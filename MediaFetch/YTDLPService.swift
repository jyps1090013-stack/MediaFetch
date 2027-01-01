//
//  YTDLPService.swift
//  MediaFetch
//
//  Created by 小睡睡 on 2026/7/8.
import Foundation

nonisolated final class YTDLPService {

    /// Directories that must always be reachable regardless of the PATH the app
    /// was launched with.
    private static let standardToolDirectories = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin"
    ]

    /// JavaScript runtimes in order of preference (yt-dlp recommends deno first).
    private static let jsRuntimes = ["deno", "node", "bun"]

    static func fetchInfo(url: String, ytdlpPath: String, options: DownloadOptions) async throws -> YTDLPVideoInfo {
        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            let outPipe = Pipe()
            let errPipe = Pipe()

            process.executableURL = URL(fileURLWithPath: ytdlpPath)
            process.environment = toolEnvironment()
            var arguments = ["--dump-json", "--no-playlist", "--no-warnings"]
            arguments.append(contentsOf: cookieArguments(for: options))
            arguments.append(url)
            process.arguments = arguments
            process.standardOutput = outPipe
            process.standardError = errPipe

            try process.run()

            let outData = try outPipe.fileHandleForReading.readToEnd() ?? Data()
            let errData = try errPipe.fileHandleForReading.readToEnd() ?? Data()

            process.waitUntilExit()

            if process.terminationStatus != 0 {
                let errString = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? L10n.string("common.unknownError")
                let message = friendlyErrorMessage(errString, options: options)
                throw NSError(domain: "YTDLPError", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: message])
            }

            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase

            do {
                return try decoder.decode(YTDLPVideoInfo.self, from: outData)
            } catch {
                throw NSError(domain: "YTDLPJSONError", code: -1, userInfo: [NSLocalizedDescriptionKey: L10n.string("ytdlp.error.jsonParse", ["detail": .string(error.localizedDescription)])])
            }
        }.value
    }

    static func startDownload(task: DownloadTask, options: DownloadOptions, destination: URL, ytdlpPath: String, ffmpegPath: String, archivePath: String? = nil) async throws {

        // 使用 detached task 將所有阻塞操作移出主執行緒
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            let outPipe = Pipe()
            let errPipe = Pipe()

            let environment = toolEnvironment()
            process.executableURL = URL(fileURLWithPath: ytdlpPath)
            process.environment = environment

            var arguments: [String] = ["--newline"]
            // 僅傳入這台 Mac 上實際可用的 JavaScript runtime，避免未安裝 deno 時直接失敗
            arguments.append(contentsOf: jsRuntimeArguments(environment: environment))

            if options.isAudioOnly {
                arguments.append(contentsOf: [
                    "-x",
                    "--audio-format", options.audioFormat,
                    "--audio-quality", options.audioQuality
                ])
            } else {
                let vq = options.videoQuality
                let formatStr = "bestvideo[height<=\(vq)]+bestaudio/best[height<=\(vq)]"
                arguments.append(contentsOf: ["-f", formatStr, "--merge-output-format", options.videoFormat])
            }

            arguments.append(contentsOf: cookieArguments(for: options))

            if options.downloadPlaylist {
                arguments.append("--yes-playlist")
            } else {
                arguments.append("--no-playlist")
            }

            if let archive = archivePath {
                arguments.append(contentsOf: ["--download-archive", archive])
            }

            let outputTemplate = destination.appendingPathComponent("%(title)s.%(ext)s").path
            arguments.append(contentsOf: ["-o", outputTemplate, "--ffmpeg-location", ffmpegPath, options.url])

            // 先產生不可變的字串，避免在 MainActor 閉包中擷取可變的 arguments
            let commandLine = arguments.joined(separator: " ")
            process.arguments = arguments
            process.standardOutput = outPipe
            process.standardError = errPipe

            await MainActor.run {
                task.process = process
                task.state = .downloading
                task.log = L10n.string("log.downloadStart", ["command": .string(commandLine)]) + "\n\n"
            }

            outPipe.fileHandleForReading.readabilityHandler = { fileHandle in
                let data = fileHandle.availableData
                guard !data.isEmpty, let output = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor in
                    task.appendLog(output)
                    Self.parseLog(output: output, task: task)
                }
            }

            errPipe.fileHandleForReading.readabilityHandler = { fileHandle in
                let data = fileHandle.availableData
                guard !data.isEmpty, let output = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor in
                    task.appendLog(output)
                }
            }

            do {
                try process.run()
                process.waitUntilExit() // 現在在背景執行緒，不會阻塞 UI

                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil

                await MainActor.run {
                    if task.state == .cancelled { return }

                    if process.terminationStatus == 0 {
                        task.state = .completed
                        task.progress = 100.0
                        task.appendLog("\n" + L10n.string("log.downloadCompleted"))
                    } else {
                        task.state = .failed
                        task.appendLog("\n" + L10n.string("log.downloadFailed", ["code": .int(Int(process.terminationStatus))]))
                    }
                }
            } catch {
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                await MainActor.run {
                    task.state = .failed
                    task.appendLog("\n" + L10n.string("log.fatalError", ["detail": .string(error.localizedDescription)]))
                }
                throw error
            }
        }.value
    }

    /// Downloads a Threads video that was already resolved by `ThreadsResolver`.
    ///
    /// The original `startDownload` flow is intentionally untouched. yt-dlp has no Threads
    /// extractor, so the resolver supplies the progressive MP4 URL and metadata; yt-dlp then
    /// performs the actual download (progress, audio extraction, remuxing) from an info JSON
    /// passed via `--load-info-json` (keeps the user-facing title/filename clean).
    static func startThreadsDownload(
        task: DownloadTask,
        options: DownloadOptions,
        destination: URL,
        ytdlpPath: String,
        ffmpegPath: String,
        info: YTDLPVideoInfo,
        mediaURL: URL
    ) async throws {
        if !options.isAudioOnly && options.videoFormat != "mp4" && options.videoFormat != "mkv" {
            throw ThreadsError.unsupportedMedia(L10n.string("threads.error.mp4MkvOnly"))
        }

        // The signed CDN URL and title are only ever written to a private temp file and
        // never printed to the task log. `secretURL` is kept only to scrub any output
        // yt-dlp might echo before it reaches the log shown in the UI.
        let secretURL = mediaURL.absoluteString
        let infoFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("mediafetch-threads-\(UUID().uuidString).json")
        var payload: [String: Any] = [
            "_type": "video",
            "id": info.id ?? "threads",
            "title": info.title ?? L10n.string("threads.videoTitleFallback"),
            "ext": "mp4",
            "url": mediaURL.absoluteString,
            "webpage_url": info.webpageUrl ?? options.url,
            "uploader": info.uploader ?? "Threads",
            "extractor": "Threads",
            "extractor_key": "Threads"
        ]
        if let thumbnail = info.thumbnailURL?.absoluteString {
            payload["thumbnail"] = thumbnail
        }
        if let channel = info.channel {
            payload["channel"] = channel
        }
        let infoData = try JSONSerialization.data(withJSONObject: payload, options: [])
        try infoData.write(to: infoFile, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: infoFile.path)
        defer { try? FileManager.default.removeItem(at: infoFile) }

        let postURLForLog = info.webpageUrl ?? options.url

        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            let outPipe = Pipe()
            let errPipe = Pipe()

            process.executableURL = URL(fileURLWithPath: ytdlpPath)
            process.environment = toolEnvironment()

            var arguments: [String] = [
                "--load-info-json", infoFile.path,
                "--newline",
                "--no-warnings",
                "--no-playlist"
            ]

            if options.isAudioOnly {
                arguments.append(contentsOf: [
                    "-x",
                    "--audio-format", options.audioFormat,
                    "--audio-quality", options.audioQuality
                ])
            } else if options.videoFormat != "mp4" {
                // The single progressive source is MP4; remux to the requested container.
                arguments.append(contentsOf: ["--remux-video", options.videoFormat])
            }

            let outputTemplate = destination.appendingPathComponent("%(title)s.%(ext)s").path
            arguments.append(contentsOf: ["-o", outputTemplate, "--ffmpeg-location", ffmpegPath])

            let logArguments = arguments.map { $0 == infoFile.path ? "<threads-info-json>" : $0 }
            let commandLine = "yt-dlp " + logArguments.joined(separator: " ")
            process.arguments = arguments
            process.standardOutput = outPipe
            process.standardError = errPipe

            await MainActor.run {
                task.process = process
                task.state = .downloading
                task.log = L10n.string("log.threadsDownloadStart", ["url": .string(postURLForLog), "command": .string(commandLine)]) + "\n\n"
            }

            outPipe.fileHandleForReading.readabilityHandler = { fileHandle in
                let data = fileHandle.availableData
                guard !data.isEmpty, let output = String(data: data, encoding: .utf8) else { return }
                let safeOutput = Self.redactSignedURLs(in: output, secret: secretURL)
                Task { @MainActor in
                    task.appendLog(safeOutput)
                    Self.parseLog(output: safeOutput, task: task)
                }
            }

            errPipe.fileHandleForReading.readabilityHandler = { fileHandle in
                let data = fileHandle.availableData
                guard !data.isEmpty, let output = String(data: data, encoding: .utf8) else { return }
                let safeOutput = Self.redactSignedURLs(in: output, secret: secretURL)
                Task { @MainActor in
                    task.appendLog(safeOutput)
                }
            }

            do {
                try process.run()
                process.waitUntilExit()

                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil

                await MainActor.run {
                    if task.state == .cancelled { return }

                    if process.terminationStatus == 0 {
                        task.state = .completed
                        task.progress = 100.0
                        task.appendLog("\n" + L10n.string("log.downloadCompleted"))
                    } else {
                        task.state = .failed
                        task.appendLog("\n" + L10n.string("log.downloadFailed", ["code": .int(Int(process.terminationStatus))]))
                    }
                }
            } catch {
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                let safeError = Self.redactSignedURLs(in: error.localizedDescription, secret: secretURL)
                await MainActor.run {
                    task.state = .failed
                    task.appendLog("\n" + L10n.string("log.fatalError", ["detail": .string(safeError)]))
                }
                throw error
            }
        }.value
    }

    /// Defense in depth: Threads' progressive media URLs are signed and short-lived.
    /// yt-dlp does not normally print them, but scrub them from any output before it
    /// reaches the task log or UI.
    static func redactSignedURLs(in text: String, secret: String) -> String {
        var result = text
        if !secret.isEmpty {
            result = result.replacingOccurrences(of: secret, with: L10n.string("log.redactedSignedURL"))
        }
        guard let regex = try? NSRegularExpression(
            pattern: #"https?://[^\s"'<>]*(?:cdninstagram\.com|fbcdn\.net)[^\s"'<>]*"#,
            options: [.caseInsensitive]
        ) else {
            return result
        }
        let range = NSRange(location: 0, length: (result as NSString).length)
        return regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: L10n.string("log.redactedSignedURL"))
    }

    /// Inherit the user's environment (HOME, TMPDIR, ...) so cookies, config and
    /// caches work, while making sure Homebrew paths are reachable.
    private static func toolEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = env["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        let extraPaths = standardToolDirectories + ["\(home)/.deno/bin", "\(home)/.bun/bin"]
        let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        let merged = extraPaths + existing.filter { !extraPaths.contains($0) }
        env["PATH"] = merged.joined(separator: ":")
        return env
    }

    /// 依 deno → node → bun 的順序，找出這台 Mac 上實際可用的 JavaScript runtime，
    /// 並產生對應的 `--js-runtimes` 參數。全部找不到時不傳任何參數，讓 yt-dlp 自行偵測。
    /// 搜尋目錄與 toolEnvironment() 提供給子程序的 PATH 一致（含 ~/.deno/bin、~/.bun/bin）。
    private static func jsRuntimeArguments(environment: [String: String]) -> [String] {
        let searchDirectories = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        let fileManager = FileManager.default

        var arguments: [String] = []
        for runtime in jsRuntimes {
            let found = searchDirectories.contains { directory in
                let candidate = (directory as NSString).appendingPathComponent(runtime)
                return fileManager.isExecutableFile(atPath: candidate)
            }
            if found {
                arguments.append(contentsOf: ["--js-runtimes", runtime])
            }
        }
        return arguments
    }

    /// Turns Safari's TCC permission failure into a message that points the user
    /// to Full Disk Access instead of showing yt-dlp's raw `Errno 1` text.
    private static func friendlyErrorMessage(_ raw: String, options: DownloadOptions) -> String {
        guard options.browserCookie == .safari else { return raw }

        if raw.contains("Operation not permitted") || raw.contains("PermissionError") {
            return L10n.string("createTask.safariCookie.unreadableWithDetail", ["detail": .string(SafariCookieAccess.fullDiskAccessExplanation)])
        }
        if raw.contains("could not find safari cookies database") {
            return L10n.string("createTask.safariCookie.notFoundWithDetail", ["detail": .string(SafariCookieAccess.noCookieDatabaseExplanation)])
        }
        return raw
    }

    private static func cookieArguments(for options: DownloadOptions) -> [String] {
        switch options.browserCookie {
        case .importFile:
            guard !options.cookiesFilePath.isEmpty else {
                return []
            }
            return ["--cookies", options.cookiesFilePath]
        case .none:
            return []
        case .safari, .chrome, .firefox, .edge:
            guard let browserName = options.browserCookie.ytDLPBrowserName else {
                return []
            }
            return ["--cookies-from-browser", browserName]
        }
    }

    /// 更新下載任務的進度、速度、ETA 與狀態，必須在主執行緒呼叫。
    @MainActor
    private static func parseLog(output: String, task: DownloadTask) {
        guard !output.contains("ERROR:") && !output.contains("WARNING:") else { return }

        if let pMatch = output.range(of: #"(\d+(?:\.\d+)?)%"#, options: .regularExpression) {
            if let val = Double(String(output[pMatch]).replacingOccurrences(of: "%", with: "")) {
                task.progress = val
            }
        }
        if let sMatch = output.range(of: #"at\s+([0-9a-zA-Z./]+)"#, options: .regularExpression) {
            task.speed = String(output[sMatch]).replacingOccurrences(of: "at", with: "").trimmingCharacters(in: .whitespaces)
        }
        if let eMatch = output.range(of: #"ETA\s+([0-9:]+)"#, options: .regularExpression) {
            task.eta = String(output[eMatch]).replacingOccurrences(of: "ETA", with: "").trimmingCharacters(in: .whitespaces)
        }
        if output.contains("Merging formats") || output.contains("Extracting audio") || output.contains("Fixing") {
            task.state = .processing
            task.progress = 100.0
        }
    }
}
