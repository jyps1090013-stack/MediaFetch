import Foundation

/// Errors surfaced to the UI when a Threads post cannot be resolved.
nonisolated enum ThreadsError: LocalizedError, Sendable, Equatable {
    case invalidURL
    case postNotFound
    case inaccessible
    case noVideo
    case unsupportedMedia(String)
    case network(String)
    case server(Int)
    case parseFailed

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Threads 網址格式不正確。請貼上公開貼文網址，例如 https://www.threads.com/@username/post/短碼"
        case .postNotFound:
            return "找不到此 Threads 貼文，可能已被刪除或不存在。"
        case .inaccessible:
            return "無法存取此 Threads 貼文，可能是私人貼文、已刪除，或 Threads 限制未登入存取。"
        case .noVideo:
            return "此 Threads 貼文不包含可下載的影片（可能是純文字或圖片貼文）。"
        case .unsupportedMedia(let detail):
            return "此 Threads 貼文的媒體格式暫不支援：\(detail)"
        case .network(let detail):
            return "網路錯誤：\(detail)"
        case .server(let code):
            return "Threads 回應錯誤（HTTP \(code)）。"
        case .parseFailed:
            return "無法解析 Threads 貼文資料，Threads 頁面格式可能已變更。"
        }
    }
}

/// A parsed reference to a single Threads post URL.
nonisolated struct ThreadsPostReference: Sendable, Equatable {
    /// Author handle without "@" when the URL uses the `/@user/post/<code>` form.
    let username: String?
    let shortcode: String
    let canonicalURL: URL
}

/// Metadata plus the direct progressive MP4 URL for a public Threads video post.
nonisolated struct ThreadsResolution: Sendable {
    let info: YTDLPVideoInfo
    let mediaURL: URL
    let postURL: URL
}

