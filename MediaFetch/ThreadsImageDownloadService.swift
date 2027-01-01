//
//  ThreadsImageDownloadService.swift
//  MediaFetch
//
//  Downloads images from a public Threads post. Threads image URLs are signed
//  and short-lived; the caller refreshes the resolution right before starting.
//  All conversion/resizing is done locally with macOS's built-in `sips` tool.
//

import Foundation

nonisolated enum ThreadsImageDownloadError: LocalizedError, Sendable {
    case noImagesSelected
    case imageUnavailable(Int)
    case downloadFailed(Int)
    case emptyImageData(Int)
    case network(String)
    case conversionFailed(String)
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .noImagesSelected:
            return L10n.string("threads.error.noImagesSelected")
        case .imageUnavailable(let index):
            return L10n.string("threads.error.imageNotFound", ["index": .int(index)])
        case .downloadFailed(let code):
            return L10n.string("threads.error.imageHTTP", ["code": .int(code)])
        case .emptyImageData(let index):
            return L10n.string("threads.error.imageEmpty", ["index": .int(index)])
        case .network(let detail):
            return L10n.string("threads.error.imageNetwork", ["detail": .string(detail)])
        case .conversionFailed(let detail):
            return L10n.string("threads.error.imageConversion", ["detail": .string(detail)])
        case .saveFailed(let detail):
            return L10n.string("threads.error.imageSave", ["detail": .string(detail)])
        }
    }
}

