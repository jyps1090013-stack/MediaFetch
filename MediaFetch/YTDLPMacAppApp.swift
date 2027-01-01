//
//  YTDLPMacAppApp.swift
//  MediaFetch
//
//  Created by 小睡睡 on 2026/7/8.
internal import SwiftUI
import AppKit

nonisolated extension Notification.Name {
    static let newDownloadTask = Notification.Name("NewDownloadTask")
    static let openConverter = Notification.Name("OpenConverter")
    static let checkDependencies = Notification.Name("CheckDependencies")
}

@main
struct YTDLPMacAppApp: App {
    @StateObject private var downloadManager = DownloadManager()
    @StateObject private var subscriptionManager = SubscriptionManager()
    @StateObject private var router = AppRouter()
    @StateObject private var localizationManager = LocalizationManager()

    var body: some Scene {
        WindowGroup {
            MainView()
                .environmentObject(downloadManager)
                .environmentObject(subscriptionManager)
                .environmentObject(router)
                .environmentObject(localizationManager)
                .environment(\.locale, localizationManager.locale)
                .frame(minWidth: 850, minHeight: 600)
                .onAppear {
                    downloadManager.checkDependencies()
                }
                .onOpenURL { url in
                    router.handleIncomingURL(url)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(L10n.string("menu.about")) {
                    NSApplication.shared.orderFrontStandardAboutPanel()
                }
            }

            CommandGroup(replacing: .newItem) {
                Button(L10n.string("menu.newDownloadTask")) {
                    NotificationCenter.default.post(
                        name: .newDownloadTask,
                        object: nil
                    )
                }
                .keyboardShortcut("n", modifiers: .command)
            }

            CommandMenu(L10n.string("menu.tools")) {
                Button(L10n.string("menu.converter")) {
                    NotificationCenter.default.post(
                        name: .openConverter,
                        object: nil
                    )
                }

                Button(L10n.string("menu.checkDependencies")) {
                    NotificationCenter.default.post(
                        name: .checkDependencies,
                        object: nil
                    )
                }
            }
        }
    }
}