/// Resolves public Threads post pages without logging in or calling private APIs.
///
/// yt-dlp (including current releases) has no Threads extractor, so MediaFetch reads the
/// publicly rendered post page and extracts the progressive MP4 URL that Threads embeds in
/// the page's JSON (`video_versions[].url`). `blob:` URLs created by the browser's
/// MediaSource player are never treated as download sources.
nonisolated enum ThreadsResolver {

    private static let mobileUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    // MARK: - URL parsing

    /// Returns true when the string points at a threads.com / threads.net host.
    static func isThreadsURL(_ raw: String) -> Bool {
        guard let url = normalizedURL(from: raw), let host = url.host?.lowercased() else { return false }
        return host == "threads.com" || host == "www.threads.com"
            || host == "threads.net" || host == "www.threads.net"
    }

    /// Parses `https://www.threads.com/@user/post/<code>` and `https://www.threads.com/t/<code>`.
    static func parsePostReference(_ raw: String) -> ThreadsPostReference? {
        guard let url = normalizedURL(from: raw), let host = url.host?.lowercased() else { return nil }
        let isThreadsHost = host == "threads.com" || host == "www.threads.com"
            || host == "threads.net" || host == "www.threads.net"
        guard isThreadsHost else { return nil }

        let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard let shortcode = shortcodeFromComponents(components) else { return nil }

        var username: String?
        if components.count == 3, components[1].lowercased() == "post", components[0].hasPrefix("@") {
            let handle = String(components[0].dropFirst())
            username = handle.isEmpty ? nil : handle
        } else if components.count == 2, components[0].lowercased() == "t" {
            username = nil
        } else {
            return nil
        }

        let canonicalPath: String
        if let username {
            canonicalPath = "/@\(username)/post/\(shortcode)"
        } else {
            canonicalPath = "/t/\(shortcode)"
        }
        guard let canonicalURL = URL(string: "https://www.threads.com\(canonicalPath)") else { return nil }
        return ThreadsPostReference(username: username, shortcode: shortcode, canonicalURL: canonicalURL)
    }

    private static func normalizedURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme: String
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            withScheme = trimmed
        } else if trimmed.lowercased().hasPrefix("threads.com/") || trimmed.lowercased().hasPrefix("www.threads.com/")
                    || trimmed.lowercased().hasPrefix("threads.net/") || trimmed.lowercased().hasPrefix("www.threads.net/") {
            withScheme = "https://" + trimmed
        } else {
            return nil
        }
        return URL(string: withScheme)
    }

    private static func shortcodeFromComponents(_ components: [String]) -> String? {
        let candidate: String
        if components.count == 3, components[1].lowercased() == "post", components[0].hasPrefix("@") {
            candidate = components[2]
        } else if components.count == 2, components[0].lowercased() == "t" {
            candidate = components[1]
        } else {
            return nil
        }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        guard candidate.count >= 5, candidate.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return candidate
    }

    // MARK: - Resolution

    static func resolve(url raw: String) async throws -> ThreadsResolution {
        guard let reference = parsePostReference(raw) else {
            throw ThreadsError.invalidURL
        }

        let html = try await fetchHTML(for: reference)
        return try parseResolution(html: html, reference: reference)
    }

    /// Parses already-fetched Threads post HTML. Split out from `resolve` so the
    /// extraction rules (blob filtering, error classification) can be tested offline.
    static func parseResolution(html: String, reference: ThreadsPostReference) throws -> ThreadsResolution {
        guard let post = try findPost(in: html, reference: reference) else {
            throw ThreadsError.postNotFound
        }
        return try buildResolution(from: post, reference: reference)
    }

    private static func fetchHTML(for reference: ThreadsPostReference) async throws -> String {
        var request = URLRequest(url: reference.canonicalURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ThreadsError.network(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse {
            guard (200...299).contains(http.statusCode) else {
                throw ThreadsError.server(http.statusCode)
            }
        }

        // Deleted / unknown posts redirect to `/?error=invalid_post` (or another error page).
        if let finalURL = response.url {
            let finalComponents = URLComponents(url: finalURL, resolvingAgainstBaseURL: false)
            if let errorValue = finalComponents?.queryItems?.first(where: { $0.name == "error" })?.value,
               !errorValue.isEmpty {
                throw ThreadsError.postNotFound
            }
            let finalPath = finalURL.path
            if !finalPath.contains("/post/\(reference.shortcode)") && !finalPath.contains("/t/\(reference.shortcode)") {
                // Redirected away from the post (e.g. login wall or home feed).
                throw ThreadsError.inaccessible
            }
        }

        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func findPost(in html: String, reference: ThreadsPostReference) throws -> [String: Any]? {
        let scripts = jsonScripts(in: html)
        var posts: [[String: Any]] = []
        for script in scripts {
            guard let data = script.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data, options: []) else { continue }
            collectPosts(from: root, into: &posts)
        }

        // A login wall / non-rendered shell ships no embedded post data at all.
        guard !posts.isEmpty else { throw ThreadsError.inaccessible }

        let matching = posts.filter { ($0["code"] as? String) == reference.shortcode }
        guard let best = bestPost(from: matching) else { return nil }
        return best
    }

    private static func jsonScripts(in html: String) -> [String] {
        let pattern = #"<script[^>]*type=["']application/json["'][^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, options: [], range: NSRange(location: 0, length: ns.length))
        return matches.compactMap { match in
            guard match.numberOfRanges > 1 else { return nil }
            return ns.substring(with: match.range(at: 1))
        }
    }

    private static func collectPosts(from root: Any, into posts: inout [[String: Any]]) {
        var stack: [Any] = [root]
        while let current = stack.popLast() {
            if let dict = current as? [String: Any] {
                if dict["code"] is String, dict["media_type"] != nil,
                   dict["video_versions"] != nil || dict["image_versions2"] != nil
                    || dict["carousel_media"] != nil || dict["text_post_app_info"] != nil {
                    posts.append(dict)
                }
                stack.append(contentsOf: dict.values)
            } else if let array = current as? [Any] {
                stack.append(contentsOf: array)
            }
        }
    }

    /// Prefers the media dictionary that actually carries playable video data.
    private static func bestPost(from matching: [[String: Any]]) -> [String: Any]? {
        guard !matching.isEmpty else { return nil }
        if let withVideo = matching.first(where: { !videoCandidates(in: $0).isEmpty }) {
            return withVideo
        }
        if let withCarouselVideo = matching.first(where: { post in
            (post["carousel_media"] as? [[String: Any]] ?? []).contains(where: { !videoCandidates(in: $0).isEmpty })
        }) {
            return withCarouselVideo
        }
        return matching.first
    }

    private static func hasRawVideoVersions(in media: [String: Any]) -> Bool {
        !(media["video_versions"] as? [[String: Any]] ?? []).isEmpty
    }

    private static func videoCandidates(in media: [String: Any]) -> [(url: URL, width: Int, height: Int)] {
        let versions = media["video_versions"] as? [[String: Any]] ?? []
        var result: [(url: URL, width: Int, height: Int)] = []
        for version in versions {
            guard let raw = version["url"] as? String else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http", url.host != nil else {
                // Explicitly ignore `blob:` (browser MediaSource handle) and non-HTTP values.
                continue
            }
            let width = (version["width"] as? NSNumber)?.intValue ?? 0
            let height = (version["height"] as? NSNumber)?.intValue ?? 0
            result.append((url, width, height))
        }
        return result
    }

    private static func bestVideo(in media: [String: Any]) -> (url: URL, width: Int, height: Int)? {
        let candidates = videoCandidates(in: media)
        return candidates.max { lhs, rhs in
            (lhs.width * lhs.height) < (rhs.width * rhs.height)
        }
    }

    private static func buildResolution(from post: [String: Any], reference: ThreadsPostReference) throws -> ThreadsResolution {
        var chosen: (url: URL, width: Int, height: Int)?
        var chosenMedia = post

        if let main = bestVideo(in: post) {
            chosen = main
        } else if let carousel = post["carousel_media"] as? [[String: Any]] {
            if let item = carousel.first(where: { !videoCandidates(in: $0).isEmpty }),
               let video = bestVideo(in: item) {
                chosen = video
                chosenMedia = item
            } else if !(post["video_dash_manifest"] as? String ?? "").isEmpty {
                throw ThreadsError.unsupportedMedia("此貼文僅提供 DASH 串流格式，沒有可下載的漸進式 MP4")
            } else if carousel.contains(where: { hasRawVideoVersions(in: $0) }) {
                throw ThreadsError.unsupportedMedia("找不到可下載的 HTTP 影片來源（已忽略 blob: 瀏覽器播放網址）")
            } else {
                throw ThreadsError.noVideo
            }
        } else if hasRawVideoVersions(in: post) {
            throw ThreadsError.unsupportedMedia("找不到可下載的 HTTP 影片來源（已忽略 blob: 瀏覽器播放網址）")
        } else if !(post["video_dash_manifest"] as? String ?? "").isEmpty
                    || post["giphy_media_info"] is [String: Any] {
            throw ThreadsError.unsupportedMedia("找不到漸進式 MP4 影片來源")
        } else {
            throw ThreadsError.noVideo
        }

        guard let video = chosen else { throw ThreadsError.noVideo }

        let user = post["user"] as? [String: Any]
        let username = (user?["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let caption = ((post["caption"] as? [String: Any])?["text"] as? String)
            ?? (post["accessibility_caption"] as? String)
            ?? ""
        let title = sanitizedTitle(caption, shortcode: reference.shortcode)
        let permalink = (post["permalink"] as? String).flatMap { URL(string: $0) }
            ?? reference.canonicalURL

        let thumbnail = (((chosenMedia["image_versions2"] as? [String: Any])?["candidates"] as? [[String: Any]])
            ?? ((post["image_versions2"] as? [String: Any])?["candidates"] as? [[String: Any]]))?
            .compactMap { $0["url"] as? String }
            .first(where: { $0.lowercased().hasPrefix("https://") || $0.lowercased().hasPrefix("http://") })

        let duration = parseDuration(fromDASHManifest: post["video_dash_manifest"] as? String)
            ?? durationString(seconds: parseDuration(fromISO8601: post["video_duration"] as? String))

        let info = YTDLPVideoInfo(
            id: reference.shortcode,
            title: title,
            uploader: username,
            channel: user?["full_name"] as? String,
            channelId: nil,
            thumbnail: thumbnail,
            webpageUrl: permalink.absoluteString,
            durationString: duration
        )
        return ThreadsResolution(info: info, mediaURL: video.url, postURL: permalink)
    }

    private static func sanitizedTitle(_ caption: String, shortcode: String) -> String {
        let collapsed = caption
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.isEmpty {
            return "Threads 影片 \(shortcode)"
        }
        return String(collapsed.prefix(100))
    }

    // MARK: - Duration helpers

    private static func parseDuration(fromDASHManifest manifest: String?) -> String? {
        guard let manifest, !manifest.isEmpty,
              let regex = try? NSRegularExpression(pattern: #"mediaPresentationDuration="PT(?:(\d+)H)?(?:(\d+)M)?(?:([0-9.]+)S)?"#),
              let match = regex.firstMatch(in: manifest, options: [], range: NSRange(location: 0, length: (manifest as NSString).length)) else {
            return nil
        }
        let ns = manifest as NSString
        var seconds = 0.0
        if match.range(at: 1).location != NSNotFound, let h = Double(ns.substring(with: match.range(at: 1))) { seconds += h * 3600 }
        if match.range(at: 2).location != NSNotFound, let m = Double(ns.substring(with: match.range(at: 2))) { seconds += m * 60 }
        if match.range(at: 3).location != NSNotFound, let s = Double(ns.substring(with: match.range(at: 3))) { seconds += s }
        guard seconds > 0 else { return nil }
        return durationString(seconds: seconds)
    }

    private static func parseDuration(fromISO8601 value: String?) -> Double? {
        guard let value, !value.isEmpty,
              let regex = try? NSRegularExpression(pattern: #"^PT(?:(\d+)H)?(?:(\d+)M)?(?:([0-9.]+)S)?$"#),
              let match = regex.firstMatch(in: value, options: [], range: NSRange(location: 0, length: (value as NSString).length)) else {
            return nil
        }
        let ns = value as NSString
        var seconds = 0.0
        if match.range(at: 1).location != NSNotFound, let h = Double(ns.substring(with: match.range(at: 1))) { seconds += h * 3600 }
        if match.range(at: 2).location != NSNotFound, let m = Double(ns.substring(with: match.range(at: 2))) { seconds += m * 60 }
        if match.range(at: 3).location != NSNotFound, let s = Double(ns.substring(with: match.range(at: 3))) { seconds += s }
        return seconds > 0 ? seconds : nil
    }

    private static func durationString(seconds: Double?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
