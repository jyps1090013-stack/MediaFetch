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

    var body: some Scene {
        WindowGroup {
            MainView()
                .environmentObject(downloadManager)
                .environmentObject(subscriptionManager)
                .environmentObject(router)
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
                Button("About MediaFetch") {
                    NSApplication.shared.orderFrontStandardAboutPanel()
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("NewDownloadTask") {
                    NotificationCenter.default.post(
                        name: .newDownloadTask,
                        object: nil
                    )
                }
                .keyboardShortcut("n", modifiers: .command)
            }

            CommandMenu("Tools") {
                Button("ConverterTool") {
                    NotificationCenter.default.post(
                        name: .openConverter,
                        object: nil
                    )
                }

                Button("CheckDependencies") {
                    NotificationCenter.default.post(
                        name: .checkDependencies,
                        object: nil
                    )
                }
            }
        }
    }
}
