import Foundation
import Combine
import CryptoKit

nonisolated enum ToolType: String, CaseIterable, Sendable {
    case ytdlp = "yt-dlp"
    case ffmpeg = "ffmpeg"

    // UserDefaults keys for the persisted latest-version cache.
    var latestVersionDefaultsKey: String { "toolLatestVersion.\(rawValue)" }
    var latestCheckDefaultsKey: String { "toolLatestCheck.\(rawValue)" }
}

nonisolated enum ToolStatus: Equatable, Sendable {
    case missing
    case ready(version: String)
    case updateAvailable(current: String, latest: String)
    case updating(progress: Double)
    /// The tool itself is healthy, but the latest version could not be determined
    /// (no network and no cached result to fall back on).
    case updateCheckFailed(current: String, message: String)
    case error(String)
}

nonisolated struct ToolVersion: Comparable, Sendable {
    let components: [Int]
    let original: String

    init(_ versionString: String) {
        self.original = versionString
        // Keep digits and dots only, e.g. "yt-dlp 2025.01.15" -> "2025.01.15".
        let cleaned = versionString.filter { $0.isNumber || $0 == "." }
        self.components = cleaned.split(separator: ".").compactMap { Int($0) }
    }

    static func < (lhs: ToolVersion, rhs: ToolVersion) -> Bool {
        for (l, r) in zip(lhs.components, rhs.components) {
            if l < r { return true }
            if l > r { return false }
        }
        return lhs.components.count < rhs.components.count
    }

    static func == (lhs: ToolVersion, rhs: ToolVersion) -> Bool {
        return lhs.components == rhs.components
    }
}

nonisolated enum ToolError: LocalizedError, Sendable {
    case networkError(String)
    case invalidFormat(String)
    case verificationFailed(String)
    case replacementFailed(String)
    case versionFetchFailed(String)
    case unzipFailed(String)

    var errorDescription: String? {
        switch self {
        case .networkError(let msg): return L10n.string("tools.error.network", ["message": .string(msg)])
        case .invalidFormat(let msg): return L10n.string("tools.error.invalidFormat", ["message": .string(msg)])
        case .verificationFailed(let msg): return L10n.string("tools.error.verification", ["message": .string(msg)])
        case .replacementFailed(let msg): return L10n.string("tools.error.replacement", ["message": .string(msg)])
        case .versionFetchFailed(let msg): return L10n.string("tools.error.versionFetch", ["message": .string(msg)])
        case .unzipFailed(let msg): return L10n.string("tools.error.unzip", ["message": .string(msg)])
        }
    }
}

