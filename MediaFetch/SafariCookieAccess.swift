//
//  SafariCookieAccess.swift
//  MediaFetch
//
//  macOS protects Safari's cookie database with TCC. Apps without Full Disk
//  Access can see that the database exists but cannot read it, which makes
//  `yt-dlp --cookies-from-browser safari` fail with "Operation not permitted".
//  This helper detects that state ahead of time and opens the right settings pane.
//

import Foundation
import AppKit

nonisolated enum SafariCookieAccess: Equatable, Sendable {
    case available
    case needsFullDiskAccess
    case noCookieDatabase

    static var fullDiskAccessExplanation: String { L10n.string("safariCookie.fullDiskAccessExplanation") }
    static var noCookieDatabaseExplanation: String { L10n.string("safariCookie.noDatabaseExplanation") }

    /// Mirrors the two paths yt-dlp's Safari extractor checks, including the
    /// container path used by modern Safari versions.
    static func current() -> SafariCookieAccess {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent("Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies"),
            home.appendingPathComponent("Library/Cookies/Cookies.binarycookies")
        ]

        var accessDenied = false
        for candidate in candidates {
            let path = candidate.path
            var info = stat()
            if stat(path, &info) != 0 {
                if errno == EPERM || errno == EACCES {
                    accessDenied = true
                }
                continue
            }

            // `stat` may succeed while opening the file is still blocked by TCC,
            // so check actual read access as well.
            if access(path, R_OK) == 0 {
                return .available
            }
            accessDenied = true
        }

        return accessDenied ? .needsFullDiskAccess : .noCookieDatabase
    }

    @MainActor
    static func openFullDiskAccessSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        ]
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) {
                return
            }
        }
    }
}
