import Foundation
internal import SwiftUI
import Combine

@MainActor
class DownloadManager: ObservableObject {
    @Published var tasks: [DownloadTask] = []

    @AppStorage("ytdlpPath") var ytdlpPath = Constants.defaultYTDLPPath
    @AppStorage("ffmpegPath") var ffmpegPath = Constants.defaultFFmpegPath
    @AppStorage("downloadPath") var downloadPath = Constants.defaultDownloadFolder.path
    @AppStorage("notifyOnDownloadComplete") var notifyOnDownloadComplete = true

    /// Keeps one Combine subscription per running task until it reaches a final state.
    private var completionObservers: [UUID: AnyCancellable] = [:]

    @Published var isYtdlpReady: Bool = false
    @Published var isFFmpegReady: Bool = false

    // MARK: - Legacy defaults migration

    // Tool status lives exclusively in `ToolManager.shared.status`; this class no longer
    // stores its own copy.

    private static let legacyDefaultsDomain = "com.xiaoshui.YouTube-Downloader"
    private static let didMigrateLegacyDefaultsKey = "didMigrateLegacyDefaults"
    private static let legacyDefaultsKeys = ["ytdlpPath", "ffmpegPath", "downloadPath"]

    init() {
        Self.migrateLegacyDefaultsIfNeeded()
        NotificationService.shared.configure()
    }

    /// Watches a task and posts a system notification once it finishes successfully.
    private func observeCompletion(of task: DownloadTask) {
        let taskID = task.id
        let cancellable = task.$state
            .removeDuplicates()
            .sink { [weak self, weak task] state in
                guard let self, let task else { return }
                switch state {
                case .completed:
                    if self.notifyOnDownloadComplete {
                        NotificationService.shared.notifyDownloadCompleted(for: task)
                    }
                    self.completionObservers.removeValue(forKey: taskID)
                case .failed, .cancelled:
                    self.completionObservers.removeValue(forKey: taskID)
                default:
                    break
                }
            }
        completionObservers[taskID] = cancellable
    }

