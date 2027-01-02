import Foundation
import ImageIO

// MARK: - Media kinds and file information

nonisolated enum ConverterMediaKind: String, Sendable, Equatable {
    case image
    case video
    case audio
    case unsupported

    var localizationKey: String { "converter.kind.\(rawValue)" }
}

nonisolated struct ConverterMediaDetails: Equatable, Sendable {
    var width: Int?
    var height: Int?
    var duration: TimeInterval?
    var videoCodec: String?
    var audioCodec: String?
    var sampleRate: Int?
    var channels: Int?
}

nonisolated struct ConverterFileInfo: Equatable, Sendable {
    let url: URL
    let kind: ConverterMediaKind
    let formatLabel: String
    let fileSize: Int64
    let details: ConverterMediaDetails

    var fileExtension: String { url.pathExtension.lowercased() }
}

nonisolated enum ConverterItemStatus: Equatable, Sendable {
    case ready
    case converting(progress: Double)
    case completed(outputURL: URL)
    case failed(message: String)
}

nonisolated struct ConverterItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let info: ConverterFileInfo
    var outputFormatID: String?
    var status: ConverterItemStatus

    init(id: UUID = UUID(), info: ConverterFileInfo, outputFormatID: String? = nil, status: ConverterItemStatus = .ready) {
        self.id = id
        self.info = info
        self.outputFormatID = outputFormatID
        self.status = status
    }
}

// MARK: - Output formats

nonisolated struct ConverterOutputFormat: Hashable, Sendable, Identifiable {
    /// File extension without the leading dot, e.g. `mp4`.
    let id: String
    /// Technical format name; not language dependent.
    let title: String
    /// FFmpeg muxer that must be available.
    let muxer: String
    /// Acceptable FFmpeg video encoders, in preference order.
    let videoEncoderCandidates: [String]
    /// Acceptable FFmpeg audio encoders, in preference order.
    let audioEncoderCandidates: [String]
    /// Extra arguments appended after the resolved codec arguments.
    let extraArguments: [String]

    var fileExtension: String { id }
    var isAudioOnly: Bool { videoEncoderCandidates.isEmpty && !audioEncoderCandidates.isEmpty }
}

nonisolated enum ConverterFormatGroup: String, Sendable, Equatable {
    case image
    case video
    case audio

    var localizationKey: String { "converter.formatGroup.\(rawValue)" }
}

nonisolated struct ConverterFormatSection: Identifiable, Equatable, Sendable {
    let group: ConverterFormatGroup
    let formats: [ConverterOutputFormat]
    var id: String { group.rawValue }
}

nonisolated struct ConverterBatchItem: Equatable, Sendable {
    let url: URL
    let sourceKind: ConverterMediaKind
    let format: ConverterOutputFormat
}

nonisolated struct ConverterConversionJob: Equatable, Sendable {
    let inputURL: URL
    let outputFormatID: String
    let outputURL: URL
    let arguments: [String]
}

