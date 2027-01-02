import Foundation
import Combine
internal import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AVFoundation
import CoreGraphics
import CoreMedia
import ImageIO

// MARK: - View model

nonisolated enum ConverterBatchStatus: Equatable, Sendable {
    case idle
    case preparing
    case converting(name: String, current: Int, total: Int)
    case completed(success: Int, failed: Int)
    case info(key: String)
}

@MainActor
final class ConverterViewModel: ObservableObject {
    @Published var items: [ConverterItem] = []
    @Published var selectedItemID: UUID?
    @Published var capabilities: FFmpegCapabilities?
    @Published var isLoadingCapabilities = true
    @Published var isAnalyzing = false
    @Published var isConverting = false
    @Published var overallProgress: Double = 0
    @Published var batchStatus: ConverterBatchStatus = .idle

    private var analysisCount = 0

    var pendingConvertibleItems: [ConverterItem] {
        guard let capabilities else { return [] }
        return items.filter { item in
            guard item.info.kind != .unsupported else { return false }
            if case .completed = item.status { return false }
            guard let formatID = item.outputFormatID,
                  let format = ConverterFormatCatalog.format(withID: formatID, for: item.info.kind) else {
                return false
            }
            return capabilities.supports(format)
        }
    }

    var pendingConvertibleCount: Int { pendingConvertibleItems.count }

    var completedOutputURLs: [URL] {
        items.compactMap { item in
            if case .completed(let url) = item.status { return url }
            return nil
        }
    }

    func loadCapabilities(ffmpegPath: String) async {
        guard !isConverting else { return }
        isLoadingCapabilities = true
        let loaded = await Task.detached(priority: .userInitiated) {
            FFmpegCapabilities.load(ffmpegPath: ffmpegPath)
        }.value
        capabilities = loaded
        isLoadingCapabilities = false
        refreshFormats()
    }

    private func refreshFormats() {
        var copy = items
        for index in copy.indices where copy[index].info.kind != .unsupported {
            guard let capabilities else {
                copy[index].outputFormatID = nil
                continue
            }
            let available = ConverterFormatCatalog.availableFormats(
                for: copy[index].info.kind,
                capabilities: capabilities
            )
            if let current = copy[index].outputFormatID,
               available.contains(where: { $0.id == current }) {
                continue
            }
            copy[index].outputFormatID = ConverterFormatCatalog.defaultFormat(
                for: copy[index].info.kind,
                capabilities: capabilities
            )?.id
            if case .completed = copy[index].status {
                copy[index].status = .ready
            }
        }
        if copy != items {
            items = copy
        }
    }

    func addFiles(_ urls: [URL], ffmpegPath: String) {
        guard !isConverting else { return }
        var seen = Set(items.map { $0.info.url.standardizedFileURL.path.lowercased() })
        var newURLs: [URL] = []
        for url in urls {
            let key = url.standardizedFileURL.path.lowercased()
            if seen.contains(key) { continue }
            seen.insert(key)
            newURLs.append(url)
        }
        guard !newURLs.isEmpty else { return }

        batchStatus = .idle
        overallProgress = 0
        analysisCount += 1
        isAnalyzing = true
        let capabilities = self.capabilities

        Task { [weak self] in
            for url in newURLs {
                let info = await ConverterFileInspector.inspect(url: url, ffmpegPath: ffmpegPath)
                guard let self else { return }
                guard !self.isConverting else { break }
                let key = info.url.standardizedFileURL.path.lowercased()
                if self.items.contains(where: { $0.info.url.standardizedFileURL.path.lowercased() == key }) {
                    continue
                }
                let formatID = capabilities.flatMap {
                    ConverterFormatCatalog.defaultFormat(for: info.kind, capabilities: $0)?.id
                }
                let item = ConverterItem(info: info, outputFormatID: formatID)
                self.items.append(item)
                if self.selectedItemID == nil {
                    self.selectedItemID = item.id
                }
            }
            guard let self else { return }
            self.analysisCount = max(0, self.analysisCount - 1)
            self.isAnalyzing = self.analysisCount > 0
        }
    }