    /// One-time carry-over of `@AppStorage` values from the old bundle ID's preferences domain
    /// (`com.xiaoshui.YouTube-Downloader`) to the current one. Existing values in the new
    /// domain are never overwritten; a key is only copied when it is missing here.
    private static func migrateLegacyDefaultsIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: didMigrateLegacyDefaultsKey) else { return }
        defer { defaults.set(true, forKey: didMigrateLegacyDefaultsKey) }
        guard let legacy = defaults.persistentDomain(forName: legacyDefaultsDomain) else { return }
        for key in legacyDefaultsKeys {
            guard defaults.object(forKey: key) == nil,
                  let value = legacy[key],
                  !(value is NSNull) else { continue }
            defaults.set(value, forKey: key)
        }
    }

    func checkDependencies() {
        Task {
            await verifyAllDependencies()
        }
    }

    func verifyAllDependencies() async {
        for tool in ToolType.allCases {
            let path = (tool == .ytdlp) ? ytdlpPath : ffmpegPath
            // Non-forced: a fresh cached latest version is used, no network call is made.
            await ToolManager.shared.checkVersion(type: tool, userPath: path, force: false) { status in
                ToolManager.shared.status[tool] = status
            }
            let ready: Bool
            switch ToolManager.shared.status[tool] {
            case .none, .some(.missing):
                ready = false
            default:
                ready = true
            }
            if tool == .ytdlp {
                isYtdlpReady = ready
            } else {
                isFFmpegReady = ready
            }
        }
    }

    /// The 「檢查更新」 button: always bypasses the version cache.
    func checkToolUpdate(_ type: ToolType) {
        Task {
            let path = (type == .ytdlp) ? ytdlpPath : ffmpegPath
            await ToolManager.shared.checkVersion(type: type, userPath: path, force: true) { status in
                ToolManager.shared.status[type] = status
            }
        }
    }

    func performToolUpdate(_ type: ToolType) {
        Task {
            ToolManager.shared.status[type] = .updating(progress: 0)
            do {
                let path = (type == .ytdlp) ? ytdlpPath : ffmpegPath
                try await ToolManager.shared.installOrUpdate(type: type, userPath: path) { progress in
                    ToolManager.shared.status[type] = .updating(progress: progress)
                }
                await verifyAllDependencies()
            } catch {
                ToolManager.shared.status[type] = .error(error.localizedDescription)
            }
        }
    }

    func addTask(options: DownloadOptions, info: YTDLPVideoInfo?) {
        let task = DownloadTask(url: options.url, info: info)
        withAnimation { tasks.insert(task, at: 0) }
        observeCompletion(of: task)

        Task {
            do {
                let destURL = URL(fileURLWithPath: downloadPath)
                let actualYTDLP = ToolManager.shared.resolvePath(for: .ytdlp, userPath: ytdlpPath) ?? ytdlpPath
                let actualFFmpeg = ToolManager.shared.resolvePath(for: .ffmpeg, userPath: ffmpegPath) ?? ffmpegPath
                
                try await YTDLPService.startDownload(task: task, options: options, destination: destURL, ytdlpPath: actualYTDLP, ffmpegPath: actualFFmpeg)
            } catch {
                task.state = .failed
            }
        }
    }

    /// Adds a Threads post (resolved by `ThreadsResolver`) to the same queue used by every
    /// other download. The media URL is refreshed right before downloading because Threads'
    /// CDN links are signed and expire.
    func addThreadsTask(options: DownloadOptions, resolution: ThreadsResolution) {
        let task = DownloadTask(url: options.url, info: resolution.info)
        withAnimation { tasks.insert(task, at: 0) }
        observeCompletion(of: task)

        Task {
            do {
                let destURL = URL(fileURLWithPath: downloadPath)
                let actualYTDLP = ToolManager.shared.resolvePath(for: .ytdlp, userPath: ytdlpPath) ?? ytdlpPath
                let actualFFmpeg = ToolManager.shared.resolvePath(for: .ffmpeg, userPath: ffmpegPath) ?? ffmpegPath

                var info = resolution.info
                var mediaURL = resolution.videoURL
                if let fresh = try? await ThreadsResolver.resolve(url: options.url), let freshURL = fresh.videoURL {
                    info = fresh.info
                    mediaURL = freshURL
                    task.info = fresh.info
                }

                guard let mediaURL else {
                    task.state = .failed
                    task.appendLog("\n" + L10n.string("log.threadsDownloadFailedNoVideo"))
                    return
                }

                try await YTDLPService.startThreadsDownload(
                    task: task,
                    options: options,
                    destination: destURL,
                    ytdlpPath: actualYTDLP,
                    ffmpegPath: actualFFmpeg,
                    info: info,
                    mediaURL: mediaURL
                )
            } catch {
                task.state = .failed
                task.appendLog("\n" + L10n.string("log.threadsDownloadFailed", ["detail": .string(error.localizedDescription)]))
            }
        }
    }

    /// Adds a Threads image download (single image or selected images from a carousel).
    /// The post is re-resolved first because Threads CDN image URLs are signed and expire.
    func addThreadsImageTask(options: DownloadOptions, resolution: ThreadsResolution, imageIndices: [Int]) {
        let task = DownloadTask(url: options.url, info: resolution.info, imageCount: imageIndices.count)
        withAnimation { tasks.insert(task, at: 0) }
        observeCompletion(of: task)

        let work = Task {
            do {
                let destURL = URL(fileURLWithPath: downloadPath)
                var fresh = resolution
                if let resolved = try? await ThreadsResolver.resolve(url: options.url), resolved.hasImages {
                    fresh = resolved
                    task.info = resolved.info
                }

                try await ThreadsImageDownloadService.startDownload(
                    task: task,
                    options: options,
                    destination: destURL,
                    resolution: fresh,
                    imageIndices: imageIndices
                )
            } catch is CancellationError {
                if task.state != .cancelled {
                    task.state = .cancelled
                }
            } catch {
                task.state = .failed
                task.appendLog("\n" + L10n.string("log.threadsImageDownloadFailed", ["detail": .string(error.localizedDescription)]))
            }
        }
        task.cancelHandler = { work.cancel() }
    }

    func addSubscriptionDownload(url: String, name: String, destination: URL, archivePath: String? = nil) {
        var options = DownloadOptions()
        options.url = url
        options.downloadPlaylist = true

        let task = DownloadTask(url: url, info: nil)
        withAnimation { tasks.insert(task, at: 0) }
        observeCompletion(of: task)

        Task {
            do {
                let actualYTDLP = ToolManager.shared.resolvePath(for: .ytdlp, userPath: ytdlpPath) ?? ytdlpPath
                let actualFFmpeg = ToolManager.shared.resolvePath(for: .ffmpeg, userPath: ffmpegPath) ?? ffmpegPath
                
                try await YTDLPService.startDownload(
                    task: task,
                    options: options,
                    destination: destination,
                    ytdlpPath: actualYTDLP,
                    ffmpegPath: actualFFmpeg,
                    archivePath: archivePath
                )
            } catch {
                await MainActor.run {
                    task.state = .failed
                }
            }
        }
    }

    func removeCompleted() {
        withAnimation { tasks.removeAll { $0.state == .completed || $0.state == .cancelled } }
    }
}