nonisolated enum ConverterFormatCatalog {
    // Image outputs
    static let png = ConverterOutputFormat(
        id: "png", title: "PNG", muxer: "image2",
        videoEncoderCandidates: ["png"], audioEncoderCandidates: [], extraArguments: []
    )
    static let jpg = ConverterOutputFormat(
        id: "jpg", title: "JPEG", muxer: "image2",
        videoEncoderCandidates: ["mjpeg"], audioEncoderCandidates: [], extraArguments: ["-q:v", "2"]
    )
    static let gif = ConverterOutputFormat(
        id: "gif", title: "GIF", muxer: "gif",
        videoEncoderCandidates: ["gif"], audioEncoderCandidates: [], extraArguments: []
    )
    static let webp = ConverterOutputFormat(
        id: "webp", title: "WebP", muxer: "webp",
        videoEncoderCandidates: ["libwebp", "libwebp_anim", "webp"], audioEncoderCandidates: [], extraArguments: []
    )

    // Video outputs
    static let mp4 = ConverterOutputFormat(
        id: "mp4", title: "MP4", muxer: "mp4",
        videoEncoderCandidates: ["libx264", "h264_videotoolbox"],
        audioEncoderCandidates: ["aac", "aac_at"], extraArguments: []
    )
    static let mkv = ConverterOutputFormat(
        id: "mkv", title: "MKV", muxer: "matroska",
        videoEncoderCandidates: ["libx264", "h264_videotoolbox"],
        audioEncoderCandidates: ["aac", "aac_at"], extraArguments: []
    )
    static let mov = ConverterOutputFormat(
        id: "mov", title: "MOV", muxer: "mov",
        videoEncoderCandidates: ["libx264", "h264_videotoolbox"],
        audioEncoderCandidates: ["aac", "aac_at"], extraArguments: []
    )
    static let webm = ConverterOutputFormat(
        id: "webm", title: "WebM", muxer: "webm",
        videoEncoderCandidates: ["libvpx-vp9", "libvpx"],
        audioEncoderCandidates: ["libopus"], extraArguments: []
    )

    // Audio outputs
    static let mp3 = ConverterOutputFormat(
        id: "mp3", title: "MP3", muxer: "mp3",
        videoEncoderCandidates: [], audioEncoderCandidates: ["libmp3lame"], extraArguments: []
    )
    static let m4a = ConverterOutputFormat(
        id: "m4a", title: "M4A", muxer: "ipod",
        videoEncoderCandidates: [], audioEncoderCandidates: ["aac", "aac_at"], extraArguments: []
    )
    static let wav = ConverterOutputFormat(
        id: "wav", title: "WAV", muxer: "wav",
        videoEncoderCandidates: [], audioEncoderCandidates: ["pcm_s16le"], extraArguments: []
    )
    static let flac = ConverterOutputFormat(
        id: "flac", title: "FLAC", muxer: "flac",
        videoEncoderCandidates: [], audioEncoderCandidates: ["flac"], extraArguments: []
    )

    static var imageFormats: [ConverterOutputFormat] { [png, jpg, gif, webp] }
    static var videoFormats: [ConverterOutputFormat] { [mp4, mkv, mov, webm, gif] }
    static var audioFormats: [ConverterOutputFormat] { [mp3, m4a, wav, flac] }

    /// Formats offered for a source kind before checking FFmpeg capabilities.
    static func candidateFormats(for kind: ConverterMediaKind) -> [ConverterOutputFormat] {
        switch kind {
        case .image:
            return imageFormats
        case .video:
            // Keep the existing ability to extract audio from video files.
            return videoFormats + audioFormats
        case .audio:
            return audioFormats
        case .unsupported:
            return []
        }
    }

    /// Formats that the configured FFmpeg build can actually produce.
    static func availableFormats(
        for kind: ConverterMediaKind,
        capabilities: FFmpegCapabilities
    ) -> [ConverterOutputFormat] {
        candidateFormats(for: kind).filter { capabilities.supports($0) }
    }

    static func sections(
        for kind: ConverterMediaKind,
        capabilities: FFmpegCapabilities
    ) -> [ConverterFormatSection] {
        let images = imageFormats.filter { capabilities.supports($0) }
        let videos = videoFormats.filter { capabilities.supports($0) }
        let audios = audioFormats.filter { capabilities.supports($0) }

        var result: [ConverterFormatSection] = []
        switch kind {
        case .image:
            if !images.isEmpty {
                result.append(ConverterFormatSection(group: .image, formats: images))
            }
        case .video:
            if !videos.isEmpty {
                result.append(ConverterFormatSection(group: .video, formats: videos))
            }
            if !audios.isEmpty {
                result.append(ConverterFormatSection(group: .audio, formats: audios))
            }
        case .audio:
            if !audios.isEmpty {
                result.append(ConverterFormatSection(group: .audio, formats: audios))
            }
        case .unsupported:
            break
        }
        return result
    }

    static func defaultFormat(
        for kind: ConverterMediaKind,
        capabilities: FFmpegCapabilities
    ) -> ConverterOutputFormat? {
        let available = availableFormats(for: kind, capabilities: capabilities)
        let preferredID: String
        switch kind {
        case .image: preferredID = png.id
        case .video: preferredID = mp4.id
        case .audio: preferredID = mp3.id
        case .unsupported: return nil
        }
        return available.first(where: { $0.id == preferredID }) ?? available.first
    }

    static func format(withID id: String, for kind: ConverterMediaKind) -> ConverterOutputFormat? {
        candidateFormats(for: kind).first(where: { $0.id == id })
    }
}

// MARK: - FFmpeg capabilities