    func removeItem(id: UUID) {
        guard !isConverting else { return }
        let wasSelected = selectedItemID == id
        items.removeAll { $0.id == id }
        if wasSelected {
            selectedItemID = items.first?.id
        }
        if items.isEmpty {
            batchStatus = .idle
            overallProgress = 0
        }
    }

    func clear() {
        guard !isConverting, !isAnalyzing else { return }
        items = []
        selectedItemID = nil
        batchStatus = .idle
        overallProgress = 0
    }

    func setFormat(_ formatID: String, for itemID: UUID) {
        guard !isConverting else { return }
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        let kind = items[index].info.kind
        guard let format = ConverterFormatCatalog.format(withID: formatID, for: kind),
              let capabilities, capabilities.supports(format) else { return }
        var copy = items
        copy[index].outputFormatID = formatID
        copy[index].status = .ready
        items = copy
        if case .completed = batchStatus {
            batchStatus = .idle
            overallProgress = 0
        }
    }

    func startConversion(ffmpegPath: String) {
        guard !isConverting else { return }
        guard let capabilities else {
            batchStatus = .info(key: "converter.ffmpeg.unavailable")
            return
        }
        guard FileManager.default.isExecutableFile(atPath: ffmpegPath) else {
            batchStatus = .info(key: "converter.ffmpeg.unavailable")
            return
        }

        var batch: [ConverterBatchItem] = []
        var itemIDsByURL: [String: UUID] = [:]
        for item in items {
            guard item.info.kind != .unsupported else { continue }
            if case .completed = item.status { continue }
            guard let formatID = item.outputFormatID,
                  let format = ConverterFormatCatalog.format(withID: formatID, for: item.info.kind),
                  capabilities.supports(format) else { continue }
            batch.append(ConverterBatchItem(
                url: item.info.url,
                sourceKind: item.info.kind,
                format: format
            ))
            itemIDsByURL[FFmpegService.normalizedPathKey(item.info.url)] = item.id
        }

        let jobs = ConverterBatchPlanner.plan(items: batch, capabilities: capabilities)
        guard !jobs.isEmpty else {
            batchStatus = .info(key: batch.isEmpty ? "converter.status.noConvertible" : "converter.error.formatUnavailable")
            return
        }

        isConverting = true
        overallProgress = 0
        batchStatus = .preparing
        let total = jobs.count

        Task { [weak self] in
            guard let self else { return }
            var success = 0
            var failed = 0

            for (index, job) in jobs.enumerated() {
                guard let itemID = itemIDsByURL[FFmpegService.normalizedPathKey(job.inputURL)] else { continue }
                self.setItem(itemID) { $0.status = .converting(progress: 0) }
                self.batchStatus = .converting(
                    name: job.inputURL.lastPathComponent,
                    current: index + 1,
                    total: total
                )

                do {
                    let outputURL = try await FFmpegService.convert(
                        inputFile: job.inputURL,
                        outputFormat: job.outputFormatID,
                        ffmpegPath: ffmpegPath,
                        outputURL: job.outputURL,
                        outputArguments: job.arguments,
                        progressHandler: { value in
                            Task { @MainActor in
                                guard self.isConverting else { return }
                                if self.updateProgress(itemID: itemID, value: value) {
                                    let fraction = min(max(value, 0), 100) / 100
                                    self.overallProgress = (Double(index) + fraction) / Double(total) * 100
                                }
                            }
                        },
                        logHandler: { _ in }
                    )
                    self.setItem(itemID) { $0.status = .completed(outputURL: outputURL) }
                    success += 1
                } catch {
                    self.setItem(itemID) { $0.status = .failed(message: error.localizedDescription) }
                    failed += 1
                }
                self.overallProgress = Double(index + 1) / Double(total) * 100
            }

            self.overallProgress = 100
            self.isConverting = false
            self.batchStatus = .completed(success: success, failed: failed)
        }
    }

