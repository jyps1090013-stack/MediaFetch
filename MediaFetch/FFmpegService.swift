import Foundation

nonisolated final class FFmpegService {

    /// Normalized key used to compare output paths safely, including on
    /// case-insensitive file systems.
    nonisolated static func normalizedPathKey(_ url: URL) -> String {
        url.standardizedFileURL.path.lowercased()
    }

    /// Picks a non-colliding output URL in the input file's directory. The
    /// result never equals the input file, an existing file, or a reserved
    /// path. Existing convention (`name-converted.ext`) is preserved.
    nonisolated static func outputURL(
        for inputFile: URL,
        outputFormat: String,
        reservedPaths: Set<String> = [],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL {
        let directory = inputFile.deletingLastPathComponent()
        let stem = inputFile.deletingPathExtension().lastPathComponent
        let inputKey = normalizedPathKey(inputFile)
        let reserved = Set(reservedPaths.map { $0.lowercased() })

        func candidate(suffix: String) -> URL {
            directory
                .appendingPathComponent(stem + suffix)
                .appendingPathExtension(outputFormat)
        }
        func isTaken(_ url: URL) -> Bool {
            let key = normalizedPathKey(url)
            if key == inputKey { return true }
            if reserved.contains(key) { return true }
            return fileExists(url.path)
        }

        var output = candidate(suffix: "")
        if isTaken(output) {
            output = candidate(suffix: "-converted")
            var counter = 2
            while isTaken(output) {
                output = candidate(suffix: "-converted-\(counter)")
                counter += 1
            }
        }
        return output
    }

    static func convert(
        inputFile: URL,
        outputFormat: String,
        ffmpegPath: String,
        outputURL: URL? = nil,
        outputArguments: [String] = [],
        progressHandler: @escaping (Double) -> Void,
        logHandler: @escaping (String) -> Void
    ) async throws -> URL {

        let inputKey = normalizedPathKey(inputFile)
        let outputFile: URL
        if let requestedOutput = outputURL {
            let requestedKey = normalizedPathKey(requestedOutput)
            if requestedKey == inputKey || FileManager.default.fileExists(atPath: requestedOutput.path) {
                let format = requestedOutput.pathExtension.isEmpty ? outputFormat : requestedOutput.pathExtension
                outputFile = Self.outputURL(
                    for: inputFile,
                    outputFormat: format,
                    reservedPaths: [requestedKey]
                )
            } else {
                outputFile = requestedOutput
            }
        } else {
            // Avoid overwriting the input file or any existing file.
            outputFile = Self.outputURL(for: inputFile, outputFormat: outputFormat)
        }

        return try await Task.detached(priority: .userInitiated) {

            // MARK: - 先取得影片總長度

            let durationProcess = Process()
            let durationPipe = Pipe()

            durationProcess.executableURL = URL(fileURLWithPath: ffmpegPath)

            durationProcess.arguments = [
                "-i", inputFile.path
            ]

            durationProcess.standardOutput = durationPipe
            durationProcess.standardError = durationPipe

            try durationProcess.run()

            let durationData =
                try durationPipe.fileHandleForReading.readToEnd() ?? Data()

            durationProcess.waitUntilExit()

            let durationOutput =
                String(data: durationData, encoding: .utf8) ?? ""

            // FFmpeg 通常會輸出：
            // Duration: 00:03:42.15
            let duration = parseDuration(from: durationOutput)

            // MARK: - 正式轉檔

            let process = Process()

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()

            process.executableURL = URL(fileURLWithPath: ffmpegPath)

            process.arguments = [
                "-i", inputFile.path,
                "-y",

                // 讓 FFmpeg 輸出機器可讀的進度
                "-progress", "pipe:1",
                "-nostats"
            ] + outputArguments + [
                outputFile.path
            ]

            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            // MARK: - Progress Output

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in

                let data = handle.availableData

                guard !data.isEmpty,
                      let output = String(data: data, encoding: .utf8)
                else {
                    return
                }

                // FFmpeg 會輸出：
                //
                // frame=123
                // fps=60
                // out_time_ms=1234567
                // speed=1.2x
                // progress=continue

                let lines = output.components(separatedBy: .newlines)

                for line in lines {

                    if line.hasPrefix("out_time_ms=") {

                        let valueString = line
                            .replacingOccurrences(of: "out_time_ms=", with: "")

                        if let microseconds = Double(valueString),
                           let duration = duration,
                           duration > 0 {

                            let currentSeconds = microseconds / 1_000_000.0

                            let progress =
                                min(
                                    max(currentSeconds / duration, 0),
                                    1
                                ) * 100

                            progressHandler(progress)
                        }
                    }

                    if line == "progress=end" {
                        progressHandler(100)
                    }
                }
            }

            // MARK: - Error / Log Output

            let stderrBuffer = LockedTextBuffer()

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in

                let data = handle.availableData

                guard !data.isEmpty else { return }

                let output = String(decoding: data, as: UTF8.self)
                stderrBuffer.append(output)
                logHandler(output)
            }

            try process.run()

            process.waitUntilExit()

            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil

            // Drain any stderr that arrived just before the process exited so
            // the failure reason is not lost to a pending readability callback.
            let remainingStderr = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
            if !remainingStderr.isEmpty {
                let text = String(decoding: remainingStderr, as: UTF8.self)
                stderrBuffer.append(text)
                logHandler(text)
            }

            if process.terminationStatus != 0 {
                let reason = Self.errorReason(from: stderrBuffer.value)
                // Never leave a partial output behind; the input and any
                // pre-existing files are untouched because outputFile is new.
                if outputFile.standardizedFileURL != inputFile.standardizedFileURL,
                   FileManager.default.fileExists(atPath: outputFile.path) {
                    try? FileManager.default.removeItem(at: outputFile)
                }
                let message: String
                if let reason, !reason.isEmpty {
                    message = L10n.string("converter.error.failedDetail", [
                        "code": .int(Int(process.terminationStatus)),
                        "reason": .string(reason)
                    ])
                } else {
                    message = L10n.string("converter.error.failed", [
                        "code": .int(Int(process.terminationStatus))
                    ])
                }
                throw NSError(
                    domain: "FFmpegError",
                    code: Int(process.terminationStatus),
                    userInfo: [NSLocalizedDescriptionKey: message]
                )
            }

            progressHandler(100)

            return outputFile
        }.value
    }

    /// Extracts a concise, human-readable reason from FFmpeg's stderr log.
    private nonisolated static func errorReason(from stderr: String) -> String? {
        let lines = stderr
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let errorLines = lines.filter { line in
            let lower = line.lowercased()
            return lower.contains("error")
                || lower.contains("invalid")
                || lower.contains("unable")
                || lower.contains("failed")
                || lower.contains("no such file")
                || lower.contains("permission denied")
                || lower.contains("not found")
                || lower.contains("unsupported")
                || lower.contains("does not contain")
        }
        guard var reason = errorLines.last ?? lines.last else { return nil }
        // Strip the leading `[component @ 0x...]` prefix when present.
        if reason.hasPrefix("["), let close = reason.firstIndex(of: "]") {
            let after = reason[reason.index(after: close)...].trimmingCharacters(in: .whitespaces)
            if !after.isEmpty { reason = String(after) }
        }
        if reason.count > 300 {
            reason = String(reason.prefix(300)) + "..."
        }
        return reason
    }

    // MARK: - 解析影片長度

    private nonisolated static func parseDuration(from output: String) -> Double? {

        let pattern =
            #"Duration:\s*(\d{2}):(\d{2}):(\d{2}(?:\.\d+)?)"#

        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                in: output,
                range: NSRange(output.startIndex..., in: output)
              )
        else {
            return nil
        }

        guard
            let hourRange = Range(match.range(at: 1), in: output),
            let minuteRange = Range(match.range(at: 2), in: output),
            let secondRange = Range(match.range(at: 3), in: output)
        else {
            return nil
        }

        let hours = Double(output[hourRange]) ?? 0
        let minutes = Double(output[minuteRange]) ?? 0
        let seconds = Double(output[secondRange]) ?? 0

        return hours * 3600 + minutes * 60 + seconds
    }
}

/// Thread-safe accumulator for FFmpeg stderr output.
nonisolated private final class LockedTextBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    func append(_ chunk: String) {
        lock.lock()
        text += chunk
        lock.unlock()
    }

    var value: String {
        lock.lock()
        defer { lock.unlock() }
        return text
    }
}