nonisolated struct FFmpegCapabilities: Equatable, Sendable {
    let encoders: Set<String>
    let muxers: Set<String>

    static let none = FFmpegCapabilities(encoders: [], muxers: [])

    func supports(_ format: ConverterOutputFormat) -> Bool {
        guard muxers.contains(format.muxer) else { return false }
        if !format.videoEncoderCandidates.isEmpty {
            guard format.videoEncoderCandidates.contains(where: encoders.contains) else { return false }
        }
        if !format.audioEncoderCandidates.isEmpty {
            guard format.audioEncoderCandidates.contains(where: encoders.contains) else { return false }
        }
        return true
    }

    private func chosenEncoder(from candidates: [String]) -> String? {
        candidates.first(where: encoders.contains)
    }

    /// Resolves explicit FFmpeg arguments for a format, or returns nil when the
    /// current FFmpeg build cannot produce it.
    func resolvedArguments(
        for format: ConverterOutputFormat,
        sourceKind: ConverterMediaKind
    ) -> [String]? {
        guard supports(format) else { return nil }
        var arguments: [String] = []

        if format.isAudioOnly {
            guard let audio = chosenEncoder(from: format.audioEncoderCandidates) else { return nil }
            arguments += ["-vn", "-c:a", audio]
        } else {
            guard let video = chosenEncoder(from: format.videoEncoderCandidates) else { return nil }
            if format.audioEncoderCandidates.isEmpty {
                arguments += ["-an"]
            } else if let audio = chosenEncoder(from: format.audioEncoderCandidates) {
                arguments += ["-c:a", audio]
            } else {
                return nil
            }
            arguments += ["-c:v", video]
            if sourceKind == .image {
                arguments += ["-frames:v", "1"]
            }
        }

        arguments += format.extraArguments
        return arguments
    }

    static func parse(encodersOutput: String, muxersOutput: String) -> FFmpegCapabilities {
        var encoders: Set<String> = []
        var inEncoderTable = false
        for rawLine in encodersOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("------") {
                inEncoderTable = true
                continue
            }
            guard inEncoderTable, !line.isEmpty else { continue }
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard tokens.count >= 2 else { continue }
            let flags = tokens[0]
            guard flags.count == 6,
                  flags.allSatisfy({ $0.isLetter || $0 == "." }),
                  flags.contains(".") else { continue }
            encoders.insert(tokens[1])
        }

        var muxers: Set<String> = []
        for rawLine in muxersOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("Formats:") else { continue }
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard tokens.count >= 2 else { continue }
            let flags = tokens[0]
            guard flags.count <= 2,
                  flags.contains("E"),
                  flags.allSatisfy({ "DE.".contains($0) }),
                  tokens[1] != "=" else { continue }
            muxers.insert(tokens[1])
        }

        return FFmpegCapabilities(encoders: encoders, muxers: muxers)
    }

    /// Asks the configured FFmpeg binary which encoders and muxers it has.
    /// Returns nil when FFmpeg is missing or produces no capability data.
    static func load(ffmpegPath: String) -> FFmpegCapabilities? {
        guard !ffmpegPath.isEmpty,
              FileManager.default.isExecutableFile(atPath: ffmpegPath),
              let encodersOutput = run(executable: ffmpegPath, arguments: ["-hide_banner", "-encoders"]),
              let muxersOutput = run(executable: ffmpegPath, arguments: ["-hide_banner", "-muxers"]) else {
            return nil
        }
        let capabilities = parse(encodersOutput: encodersOutput, muxersOutput: muxersOutput)
        guard !capabilities.encoders.isEmpty, !capabilities.muxers.isEmpty else { return nil }
        return capabilities
    }

    private static func run(executable: String, arguments: [String]) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Magic-byte signatures

nonisolated struct ConverterMagicSignature: Equatable, Sendable {
    let kind: ConverterMediaKind
    let label: String
}

