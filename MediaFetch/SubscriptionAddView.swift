//
//  SubscriptionAddView.swift
//  MediaFetch
//

internal import SwiftUI
import AppKit

struct SubscriptionAddView: View {

    @EnvironmentObject var manager: SubscriptionManager
    @Environment(\.dismiss) var dismiss

    @State private var name = ""
    @State private var url = ""
    @State private var folder = ""

    private var trimmedURL: String {
        url.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 網址格式驗證：非空、必須以 http:// 或 https:// 開頭，且可解析出主機名稱。
    private var isURLFormatValid: Bool {
        guard !trimmedURL.isEmpty,
              let components = URLComponents(string: trimmedURL),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty
        else {
            return false
        }
        return true
    }

    /// 重複檢查：與現有訂閱的網址去除前後空白後，忽略大小寫比對。
    private var isDuplicateURL: Bool {
        guard !trimmedURL.isEmpty else { return false }
        let candidate = trimmedURL.lowercased()
        return manager.subscriptions.contains { item in
            item.url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == candidate
        }
    }

    /// 欄位下方的紅字錯誤提示；空白時只停用儲存，不顯示紅字。
    private var urlError: String? {
        guard !trimmedURL.isEmpty else { return nil }
        if !isURLFormatValid {
            return "網址格式不正確，請輸入以 http:// 或 https:// 開頭的網址"
        }
        if isDuplicateURL {
            return "此網址已在訂閱列表中"
        }
        return nil
    }

    private var canSave: Bool {
        isURLFormatValid && !isDuplicateURL
    }

    var body: some View {

        VStack(spacing: 20) {

            Text("新增訂閱")
                .font(.title2)
                .bold()

            VStack(alignment: .leading, spacing: 12) {

                TextField("名稱", text: $name)
                    .textFieldStyle(.roundedBorder)

                VStack(alignment: .leading, spacing: 4) {

                    TextField(
                        "YouTube 或 Bilibili 頻道/播放清單網址",
                        text: $url
                    )
                    .textFieldStyle(.roundedBorder)

                    if let urlError {
                        Text(urlError)
                            .font(.caption)
                            .foregroundColor(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack {

                    TextField(
                        "下載位置 (可留空以使用預設路徑)",
                        text: $folder
                    )
                    .textFieldStyle(.roundedBorder)

                    Button("選擇") {
                        chooseFolder()
                    }
                }
            }

            Spacer(minLength: 0)

            HStack {

                Button("取消") {
                    dismiss()
                }

                Spacer()

                Button("儲存") {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
            }

        }
        .padding()
        .frame(width: 500, height: 300)
    }

    private func save() {
        guard canSave else { return }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = Subscription(
            name: trimmedName.isEmpty ? "未命名訂閱" : trimmedName,
            url: trimmedURL,
            downloadFolderPath: folder
        )

        manager.add(item)

        dismiss()
    }

    private func chooseFolder() {

        let panel = NSOpenPanel()

        panel.canChooseDirectories = true
        panel.canChooseFiles = false

        if panel.runModal() == .OK,
           let url = panel.url {

            folder = url.path
        }
    }
}