@MainActor
class ToolManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = ToolManager()

    /// Fetched latest-version strings are reused for this long before hitting the network again.
    private static let versionCacheTTL: TimeInterval = 12 * 60 * 60
    private static let checksumURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/SHA2-256SUMS")!

    @Published var status: [ToolType: ToolStatus] = [:]

    private nonisolated let appSupportDir: URL = {
        let paths = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        let appSupport = paths[0].appendingPathComponent("MediaFetch", isDirectory: true)
        let binDir = appSupport.appendingPathComponent("bin", isDirectory: true)
        try? FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        return binDir
    }()

    // Implicitly unwrapped because `self` can only be passed as the session delegate after
    // `super.init()`. It is assigned once in `init()` and only read on the main actor.
    private nonisolated(unsafe) var session: URLSession!
    private nonisolated let downloads = ToolDownloadRegistry()

    private override init() {
        super.init()
        let config = URLSessionConfiguration.default
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        for tool in ToolType.allCases {
            status[tool] = .missing
        }
    }

    func resolvePath(for tool: ToolType, userPath: String) -> String? {
        // App-managed copy wins, so a tool updated by the app is actually used
        // instead of an older Homebrew/system binary.
        let internalPath = appSupportDir.appendingPathComponent(tool.rawValue).path
        if FileManager.default.isExecutableFile(atPath: internalPath) {
            return internalPath
        }
        if !userPath.isEmpty && FileManager.default.isExecutableFile(atPath: userPath) {
            return userPath
        }
        let systemPaths = ["/opt/homebrew/bin/\(tool.rawValue)", "/usr/local/bin/\(tool.rawValue)", "/usr/bin/\(tool.rawValue)", "/bin/\(tool.rawValue)"]
        for path in systemPaths {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    func verifyTool(type: ToolType, path: String) async -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = type == .ytdlp ? ["--version"] : ["-version"]
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
            let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            if process.terminationStatus == 0 {
                let output = String(data: data, encoding: .utf8) ?? ""
                return parseVersion(from: output, for: type)
            }
        } catch {
            return nil
        }
        return nil
    }

    private func parseVersion(from output: String, for type: ToolType) -> String? {
        let lines = output.components(separatedBy: .newlines)
        if type == .ytdlp {
            return lines.first?.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            if let firstLine = lines.first {
                let parts = firstLine.components(separatedBy: " ")
                if let idx = parts.firstIndex(of: "version"), idx + 1 < parts.count {
                    return parts[idx + 1]
                }
            }
        }
        return nil
    }

    // MARK: - Latest version cache

    private func cachedLatestVersion(for type: ToolType) -> String? {
        UserDefaults.standard.string(forKey: type.latestVersionDefaultsKey)
    }

    private func isCacheFresh(for type: ToolType) -> Bool {
        guard cachedLatestVersion(for: type) != nil,
              let lastChecked = UserDefaults.standard.object(forKey: type.latestCheckDefaultsKey) as? Date else {
            return false
        }
        let age = Date().timeIntervalSince(lastChecked)
        return age >= 0 && age < Self.versionCacheTTL
    }

    private func storeLatestVersion(_ version: String, for type: ToolType) {
        let defaults = UserDefaults.standard
        defaults.set(version, forKey: type.latestVersionDefaultsKey)
        defaults.set(Date(), forKey: type.latestCheckDefaultsKey)
    }

    /// Returns the newest known version for `type`.
    /// - Fresh cache and `force == false`: no network traffic at all.
    /// - Otherwise fetches from the network; on failure falls back to a cached value if one exists,
    ///   and only then throws.
    private func latestVersion(for type: ToolType, force: Bool) async throws -> String {
        if !force, isCacheFresh(for: type), let cached = cachedLatestVersion(for: type) {
            return cached
        }
        do {
            let fetched = try await fetchLatestVersion(for: type)
            storeLatestVersion(fetched, for: type)
            return fetched
        } catch {
            if let cached = cachedLatestVersion(for: type) {
                return cached
            }
            throw error
        }
    }

    // MARK: - Public API

    /// Checks the installed tool and compares it against the latest known version.
    /// `force == false` serves a fresh (< 12h) cached latest version without any network call;
    /// `force == true` (the 「檢查更新」 button) always re-fetches.
    func checkVersion(type: ToolType, userPath: String, force: Bool = false, onUpdate: @escaping @MainActor (ToolStatus) -> Void) async {
        guard let path = resolvePath(for: type, userPath: userPath),
              let currentVerStr = await verifyTool(type: type, path: path) else {
            publish(.missing, for: type, onUpdate: onUpdate)
            return
        }

        do {
            let latestVerStr = try await latestVersion(for: type, force: force)
            let current = ToolVersion(currentVerStr)
            let latest = ToolVersion(latestVerStr)

            if !latest.components.isEmpty && current < latest {
                publish(.updateAvailable(current: currentVerStr, latest: latestVerStr), for: type, onUpdate: onUpdate)
            } else {
                publish(.ready(version: currentVerStr), for: type, onUpdate: onUpdate)
            }
        } catch {
            // Version fetch failed and there is no cached latest version to fall back on.
            // Never pretend the tool is fully up to date in this case.
            let message = L10n.string("tools.updateCheckFailed", ["reason": .string(shortFailureReason(for: error))])
            publish(.updateCheckFailed(current: currentVerStr, message: message), for: type, onUpdate: onUpdate)
        }
    }

    private func publish(_ newStatus: ToolStatus, for type: ToolType, onUpdate: @MainActor (ToolStatus) -> Void) {
        status[type] = newStatus
        onUpdate(newStatus)
    }

    private func shortFailureReason(for error: Error) -> String {
        if let toolError = error as? ToolError {
            switch toolError {
            case .versionFetchFailed(let reason), .networkError(let reason):
                return reason
            default:
                return toolError.localizedDescription
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return L10n.string("tools.network.lostConnection")
            case .timedOut:
                return L10n.string("tools.network.timeout")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return L10n.string("tools.network.cannotConnect")
            default:
                return L10n.string("tools.network.errorCode", ["code": .int(urlError.code.rawValue)])
            }
        }
        return error.localizedDescription
    }

    private var installing: Set<ToolType> = []

    func installOrUpdate(type: ToolType, userPath: String, onProgress: @escaping @MainActor (Double) -> Void) async throws {
        guard !installing.contains(type) else { return }
        installing.insert(type)
        defer { installing.remove(type) }

        // 1. Health Guard: If a healthy copy exists that we do NOT manage, only
        // take over when it is outdated. Otherwise leave it untouched.
        if let path = resolvePath(for: type, userPath: userPath) {
            let isInternal = (path == appSupportDir.appendingPathComponent(type.rawValue).path)
            if !isInternal, let version = await verifyTool(type: type, path: path) {
                let latest = try? await latestVersion(for: type, force: false)
                if let latest, ToolVersion(version) < ToolVersion(latest) {
                    // Outdated external copy: fall through and install the managed copy.
                } else {
                    status[type] = .ready(version: version)
                    return
                }
            }
        }

        onProgress(0)
        let downloadURL = try getDownloadURL(for: type)
        let destination = appSupportDir.appendingPathComponent(type.rawValue)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let downloadedFile = tempDir.appendingPathComponent(type.rawValue)

        try await downloadFileWithProgress(from: downloadURL, to: downloadedFile, onProgress: onProgress)

        // 1.5 Supply-chain verification. This MUST run before anything is unzipped, moved or executed.
        switch type {
        case .ytdlp:
            // The downloaded asset name is "yt-dlp_macos"; the checksum list uses the same name.
            try await verifySHA256(of: downloadedFile, expectedAssetName: downloadURL.lastPathComponent)
        case .ffmpeg:
            // evermeet.cx does not publish a checksum file for its release builds, so there is no
            // reference hash to compare against here. The zip is still validated structurally by
            // extraction and must pass the execution check (`-version`) in step 4 before install.
            break
        }

        // 2. Extraction/Verification
        var executableURL = downloadedFile

        // Check if it's a ZIP file
        if isZipFile(at: downloadedFile) {
            do {
                try unzipFile(at: downloadedFile, to: tempDir)
                if let foundBinary = findBinary(name: type.rawValue, in: tempDir) {
                    executableURL = foundBinary
                } else {
                    throw ToolError.unzipFailed(L10n.string("tools.error.executableMissing", ["name": .string(type.rawValue)]))
                }
            } catch {
                throw ToolError.unzipFailed(error.localizedDescription)
            }
        }

        // 3. Security & Permissions
        removeQuarantine(at: executableURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)

        // 4. Execution Verification
        guard let version = await verifyTool(type: type, path: executableURL.path) else {
            throw ToolError.verificationFailed(L10n.string("tools.error.versionCommandFailed"))
        }

        // 5. Atomic Replacement
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: executableURL, to: destination)
        } catch {
            throw ToolError.replacementFailed(error.localizedDescription)
        }

        // 6. We just installed the latest release; refresh the cache and publish the new status.
        storeLatestVersion(version, for: type)
        status[type] = .ready(version: version)
    }

    // MARK: - SHA-256 verification (yt-dlp)

    /// Downloads yt-dlp's published SHA2-256SUMS list, finds the line for `expectedAssetName`,
    /// and compares it with the SHA-256 of the downloaded file. Fails closed: throws if the list
    /// cannot be fetched, the asset is not listed, or the digest does not match.
    private func verifySHA256(of fileURL: URL, expectedAssetName: String) async throws {
        let checksumText: String
        do {
            var request = URLRequest(url: Self.checksumURL)
            request.timeoutInterval = 30
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ToolError.networkError(L10n.string("tools.error.checksumListNoResponse"))
            }
            guard http.statusCode == 200 else {
                throw ToolError.networkError(L10n.string("tools.error.checksumListHTTP", ["code": .int(http.statusCode)]))
            }
            guard let text = String(data: data, encoding: .utf8) else {
                throw ToolError.networkError(L10n.string("tools.error.checksumListUnparsable"))
            }
            checksumText = text
        } catch let error as ToolError {
            throw error
        } catch {
            throw ToolError.networkError(L10n.string("tools.error.checksumListFailed", ["reason": .string(shortFailureReason(for: error))]))
        }

        guard let expected = Self.checksum(in: checksumText, forAsset: expectedAssetName) else {
            throw ToolError.verificationFailed(L10n.string("tools.error.checksumMissing", ["name": .string(expectedAssetName)]))
        }

        let actual: String
        do {
            actual = try Self.sha256Hex(of: fileURL)
        } catch {
            throw ToolError.verificationFailed(L10n.string("tools.error.sha256Failed", ["detail": .string(error.localizedDescription)]))
        }

        guard actual.caseInsensitiveCompare(expected) == .orderedSame else {
            throw ToolError.verificationFailed(L10n.string("tools.error.sha256Mismatch", ["expected": .string(expected), "actual": .string(actual)]))
        }
    }

    /// Parses lines of the form `<hex sha256>  <asset filename>` (also tolerates a leading `*`).
    private static func checksum(in text: String, forAsset assetName: String) -> String? {
        for line in text.components(separatedBy: .newlines) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 2 else { continue }
            var name = parts[1]
            if name.hasPrefix("*") {
                name.removeFirst()
            }
            if name == assetName {
                let hex = parts[0]
                guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
                return hex
            }
        }
        return nil
    }

    /// Streaming SHA-256 so large binaries are not loaded into memory all at once.
    private static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func isZipFile(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe).prefix(4) else { return false }
        let hex = data.map { String(format: "%02X", $0) }.joined()
        return hex == "504B0304" // ZIP magic number
    }

    private func unzipFile(at source: URL, to destination: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-o", source.path, "-d", destination.path]

        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw NSError(domain: "ToolManager", code: -6, userInfo: [NSLocalizedDescriptionKey: L10n.string("tools.error.unzipFailed")])
        }
    }

    private func findBinary(name: String, in directory: URL) -> URL? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: [.isExecutableKey], options: [.skipsHiddenFiles]) else { return nil }

        for case let fileURL as URL in enumerator {
            if fileURL.lastPathComponent == name && fm.isExecutableFile(atPath: fileURL.path) {
                return fileURL
            }
        }
        return nil
    }

    private func removeQuarantine(at url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        process.arguments = ["-d", "com.apple.quarantine", url.path]
        try? process.run()
        process.waitUntilExit()
    }

    // MARK: - Version discovery

    private func fetchLatestVersion(for type: ToolType) async throws -> String {
        switch type {
        case .ytdlp:
            return try await fetchLatestYTDLPVersion()
        case .ffmpeg:
            return try await fetchLatestFFmpegVersion()
        }
    }

    private func fetchLatestYTDLPVersion() async throws -> String {
        let url = URL(string: "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest")!
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ToolError.versionFetchFailed(L10n.string("tools.error.githubAPI"))
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else {
            throw ToolError.versionFetchFailed(L10n.string("tools.error.githubAPIFormat"))
        }
        guard let version = normalizedVersion(tag) else {
            throw ToolError.versionFetchFailed(L10n.string("tools.error.githubTagFormat", ["tag": .string(tag)]))
        }
        return version
    }

    private func fetchLatestFFmpegVersion() async throws -> String {
        // Primary: evermeet.cx serves a JSON document like {"name":"ffmpeg","version":"9.1",...}.
        var jsonReason = L10n.string("common.unknownError")
        do {
            var request = URLRequest(url: URL(string: "https://evermeet.cx/ffmpeg/info/ffmpeg/release")!)
            request.timeoutInterval = 20
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw ToolError.versionFetchFailed(L10n.string("tools.error.evermeetResponse"))
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let raw = json["version"] as? String else {
                throw ToolError.versionFetchFailed(L10n.string("tools.error.evermeetMissingVersion"))
            }
            guard let version = normalizedVersion(raw) else {
                throw ToolError.versionFetchFailed(L10n.string("tools.error.evermeetVersionFormat", ["version": .string(raw)]))
            }
            return version
        } catch {
            jsonReason = shortFailureReason(for: error)
        }

        // Fallback: parse the HTML page for release archive links such as "ffmpeg-9.1.zip".
        do {
            var request = URLRequest(url: URL(string: "https://evermeet.cx/ffmpeg/")!)
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw ToolError.versionFetchFailed(L10n.string("tools.error.evermeetPageResponse"))
            }
            let html = String(decoding: data, as: UTF8.self)
            guard let version = firstFFmpegVersion(inHTML: html) else {
                throw ToolError.versionFetchFailed(L10n.string("tools.error.evermeetVersionNotFound"))
            }
            return version
        } catch {
            throw ToolError.versionFetchFailed("JSON：\(jsonReason)；HTML：\(shortFailureReason(for: error))")
        }
    }

    /// Finds the first `ffmpeg-<version>.zip` / `.7z` archive reference in the HTML page.
    private func firstFFmpegVersion(inHTML html: String) -> String? {
        let pattern = #"ffmpeg-(\d+(?:\.\d+)+)\.(?:zip|7z)(?![0-9A-Za-z])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        for match in regex.matches(in: html, range: range) {
            guard match.numberOfRanges > 1, let versionRange = Range(match.range(at: 1), in: html) else { continue }
            if let version = normalizedVersion(String(html[versionRange])) {
                return version
            }
        }
        return nil
    }

    /// Normalizes a raw version/tag/filename fragment to just the version number, e.g.
    /// "ffmpeg-9.1" -> "9.1", "v2025.01.15" -> "2025.01.15", "n2025.01.15" -> "2025.01.15".
    private func normalizedVersion(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["ffmpeg-", "ffmpeg_", "release-"] where text.lowercased().hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if let first = text.first, first == "v" || first == "V" || first == "n" || first == "N" {
            let rest = text.dropFirst()
            if let next = rest.first, next.isNumber {
                text = String(rest)
            }
        }
        // Only the leading run of digits and dots can be a version number.
        let leading = text.prefix { $0.isNumber || $0 == "." }
        let trimmed = leading.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard let firstChar = trimmed.first, firstChar.isNumber else { return nil }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
        return trimmed
    }

    private func getDownloadURL(for type: ToolType) throws -> URL {
        if type == .ytdlp {
            // Standalone macOS binary; does not require a system Python install.
            return URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!
        } else {
            // evermeet.cx usually provides a zip of the binary.
            return URL(string: "https://evermeet.cx/ffmpeg/getrelease/ffmpeg")!
        }
    }

    private func downloadFileWithProgress(from url: URL, to destination: URL, onProgress: @escaping @MainActor (Double) -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let task = session.downloadTask(with: url)
            let wrapper = ToolDownloadContinuation(onProgress: onProgress) { result in
                switch result {
                case .success(let location):
                    do {
                        if FileManager.default.fileExists(atPath: destination.path) {
                            try FileManager.default.removeItem(at: destination)
                        }
                        try FileManager.default.moveItem(at: location, to: destination)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
            downloads.register(wrapper, for: task.taskIdentifier)
            task.resume()
        }
    }

    // MARK: - URLSessionDownloadDelegate (called on URLSession's background queue)

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let wrapper = downloads.remove(downloadTask.taskIdentifier) else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            wrapper.completion?(.failure(ToolError.networkError("HTTP \(http.statusCode)")))
            return
        }
        // The temporary file at `location` is only valid inside this callback, so the
        // completion below moves it synchronously before returning.
        wrapper.completion?(.success(location))
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0,
              let wrapper = downloads.continuation(for: downloadTask.taskIdentifier) else { return }
        let progress = min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        // Progress callbacks are delivered on the main actor.
        Task { @MainActor in
            wrapper.onProgress(progress)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        guard let wrapper = downloads.remove(task.taskIdentifier) else { return }
        wrapper.completion?(.failure(error))
    }

    private func getArchitecture() -> String {
        var sysname = [CChar](repeating: 0, count: 256)
        var size: Int = 256
        sysctlbyname("hw.machine", &sysname, &size, nil, 0)
        return String(cString: sysname)
    }
}

/// Thread-safe map of in-flight download continuations, keyed by URLSession task identifier.
/// Accessed from both the main actor (registration) and URLSession's delegate queue (callbacks).
nonisolated final class ToolDownloadRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [Int: ToolDownloadContinuation] = [:]

    func register(_ continuation: ToolDownloadContinuation, for taskIdentifier: Int) {
        lock.lock()
        defer { lock.unlock() }
        continuations[taskIdentifier] = continuation
    }

    func continuation(for taskIdentifier: Int) -> ToolDownloadContinuation? {
        lock.lock()
        defer { lock.unlock() }
        return continuations[taskIdentifier]
    }

    @discardableResult
    func remove(_ taskIdentifier: Int) -> ToolDownloadContinuation? {
        lock.lock()
        defer { lock.unlock() }
        return continuations.removeValue(forKey: taskIdentifier)
    }
}

nonisolated final class ToolDownloadContinuation: @unchecked Sendable {
    let onProgress: @MainActor (Double) -> Void
    let completion: ((Result<URL, Error>) -> Void)?

    init(onProgress: @escaping @MainActor (Double) -> Void, completion: ((Result<URL, Error>) -> Void)? = nil) {
        self.onProgress = onProgress
        self.completion = completion
    }
}
