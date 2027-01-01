//
//  SubscriptionAddView.swift
//  MediaFetch
//

internal import SwiftUI
import AppKit

struct SubscriptionAddView: View {
    @EnvironmentObject var localization: LocalizationManager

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
            return L10n.string("subscriptions.add.invalidURL")
        }
        if isDuplicateURL {
            return L10n.string("subscriptions.add.duplicateURL")
        }
        return nil
    }

    private var canSave: Bool {
        isURLFormatValid && !isDuplicateURL
    }

    var body: some View {

        VStack(spacing: 20) {

            Text(L10n.string("subscriptions.add.title"))
                .font(.title2)
                .bold()

            VStack(alignment: .leading, spacing: 12) {

                TextField(L10n.string("subscriptions.add.name"), text: $name)
                    .textFieldStyle(.roundedBorder)

                VStack(alignment: .leading, spacing: 4) {

                    TextField(
                        L10n.string("subscriptions.add.urlPlaceholder"),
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
                        L10n.string("subscriptions.add.folderPlaceholder"),
                        text: $folder
                    )
                    .textFieldStyle(.roundedBorder)

                    Button(L10n.string("common.chooseShort")) {
                        chooseFolder()
                    }
                }
            }

            Spacer(minLength: 0)

            HStack {

                Button(L10n.string("common.cancel")) {
                    dismiss()
                }

                Spacer()

                Button(L10n.string("common.save")) {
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
            name: trimmedName.isEmpty ? L10n.string("subscriptions.unnamed") : trimmedName,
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