nonisolated enum ThreadsImageDownloadService {
    private static let mobileUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    private static let sipsPath = "/usr/bin/sips"

    /// Downloads the selected images (by their 1-based `ThreadsImage.index`) in
    /// order, saves them into `destination`, and updates `task` as it goes.
    static func startDownload(
        task: DownloadTask,
        options: DownloadOptions,
        destination: URL,
        resolution: ThreadsResolution,
        imageIndices: [Int]
    ) async throws {
        let byIndex = Dictionary(resolution.images.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first })
        var selected: [ThreadsImage] = []
        var seen = Set<Int>()
        for index in imageIndices {
            guard let image = byIndex[index] else {
                throw ThreadsImageDownloadError.imageUnavailable(index)
            }
            if seen.insert(index).inserted {
                selected.append(image)
            }
        }
        guard !selected.isEmpty else {
            throw ThreadsImageDownloadError.noImagesSelected
        }

        let format = options.threadsImageFormat
        let maxDimension = options.threadsImageMaxDimension
        let quality = options.threadsImageQuality
        let total = selected.count
        let totalImagesInPost = resolution.images.count
        let fileBase = sanitizedFileBase(resolution.info.title ?? "", shortcode: resolution.info.id ?? "")
        let indexList = selected.map { String($0.index) }.joined(separator: ", ")
        let dimensionText = maxDimension == .original ? L10n.string(maxDimension.localizationKey) : L10n.string(maxDimension.localizationKey, ["pixels": .int(maxDimension.rawValue)]); let optionSummary = L10n.string("log.threadsImageOptions", ["format": .string(L10n.string(format.localizationKey)), "size": .string(dimensionText), "quality": .string(L10n.string(quality.localizationKey))])

        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            throw ThreadsImageDownloadError.saveFailed(error.localizedDescription)
        }

        await MainActor.run {
            task.state = .downloading
            task.progress = 0
            task.speed = "-- MB/s"
            task.eta = "--:--"
            task.log = L10n.string("log.threadsImagesStart", ["url": .string(resolution.postURL.absoluteString), "total": .int(total), "indices": .string(indexList), "options": .string(optionSummary)]) + "\n\n"
        }

        let startedAt = Date()
        var downloadedBytes: Int64 = 0

        for (offset, image) in selected.enumerated() {
            try Task.checkCancellation()
            await MainActor.run {
                guard task.state != .cancelled else { return }
                task.appendLog(L10n.string("log.threadsImageDownloading", ["current": .int(offset + 1), "total": .int(total), "index": .int(image.index)]) + "\n")
            }

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await fetchImage(from: image.url)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as ThreadsImageDownloadError {
                throw error
            } catch {
                let detail = safeErrorMessage(error.localizedDescription, secret: image.url.absoluteString)
                throw ThreadsImageDownloadError.network(detail)
            }

            try Task.checkCancellation()
            guard !data.isEmpty else {
                throw ThreadsImageDownloadError.emptyImageData(image.index)
            }
            downloadedBytes += Int64(data.count)

            let originalExt = originalFileExtension(for: response, fallbackURL: image.url)
            let requiresConversion = format != .original
                || maxDimension != .original
                || quality != .original
            let indexSuffix = totalImagesInPost > 1 ? String(format: "_%02d", image.index) : ""

            if requiresConversion {
                await MainActor.run {
                    guard task.state != .cancelled else { return }
                    task.state = .processing
                    task.appendLog(L10n.string("log.threadsImageConverting", ["index": .int(image.index), "format": .string(L10n.string(format.localizationKey)), "size": .string(maxDimension == .original ? L10n.string(maxDimension.localizationKey) : L10n.string(maxDimension.localizationKey, ["pixels": .int(maxDimension.rawValue)]))]) + "\n")
                }
                try Task.checkCancellation()
            }

            let savedURL: URL
            do {
                savedURL = try await Task.detached(priority: .userInitiated) {
                    try saveImage(
                        data: data,
                        originalExt: originalExt,
                        imageWidth: image.width,
                        imageHeight: image.height,
                        format: format,
                        maxDimension: maxDimension,
                        quality: quality,
                        destination: destination,
                        fileBase: fileBase,
                        indexSuffix: indexSuffix
                    )
                }.value
            } catch let error as ThreadsImageDownloadError {
                throw error
            } catch {
                throw ThreadsImageDownloadError.saveFailed(error.localizedDescription)
            }

            try Task.checkCancellation()
            let done = offset + 1
            let elapsed = max(Date().timeIntervalSince(startedAt), 0.001)
            let speedMB = Double(downloadedBytes) / 1_048_576.0 / elapsed
            let remainingSeconds = Int((elapsed / Double(done) * Double(total - done)).rounded())
            let eta = remainingSeconds > 0
                ? String(format: "%d:%02d", remainingSeconds / 60, remainingSeconds % 60)
                : "--:--"

            await MainActor.run {
                guard task.state != .cancelled else { return }
                task.state = .downloading
                task.progress = Double(done) / Double(total) * 100.0
                task.speed = String(format: "%.2f MB/s", speedMB)
                task.eta = eta
                task.appendLog(L10n.string("log.threadsImageSaved", ["index": .int(image.index), "name": .string(savedURL.lastPathComponent)]) + "\n")
            }
        }

        await MainActor.run {
            guard task.state != .cancelled else { return }
            task.state = .completed
            task.progress = 100.0
            task.appendLog("\n" + L10n.string("log.threadsImagesCompleted", ["total": .int(total)]))
        }
    }

    // MARK: - Network

    private static func fetchImage(from url: URL) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "GET"
        request.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 180
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw error
        }

        guard let http = response as? HTTPURLResponse else {
            throw ThreadsImageDownloadError.network(L10n.string("threads.error.badServerResponse"))
        }
        guard (200...299).contains(http.statusCode) else {
            throw ThreadsImageDownloadError.downloadFailed(http.statusCode)
        }
        return (data, response)
    }

    // MARK: - Saving & conversion

    private static func saveImage(
        data: Data,
        originalExt: String,
        imageWidth: Int,
        imageHeight: Int,
        format: ThreadsImageFormat,
        maxDimension: ThreadsImageMaxDimension,
        quality: ThreadsImageQuality,
        destination: URL,
        fileBase: String,
        indexSuffix: String
    ) throws -> URL {
        let targetExt = format.fileExtension ?? originalExt
        let requiresConversion = format != .original
            || maxDimension != .original
            || quality != .original
        let finalNameBase = fileBase + indexSuffix

        if !requiresConversion {
            let outputURL = uniqueFileURL(in: destination, base: finalNameBase, ext: targetExt)
            do {
                try data.write(to: outputURL, options: [.atomic])
            } catch {
                throw ThreadsImageDownloadError.saveFailed(error.localizedDescription)
            }
            return outputURL
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mediafetch-image-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let inputURL = tempDir.appendingPathComponent("input.\(originalExt)")
        let outputURL = tempDir.appendingPathComponent("output.\(targetExt)")
        do {
            try data.write(to: inputURL, options: [.atomic])
        } catch {
            throw ThreadsImageDownloadError.saveFailed(error.localizedDescription)
        }

        var arguments: [String] = []
        if let sipsFormat = format.sipsFormat {
            arguments.append(contentsOf: ["-s", "format", sipsFormat])
        }
        // PNG ignores quality; avoid passing a meaningless option for it.
        if format != .png, let formatOptions = quality.formatOptions {
            arguments.append(contentsOf: ["-s", "formatOptions", "\(formatOptions)"])
        }
        if let maxPixel = maxDimension.maxPixel {
            let sourceMax = max(imageWidth, imageHeight)
            // `sips -Z` also upscales small images, so only request shrinking.
            if sourceMax == 0 || sourceMax > maxPixel {
                arguments.append(contentsOf: ["-Z", "\(maxPixel)"])
            }
        }
        arguments.append(contentsOf: [inputURL.path, "--out", outputURL.path])

        let process = Process()
        process.executableURL = URL(fileURLWithPath: sipsPath)
        process.arguments = arguments
        let errPipe = Pipe()
        let outPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = outPipe

        do {
            try process.run()
        } catch {
            throw ThreadsImageDownloadError.conversionFailed(error.localizedDescription)
        }
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let raw = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = raw.isEmpty ? L10n.string("threads.error.sipsExitCode", ["code": .int(Int(process.terminationStatus))]) : raw
            throw ThreadsImageDownloadError.conversionFailed(detail)
        }
        guard FileManager.default.fileExists(atPath: outputURL.path) else {
            throw ThreadsImageDownloadError.conversionFailed(L10n.string("threads.error.sipsNoOutput"))
        }

        let finalURL = uniqueFileURL(in: destination, base: finalNameBase, ext: targetExt)
        do {
            try FileManager.default.moveItem(at: outputURL, to: finalURL)
        } catch {
            throw ThreadsImageDownloadError.saveFailed(error.localizedDescription)
        }
        return finalURL
    }

    // MARK: - Helpers

    private static func originalFileExtension(for response: URLResponse, fallbackURL: URL) -> String {
        switch response.mimeType?.lowercased() ?? "" {
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/png": return "png"
        case "image/webp": return "webp"
        case "image/heic": return "heic"
        case "image/heif": return "heif"
        case "image/avif": return "avif"
        case "image/gif": return "gif"
        default: break
        }
        if let ext = response.url?.pathExtension.lowercased(), !ext.isEmpty {
            return ext == "jpeg" ? "jpg" : ext
        }
        let ext = fallbackURL.pathExtension.lowercased()
        if !ext.isEmpty { return ext == "jpeg" ? "jpg" : ext }
        return "jpg"
    }

    private static func sanitizedFileBase(_ title: String, shortcode: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = shortcode.isEmpty ? L10n.string("threads.imageFileFallback") : L10n.string("threads.imageFileFallbackWithCode", ["code": .string(shortcode)])
        let source = trimmed.isEmpty ? fallback : trimmed
        let invalid = CharacterSet(charactersIn: "/\\:\0\n\r\t")
        var cleaned = source.components(separatedBy: invalid).joined(separator: " ")
        cleaned = cleaned
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.isEmpty { cleaned = fallback }
        let clipped = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        return clipped.isEmpty ? fallback : clipped
    }

    private static func uniqueFileURL(in directory: URL, base: String, ext: String) -> URL {
        let safeBase = base.isEmpty ? L10n.string("threads.imageFileFallback") : base
        var candidate = directory.appendingPathComponent(safeBase).appendingPathExtension(ext)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(safeBase) (\(counter))").appendingPathExtension(ext)
            counter += 1
        }
        return candidate
    }

    private static func safeErrorMessage(_ raw: String, secret: String) -> String {
        let scrubbed = YTDLPService.redactSignedURLs(in: raw, secret: secret)
        let singleLine = scrubbed.components(separatedBy: .newlines).joined(separator: " ")
        return String(singleLine.prefix(200))
    }
}
