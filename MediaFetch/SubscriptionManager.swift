//
//  SubscriptionManager.swift
//  MediaFetch
//

import Foundation
import Combine
internal import SwiftUI

@MainActor
class SubscriptionManager: ObservableObject {
    // 統一的 Application Support 資料夾名稱（與 ToolManager 的 bin/ 共用 MediaFetch 資料夾）。
    private let applicationSupportFolderName = "MediaFetch"

    // 舊版資料夾名稱，僅用於一次性搬移舊的 subscriptions.json，不再是實際儲存位置。
    private let legacyApplicationSupportFolderName = "YouTube Downloader"

    @Published var subscriptions: [Subscription] = [] {
        didSet {
            // 載入／搬移期間不寫檔，避免初始化時多存一次。
            guard !isLoading else { return }
            save()
        }
    }

    // 是否正在執行「更新全部」。DownloadManager.addSubscriptionDownload 是 fire-and-forget，
    // 這裡只能防止同一時間重複觸發（例如連點按鈕），無法追蹤實際下載完成度。
    @Published private(set) var isUpdatingAll = false

    // 載入（含舊資料搬移）期間暫停 didSet 的存檔。
    private var isLoading = false

    private let fileURL: URL

    init() {
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(applicationSupportFolderName, isDirectory: true)

        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        fileURL = appSupport.appendingPathComponent("subscriptions.json")
        load()
    }

    func add(_ subscription: Subscription) {
        var item = subscription
        item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        item.url = item.url.trimmingCharacters(in: .whitespacesAndNewlines)
        subscriptions.append(item)
    }

    func remove(at offsets: IndexSet) {
        subscriptions.remove(atOffsets: offsets)
    }

    func updateAll(downloadManager: DownloadManager) {
        guard !isUpdatingAll else { return }
        isUpdatingAll = true
        defer { isUpdatingAll = false }

        // 先記下目前的 id 順序再逐一以索引修改，避免邊迭代邊變動陣列；
        // 透過 subscriptions[index] 修改會觸發 didSet，讓新的 lastUpdate 自動存檔。
        let ids = subscriptions.map(\.id)
        for id in ids {
            guard let index = subscriptions.firstIndex(where: { $0.id == id }) else { continue }

            let item = subscriptions[index]
            guard item.enabled else { continue }

            // 決定儲存路徑：優先使用訂閱設定的路徑，否則使用全域路徑 + 訂閱名稱
            let destinationPath: String
            if !item.downloadFolderPath.isEmpty {
                destinationPath = item.downloadFolderPath
            } else {
                destinationPath = URL(fileURLWithPath: downloadManager.downloadPath)
                    .appendingPathComponent(item.name).path
            }

            let destinationURL = URL(fileURLWithPath: destinationPath)

            // 建立目錄
            try? FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)

            // 建立該訂閱專用的 archive 檔案，用於紀錄已下載影片（只下載新影片由 yt-dlp --download-archive 處理）
            let archiveURL = destinationURL.appendingPathComponent("archive.txt")
            let archivePath = archiveURL.path

            downloadManager.addSubscriptionDownload(
                url: item.url,
                name: item.name,
                destination: destinationURL,
                archivePath: archivePath
            )

            subscriptions[index].lastUpdate = Date()
        }
    }

    @discardableResult
    private func save() -> Bool {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(subscriptions)
            try data.write(to: fileURL, options: [.atomic])
            return true
        } catch {
            print("保存失敗:", error)
            return false
        }
    }

    private func load() {
        isLoading = true
        defer { isLoading = false }

        let fileManager = FileManager.default

        // 新位置已有檔案：直接讀取，解碼失敗時維持空清單（與舊版行為一致）。
        if fileManager.fileExists(atPath: fileURL.path) {
            subscriptions = decodeSubscriptions(at: fileURL) ?? []
            return
        }

        // 舊資料搬移：Application Support 資料夾由「YouTube Downloader」改名為「MediaFetch」後，
        // 若新位置還沒有 subscriptions.json，但舊位置（YouTube Downloader/subscriptions.json）存在，
        // 就先從舊檔讀取，再寫入新位置；只有新檔寫入成功後才刪除舊檔。
        // 舊檔解碼失敗時不搬移、不刪除，維持空清單。
        let legacyFolder = fileManager
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(legacyApplicationSupportFolderName, isDirectory: true)
        let legacyFileURL = legacyFolder.appendingPathComponent("subscriptions.json")

        guard fileManager.fileExists(atPath: legacyFileURL.path),
              let legacySubscriptions = decodeSubscriptions(at: legacyFileURL) else {
            return
        }

        subscriptions = legacySubscriptions

        // 寫入成功才移除舊檔，避免資料遺失。
        if save() {
            try? fileManager.removeItem(at: legacyFileURL)
        }
    }

    private func decodeSubscriptions(at url: URL) -> [Subscription]? {
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode([Subscription].self, from: data)
        } catch {
            print("載入失敗:", error)
            return nil
        }
    }
}
