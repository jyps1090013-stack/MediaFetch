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
            return L10n.string("threads.error.invalidURL")
        case .postNotFound:
            return L10n.string("threads.error.postNotFound")
        case .inaccessible:
            return L10n.string("threads.error.inaccessible")
        case .noVideo:
            return L10n.string("threads.error.noMedia")
        case .unsupportedMedia(let detail):
            return L10n.string("threads.error.unsupportedMedia", ["detail": .string(detail)])
        case .network(let detail):
            return L10n.string("threads.error.network", ["detail": .string(detail)])
        case .server(let code):
            return L10n.string("threads.error.http", ["code": .int(code)])
        case .parseFailed:
            return L10n.string("threads.error.parseFailed")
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

/// A single downloadable image extracted from a public Threads post.
nonisolated struct ThreadsImage: Sendable, Equatable, Identifiable {
    /// 1-based position among the post's images, in carousel order.
    let index: Int
    let url: URL
    let width: Int
    let height: Int

    var id: Int { index }

    var dimensionText: String? {
        guard width > 0, height > 0 else { return nil }
        return "\(width) × \(height)"
    }
}

/// Metadata plus the downloadable media extracted from a public Threads post.
///
/// A post can contain a video, one or more images (including an image carousel),
/// or both (a mixed carousel with video and image items).
nonisolated struct ThreadsResolution: Sendable {
    let info: YTDLPVideoInfo
    let videoURL: URL?
    let postURL: URL
    let images: [ThreadsImage]

    var hasVideo: Bool { videoURL != nil }
    var hasImages: Bool { !images.isEmpty }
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
        if let withImage = matching.first(where: { !imageCandidates(in: $0).isEmpty }) {
            return withImage
        }
        if let withCarouselImage = matching.first(where: { post in
            (post["carousel_media"] as? [[String: Any]] ?? []).contains(where: { !imageCandidates(in: $0).isEmpty })
        }) {
            return withCarouselImage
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

    private static func imageCandidates(in media: [String: Any]) -> [(url: URL, width: Int, height: Int)] {
        let versions = (media["image_versions2"] as? [String: Any])?["candidates"] as? [[String: Any]] ?? []
        var result: [(url: URL, width: Int, height: Int)] = []
        for version in versions {
            guard let raw = version["url"] as? String else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http", url.host != nil else {
                // Ignore `blob:` and any non-HTTP values.
                continue
            }
            let width = (version["width"] as? NSNumber)?.intValue ?? 0
            let height = (version["height"] as? NSNumber)?.intValue ?? 0
            result.append((url, width, height))
        }
        return result
    }

    private static func bestImage(in media: [String: Any]) -> (url: URL, width: Int, height: Int)? {
        let candidates = imageCandidates(in: media)
        return candidates.max { lhs, rhs in
            let lhsArea = lhs.width * lhs.height
            let rhsArea = rhs.width * rhs.height
            if lhsArea != rhsArea { return lhsArea < rhsArea }
            return lhs.width < rhs.width
        }
    }

    private static func buildResolution(from post: [String: Any], reference: ThreadsPostReference) throws -> ThreadsResolution {
        var chosenVideo: (url: URL, width: Int, height: Int)?
        var chosenVideoMedia = post
        var images: [ThreadsImage] = []

        let carousel = post["carousel_media"] as? [[String: Any]] ?? []
        let mediaType = (post["media_type"] as? NSNumber)?.intValue

        if !carousel.isEmpty {
            // Image items become selectable images; video items stay on the video path.
            for item in carousel {
                let itemType = (item["media_type"] as? NSNumber)?.intValue
                if itemType == 2 { continue }
                if itemType != 1, !videoCandidates(in: item).isEmpty { continue }
                guard let image = bestImage(in: item) else { continue }
                images.append(ThreadsImage(
                    index: images.count + 1,
                    url: image.url,
                    width: image.width,
                    height: image.height
                ))
            }

            if let item = carousel.first(where: { !videoCandidates(in: $0).isEmpty }),
               let video = bestVideo(in: item) {
                chosenVideo = video
                chosenVideoMedia = item
            }
        } else if let main = bestVideo(in: post) {
            chosenVideo = main
        } else {
            // A video post's `image_versions2` is only its thumbnail, so only
            // photo posts (media_type 1) are treated as image posts.
            let hasVideoSignals = hasRawVideoVersions(in: post)
                || !(post["video_dash_manifest"] as? String ?? "").isEmpty
                || post["giphy_media_info"] is [String: Any]
                || mediaType == 2
                || mediaType == 8
            if mediaType == 1 || (mediaType == nil && !hasVideoSignals),
               let image = bestImage(in: post) {
                images = [ThreadsImage(index: 1, url: image.url, width: image.width, height: image.height)]
            }
        }

        if chosenVideo == nil && images.isEmpty {
            if !carousel.isEmpty {
                if !(post["video_dash_manifest"] as? String ?? "").isEmpty {
                    throw ThreadsError.unsupportedMedia(L10n.string("threads.error.dashOnly"))
                } else if carousel.contains(where: { hasRawVideoVersions(in: $0) }) {
                    throw ThreadsError.unsupportedMedia(L10n.string("threads.error.noHTTPSource"))
                }
            } else if hasRawVideoVersions(in: post) {
                throw ThreadsError.unsupportedMedia(L10n.string("threads.error.noHTTPSource"))
            } else if !(post["video_dash_manifest"] as? String ?? "").isEmpty
                        || post["giphy_media_info"] is [String: Any] {
                throw ThreadsError.unsupportedMedia(L10n.string("threads.error.noProgressiveMP4"))
            }
            throw ThreadsError.noVideo
        }

        let user = post["user"] as? [String: Any]
        let username = (user?["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let caption = ((post["caption"] as? [String: Any])?["text"] as? String)
            ?? (post["accessibility_caption"] as? String)
            ?? ""
        let fallbackKind = chosenVideo == nil ? L10n.string("threads.mediaKind.images") : L10n.string("threads.mediaKind.video")
        let title = sanitizedTitle(caption, shortcode: reference.shortcode, fallbackKind: fallbackKind)
        let permalink = (post["permalink"] as? String).flatMap { URL(string: $0) }
            ?? reference.canonicalURL

        let thumbnail: String?
        if let firstImage = images.first {
            thumbnail = firstImage.url.absoluteString
        } else {
            thumbnail = (((chosenVideoMedia["image_versions2"] as? [String: Any])?["candidates"] as? [[String: Any]])
                ?? ((post["image_versions2"] as? [String: Any])?["candidates"] as? [[String: Any]]))?
                .compactMap { $0["url"] as? String }
                .first(where: { $0.lowercased().hasPrefix("https://") || $0.lowercased().hasPrefix("http://") })
        }

        let duration: String?
        if chosenVideo != nil {
            duration = parseDuration(fromDASHManifest: post["video_dash_manifest"] as? String)
                ?? durationString(seconds: parseDuration(fromISO8601: post["video_duration"] as? String))
        } else {
            duration = L10n.string("threads.images.count", ["count": .int(images.count)])
        }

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
        return ThreadsResolution(
            info: info,
            videoURL: chosenVideo?.url,
            postURL: permalink,
            images: images
        )
    }

    private static func sanitizedTitle(_ caption: String, shortcode: String, fallbackKind: String) -> String {
        let collapsed = caption
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.isEmpty {
            return "Threads \(fallbackKind) \(shortcode)"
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