    private func setItem(_ id: UUID, _ transform: (inout ConverterItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var copy = items
        transform(&copy[index])
        items = copy
    }

    private func updateProgress(itemID: UUID, value: Double) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return false }
        guard case .converting = items[index].status else { return false }
        var copy = items
        copy[index].status = .converting(progress: value)
        items = copy
        return true
    }
}

// MARK: - Formatting helpers

nonisolated enum ConverterFormatting {
    static func fileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

// MARK: - Thumbnails

nonisolated enum ConverterThumbnailGenerator {
    static func imageData(url: URL, maxPixelSize: CGFloat) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return pngData(from: image)
    }

    static func videoFrameData(url: URL, duration: TimeInterval?, ffmpegPath: String?) async -> Data? {
        if let data = await videoFrameDataUsingAVFoundation(url: url, duration: duration) {
            return data
        }
        guard let ffmpegPath else { return nil }
        return await Task.detached(priority: .utility) {
            videoFrameDataUsingFFmpeg(url: url, duration: duration, ffmpegPath: ffmpegPath)
        }.value
    }

    private static func videoFrameDataUsingAVFoundation(url: URL, duration: TimeInterval?) async -> Data? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        let seconds = frameTime(duration: duration)
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        do {
            let result = try await generator.image(at: time)
            return pngData(from: result.image)
        } catch {
            return nil
        }
    }

    private static func videoFrameDataUsingFFmpeg(url: URL, duration: TimeInterval?, ffmpegPath: String) -> Data? {
        guard !ffmpegPath.isEmpty, FileManager.default.isExecutableFile(atPath: ffmpegPath) else { return nil }
        let process = Process()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: ffmpegPath)
        let seconds = frameTime(duration: duration)
        process.arguments = [
            "-hide_banner", "-loglevel", "error", "-nostdin",
            "-ss", String(format: "%.2f", seconds),
            "-i", url.path,
            "-frames:v", "1",
            "-vf", "scale=w=640:h=-2:force_original_aspect_ratio=decrease",
            "-f", "image2pipe", "-vcodec", "png", "-"
        ]
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = (try? outputPipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !data.isEmpty else { return nil }
        return data
    }

    private static func frameTime(duration: TimeInterval?) -> Double {
        guard let duration, duration > 0 else { return 0 }
        return min(1.0, duration * 0.25)
    }

    private static func pngData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

@MainActor
enum ConverterThumbnailLoader {
    private static let cache = NSCache<NSString, NSImage>()
    private static var failedKeys = Set<String>()

    static func load(
        url: URL,
        kind: ConverterMediaKind,
        ffmpegPath: String?,
        duration: TimeInterval?
    ) async -> NSImage? {
        guard kind == .image || kind == .video else { return nil }
        let keyString = "\(url.path)|\(kind.rawValue)|\(ffmpegPath ?? "")"
        let key = keyString as NSString
        if let cached = cache.object(forKey: key) { return cached }
        if failedKeys.contains(keyString) { return nil }

        let data: Data?
        if kind == .image {
            data = await Task.detached(priority: .utility) {
                ConverterThumbnailGenerator.imageData(url: url, maxPixelSize: 640)
            }.value
        } else {
            data = await ConverterThumbnailGenerator.videoFrameData(
                url: url, duration: duration, ffmpegPath: ffmpegPath
            )
        }
        guard let data, let image = NSImage(data: data) else {
            failedKeys.insert(keyString)
            return nil
        }
        cache.setObject(image, forKey: key)
        return image
    }
}

// MARK: - Converter view

extension MainView {
    struct ConverterView: View {
        @EnvironmentObject var localization: LocalizationManager
        @EnvironmentObject var manager: DownloadManager
        @StateObject private var model = ConverterViewModel()
        @State private var isDraggingEmpty = false
        @State private var isDraggingCompact = false

