//
//  ExternalURLHandler.swift
//  MediaFetch
//
//  Handles `mediafetch://open?url=...` links sent by the Safari Web Extension.
//

import Foundation
import AppKit
import Combine

nonisolated enum MediaFetchURLHandler {
    static let scheme = "mediafetch"
    static let supportedHosts = [
        "youtube.com",
        "youtu.be",
        "bilibili.com",
        "b23.tv",
        "threads.com",
        "threads.net"
    ]

    static func isSupportedTarget(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else {
            return false
        }

        return supportedHosts.contains { base in
            host == base || host.hasSuffix("." + base)
        }
    }

    /// Extracts the target page URL from a `mediafetch://open?url=...` deep link.
    static func targetURL(from incoming: URL) -> URL? {
        guard incoming.scheme?.lowercased() == scheme,
              let components = URLComponents(url: incoming, resolvingAgainstBaseURL: false) else {
            return nil
        }

        let route = (components.host ?? components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        guard route == "open" else { return nil }

        guard let rawURL = components.queryItems?.first(where: { $0.name == "url" })?.value,
              let target = URL(string: rawURL),
              isSupportedTarget(target) else {
            return nil
        }

        return target
    }
}

@MainActor
final class AppRouter: ObservableObject {
    struct Request: Identifiable, Equatable {
        let id = UUID()
        let url: String
    }

    @Published var pendingRequest: Request?

    func handleIncomingURL(_ url: URL) {
        guard let target = MediaFetchURLHandler.targetURL(from: url) else { return }
        pendingRequest = Request(url: target.absoluteString)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}
