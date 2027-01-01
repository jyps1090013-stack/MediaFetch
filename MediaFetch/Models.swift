//
//  Models.swift
//  MediaFetch
//
//  Created by 小睡睡 on 2026/7/8.
import Foundation
internal import SwiftUI
import Combine

nonisolated struct Constants {
    static let defaultYTDLPPath = "/opt/homebrew/bin/yt-dlp"
    static let defaultFFmpegPath = "/opt/homebrew/bin/ffmpeg"
    static let defaultDownloadFolder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
}

nonisolated enum VideoSource: String, CaseIterable, Identifiable, Sendable {
    case auto = "自動辨識"
    case youtube = "YouTube"
    case bilibili = "Bilibili"
    case threads = "Threads"

    var id: String { self.rawValue }
}

nonisolated struct YTDLPVideoInfo: Codable, Sendable {
    let id: String?
    let title: String?
    let uploader: String?
    let channel: String?
    let channelId: String?
    let thumbnail: String?
    let webpageUrl: String?
    let durationString: String?

    init(
        id: String? = nil,
        title: String? = nil,
        uploader: String? = nil,
        channel: String? = nil,
        channelId: String? = nil,
        thumbnail: String? = nil,
        webpageUrl: String? = nil,
        durationString: String? = nil
    ) {
        self.id = id
        self.title = title
        self.uploader = uploader
        self.channel = channel
        self.channelId = channelId
        self.thumbnail = thumbnail
        self.webpageUrl = webpageUrl
        self.durationString = durationString
    }

    /// yt-dlp returns Bilibili artwork as HTTP. App Transport Security refuses
    /// non-secure requests, while Bilibili's CDN supports the equivalent HTTPS URL.
    var thumbnailURL: URL? {
        guard var components = URLComponents(string: thumbnail ?? "") else {
            return nil
        }

        if components.scheme?.lowercased() == "http" {
            components.scheme = "https"
        }

        return components.url
    }
}

nonisolated enum ThreadsImageFormat: String, CaseIterable, Identifiable, Sendable {
    case original = "原始格式"
    case jpeg = "JPG"
    case png = "PNG"
    case heic = "HEIC"
    case avif = "AVIF"

    var id: String { rawValue }

    /// File extension for converted images; `nil` keeps the original format.
    var fileExtension: String? {
        switch self {
        case .original: return nil
        case .jpeg: return "jpg"
        case .png: return "png"
        case .heic: return "heic"
        case .avif: return "avif"
        }
    }

    /// Format name accepted by `/usr/bin/sips -s format`.
    var sipsFormat: String? {
        switch self {
        case .original: return nil
        case .jpeg: return "jpeg"
        case .png: return "png"
        case .heic: return "heic"
        case .avif: return "avif"
        }
    }
}

nonisolated enum ThreadsImageMaxDimension: Int, CaseIterable, Identifiable, Sendable {
    case original = 0
    case px2160 = 2160
    case px1440 = 1440
    case px1080 = 1080
    case px720 = 720
    case px480 = 480

    var id: Int { rawValue }

    var label: String {
        self == .original ? "原始尺寸" : "\(rawValue)px"
    }

    var maxPixel: Int? {
        self == .original ? nil : rawValue
    }
}

nonisolated enum ThreadsImageQuality: String, CaseIterable, Identifiable, Sendable {
    case original = "原始畫質"
    case high = "高畫質 (95%)"
    case standard = "標準 (80%)"
    case compact = "輕量 (60%)"

    var id: String { rawValue }

    /// Quality value passed to `sips -s formatOptions`.
    var formatOptions: Int? {
        switch self {
        case .original: return nil
        case .high: return 95
        case .standard: return 80
        case .compact: return 60
        }
    }
}

nonisolated struct DownloadOptions: Sendable {
    var url: String = ""
    var source: VideoSource = .auto
    var isAudioOnly: Bool = false
    var videoQuality: String = "1080"
    var audioFormat: String = "mp3"
    var videoFormat: String = "mp4"
    var browserCookie: String = "None"
    var cookiesFilePath: String = ""
    var downloadPlaylist: Bool = false
    var audioQuality = "0"
    // Threads 圖片下載選項
    var threadsImageFormat: ThreadsImageFormat = .original
    var threadsImageMaxDimension: ThreadsImageMaxDimension = .original
    var threadsImageQuality: ThreadsImageQuality = .original
}

nonisolated enum DownloadState: String, Codable, Sendable {
    case pending = "等待中"
    case downloading = "下載中"
    case processing = "處理中 (轉檔/合併)"
    case completed = "已完成"
    case failed = "失敗"
    case cancelled = "已取消"
}

@MainActor
class DownloadTask: Identifiable, ObservableObject {
    let id = UUID()
    @Published var url: String
    @Published var info: YTDLPVideoInfo? { didSet { notifyUpdate() } }
    @Published var progress: Double = 0.0 { didSet { notifyUpdate() } }
    @Published var speed: String = "-- MB/s" { didSet { notifyUpdate() } }
    @Published var eta: String = "--:--" { didSet { notifyUpdate() } }
    @Published var state: DownloadState = .pending { didSet { notifyUpdate() } }

    // 終端機日誌與展開狀態
    @Published var log: String = ""
    @Published var isLogExpanded: Bool = false

    var process: Process?
    /// Cancels work that does not run through a `Process` (for example Threads image downloads).
    var cancelHandler: (() -> Void)?
    let subscriptionID: UUID?
    let subscriptionVideoID: String?
    var onUpdate: (() -> Void)?

    init(
        url: String,
        info: YTDLPVideoInfo? = nil,
        subscriptionID: UUID? = nil,
        subscriptionVideoID: String? = nil
    ) {
        self.url = url
        self.info = info
        self.subscriptionID = subscriptionID
        self.subscriptionVideoID = subscriptionVideoID
    }

    func cancel() {
        if process?.isRunning == true {
            process?.terminate()
            state = .cancelled
            appendLog("\n=== 任務已由使用者取消 ===")
        } else if let cancelHandler, state != .completed && state != .failed && state != .cancelled {
            cancelHandler()
            state = .cancelled
            appendLog("\n=== 任務已由使用者取消 ===")
        }
    }

    func appendLog(_ text: String) {
        log += text
    }

    private func notifyUpdate() {
        onUpdate?()
    }
}
