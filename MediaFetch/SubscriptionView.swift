//
//  SubscriptionView.swift
//  MediaFetch
//

internal import SwiftUI

struct SubscriptionView: View {
    @EnvironmentObject var downloadManager: DownloadManager
    @EnvironmentObject var manager: SubscriptionManager
    @State private var showingAdd = false

    var body: some View {

        VStack {

            HStack {

                Text("訂閱列表")
                    .font(.headline)

                Spacer()

                Button {
                    showingAdd = true
                } label: {
                    Label("新增", systemImage: "plus")
                }
            }

            HStack {
                Button("更新全部") {
                    manager.updateAll(
                        downloadManager: downloadManager
                    )
                }
                .buttonStyle(.borderedProminent)
                .disabled(manager.isUpdatingAll)

                if manager.isUpdatingAll {
                    ProgressView()
                        .controlSize(.small)
                }

                Text("將檢查所有訂閱並下載新影片")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical)

            List {

                ForEach(manager.subscriptions) { item in

                    HStack {

                        // 啟用／停用開關：以 id 找回索引後修改，didSet 會自動存檔
                        Toggle("", isOn: enabledBinding(for: item))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .help(item.enabled ? "點擊停用此訂閱" : "點擊啟用此訂閱")

                        VStack(alignment: .leading, spacing: 5) {

                            Text(item.name)
                                .font(.headline)

                            Text(item.url)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)

                            HStack(spacing: 4) {
                                Text("上次更新：\(formattedLastUpdate(item.lastUpdate))")

                                if !item.videos.isEmpty {
                                    Text("・共 \(item.videos.count) 部影片")
                                }
                            }
                            .font(.caption2)
                            .foregroundColor(.secondary)

                        }
                        // 停用的訂閱以半透明顯示
                        .opacity(item.enabled ? 1.0 : 0.5)

                        Spacer()

                        Button {
                            if let index = manager.subscriptions.firstIndex(where: {
                                $0.id == item.id
                            }) {
                                manager.subscriptions.remove(at: index)
                            }
                        } label: {
                            Image(systemName: "trash")
                                .foregroundColor(.red)
                        }
                        .buttonStyle(.plain)
                    }
                    .opacity(item.enabled ? 1.0 : 0.7)
                }
            }
        }
        .padding()
        .sheet(isPresented: $showingAdd) {
            SubscriptionAddView()
        }
    }

    private func enabledBinding(for item: Subscription) -> Binding<Bool> {
        Binding(
            get: {
                manager.subscriptions.first(where: { $0.id == item.id })?.enabled ?? item.enabled
            },
            set: { newValue in
                if let index = manager.subscriptions.firstIndex(where: { $0.id == item.id }) {
                    manager.subscriptions[index].enabled = newValue
                }
            }
        )
    }

    private func formattedLastUpdate(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
