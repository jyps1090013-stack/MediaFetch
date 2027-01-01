//
//  Views.swift
//  MediaFetch
//
//  Created by 小睡睡 on 2026/7/8.
internal import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct MainView: View {
    @EnvironmentObject var manager: DownloadManager
    @EnvironmentObject var localization: LocalizationManager
    @EnvironmentObject var router: AppRouter
    @ObservedObject private var toolManager = ToolManager.shared
    @State private var selectedTab: String? = "downloads"
    @State private var columnVisibility: NavigationSplitViewVisibility = .doubleColumn
    @State private var isShowingCreateTask = false
    @State private var createTaskInitialURL = ""
    @State private var createTaskID = UUID()

    var body: some View {
        ZStack {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                // Sidebar must be a single view: two sibling views here made
                // the List collapse to blank when the detail switched to
                // Settings (Form) and the split view relaid out.
                VStack(spacing: 0) {
                    List(selection: $selectedTab) {
                        Label(L10n.string("sidebar.downloads"), systemImage: "arrow.down.circle.fill").tag("downloads")
                        Label(L10n.string("sidebar.subscriptions"), systemImage: "antenna.radiowaves.left.and.right").tag("subscriptions")
                        Label(L10n.string("sidebar.converter"), systemImage: "arrow.triangle.2.circlepath").tag("converter")
                        Label(L10n.string("sidebar.settings"), systemImage: "gearshape.fill").tag("settings")
                        Label(L10n.string("sidebar.about"), systemImage: "info.circle.fill").tag("about")
                    }
                    .listStyle(.sidebar)

                    VStack(alignment: .leading, spacing: 4) {
                        Divider()
                        DependencyStatusView(name: "yt-dlp", status: toolManager.status[.ytdlp], isReady: manager.isYtdlpReady)
                        DependencyStatusView(name: "FFmpeg", status: toolManager.status[.ffmpeg], isReady: manager.isFFmpegReady)
                    }
                    .padding()
                }
                .navigationTitle("MediaFetch")
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 320)

            } detail: {

                if selectedTab == "downloads" {

                    TaskListView()
                        .toolbar {
                            ToolbarItem(placement: .primaryAction) {
                                Button {
                                    createTaskInitialURL = ""
                                    createTaskID = UUID()
                                    isShowingCreateTask = true
                                } label: {
                                    Label(L10n.string("downloads.add"), systemImage: "plus")
                                }
                            }
                        }

                } else if selectedTab == "subscriptions" {

                    SubscriptionView()

                } else if selectedTab == "converter" {

                    ConverterView()

                } else if selectedTab == "settings" {

                    SettingsView()

                } else {

                    AboutView()

                }
            }

            if isShowingCreateTask {
                Color.black.opacity(0.01)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation {
                            isShowingCreateTask = false
                        }
                    }
                    .ignoresSafeArea()
                    .zIndex(1)

                CreateTaskView(isPresented: $isShowingCreateTask, initialURL: createTaskInitialURL)
                    .id(createTaskID)
                    .background(Color(NSColor.windowBackgroundColor))
                    .cornerRadius(12)
                    .shadow(color: Color.black.opacity(0.3), radius: 20, x: 0, y: 10)
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    .zIndex(2)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isShowingCreateTask)
        .onChange(of: columnVisibility) { _, newValue in
            if newValue != .doubleColumn { columnVisibility = .doubleColumn }
        }
        .onReceive(NotificationCenter.default.publisher(for: .newDownloadTask)) { _ in
            selectedTab = "downloads"
            createTaskInitialURL = ""
            createTaskID = UUID()
            isShowingCreateTask = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .openConverter)) { _ in
            selectedTab = "converter"
        }
        .onReceive(NotificationCenter.default.publisher(for: .checkDependencies)) { _ in
            manager.checkDependencies()
        }
        .onChange(of: router.pendingRequest) { _, request in
            consumePendingRequest(request)
        }
        .onAppear {
            consumePendingRequest(router.pendingRequest)
        }
    }

    private func consumePendingRequest(_ request: AppRouter.Request?) {
        guard let request else { return }
        selectedTab = "downloads"
        createTaskInitialURL = request.url
        createTaskID = request.id
        isShowingCreateTask = true
        if router.pendingRequest?.id == request.id {
            router.pendingRequest = nil
        }
    }

    struct DependencyStatusView: View {
        let name: String
        let status: ToolStatus?
        let isReady: Bool

        var body: some View {
            HStack {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(name)
                    .font(.caption)
                    .foregroundColor(.secondary)
                
                if case .updating(let progress) = status {
                    Text(String(format: "%.0f%%", progress * 100))
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(.blue)
                }
            }
        }

        private var statusColor: Color {
            if case .updating = status { return .blue }
            if case .error = status { return .red }
            if case .updateCheckFailed = status { return .orange }
            if isReady { return .green }
            return .red
        }
    }

    struct TaskListView: View {
        @EnvironmentObject var manager: DownloadManager

        var body: some View {
            ZStack {
                Color(NSColor.windowBackgroundColor).ignoresSafeArea()

                if manager.tasks.isEmpty {
                    ContentUnavailableView(L10n.string("downloads.empty.title"), systemImage: "tray", description: Text(L10n.string("downloads.empty.hint")))
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(manager.tasks) { task in
                                TaskCardView(task: task)
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle(L10n.string("downloads.title"))
            .toolbar {
                if !manager.tasks.isEmpty {
                    Button(L10n.string("downloads.clearCompleted"), systemImage: "trash") { manager.removeCompleted() }
                }
            }
        }
    }

    struct TaskCardView: View {
        @ObservedObject var task: DownloadTask

        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 16) {
                    if let url = task.info?.thumbnailURL {
                        AsyncImage(url: url) { phase in
                            if let image = phase.image {
                                image.resizable().aspectRatio(contentMode: .fill)
                            } else if phase.error != nil {
                                thumbnailPlaceholder
                            } else {
                                Color.gray.opacity(0.3).overlay(ProgressView())
                            }
                        }
                        .frame(width: 120, height: 68)
                        .cornerRadius(6)
                        .clipped()
                    } else {
                        thumbnailPlaceholder
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(task.info?.title ?? task.url)
                            .font(.headline)
                            .lineLimit(1)

                        HStack {
                            Text(task.info?.uploader ?? L10n.string("downloads.unknownChannel"))
                            Spacer()
                            Text(task.info?.durationString ?? "")
                        }
                        .font(.caption)
                        .foregroundColor(.secondary)

                        HStack {
                            ProgressView(value: task.progress, total: 100.0)
                                .progressViewStyle(.linear)
                                .tint(statusColor)

                            Text(String(format: "%.1f%%", task.progress))
                                .font(.caption.monospacedDigit())
                                .frame(width: 50, alignment: .trailing)
                        }

                        HStack {
                            Text(L10n.string(task.state.localizationKey)).foregroundColor(statusColor).fontWeight(.medium)
                            Spacer()
                            if task.state == .downloading {
                                Text(L10n.string("downloads.speedEta", ["speed": .string(task.speed), "eta": .string(task.eta)]))
                            }
                        }
                        .font(.caption2)
                    }

                    VStack(spacing: 12) {
                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                task.isLogExpanded.toggle()
                            }
                        }) {
                            Image(systemName: task.isLogExpanded ? "chevron.up.circle.fill" : "chevron.down.circle.fill")
                                .font(.title2)
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.string("downloads.viewLog"))

                        if task.state == .downloading || task.state == .pending || task.state == .processing {
                            Button(action: { task.cancel() }) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.title2)
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(.plain)
                            .help(L10n.string("downloads.cancel"))
                        }
                    }
                }
                .padding(12)

                if task.isLogExpanded {
                    Divider()
                    TextEditor(text: .constant(task.log))
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding()
                        .scrollContentBackground(.hidden)
                        .background(Color(NSColor.underPageBackgroundColor))
                    .frame(height: 180)            }
            }
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(12)
            .shadow(color: Color.black.opacity(0.1), radius: 3, x: 0, y: 1)
        }

        private var statusColor: Color {
            switch task.state {
            case .completed: return .green
            case .failed: return .red
            case .downloading, .processing: return .blue
            case .cancelled: return .orange
            default: return .secondary
            }
        }

        private var thumbnailPlaceholder: some View {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.gray.opacity(0.2))
                .frame(width: 120, height: 68)
                .overlay(Image(systemName: "video.fill").foregroundColor(.gray))
        }
    }

    struct CreateTaskView: View {
        @Binding var isPresented: Bool
        @EnvironmentObject var manager: DownloadManager

        @State private var options: DownloadOptions
        @State private var phase: Phase = .input
        @State private var videoInfo: YTDLPVideoInfo?
        @State private var threadsResolution: ThreadsResolution?
        @State private var isParsing = false
        @State private var didAutoParse = false
        @State private var safariCookieAccess: SafariCookieAccess = .available
        @State private var threadsMediaKind: ThreadsMediaKind = .video
        @State private var threadsImageSelectionMode: ThreadsImageSelectionMode = .all
        @State private var selectedThreadsImageIndices: Set<Int> = []
        private let initialURL: String

        @State private var showingErrorAlert = false
        @State private var errorTitle = ""
        @State private var errorMessage = ""

        enum Phase { case input, configure }
        enum ThreadsMediaKind: String, CaseIterable, Identifiable {
            case video = "影片"
            case images = "圖片"
            var id: String { rawValue }
            var localizationKey: String {
                switch self {
                case .video: return "threads.mediaKind.video"
                case .images: return "threads.mediaKind.images"
                }
            }
        }
        enum ThreadsImageSelectionMode: String, CaseIterable, Identifiable {
            case all = "全部圖片"
            case custom = "自訂選取"
            var id: String { rawValue }
            var localizationKey: String {
                switch self {
                case .all: return "threads.imageSelection.all"
                case .custom: return "threads.imageSelection.custom"
                }
            }
        }

        init(isPresented: Binding<Bool>, initialURL: String = "") {
            self._isPresented = isPresented
            self.initialURL = initialURL
            var initialOptions = DownloadOptions()
            initialOptions.url = initialURL
            self._options = State(initialValue: initialOptions)
        }

        let vQualities = ["2160", "1440", "1080", "720", "480"]
        let vFormats = ["mp4", "mkv", "webm"]
        let threadsVFormats = ["mp4", "mkv"]
        let aFormats = ["mp3", "m4a", "flac"]
        let aQualities = [
            ("0", L10n.string("createTask.audioQuality.best")),
            ("320K", "320 kbps"),
            ("256K", "256 kbps"),
            ("192K", "192 kbps"),
            ("128K", "128 kbps")
        ]

        var body: some View {
            VStack(spacing: 0) {
                HStack {
                    Text(L10n.string("createTask.title")).font(.headline)
                    Spacer()
                    Button(action: { isPresented = false }) {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                    }.buttonStyle(.plain)
                }
                .padding()

                Divider()

                if phase == .input {
                    inputView
                } else {
                    configureView
                }
            }
            .frame(width: 550)
            .onAppear {
                refreshSafariCookieAccess()
                autoParseInitialURLIfNeeded()
            }
            .onChange(of: options.browserCookie) { _, _ in
                refreshSafariCookieAccess()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refreshSafariCookieAccess()
            }
            .alert(errorTitle, isPresented: $showingErrorAlert) {
                if options.source != .threads,
                   options.browserCookie == .safari,
                   safariCookieAccess == .needsFullDiskAccess {
                    Button(L10n.string("common.openSystemSettings")) {
                        SafariCookieAccess.openFullDiskAccessSettings()
                    }
                }
                Button(L10n.string("common.ok"), role: .cancel) { }
            } message: {
                Text(errorMessage)
            }
        }

        @ViewBuilder
        private var safariCookieNotice: some View {
            switch safariCookieAccess {
            case .available:
                EmptyView()
            case .needsFullDiskAccess:
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.string("createTask.safariCookie.title"))
                            .font(.caption)
                            .fontWeight(.semibold)
                        Text(SafariCookieAccess.fullDiskAccessExplanation)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 6) {
                        Button(L10n.string("common.openSettings")) {
                            SafariCookieAccess.openFullDiskAccessSettings()
                        }
                        .controlSize(.small)
                        Button(L10n.string("common.recheck")) {
                            refreshSafariCookieAccess()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.12))
                .cornerRadius(8)
            case .noCookieDatabase:
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundColor(.secondary)
                    Text(SafariCookieAccess.noCookieDatabaseExplanation)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(L10n.string("common.recheck")) {
                        refreshSafariCookieAccess()
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color.gray.opacity(0.12))
                .cornerRadius(8)
            }
        }

        private func refreshSafariCookieAccess() {
            safariCookieAccess = options.browserCookie == .safari ? SafariCookieAccess.current() : .available
        }

        /// Returns false and presents an actionable alert when Safari cookies were
        /// requested but cannot be read. Must be called on the main actor.
        private func ensureSafariCookiesReadable() -> Bool {
            guard options.browserCookie == .safari, options.source != .threads else {
                safariCookieAccess = .available
                return true
            }

            let access = SafariCookieAccess.current()
            safariCookieAccess = access
            switch access {
            case .available:
                return true
            case .needsFullDiskAccess:
                errorTitle = L10n.string("createTask.safariCookie.unreadable")
                errorMessage = SafariCookieAccess.fullDiskAccessExplanation
                showingErrorAlert = true
                return false
            case .noCookieDatabase:
                errorTitle = L10n.string("createTask.safariCookie.notFound")
                errorMessage = SafariCookieAccess.noCookieDatabaseExplanation
                showingErrorAlert = true
                return false
            }
        }

        private var inputView: some View {
            VStack(spacing: 20) {
                HStack {
                    Picker(L10n.string("createTask.source"), selection: $options.source) {
                        ForEach(VideoSource.allCases) { source in
                            Text(L10n.string(source.localizationKey)).tag(source)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 120)

                    TextField(L10n.string("createTask.urlPlaceholder"), text: $options.url)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.large)
                        .onChange(of: options.url) { _, newValue in
                            autoDetectSource(url: newValue)
                        }
                }

                if options.source != .threads, options.browserCookie == .safari {
                    safariCookieNotice
                }

                if !manager.isYtdlpReady {
                    Label(L10n.string("createTask.ytdlpMissing"), systemImage: "exclamationmark.triangle.fill")
                        .foregroundColor(.red)
                        .font(.caption)
                }

                HStack {
                    Spacer()
                    Button(L10n.string("createTask.parse")) {
                        parseVideo()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(options.url.isEmpty || isParsing || !manager.isYtdlpReady)

                    if isParsing { ProgressView().padding(.leading) }
                }
            }
            .padding(30)
        }

        private var configureView: some View {
            VStack(spacing: 20) {
                if let info = videoInfo {
                    HStack(alignment: .top, spacing: 12) {
                        if let url = info.thumbnailURL {
                            AsyncImage(url: url) { phase in
                                if let image = phase.image {
                                    image.resizable().aspectRatio(contentMode: .fill)
                                } else if phase.error != nil {
                                    previewThumbnailPlaceholder
                                } else {
                                    Color.gray.opacity(0.3).overlay(ProgressView())
                                }
                            }
                            .frame(width: 140, height: 79)
                            .cornerRadius(8)
                            .clipped()
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(info.title ?? L10n.string("createTask.unknownTitle")).font(.headline).lineLimit(2)
                            Text(info.uploader ?? L10n.string("createTask.channel")).font(.subheadline).foregroundColor(.secondary)
                            Text(info.durationString ?? "").font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(Color(NSColor.textBackgroundColor))
                    .cornerRadius(10)
                }

                if options.source == .threads,
                   let resolution = threadsResolution,
                   resolution.hasImages,
                   resolution.hasVideo {
                    Picker(L10n.string("threads.mediaKind"), selection: $threadsMediaKind) {
                        Text(L10n.string("threads.mediaKind.video")).tag(ThreadsMediaKind.video)
                        Text(L10n.string("threads.mediaKind.imagesWithCount", ["count": .int(resolution.images.count)])).tag(ThreadsMediaKind.images)
                    }
                    .pickerStyle(.segmented)
                }

                Form {
                    if threadsImageModeActive {
                        Picker(L10n.string("threads.imageFormat"), selection: $options.threadsImageFormat) {
                            ForEach(ThreadsImageFormat.allCases) { format in
                                Text(L10n.string(format.localizationKey)).tag(format)
                            }
                        }
                        Picker(L10n.string("threads.imageSize"), selection: $options.threadsImageMaxDimension) {
                            ForEach(ThreadsImageMaxDimension.allCases) { dimension in
                                Text(dimension == .original ? L10n.string(dimension.localizationKey) : L10n.string(dimension.localizationKey, ["pixels": .int(dimension.rawValue)])).tag(dimension)
                            }
                        }
                        Picker(L10n.string("threads.imageQuality"), selection: $options.threadsImageQuality) {
                            ForEach(ThreadsImageQuality.allCases) { quality in
                                Text(L10n.string(quality.localizationKey)).tag(quality)
                            }
                        }
                    } else {
                        Picker(L10n.string("createTask.mode"), selection: $options.isAudioOnly) {
                            Text(L10n.string("createTask.mode.video")).tag(false)
                            Text(L10n.string("createTask.mode.audioOnly")).tag(true)
                        }.pickerStyle(.segmented)

                        if options.isAudioOnly {
                            Picker(L10n.string("createTask.audioFormat"), selection: $options.audioFormat) { ForEach(aFormats, id: \.self) { Text($0.uppercased()).tag($0) } }
                        } else if options.source == .threads {
                            VStack(alignment: .leading, spacing: 4) {
                                Picker(L10n.string("createTask.format"), selection: $options.videoFormat) { ForEach(threadsVFormats, id: \.self) { Text($0.uppercased()).tag($0) } }
                                Text(L10n.string("threads.videoFormatNote"))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        } else {
                            HStack {
                                Picker(L10n.string("createTask.maxQuality"), selection: $options.videoQuality) {
                                    Text("4K").tag("2160")
                                    Text("1440p").tag("1440")
                                    Text("1080p").tag("1080")
                                    Text("720p").tag("720")
                                    Text("480p").tag("480")
                                }
                                Picker(L10n.string("createTask.format"), selection: $options.videoFormat) { ForEach(vFormats, id: \.self) { Text($0.uppercased()).tag($0) } }
                            }
                        }

                        if options.source != .threads {
                            Toggle(L10n.string("createTask.playlist"), isOn: $options.downloadPlaylist)
                            Picker(L10n.string("createTask.browserCookie"), selection: $options.browserCookie) {
                                ForEach(CookieSource.allCases) { cookie in
                                    Text(L10n.string(cookie.localizationKey)).tag(cookie)
                                }
                            }
                        }
                    }
                }

                if threadsImageModeActive, let resolution = threadsResolution {
                    threadsImageSelectionControls(resolution)
                }

                if options.source != .threads, options.browserCookie == .safari {
                    safariCookieNotice
                }

                if options.browserCookie == .importFile && options.source != .threads {
                    HStack {
                        Text(options.cookiesFilePath.isEmpty ? L10n.string("createTask.cookiesFileNotSelected") : options.cookiesFilePath)
                            .font(.caption)
                            .lineLimit(1)

                        Spacer()

                        Button(L10n.string("common.chooseFile")) {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = [.text]

                            if panel.runModal() == .OK,
                               let url = panel.url {
                                options.cookiesFilePath = url.path
                            }
                        }
                    }
                }

                HStack {
                    Button(L10n.string("createTask.backToURL")) {
                        threadsResolution = nil
                        selectedThreadsImageIndices = []
                        threadsImageSelectionMode = .all
                        threadsMediaKind = .video
                        videoInfo = nil
                        withAnimation { phase = .input }
                    }
                    Spacer()
                    Button(L10n.string("createTask.startDownload")) {
                        if options.source == .threads, let resolution = threadsResolution {
                            if isThreadsImageMode(resolution) {
                                let indices = selectedImageIndices(for: resolution)
                                guard !indices.isEmpty else {
                                    errorTitle = L10n.string("threads.noImagesSelected.title")
                                    errorMessage = L10n.string("threads.noImagesSelected.message")
                                    showingErrorAlert = true
                                    return
                                }
                                manager.addThreadsImageTask(
                                    options: options,
                                    resolution: resolution,
                                    imageIndices: indices
                                )
                            } else {
                                guard ensureSafariCookiesReadable() else { return }
                                manager.addThreadsTask(options: options, resolution: resolution)
                            }
                        } else {
                            guard ensureSafariCookiesReadable() else { return }
                            manager.addTask(options: options, info: videoInfo)
                        }
                        isPresented = false
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isStartDisabled)
                }
            }
            .padding(20)
        }

        // MARK: - Threads image selection & options

        private var threadsImageModeActive: Bool {
            guard options.source == .threads, let resolution = threadsResolution else { return false }
            return isThreadsImageMode(resolution)
        }

        private func isThreadsImageMode(_ resolution: ThreadsResolution) -> Bool {
            guard resolution.hasImages else { return false }
            if resolution.hasVideo {
                return threadsMediaKind == .images
            }
            return true
        }

        private func selectedImageIndices(for resolution: ThreadsResolution) -> [Int] {
            switch threadsImageSelectionMode {
            case .all:
                return resolution.images.map(\.index)
            case .custom:
                return resolution.images.map(\.index).filter { selectedThreadsImageIndices.contains($0) }
            }
        }

        private var isStartDisabled: Bool {
            guard options.source == .threads else { return false }
            guard let resolution = threadsResolution else { return true }
            if isThreadsImageMode(resolution) {
                return selectedImageIndices(for: resolution).isEmpty
            }
            return resolution.videoURL == nil
        }

        private func prepareThreadsMediaState(for resolution: ThreadsResolution) {
            if resolution.hasVideo {
                // Preserve the previous behaviour for mixed carousels: video is the default.
                threadsMediaKind = .video
            } else {
                threadsMediaKind = .images
            }
            threadsImageSelectionMode = .all
            selectedThreadsImageIndices = Set(resolution.images.map(\.index))
        }

        @ViewBuilder
        private func threadsImageSelectionControls(_ resolution: ThreadsResolution) -> some View {
            if resolution.images.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    Picker(L10n.string("threads.downloadImages"), selection: $threadsImageSelectionMode) {
                        Text(L10n.string("threads.imageSelection.allWithCount", ["count": .int(resolution.images.count)])).tag(ThreadsImageSelectionMode.all)
                        Text(L10n.string("threads.imageSelection.custom")).tag(ThreadsImageSelectionMode.custom)
                    }
                    .pickerStyle(.segmented)

                    if threadsImageSelectionMode == .custom {
                        threadsImageChecklist(resolution.images)
                    }
                }
            } else if let image = resolution.images.first {
                HStack(spacing: 6) {
                    Image(systemName: "photo")
                        .foregroundColor(.secondary)
                    Text(L10n.string("threads.singleImage") + (image.dimensionText.map { "・\($0)" } ?? ""))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text(L10n.string("threads.imageOptionsNote"))
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        private func threadsImageChecklist(_ images: [ThreadsImage]) -> some View {
            let allIndices = Set(images.map(\.index))
            let selectedCount = selectedThreadsImageIndices.intersection(allIndices).count
            return VStack(spacing: 6) {
                HStack {
                    Text(L10n.string("threads.imageSelection.prompt", ["selected": .int(selectedCount), "total": .int(images.count)]))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(L10n.string("common.selectAll")) {
                        selectedThreadsImageIndices = selectedThreadsImageIndices.union(allIndices)
                    }
                    .controlSize(.small)
                    Button(L10n.string("common.selectNone")) {
                        selectedThreadsImageIndices = selectedThreadsImageIndices.subtracting(allIndices)
                    }
                    .controlSize(.small)
                }

                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(images) { image in
                            HStack(spacing: 10) {
                                AsyncImage(url: image.url) { phase in
                                    if let loaded = phase.image {
                                        loaded.resizable().aspectRatio(contentMode: .fill)
                                    } else if phase.error != nil {
                                        Color.gray.opacity(0.2)
                                            .overlay(Image(systemName: "photo").foregroundColor(.secondary))
                                    } else {
                                        Color.gray.opacity(0.2)
                                            .overlay(ProgressView().controlSize(.small))
                                    }
                                }
                                .frame(width: 40, height: 40)
                                .clipShape(RoundedRectangle(cornerRadius: 5))

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(L10n.string("threads.imageIndex", ["index": .int(image.index)])).font(.callout)
                                    if let dimensions = image.dimensionText {
                                        Text(dimensions)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { selectedThreadsImageIndices.contains(image.index) },
                                    set: { isOn in
                                        var next = selectedThreadsImageIndices
                                        if isOn {
                                            next.insert(image.index)
                                        } else {
                                            next.remove(image.index)
                                        }
                                        selectedThreadsImageIndices = next
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.checkbox)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(Color(NSColor.controlBackgroundColor))
                            .cornerRadius(6)
                        }
                    }
                }
                .frame(maxHeight: 190)
            }
            .padding(10)
            .background(Color(NSColor.textBackgroundColor))
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
            )
        }

        private var previewThumbnailPlaceholder: some View {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.gray.opacity(0.3))
                .overlay(Image(systemName: "video.fill").foregroundColor(.gray))
        }

        private func autoParseInitialURLIfNeeded() {
            guard !didAutoParse else { return }
            didAutoParse = true
            let trimmed = initialURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            options.url = trimmed
            autoDetectSource(url: trimmed)
            parseVideo()
        }

        private func autoDetectSource(url: String) {
            threadsResolution = nil
            selectedThreadsImageIndices = []
            threadsImageSelectionMode = .all
            threadsMediaKind = .video
            if ThreadsResolver.isThreadsURL(url) {
                options.source = .threads
                if !threadsVFormats.contains(options.videoFormat) {
                    options.videoFormat = "mp4"
                }
                return
            }
            if options.source == .threads {
                options.source = .auto
            }
            if options.source == .auto {
                if url.contains("bilibili.com") || url.contains("b23.tv") {
                    options.source = .bilibili
                } else if url.contains("youtube.com") || url.contains("youtu.be") {
                    options.source = .youtube
                } else {
                    options.source = .auto
                }
            }
        }

        private func parseVideo() {
            isParsing = true
            threadsResolution = nil
            let url = options.url.trimmingCharacters(in: .whitespacesAndNewlines)

            // Keep "Auto" honest for Threads: yt-dlp cannot parse Threads URLs itself.
            if options.source == .auto, ThreadsResolver.isThreadsURL(url) {
                options.source = .threads
                if !threadsVFormats.contains(options.videoFormat) {
                    options.videoFormat = "mp4"
                }
            }

            if options.source == .threads {
                // yt-dlp has no Threads extractor: resolve the public post page directly.
                Task {
                    do {
                        let resolution = try await ThreadsResolver.resolve(url: url)
                        await MainActor.run {
                            self.threadsResolution = resolution
                            self.videoInfo = resolution.info
                            self.prepareThreadsMediaState(for: resolution)
                            self.options.isAudioOnly = false
                            withAnimation { self.phase = .configure }
                            self.isParsing = false
                        }
                    } catch {
                        await MainActor.run {
                            self.errorTitle = L10n.string("createTask.parseFailed")
                            self.errorMessage = error.localizedDescription
                            self.showingErrorAlert = true
                            self.isParsing = false
                        }
                    }
                }
                return
            }

            guard ensureSafariCookiesReadable() else {
                isParsing = false
                return
            }

            Task {
                do {
                    let ytdlpPath = ToolManager.shared.resolvePath(for: .ytdlp, userPath: manager.ytdlpPath) ?? manager.ytdlpPath
                    let info = try await YTDLPService.fetchInfo(
                        url: options.url,
                        ytdlpPath: ytdlpPath,
                        options: options
                    )
                    await MainActor.run {
                        self.videoInfo = info
                        withAnimation { self.phase = .configure }
                        self.isParsing = false
                    }
                } catch {
                    await MainActor.run {
                        self.errorTitle = L10n.string("createTask.parseFailed")
                        self.errorMessage = error.localizedDescription
                        self.showingErrorAlert = true
                        self.isParsing = false
                    }
                }
            }
        }
    }

    struct SettingsView: View {
        @EnvironmentObject var manager: DownloadManager
        @EnvironmentObject var localization: LocalizationManager
        @ObservedObject private var toolManager = ToolManager.shared
        @State private var pendingImport: PendingLanguageImport?
        @State private var languageAlert: String?

        struct PendingLanguageImport: Identifiable {
            let id = UUID()
            let report: LanguagePackValidationReport
            let data: Data
        }

        var body: some View {
            // Not a Form: a Form as the NavigationSplitView detail root made
            // the sidebar render blank after selecting Settings on macOS.
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    GroupBox(L10n.string("settings.language.section")) {
                        VStack(alignment: .leading, spacing: 12) {
                            Picker(L10n.string("settings.language.picker"), selection: Binding(
                                get: { localization.selectedID },
                                set: { localization.select($0) }
                            )) {
                                Text(L10n.string("settings.language.system")).tag("system")
                                ForEach(localization.packs) { pack in
                                    Text(pack.isBuiltIn
                                         ? "\(pack.name)（\(L10n.string("settings.language.builtIn"))）"
                                         : "\(pack.name)（\(pack.author) \(pack.version)）")
                                        .tag(pack.id)
                                }
                            }
                            if let warning = localization.loadWarning {
                                Text(warning)
                                    .font(.caption)
                                    .foregroundColor(.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Text(L10n.string("settings.language.restartNote"))
                                .font(.caption)
                                .foregroundColor(.secondary)

                            HStack {
                                Button(L10n.string("settings.language.import")) { importLanguagePack() }
                                Button(L10n.string("settings.language.exportTemplate")) { exportTemplate() }
                            }

                            ForEach(localization.externalPacks) { pack in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(pack.name)（\(pack.author) \(pack.version)）")
                                        let coverage = localization.coverage(for: pack)
                                        Text(L10n.string("settings.language.coverage", ["percent": .string(String(format: "%.0f%%", coverage * 100))]))
                                            .font(.caption)
                                            .foregroundColor(coverage < 0.8 ? .orange : .secondary)
                                    }
                                    Spacer()
                                    Button(L10n.string("settings.language.export")) { exportPack(pack) }
                                        .controlSize(.small)
                                    Button(L10n.string("settings.language.remove"), role: .destructive) {
                                        do { try localization.removeExternalPack(id: pack.id) }
                                        catch { languageAlert = error.localizedDescription }
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }

                    GroupBox {
                        VStack(alignment: .leading, spacing: 12) {
                            VStack(alignment: .leading) {
                                Text(L10n.string("settings.tools.title")).font(.headline)
                                Text(L10n.string("settings.tools.note")).font(.caption).foregroundColor(.secondary)
                            }.padding(.bottom, 5)

                            toolPathRow(name: "yt-dlp", path: $manager.ytdlpPath, status: toolManager.status[.ytdlp], isReady: manager.isYtdlpReady, type: .ytdlp)

                            toolPathRow(name: "FFmpeg", path: $manager.ffmpegPath, status: toolManager.status[.ffmpeg], isReady: manager.isFFmpegReady, type: .ffmpeg)

                            Button(L10n.string("settings.tools.recheck")) { manager.checkDependencies() }
                                .padding(.top, 5)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }

                    GroupBox(L10n.string("settings.storage.section")) {
                        HStack {
                            TextField(L10n.string("settings.storage.downloadFolder"), text: $manager.downloadPath).textFieldStyle(.roundedBorder)
                            Button(L10n.string("common.choose")) { selectFolder() }
                        }
                        .padding(8)
                    }

                    GroupBox(L10n.string("settings.notifications.section")) {
                        VStack(alignment: .leading, spacing: 12) {
                            Toggle(L10n.string("settings.notifications.toggle"), isOn: $manager.notifyOnDownloadComplete)
                            Text(L10n.string("settings.notifications.note"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }
                }
                .padding(30)
            }
            .navigationTitle(L10n.string("settings.title"))
            .alert(L10n.string("settings.language.importTitle"), isPresented: Binding(
                get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }
            ), presenting: pendingImport) { pending in
                Button(L10n.string("settings.language.importAndUse")) {
                    installImported(pending, useNow: true)
                }
                Button(L10n.string("common.cancel"), role: .cancel) { }
            } message: { pending in
                Text(importSummary(for: pending))
            }
            .alert(L10n.string("settings.language.section"), isPresented: Binding(
                get: { languageAlert != nil }, set: { if !$0 { languageAlert = nil } }
            )) {
                Button(L10n.string("common.ok"), role: .cancel) { }
            } message: {
                Text(languageAlert ?? "")
            }
        }


        private func importSummary(for pending: PendingLanguageImport) -> String {
            let pack = pending.report.pack
            let coverage = Int((pending.report.coverage * 100).rounded())
            var message = L10n.string("settings.language.importSummary", [
                "name": .string(pack?.name ?? ""), "author": .string(pack?.author ?? ""),
                "version": .string(pack?.version ?? ""), "percent": .string("\(coverage)%")
            ])
            if pending.report.coverage < 0.8 {
                message += "\n" + L10n.string("languagePack.warning.lowCoverage")
            }
            if !pending.report.warnings.isEmpty {
                message += "\n\n" + pending.report.warnings.joined(separator: "\n")
            }
            return message
        }

        private func importLanguagePack() {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.json]
            panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let report = localization.validateImport(at: url)
            guard report.isAcceptable, report.pack != nil, let data = try? Data(contentsOf: url) else {
                languageAlert = report.errors.joined(separator: "\n")
                return
            }
            pendingImport = PendingLanguageImport(report: report, data: data)
        }

        private func installImported(_ pending: PendingLanguageImport, useNow: Bool) {
            guard let pack = pending.report.pack else { return }
            do {
                try localization.install(pack, sourceData: pending.data)
                if useNow { localization.select(pack.id) }
            } catch {
                languageAlert = error.localizedDescription
            }
        }

        private func exportPack(_ pack: LanguagePack) {
            guard let data = localization.exportData(for: pack) else { return }
            saveJSON(data, suggestedName: "\(pack.id).json")
        }

        private func exportTemplate() {
            guard let data = localization.templateData() else { return }
            saveJSON(data, suggestedName: "ja.json")
        }

        private func saveJSON(_ data: Data, suggestedName: String) {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = suggestedName
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do { try data.write(to: url, options: [.atomic]) }
            catch { languageAlert = error.localizedDescription }
        }

        private func toolPathRow(name: String, path: Binding<String>, status: ToolStatus?, isReady: Bool, type: ToolType) -> some View {
            let isUpdating: Bool = {
                if case .updating = status { return true }
                return false
            }()
            return VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TextField(name, text: path).textFieldStyle(.roundedBorder)
                    Image(systemName: isReady ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundColor(isReady ? .green : .red)
                }

                HStack {
                    if let status = status {
                        switch status {
                        case .ready(let version):
                            Text(L10n.string("settings.tools.currentVersion", ["version": .string(version)])).font(.caption).foregroundColor(.secondary)
                        case .updateAvailable(let current, let latest):
                            HStack {
                                Text(L10n.string("settings.tools.version", ["version": .string(current)])).font(.caption).foregroundColor(.secondary)
                                Text("→").font(.caption).foregroundColor(.blue)
                                Text(L10n.string("settings.tools.latestVersion", ["version": .string(latest)])).font(.caption).fontWeight(.bold).foregroundColor(.blue)
                            }
                        case .updating(let progress):
                            ProgressView(value: progress, total: 1.0)
                                .progressViewStyle(.linear)
                                .frame(width: 100)
                            Text(L10n.string("settings.tools.updating")).font(.caption).foregroundColor(.blue)
                        case .error(let msg):
                            Text(L10n.string("common.errorWithMessage", ["message": .string(msg)])).font(.caption).foregroundColor(.red)
                        case .updateCheckFailed(let current, let message):
                            HStack {
                                Text(L10n.string("settings.tools.currentVersion", ["version": .string(current)])).font(.caption).foregroundColor(.secondary)
                                Text(message).font(.caption).foregroundColor(.orange)
                            }
                        case .missing:
                            Text(L10n.string("settings.tools.notInstalled")).font(.caption).foregroundColor(.secondary)
                        }
                    }

                    Spacer()

                    Button(L10n.string("settings.tools.checkUpdate")) {
                        manager.checkToolUpdate(type)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isUpdating)

                    Button(L10n.string("settings.tools.installRepair")) {
                        manager.performToolUpdate(type)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isUpdating)
                }
                .font(.caption)
            }
            .padding(.vertical, 4)
        }

        private func selectFolder() {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            if panel.runModal() == .OK, let url = panel.url { manager.downloadPath = url.path }
        }
    }


    struct ConverterView: View {
        @State private var selectedFile: URL?
        @State private var isDragging = false
        @State private var outputFormat = "mp3"
        @State private var status = ""

        @EnvironmentObject var manager: DownloadManager

        @State private var isProcessing = false
        @State private var progress: Double = 0
        @State private var logs = ""

        let formats = ["mp3", "m4a", "wav", "mp4", "mkv"]

        var body: some View {
            VStack(spacing: 20) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 50))

                Text(L10n.string("converter.title"))
                    .font(.title)

                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(
                            isDragging ? Color.accentColor : Color.secondary.opacity(0.4),
                            style: StrokeStyle(lineWidth: 2, dash: [8])
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .fill(isDragging ? Color.accentColor.opacity(0.1) : Color.clear)
                        )

                    VStack(spacing: 8) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 30))

                        Text(selectedFile?.lastPathComponent ?? L10n.string("converter.dropHint"))
                            .foregroundColor(.secondary)

                        Text(L10n.string("converter.orChoose"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 140)
                .onDrop(of: [.fileURL], isTargeted: $isDragging) { providers in
                    guard let provider = providers.first else {
                        return false
                    }

                    _ = provider.loadObject(ofClass: URL.self) { url, error in
                        guard let url = url, error == nil else {
                            return
                        }

                        DispatchQueue.main.async {
                            selectedFile = url
                            status = L10n.string("converter.selectedFile", ["name": .string(url.lastPathComponent)])
                        }
                    }

                    return true
                }

                Button(L10n.string("common.chooseFile")) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK {
                        selectedFile = panel.url
                        status = L10n.string("converter.selectedFile", ["name": .string(panel.url?.lastPathComponent ?? "")])
                    }
                }

                Picker(L10n.string("converter.outputFormat"), selection: $outputFormat) {
                    ForEach(formats, id: \.self) { format in
                        Text(format.uppercased()).tag(format)
                    }
                }
                .frame(width: 250)

                Button(L10n.string("converter.start")) {
                    startConversion()
                }
                .disabled(isProcessing || selectedFile == nil)
                .buttonStyle(.borderedProminent)

                if isProcessing {
                    VStack(spacing: 8) {

                        ProgressView(value: progress, total: 100)
                            .progressViewStyle(.linear)

                        HStack {
                            Text(L10n.string("converter.converting"))
                                .font(.caption)
                                .foregroundColor(.secondary)

                            Spacer()

                            Text(String(format: "%.1f%%", progress))
                                .font(.caption.monospacedDigit())
                        }
                    }
                    .frame(width: 300)
                }

                Text(status.isEmpty ? L10n.string("converter.noFileSelected") : status)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(L10n.string("sidebar.converter"))
        }

        private func startConversion() {
            guard let file = selectedFile else {
                status = L10n.string("converter.error.noFile")
                return
            }

            isProcessing = true
            progress = 0
            status = L10n.string("converter.preparing")
            logs = ""

            Task {
                do {

                    let ffmpegPath = ToolManager.shared.resolvePath(for: .ffmpeg, userPath: manager.ffmpegPath) ?? manager.ffmpegPath
                    let output = try await FFmpegService.convert(
                        inputFile: file,
                        outputFormat: outputFormat,
                        ffmpegPath: ffmpegPath,

                        progressHandler: { value in
                            Task { @MainActor in
                                progress = value
                                status = L10n.string("converter.convertingPercent", ["percent": .string(String(format: "%.1f", value))])
                            }
                        },

                        logHandler: { log in
                            Task { @MainActor in
                                logs += log
                            }
                        }
                    )

                    await MainActor.run {
                        progress = 100
                        isProcessing = false
                        status = L10n.string("converter.success", ["name": .string(output.lastPathComponent)])
                    }

                } catch {

                    await MainActor.run {
                        isProcessing = false
                        status = L10n.string("converter.failure", ["message": .string(error.localizedDescription)])
                    }
                }
            }
        }
    }
}
