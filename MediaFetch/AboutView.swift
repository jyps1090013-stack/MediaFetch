//
//  AboutView.swift
//  MediaFetch
//
//  Created by 小睡睡 on 2026/8/19.
//
internal import SwiftUI
import AppKit

struct AboutView: View {
    @EnvironmentObject var localization: LocalizationManager
    private nonisolated static let githubURL = URL(string: "https://github.com/jyps1090013-stack/MediaFetch")!

    var body: some View {
        VStack(spacing: 20) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 120, height: 120)
                .cornerRadius(24)
                .shadow(color: Color.black.opacity(0.2), radius: 10, x: 0, y: 5)
                .padding(.bottom, 10)

            Text("MediaFetch")
                .font(.largeTitle)
                .fontWeight(.bold)

            Text(L10n.string("about.version", ["version": .string(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.0")]))
                .foregroundColor(.secondary)

            Divider()
                .frame(width: 250)

            VStack(spacing: 8) {
                Label(L10n.string("about.poweredByYTDLP"), systemImage: "terminal")
                Label(L10n.string("about.poweredByFFmpeg"), systemImage: "film")
                Label(L10n.string("about.builtWithSwiftUI"), systemImage: "swift")
            }
            .font(.subheadline)

            Spacer()

            HStack {
                Button {
                    NSWorkspace.shared.open(Self.githubURL)
                } label: {
                    Label(L10n.string("about.github"), systemImage: "link")
                }

                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Label(L10n.string("common.close"), systemImage: "xmark")
                }
            }

        }
        .padding(40)
        .frame(width: 380, height: 500)
    }
}