        private var ffmpegPath: String {
            ToolManager.shared.resolvePath(for: .ffmpeg, userPath: manager.ffmpegPath) ?? manager.ffmpegPath
        }

        var body: some View {
            ZStack {
                Color(NSColor.windowBackgroundColor).ignoresSafeArea()
                if model.items.isEmpty {
                    emptyState
                } else {
                    converterContent
                }
            }
            .navigationTitle(L10n.string("converter.title"))
            .task(id: ffmpegPath) {
                await model.loadCapabilities(ffmpegPath: ffmpegPath)
            }
        }

        // MARK: Empty state

        private var emptyState: some View {
            VStack(spacing: 22) {
                Spacer(minLength: 16)
                VStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 42, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(L10n.string("converter.empty.title"))
                        .font(.title2.weight(.semibold))
                    Text(L10n.string("converter.empty.subtitle"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                dropZone(isTargeted: $isDraggingEmpty, large: true)
                if model.isAnalyzing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.string("converter.analyzing"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button {
                        chooseFiles()
                    } label: {
                        Label(L10n.string("converter.chooseFiles"), systemImage: "folder")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                if !model.isLoadingCapabilities && model.capabilities == nil {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(L10n.string("converter.ffmpeg.unavailable"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: 420, alignment: .leading)
                }
                Spacer(minLength: 16)
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }

        // MARK: Main content

        private var converterContent: some View {
            VStack(spacing: 0) {
                dropZone(isTargeted: $isDraggingCompact, large: false)
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 12)

                Divider()

                HStack(spacing: 0) {
                    List(selection: $model.selectedItemID) {
                        ForEach(model.items) { item in
                            fileRow(for: item)
                                .tag(item.id)
                        }
                    }
                    .listStyle(.inset)
                    .frame(minWidth: 270, idealWidth: 330, maxWidth: 400)

                    Divider()

                    detailPane(for: selectedItem)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                footerBar
            }
        }

        private var selectedItem: ConverterItem? {
            if let id = model.selectedItemID,
               let item = model.items.first(where: { $0.id == id }) {
                return item
            }
            return model.items.first
        }

        private func dropZone(isTargeted: Binding<Bool>, large: Bool) -> some View {
            let dragging = isTargeted.wrappedValue
            return VStack(spacing: large ? 10 : 0) {
                if large {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(dragging ? Color.accentColor : Color.secondary)
                    Text(L10n.string("converter.dropHint"))
                        .font(.headline)
                    Text(L10n.string("converter.orChoose"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "square.and.arrow.down")
                            .foregroundStyle(dragging ? Color.accentColor : Color.secondary)
                        Text(L10n.string("converter.dropMore"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if model.isAnalyzing {
                            ProgressView().controlSize(.small)
                            Text(L10n.string("converter.analyzing"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Button(L10n.string("converter.addFiles")) {
                                chooseFiles()
                            }
                            .controlSize(.small)
                            .disabled(model.isConverting)
                        }
                    }
                }
            }
            .frame(maxWidth: large ? 500 : .infinity, minHeight: large ? 200 : 40)
            .padding(.horizontal, large ? 24 : 10)
            .padding(.vertical, large ? 20 : 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(dragging ? Color.accentColor.opacity(0.08) : Color(NSColor.controlBackgroundColor).opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        dragging ? Color.accentColor : Color.secondary.opacity(0.35),
                        style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])
                    )
            )
            .onDrop(of: [UTType.fileURL], isTargeted: isTargeted) { providers in
                handleDrop(providers)
            }
        }

        private func fileRow(for item: ConverterItem) -> some View {
            HStack(spacing: 12) {
                ConverterPreviewImage(
                    url: item.info.url,
                    kind: item.info.kind,
                    ffmpegPath: ffmpegPath,
                    duration: item.info.details.duration,
                    style: .row
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(item.info.url.lastPathComponent)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 5) {
                        Text(L10n.string(item.info.kind.localizationKey))
                        Text("·")
                        Text(item.info.formatLabel)
                        Text("·")
                        Text(ConverterFormatting.fileSize(item.info.fileSize))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                    switch item.status {
                    case .ready:
                        if item.info.kind != .unsupported, let formatID = item.outputFormatID {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.right")
                                Text(formatID.uppercased())
                            }
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                        } else if item.info.kind == .unsupported {
                            Text(L10n.string("converter.unsupported.title"))
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    case .converting(let progress):
                        ProgressView(value: progress, total: 100)
                            .progressViewStyle(.linear)
                            .frame(maxWidth: 180)
                    case .completed(let outputURL):
                        Text(outputURL.lastPathComponent)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    case .failed(let message):
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 6)

                statusIcon(for: item)
            }
            .padding(.vertical, 4)
            .contextMenu {
                if !model.isConverting {
                    Button(role: .destructive) {
                        model.removeItem(id: item.id)
                    } label: {
                        Label(L10n.string("converter.remove"), systemImage: "trash")
                    }
                }
            }
        }

        @ViewBuilder
        private func statusIcon(for item: ConverterItem) -> some View {
            switch item.status {
            case .converting:
                ProgressView().controlSize(.small)
            case .completed:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
            case .ready:
                if item.info.kind == .unsupported {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }

        // MARK: Detail pane

        @ViewBuilder
        private func detailPane(for item: ConverterItem?) -> some View {
            if let item {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ConverterPreviewImage(
                            url: item.info.url,
                            kind: item.info.kind,
                            ffmpegPath: ffmpegPath,
                            duration: item.info.details.duration,
                            style: .detail
                        )

                        VStack(alignment: .leading, spacing: 8) {
                            Text(item.info.url.lastPathComponent)
                                .font(.title3.weight(.semibold))
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)

                            HStack(spacing: 8) {
                                kindBadge(for: item.info.kind)
                                Text(item.info.formatLabel)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("·")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                Text(ConverterFormatting.fileSize(item.info.fileSize))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if item.info.kind == .unsupported {
                            unsupportedNotice
                        } else {
                            infoSection(for: item)
                            formatSection(for: item)
                        }

                        statusSection(for: item)

                        if !model.isConverting {
                            Button(role: .destructive) {
                                model.removeItem(id: item.id)
                            } label: {
                                Label(L10n.string("converter.remove"), systemImage: "trash")
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 560, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 34, weight: .light))
                    Text(L10n.string("converter.selectFileHint"))
                        .font(.callout)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }

        private func kindBadge(for kind: ConverterMediaKind) -> some View {
            Text(L10n.string(kind.localizationKey))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(
                    Capsule().fill(Color.secondary.opacity(0.12))
                )
        }

        private var unsupportedNotice: some View {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.string("converter.unsupported.title"))
                        .font(.callout.weight(.semibold))
                    Text(L10n.string("converter.unsupported.message"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }

        private func infoSection(for item: ConverterItem) -> some View {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                infoRow(L10n.string("converter.info.format"), item.info.formatLabel)
                infoRow(L10n.string("converter.info.size"), ConverterFormatting.fileSize(item.info.fileSize))
                if let width = item.info.details.width, let height = item.info.details.height {
                    infoRow(L10n.string("converter.info.dimensions"), "\(width) × \(height)")
                }
                if let duration = item.info.details.duration {
                    infoRow(L10n.string("converter.info.duration"), ConverterFormatting.duration(duration))
                }
                if let codec = item.info.details.videoCodec {
                    infoRow(L10n.string("converter.info.videoCodec"), codec.uppercased())
                }
                if let codec = item.info.details.audioCodec {
                    infoRow(L10n.string("converter.info.audioCodec"), codec.uppercased())
                }
                if let rate = item.info.details.sampleRate {
                    infoRow(L10n.string("converter.info.sampleRate"), "\(rate) Hz")
                }
                if let channels = item.info.details.channels {
                    infoRow(
                        L10n.string("converter.info.channels"),
                        L10n.string("converter.info.channelsValue", ["count": .int(channels)])
                    )
                }
            }
        }

        @ViewBuilder
        private func infoRow(_ label: String, _ value: String) -> some View {
            GridRow {
                Text(label)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .gridColumnAlignment(.trailing)
                Text(value)
                    .font(.callout)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        @ViewBuilder
        private func formatSection(for item: ConverterItem) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.string("converter.outputFormat"))
                    .font(.headline)

                if model.isLoadingCapabilities {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.string("converter.loadingFormats"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else if let capabilities = model.capabilities {
                    let sections = ConverterFormatCatalog.sections(
                        for: item.info.kind,
                        capabilities: capabilities
                    )
                    if sections.isEmpty {
                        Text(L10n.string("converter.noFormats"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ConverterFormatPicker(
                            sections: sections,
                            selectedFormatID: item.outputFormatID,
                            sourceKind: item.info.kind,
                            isDisabled: model.isConverting
                        ) { formatID in
                            model.setFormat(formatID, for: item.id)
                        }
                    }
                } else {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(L10n.string("converter.ffmpeg.unavailable"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }

        @ViewBuilder
        private func statusSection(for item: ConverterItem) -> some View {
            switch item.status {
            case .ready:
                EmptyView()
            case .converting(let progress):
                HStack(spacing: 8) {
                    ProgressView(value: progress, total: 100)
                        .frame(width: 140)
                    Text("\(Int(progress.rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            case .completed(let outputURL):
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.string("converter.completed.output", [
                            "name": .string(outputURL.lastPathComponent)
                        ]))
                        .font(.callout.weight(.medium))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        Button(L10n.string("converter.revealInFinder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([outputURL])
                        }
                        .controlSize(.small)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            case .failed(let message):
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.string("converter.failed.title"))
                            .font(.callout.weight(.semibold))
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }

        // MARK: Footer

        private var footerBar: some View {
            HStack(spacing: 12) {
                if model.isConverting {
                    ProgressView(value: model.overallProgress, total: 100)
                        .progressViewStyle(.linear)
                        .frame(width: 160)
                }
                if let message = footerMessage {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if !model.completedOutputURLs.isEmpty && !model.isConverting {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting(model.completedOutputURLs)
                    } label: {
                        Label(L10n.string("converter.revealInFinder"), systemImage: "folder")
                    }
                }
                Button(L10n.string("converter.clear")) {
                    model.clear()
                }
                .disabled(model.isConverting || model.isAnalyzing)
                Button {
                    model.startConversion(ffmpegPath: ffmpegPath)
                } label: {
                    Label(startButtonTitle, systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canStart)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color(NSColor.windowBackgroundColor))
        }

        private var startButtonTitle: String {
            let count = model.pendingConvertibleCount
            if count > 1 {
                return L10n.string("converter.startMultiple", ["count": .int(count)])
            }
            return L10n.string("converter.start")
        }

        private var canStart: Bool {
            !model.isConverting && !model.isAnalyzing && model.capabilities != nil
                && model.pendingConvertibleCount > 0
        }

        private var footerMessage: String? {
            switch model.batchStatus {
            case .idle:
                if !model.items.contains(where: { $0.info.kind != .unsupported }) {
                    return L10n.string("converter.status.noConvertible")
                }
                if model.isLoadingCapabilities { return nil }
                if model.capabilities == nil {
                    return L10n.string("converter.ffmpeg.unavailable")
                }
                if model.pendingConvertibleCount > 0 {
                    return L10n.string("converter.status.ready")
                }
                return nil
            case .preparing:
                return L10n.string("converter.preparing")
            case .converting(let name, let current, let total):
                return L10n.string("converter.convertingFile", [
                    "name": .string(name),
                    "current": .int(current),
                    "total": .int(total)
                ])
            case .completed(let success, let failed):
                if failed > 0 {
                    return L10n.string("converter.batchCompletedWithFailures", [
                        "success": .int(success),
                        "failed": .int(failed)
                    ])
                }
                return L10n.string("converter.batchCompleted", ["count": .int(success)])
            case .info(let key):
                return L10n.string(key)
            }
        }

        // MARK: Actions

        private func chooseFiles() {
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsOtherFileTypes = true
            panel.title = L10n.string("converter.chooseFiles")
            if panel.runModal() == .OK {
                model.addFiles(panel.urls, ffmpegPath: ffmpegPath)
            }
        }

        private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
            guard !providers.isEmpty else { return false }
            let collector = URLDropCollector()
            let group = DispatchGroup()
            for provider in providers {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { object, _ in
                    if let url = object {
                        collector.append(url)
                    }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                let urls = collector.snapshot()
                if !urls.isEmpty {
                    model.addFiles(urls, ffmpegPath: ffmpegPath)
                }
            }
            return true
        }
    }
}

// MARK: - Supporting views

private nonisolated final class URLDropCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }

    func snapshot() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}

private struct ConverterPreviewImage: View {
    enum Style {
        case row
        case detail
    }

    let url: URL
    let kind: ConverterMediaKind
    let ffmpegPath: String?
    let duration: TimeInterval?
    let style: Style

    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(NSColor.controlBackgroundColor))

            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: style == .row ? .fill : .fit)
                    .padding(style == .detail ? 6 : 0)
            } else {
                Image(systemName: placeholderSymbol)
                    .font(.system(size: style == .row ? 15 : 34, weight: .regular))
                    .foregroundStyle(.secondary)
            }

            if style == .detail, kind == .video, image != nil {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Image(systemName: "play.fill")
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(Circle().fill(Color.black.opacity(0.55)))
                            .padding(10)
                    }
                }
            }
        }
        .frame(width: style == .row ? 56 : nil, height: style == .row ? 40 : 220)
        .frame(maxWidth: style == .row ? 56 : .infinity)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .task(id: url) {
            image = await ConverterThumbnailLoader.load(
                url: url,
                kind: kind,
                ffmpegPath: ffmpegPath,
                duration: duration
            )
        }
    }

    private var cornerRadius: CGFloat {
        style == .row ? 6 : 10
    }

    private var placeholderSymbol: String {
        switch kind {
        case .image: return "photo"
        case .video: return "film"
        case .audio: return "waveform"
        case .unsupported: return "doc.questionmark"
        }
    }
}

private struct ConverterFormatPicker: View {
    let sections: [ConverterFormatSection]
    let selectedFormatID: String?
    let sourceKind: ConverterMediaKind
    let isDisabled: Bool
    let onSelect: (String) -> Void

    private let columns = [GridItem(.adaptive(minimum: 78, maximum: 150), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 8) {
                    Text(sectionTitle(for: section.group))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                        ForEach(section.formats) { format in
                            Button {
                                onSelect(format.id)
                            } label: {
                                Text(format.title)
                                    .font(.callout.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 10)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(selectedFormatID == format.id
                                                  ? Color.accentColor
                                                  : Color(NSColor.controlBackgroundColor))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(
                                                selectedFormatID == format.id
                                                    ? Color.clear
                                                    : Color.primary.opacity(0.12),
                                                lineWidth: 1
                                            )
                                    )
                                    .foregroundStyle(selectedFormatID == format.id ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                            .disabled(isDisabled)
                        }
                    }
                }
            }
        }
    }

    private func sectionTitle(for group: ConverterFormatGroup) -> String {
        if sourceKind == .video && group == .audio {
            return L10n.string("converter.formatGroup.audioOnly")
        }
        return L10n.string(group.localizationKey)
    }
}
