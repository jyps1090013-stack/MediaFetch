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

    static let fullDiskAccessExplanation = "macOS 會保護 Safari 的 Cookie 資料庫。請到「系統設定 → 隱私權與安全性 → 完全取得磁碟存取權」，開啟 MediaFetch 後再試一次。"
    static let noCookieDatabaseExplanation = "找不到 Safari 的 Cookie 資料庫。請先在 Safari 開啟允許 Cookie 並登入網站後再試。"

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
