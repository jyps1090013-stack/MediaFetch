//
//  NotificationService.swift
//  MediaFetch
//
//  Local (system) notifications shown when a download finishes.
//  Uses UserNotifications directly; no push entitlement or server is involved.
//

import Foundation
import AppKit
import UserNotifications

/// Text for one completed-download notification. Kept separate from
/// `UNUserNotificationCenter` so the wording can be unit tested offline.
nonisolated struct DownloadNotificationContent: Equatable, Sendable {
    let title: String
    let subtitle: String
    let body: String
}

nonisolated enum DownloadNotificationBuilder {
    static func completed(
        title: String?,
        uploader: String?,
        imageCount: Int?,
        urlString: String
    ) -> DownloadNotificationContent {
        let trimmedTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmedTitle.isEmpty ? fallbackName(for: urlString) : trimmedTitle
        let subtitle = String(name.prefix(90))

        let body: String
        if let imageCount {
            body = L10n.string("notifications.completedImages", ["count": .int(imageCount)])
        } else if let uploader = uploader?.trimmingCharacters(in: .whitespacesAndNewlines), !uploader.isEmpty {
            body = L10n.string("notifications.completedFromUploader", ["uploader": .string(uploader)])
        } else {
            body = L10n.string("notifications.completedFile")
        }

        return DownloadNotificationContent(title: L10n.string("notifications.completedTitle"), subtitle: subtitle, body: body)
    }

    private static func fallbackName(for urlString: String) -> String {
        if let host = URL(string: urlString)?.host, !host.isEmpty {
            return host
        }
        return "MediaFetch"
    }
}

@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()

    private var didConfigure = false

    private override init() {
        super.init()
    }

    /// Registers the notification delegate and asks for permission once.
    /// Safe to call repeatedly; does nothing in an unbundled process (e.g. CLI harness).
    func configure() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        if !didConfigure {
            didConfigure = true
            center.delegate = self
        }
        Task {
            // Once the user has answered, macOS remembers the choice and does not prompt again.
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    /// Posts a local notification for a task that just entered `.completed`.
    func notifyDownloadCompleted(for task: DownloadTask) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = DownloadNotificationBuilder.completed(
            title: task.info?.title,
            uploader: task.info?.uploader,
            imageCount: task.imageCount,
            urlString: task.url
        )

        let notificationContent = UNMutableNotificationContent()
        notificationContent.title = content.title
        notificationContent.subtitle = content.subtitle
        notificationContent.body = content.body
        notificationContent.sound = .default

        let request = UNNotificationRequest(
            identifier: "download-completed-\(task.id.uuidString)",
            content: notificationContent,
            trigger: nil
        )
        let center = UNUserNotificationCenter.current()
        Task {
            // Permission can be denied or revoked in System Settings; a failure here is
            // non-fatal and must never affect the finished download.
            try? await center.add(request)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// Shows the banner and plays the sound even while MediaFetch is the active app.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    /// Clicking a notification brings MediaFetch's window to the front.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            NSApplication.shared.activate(ignoringOtherApps: true)
            for window in NSApplication.shared.windows where window.isVisible {
                window.makeKeyAndOrderFront(nil)
            }
        }
        completionHandler()
    }
}
