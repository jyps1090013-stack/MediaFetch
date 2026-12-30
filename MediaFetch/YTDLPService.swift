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
                let errString = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "未知錯誤"
                throw NSError(domain: "YTDLPError", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: errString])
            }

            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase

            do {
                return try decoder.decode(YTDLPVideoInfo.self, from: outData)
            } catch {
                throw NSError(domain: "YTDLPJSONError", code: -1, userInfo: [NSLocalizedDescriptionKey: "JSON 解析失敗：\(error.localizedDescription)"])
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
                task.log = "=== 開始下載 ===\n執行指令： yt-dlp \(commandLine)\n\n"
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
                        task.appendLog("\n=== 下載順利完成 ===")
                    } else {
                        task.state = .failed
                        task.appendLog("\n=== 下載失敗 (Exit Code: \(process.terminationStatus)) ===")
                    }
                }
            } catch {
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                await MainActor.run {
                    task.state = .failed
                    task.appendLog("\n=== 發生嚴重例外錯誤 ===\n\(error.localizedDescription)")
                }
                throw error
            }
        }.value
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

    private static func cookieArguments(for options: DownloadOptions) -> [String] {
        if options.browserCookie == "匯入 cookies.txt" {
            guard !options.cookiesFilePath.isEmpty else {
                return []
            }
            return ["--cookies", options.cookiesFilePath]
        }

        if options.browserCookie != "None" {
            return ["--cookies-from-browser", options.browserCookie.lowercased()]
        }

        return []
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
