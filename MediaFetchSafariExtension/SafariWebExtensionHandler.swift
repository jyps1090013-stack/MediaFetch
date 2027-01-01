//
//  SafariWebExtensionHandler.swift
//  MediaFetchSafariExtension
//
//  Receives the current page URL from the Safari Web Extension and hands it to
//  the main MediaFetch app through the `mediafetch://open?url=...` URL scheme.
//

import SafariServices
import AppKit
import os.log

final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    private static let supportedHosts = [
        "youtube.com",
        "youtu.be",
        "bilibili.com",
        "b23.tv",
        "threads.com",
        "threads.net"
    ]

    func beginRequest(with context: NSExtensionContext) {
        let request = context.inputItems.first as? NSExtensionItem
        let message = request?.userInfo?[SFExtensionMessageKey]

        let response = NSExtensionItem()
        var reply: [String: Any] = ["ok": false]

        if let payload = message as? [String: Any],
           let rawURL = payload["url"] as? String,
           let targetURL = URL(string: rawURL),
           Self.isSupportedTarget(targetURL),
           let deepLink = Self.makeDeepLink(for: targetURL) {
            let opened = NSWorkspace.shared.open(deepLink)
            reply = ["ok": opened]
            if !opened {
                reply["error"] = "open_failed"
            }
            os_log(.default, "MediaFetch: forwarding supported page to app, opened=%{public}@", opened ? "true" : "false")
        } else {
            reply["error"] = "unsupported_url"
            os_log(.default, "MediaFetch: rejected unsupported or invalid page URL")
        }

        response.userInfo = [SFExtensionMessageKey: reply]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }

    private static func isSupportedTarget(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else {
            return false
        }

        return supportedHosts.contains { base in
            host == base || host.hasSuffix("." + base)
        }
    }

    private static func makeDeepLink(for targetURL: URL) -> URL? {
        var components = URLComponents()
        components.scheme = "mediafetch"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "url", value: targetURL.absoluteString)]
        return components.url
    }
}
