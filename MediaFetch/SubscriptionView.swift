//
//  SubscriptionView.swift
//  MediaFetch
//

internal import SwiftUI

struct SubscriptionView: View {
    @EnvironmentObject var localization: LocalizationManager
    @EnvironmentObject var downloadManager: DownloadManager
    @EnvironmentObject var manager: SubscriptionManager
    @State private var showingAdd = false

    var body: some View {

        VStack {

            HStack {

                Text(L10n.string("subscriptions.title"))
                    .font(.headline)

                Spacer()

                Button {
                    showingAdd = true
                } label: {
                    Label(L10n.string("common.add"), systemImage: "plus")
                }
            }

            HStack {
                Button(L10n.string("subscriptions.updateAll")) {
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

                Text(L10n.string("subscriptions.updateAllNote"))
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
                            .help(item.enabled ? L10n.string("subscriptions.disableHint") : L10n.string("subscriptions.enableHint"))

                        VStack(alignment: .leading, spacing: 5) {

                            Text(item.name)
                                .font(.headline)

                            Text(item.url)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)

                            HStack(spacing: 4) {
                                Text(L10n.string("subscriptions.lastUpdate", ["date": .string(formattedLastUpdate(item.lastUpdate))]))

                                if !item.videos.isEmpty {
                                    Text(L10n.string("subscriptions.videoCount", ["count": .int(item.videos.count)]))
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