nonisolated enum ConverterMagic {
    /// Recognizes common media containers from their leading bytes. The file
    /// extension is only used to label ambiguous containers (e.g. MKV vs WebM).
    static func sniff(data: Data, fileExtension: String) -> ConverterMagicSignature? {
        let bytes = [UInt8](data.prefix(64))
        let ext = fileExtension.lowercased()

        func matches(_ pattern: [UInt8], at offset: Int = 0) -> Bool {
            guard bytes.count >= offset + pattern.count else { return false }
            for (index, byte) in pattern.enumerated() where bytes[offset + index] != byte {
                return false
            }
            return true
        }
        func ascii(_ value: String, at offset: Int = 0) -> Bool {
            matches(Array(value.utf8), at: offset)
        }

        // Images
        if matches([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return ConverterMagicSignature(kind: .image, label: "PNG")
        }
        if matches([0xFF, 0xD8, 0xFF]) {
            return ConverterMagicSignature(kind: .image, label: "JPEG")
        }
        if ascii("GIF87a") || ascii("GIF89a") {
            return ConverterMagicSignature(kind: .image, label: "GIF")
        }
        if ascii("RIFF"), ascii("WEBP", at: 8) {
            return ConverterMagicSignature(kind: .image, label: "WebP")
        }
        if matches([0x49, 0x49, 0x2A, 0x00]) || matches([0x4D, 0x4D, 0x00, 0x2A]) {
            return ConverterMagicSignature(kind: .image, label: "TIFF")
        }
        if ascii("BM"), bytes.count >= 14 {
            return ConverterMagicSignature(kind: .image, label: "BMP")
        }

        // RIFF audio / video
        if ascii("RIFF"), ascii("WAVE", at: 8) {
            return ConverterMagicSignature(kind: .audio, label: "WAV")
        }
        if ascii("RIFF"), ascii("AVI ", at: 8) {
            return ConverterMagicSignature(kind: .video, label: "AVI")
        }

        // Audio containers
        if ascii("fLaC") {
            return ConverterMagicSignature(kind: .audio, label: "FLAC")
        }
        if ascii("OggS") {
            let isVideo = ext == "ogv"
            return ConverterMagicSignature(kind: isVideo ? .video : .audio, label: isVideo ? "OGV" : "OGG")
        }
        if ascii("FORM"), ascii("AIFF", at: 8) || ascii("AIFC", at: 8) {
            return ConverterMagicSignature(kind: .audio, label: "AIFF")
        }

        // Matroska / WebM
        if matches([0x1A, 0x45, 0xDF, 0xA3]) {
            let label = ext == "webm" ? "WebM" : "MKV"
            let kind: ConverterMediaKind = ext == "mka" ? .audio : .video
            return ConverterMagicSignature(kind: kind, label: label)
        }

        // Flash video
        if ascii("FLV") {
            return ConverterMagicSignature(kind: .video, label: "FLV")
        }

        // ISO base media file format (MP4, MOV, M4A, HEIC, AVIF...)
        if ascii("ftyp", at: 4), bytes.count >= 12 {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
            let imageBrands = ["heic", "heix", "hevc", "hevx", "mif1", "msf1", "avif", "avis"]
            if imageBrands.contains(brand) {
                return ConverterMagicSignature(kind: .image, label: brand.hasPrefix("avi") ? "AVIF" : "HEIC")
            }
            if brand == "M4A " || brand == "M4B " {
                return ConverterMagicSignature(kind: .audio, label: "M4A")
            }
            if brand == "qt  " {
                return ConverterMagicSignature(kind: .video, label: "MOV")
            }
            let videoExtensions = ["mp4", "m4v", "mov", "3gp", "3g2"]
            let label = videoExtensions.contains(ext) ? ext.uppercased() : "MP4"
            return ConverterMagicSignature(kind: .video, label: label)
        }

        // MP3 / ADTS AAC frame sync or ID3 tag
        if ascii("ID3") {
            return ConverterMagicSignature(kind: .audio, label: "MP3")
        }
        if bytes.count >= 2, bytes[0] == 0xFF, (bytes[1] & 0xE0) == 0xE0 {
            let label = (bytes[1] & 0x06) == 0 ? "AAC" : "MP3"
            return ConverterMagicSignature(kind: .audio, label: label)
        }

        return nil
    }
}

// MARK: - FFmpeg stream probe

nonisolated struct ConverterFFmpegProbe: Equatable, Sendable {
    var hasVideo = false
    var hasAudio = false
    var width: Int?
    var height: Int?
    var duration: TimeInterval?
    var videoCodec: String?
    var audioCodec: String?
    var sampleRate: Int?
    var channels: Int?
}

nonisolated enum ConverterFileInspector {
    /// Inspects a file off the main actor and returns its detected media kind
    /// and basic metadata. Detection uses file contents (magic bytes, ImageIO
    /// and FFmpeg stream probing), not just the file extension.
    static func inspect(url: URL, ffmpegPath: String?) async -> ConverterFileInfo {
        await Task.detached(priority: .userInitiated) {
            inspectSync(url: url, ffmpegPath: ffmpegPath)
        }.value
    }

    static func inspectSync(url: URL, ffmpegPath: String?) -> ConverterFileInfo {
        let ext = url.pathExtension.lowercased()
        let fallbackLabel = ext.isEmpty ? "—" : ext.uppercased()
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        let fileSize = Int64(values?.fileSize ?? 0)

        if values?.isDirectory == true {
            return ConverterFileInfo(
                url: url, kind: .unsupported, formatLabel: fallbackLabel,
                fileSize: 0, details: ConverterMediaDetails()
            )
        }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            return ConverterFileInfo(
                url: url, kind: .unsupported, formatLabel: fallbackLabel,
                fileSize: fileSize, details: ConverterMediaDetails()
            )
        }

        let prefix = readPrefix(url: url, count: 64)
        let magic = prefix.flatMap { ConverterMagic.sniff(data: $0, fileExtension: ext) }
        let usableFFmpeg = ffmpegPath.flatMap { path -> String? in
            guard !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) else { return nil }
            return path
        }

        // Images: confirm with ImageIO first (also yields pixel dimensions),
        // then fall back to FFmpeg for still-image containers ImageIO rejects.
        if let magic, magic.kind == .image {
            if let properties = imageProperties(url: url) {
                var details = ConverterMediaDetails()
                details.width = properties.width
                details.height = properties.height
                return ConverterFileInfo(
                    url: url, kind: .image, formatLabel: magic.label,
                    fileSize: fileSize, details: details
                )
            }
            if let usableFFmpeg, let probe = probe(url: url, ffmpegPath: usableFFmpeg), probe.hasVideo {
                return ConverterFileInfo(
                    url: url, kind: .image, formatLabel: magic.label,
                    fileSize: fileSize, details: details(from: probe)
                )
            }
            return ConverterFileInfo(
                url: url, kind: .unsupported, formatLabel: magic.label,
                fileSize: fileSize, details: ConverterMediaDetails()
            )
        }

        let probeResult: ConverterFFmpegProbe?
        if let usableFFmpeg {
            probeResult = probe(url: url, ffmpegPath: usableFFmpeg)
        } else {
            probeResult = nil
        }

        if let probeResult, probeResult.hasVideo || probeResult.hasAudio {
            let kind: ConverterMediaKind = probeResult.hasVideo ? .video : .audio
            let label = magic?.label ?? fallbackLabel
            return ConverterFileInfo(
                url: url, kind: kind, formatLabel: label,
                fileSize: fileSize, details: details(from: probeResult)
            )
        }

        if let magic, usableFFmpeg == nil, magic.kind == .video || magic.kind == .audio {
            // FFmpeg is unavailable, so stream probing is impossible; the
            // recognized container signature is still enough to classify.
            return ConverterFileInfo(
                url: url, kind: magic.kind, formatLabel: magic.label,
                fileSize: fileSize, details: ConverterMediaDetails()
            )
        }

        return ConverterFileInfo(
            url: url, kind: .unsupported, formatLabel: magic?.label ?? fallbackLabel,
            fileSize: fileSize, details: ConverterMediaDetails()
        )
    }

    private static func details(from probe: ConverterFFmpegProbe) -> ConverterMediaDetails {
        var details = ConverterMediaDetails()
        details.width = probe.width
        details.height = probe.height
        details.duration = probe.duration
        details.videoCodec = probe.videoCodec
        details.audioCodec = probe.audioCodec
        details.sampleRate = probe.sampleRate
        details.channels = probe.channels
        return details
    }

    private static func readPrefix(url: URL, count: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: count)
    }

    static func imageProperties(url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else {
            return nil
        }
        return (width, height)
    }

    static func probe(url: URL, ffmpegPath: String) -> ConverterFFmpegProbe? {
        guard !ffmpegPath.isEmpty,
              FileManager.default.isExecutableFile(atPath: ffmpegPath) else { return nil }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: ffmpegPath)
        process.arguments = ["-hide_banner", "-nostdin", "-i", url.path]
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""
        return parseProbeOutput(output)
    }

    static func parseProbeOutput(_ output: String) -> ConverterFFmpegProbe? {
        var result = ConverterFFmpegProbe()
        result.duration = parseDuration(output)

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.contains("Stream #0:") else { continue }

            if line.contains(": Video:") {
                // Album art and embedded cover images are not real video streams.
                if line.lowercased().contains("attached pic") { continue }
                result.hasVideo = true
                if result.videoCodec == nil {
                    result.videoCodec = codecName(in: line, after: ": Video:")
                }
                if result.width == nil, let size = firstMatch(
                    in: line, pattern: #"\b(\d{2,5})x(\d{2,5})\b"#
                ) {
                    result.width = Int(size.0)
                    result.height = Int(size.1)
                }
            } else if line.contains(": Audio:") {
                result.hasAudio = true
                if result.audioCodec == nil {
                    result.audioCodec = codecName(in: line, after: ": Audio:")
                }
                if result.sampleRate == nil, let rate = firstMatch(in: line, pattern: #"\b(\d{3,6})\s*Hz\b"#) {
                    result.sampleRate = Int(rate.0)
                }
                if result.channels == nil {
                    let parts = line.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    if let hzIndex = parts.firstIndex(where: { $0.contains("Hz") }), hzIndex + 1 < parts.count {
                        result.channels = channelCount(from: parts[hzIndex + 1])
                    }
                }
            }
        }

        guard result.hasVideo || result.hasAudio else { return nil }
        return result
    }

    private static func codecName(in line: String, after marker: String) -> String? {
        guard let range = line.range(of: marker) else { return nil }
        let rest = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard let token = rest.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "(" }).first else {
            return nil
        }
        return String(token)
    }

    private static func channelCount(from layout: String) -> Int? {
        let lower = layout.lowercased()
        if lower.contains("mono") { return 1 }
        if lower.contains("stereo") { return 2 }
        if lower.contains("7.1") { return 8 }
        if lower.contains("6.1") { return 7 }
        if lower.contains("5.1") { return 6 }
        if lower.contains("2.1") { return 3 }
        let leading = lower.prefix { $0.isNumber }
        if let value = Int(leading), value > 0 { return value }
        return nil
    }

    private static func parseDuration(_ output: String) -> TimeInterval? {
        let pattern = #"Duration:\s*(\d{2,}):(\d{2}):(\d{2}(?:\.\d+)?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(output.startIndex..., in: output)
        guard let match = regex.firstMatch(in: output, range: range) else { return nil }
        func group(_ index: Int) -> Double? {
            guard index < match.numberOfRanges,
                  let swiftRange = Range(match.range(at: index), in: output) else { return nil }
            return Double(output[swiftRange])
        }
        guard let hours = group(1), let minutes = group(2), let seconds = group(3) else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }

    private static func firstMatch(in text: String, pattern: String) -> (String, String)? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        // Only two capture groups are exposed here; callers needing more use regex directly.
        func group(_ index: Int) -> String? {
            guard index < match.numberOfRanges,
                  let swiftRange = Range(match.range(at: index), in: text) else { return nil }
            return String(text[swiftRange])
        }
        return (group(1) ?? "", group(2) ?? "")
    }
}

// MARK: - Batch planning

nonisolated enum ConverterBatchPlanner {
    /// Plans output paths and FFmpeg arguments for a batch. Unsupported
    /// formats are skipped, and no planned output can overwrite an input or
    /// another planned output. Files are processed in the given order.
    static func plan(
        items: [ConverterBatchItem],
        capabilities: FFmpegCapabilities,
        reservedPaths: Set<String> = [],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [ConverterConversionJob] {
        var reserved = Set(reservedPaths.map { $0.lowercased() })
        var jobs: [ConverterConversionJob] = []

        for item in items {
            guard let arguments = capabilities.resolvedArguments(
                for: item.format, sourceKind: item.sourceKind
            ) else { continue }

            let outputURL = FFmpegService.outputURL(
                for: item.url,
                outputFormat: item.format.fileExtension,
                reservedPaths: reserved,
                fileExists: fileExists
            )
            reserved.insert(FFmpegService.normalizedPathKey(outputURL))
            jobs.append(ConverterConversionJob(
                inputURL: item.url,
                outputFormatID: item.format.fileExtension,
                outputURL: outputURL,
                arguments: arguments
            ))
        }
        return jobs
    }
}
