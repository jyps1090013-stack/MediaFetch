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
    @EnvironmentObject var router: AppRouter
    @ObservedObject private var toolManager = ToolManager.shared
    @State private var selectedTab: String? = "downloads"
    @State private var isShowingCreateTask = false
    @State private var createTaskInitialURL = ""
    @State private var createTaskID = UUID()

    var body: some View {
        ZStack {
            NavigationSplitView {
                List(selection: $selectedTab) {
                    Label("下載任務", systemImage: "arrow.down.circle.fill").tag("downloads")
                    Label("訂閱", systemImage: "antenna.radiowaves.left.and.right").tag("subscriptions")
                    Label("轉檔工具", systemImage: "arrow.triangle.2.circlepath").tag("converter")
                    Label("設定", systemImage: "gearshape.fill").tag("settings")
                    Label("關於", systemImage: "info.circle.fill").tag("about")
                }
                .navigationTitle("MediaFetch")
                .listStyle(.sidebar)

                VStack(alignment: .leading, spacing: 4) {
                    Divider()
                    DependencyStatusView(name: "yt-dlp", status: toolManager.status[.ytdlp], isReady: manager.isYtdlpReady)
                    DependencyStatusView(name: "FFmpeg", status: toolManager.status[.ffmpeg], isReady: manager.isFFmpegReady)
                }
                .padding()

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
                                    Label("新增下載", systemImage: "plus")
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
                    ContentUnavailableView("無任務", systemImage: "tray", description: Text("點擊右上角新增下載"))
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
            .navigationTitle("任務列表")
            .toolbar {
                if !manager.tasks.isEmpty {
                    Button("清除已完成", systemImage: "trash") { manager.removeCompleted() }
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
                            Text(task.info?.uploader ?? "未知頻道")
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
                            Text(task.state.rawValue).foregroundColor(statusColor).fontWeight(.medium)
                            Spacer()
                            if task.state == .downloading {
                                Text("\(task.speed) • 剩餘: \(task.eta)")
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
                        .help("查看詳細日誌")

                        if task.state == .downloading || task.state == .pending || task.state == .processing {
                            Button(action: { task.cancel() }) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.title2)
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(.plain)
                            .help("取消下載")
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
        @State private var errorTitle = "解析失敗"
        @State private var errorMessage = ""

        enum Phase { case input, configure }
        enum ThreadsMediaKind: String, CaseIterable, Identifiable {
            case video = "影片"
            case images = "圖片"
            var id: String { rawValue }
        }
        enum ThreadsImageSelectionMode: String, CaseIterable, Identifiable {
            case all = "全部圖片"
            case custom = "自訂選取"
            var id: String { rawValue }
        }

        init(isPresented: Binding<Bool>, initialURL: String = "") {
            self._isPresented = isPresented
            self.initialURL = initialURL
            var initialOptions = DownloadOptions()
            initialOptions.url = initialURL
            self._options = State(initialValue: initialOptions)
        }

        let cookies = ["None", "Safari", "Chrome", "Firefox", "Edge", "匯入 cookies.txt"]
        let vQualities = ["2160", "1440", "1080", "720", "480"]
        let vFormats = ["mp4", "mkv", "webm"]
        let threadsVFormats = ["mp4", "mkv"]
        let aFormats = ["mp3", "m4a", "flac"]
        let aQualities = [
            ("0", "最佳品質"),
            ("320K", "320 kbps"),
            ("256K", "256 kbps"),
            ("192K", "192 kbps"),
            ("128K", "128 kbps")
        ]

        var body: some View {
            VStack(spacing: 0) {
                HStack {
                    Text("新增下載任務").font(.headline)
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
                   options.browserCookie == "Safari",
                   safariCookieAccess == .needsFullDiskAccess {
                    Button("開啟系統設定") {
                        SafariCookieAccess.openFullDiskAccessSettings()
                    }
                }
                Button("確定", role: .cancel) { }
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
                        Text("Safari Cookie 需要「完全取得磁碟存取權」")
                            .font(.caption)
                            .fontWeight(.semibold)
                        Text(SafariCookieAccess.fullDiskAccessExplanation)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 6) {
                        Button("開啟設定") {
                            SafariCookieAccess.openFullDiskAccessSettings()
                        }
                        .controlSize(.small)
                        Button("重新檢查") {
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
                    Button("重新檢查") {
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
            safariCookieAccess = options.browserCookie == "Safari" ? SafariCookieAccess.current() : .available
        }

        /// Returns false and presents an actionable alert when Safari cookies were
        /// requested but cannot be read. Must be called on the main actor.
        private func ensureSafariCookiesReadable() -> Bool {
            guard options.browserCookie == "Safari", options.source != .threads else {
                safariCookieAccess = .available
                return true
            }

            let access = SafariCookieAccess.current()
            safariCookieAccess = access
            switch access {
            case .available:
                return true
            case .needsFullDiskAccess:
                errorTitle = "無法讀取 Safari Cookie"
                errorMessage = SafariCookieAccess.fullDiskAccessExplanation
                showingErrorAlert = true
                return false
            case .noCookieDatabase:
                errorTitle = "找不到 Safari Cookie"
                errorMessage = SafariCookieAccess.noCookieDatabaseExplanation
                showingErrorAlert = true
                return false
            }
        }

        private var inputView: some View {
            VStack(spacing: 20) {
                HStack {
                    Picker("來源", selection: $options.source) {
                        ForEach(VideoSource.allCases) { source in
                            Text(source.rawValue).tag(source)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 120)

                    TextField("貼上影片網址 (YouTube / Bilibili / Threads)...", text: $options.url)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.large)
                        .onChange(of: options.url) { _, newValue in
                            autoDetectSource(url: newValue)
                        }
                }

                if options.source != .threads, options.browserCookie == "Safari" {
                    safariCookieNotice
                }

                if !manager.isYtdlpReady {
                    Label("找不到 yt-dlp，請先至設定頁面配置路徑或安裝。", systemImage: "exclamationmark.triangle.fill")
                        .foregroundColor(.red)
                        .font(.caption)
                }

                HStack {
                    Spacer()
                    Button("解析影片") {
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
                            Text(info.title ?? "未知標題").font(.headline).lineLimit(2)
                            Text(info.uploader ?? "頻道").font(.subheadline).foregroundColor(.secondary)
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
                    Picker("下載內容", selection: $threadsMediaKind) {
                        Text("影片").tag(ThreadsMediaKind.video)
                        Text("圖片 (\(resolution.images.count) 張)").tag(ThreadsMediaKind.images)
                    }
                    .pickerStyle(.segmented)
                }

                Form {
                    if threadsImageModeActive {
                        Picker("圖片格式", selection: $options.threadsImageFormat) {
                            ForEach(ThreadsImageFormat.allCases) { format in
                                Text(format.rawValue).tag(format)
                            }
                        }
                        Picker("圖片尺寸", selection: $options.threadsImageMaxDimension) {
                            ForEach(ThreadsImageMaxDimension.allCases) { dimension in
                                Text(dimension.label).tag(dimension)
                            }
                        }
                        Picker("圖片畫質", selection: $options.threadsImageQuality) {
                            ForEach(ThreadsImageQuality.allCases) { quality in
                                Text(quality.rawValue).tag(quality)
                            }
                        }
                    } else {
                        Picker("模式", selection: $options.isAudioOnly) {
                            Text("下載影片").tag(false)
                            Text("僅下載音訊").tag(true)
                        }.pickerStyle(.segmented)

                        if options.isAudioOnly {
                            Picker("音訊格式", selection: $options.audioFormat) { ForEach(aFormats, id: \.self) { Text($0.uppercased()).tag($0) } }
                        } else if options.source == .threads {
                            VStack(alignment: .leading, spacing: 4) {
                                Picker("格式", selection: $options.videoFormat) { ForEach(threadsVFormats, id: \.self) { Text($0.uppercased()).tag($0) } }
                                Text("Threads 貼文僅提供單一影片畫質，將下載原始 MP4；可保留 MP4 或轉封裝為 MKV（原始 H.264/AAC 不支援封裝成 WebM）。")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        } else {
                            HStack {
                                Picker("最高畫質", selection: $options.videoQuality) {
                                    Text("4K").tag("2160")
                                    Text("1440p").tag("1440")
                                    Text("1080p").tag("1080")
                                    Text("720p").tag("720")
                                    Text("480p").tag("480")
                                }
                                Picker("格式", selection: $options.videoFormat) { ForEach(vFormats, id: \.self) { Text($0.uppercased()).tag($0) } }
                            }
                        }

                        if options.source != .threads {
                            Toggle("這是一個播放清單，下載全部", isOn: $options.downloadPlaylist)
                            Picker("瀏覽器 Cookie (下載會員專屬影片)", selection: $options.browserCookie) {
                                ForEach(cookies, id: \.self) { cookie in
                                    Text(cookie).tag(cookie)
                                }
                            }
                        }
                    }
                }

                if threadsImageModeActive, let resolution = threadsResolution {
                    threadsImageSelectionControls(resolution)
                }

                if options.source != .threads, options.browserCookie == "Safari" {
                    safariCookieNotice
                }

                if options.browserCookie == "匯入 cookies.txt" && options.source != .threads {
                    HStack {
                        Text(options.cookiesFilePath.isEmpty ? "尚未選擇 cookies.txt" : options.cookiesFilePath)
                            .font(.caption)
                            .lineLimit(1)

                        Spacer()

                        Button("選擇檔案") {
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
                    Button("返回修改 URL") {
                        threadsResolution = nil
                        selectedThreadsImageIndices = []
                        threadsImageSelectionMode = .all
                        threadsMediaKind = .video
                        videoInfo = nil
                        withAnimation { phase = .input }
                    }
                    Spacer()
                    Button("開始下載") {
                        if options.source == .threads, let resolution = threadsResolution {
                            if isThreadsImageMode(resolution) {
                                let indices = selectedImageIndices(for: resolution)
                                guard !indices.isEmpty else {
                                    errorTitle = "尚未選取圖片"
                                    errorMessage = "請至少勾選一張要下載的圖片。"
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
                    Picker("下載圖片", selection: $threadsImageSelectionMode) {
                        Text("全部圖片 (\(resolution.images.count) 張)").tag(ThreadsImageSelectionMode.all)
                        Text("自訂選取").tag(ThreadsImageSelectionMode.custom)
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
                    Text("圖片：第 1 張" + (image.dimensionText.map { "・\($0)" } ?? ""))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text("「原始格式／原始尺寸／原始畫質」會直接下載原始圖片；其他組合會透過 macOS sips 轉換或縮放。貼文有多張圖片時，檔名會自動加上 _01、_02 等編號。")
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
                    Text("勾選要下載的圖片（已選 \(selectedCount)/\(images.count) 張）")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("全選") {
                        selectedThreadsImageIndices = selectedThreadsImageIndices.union(allIndices)
                    }
                    .controlSize(.small)
                    Button("全不選") {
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
                                    Text("第 \(image.index) 張").font(.callout)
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
                            self.errorTitle = "解析失敗"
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
                        self.errorTitle = "解析失敗"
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
        @ObservedObject private var toolManager = ToolManager.shared

        var body: some View {
            Form {
                Section {
                    VStack(alignment: .leading) {
                        Text("核心引擎路徑").font(.headline)
                        Text("應用程式需要這兩個核心元件才能運作。").font(.caption).foregroundColor(.secondary)
                    }.padding(.bottom, 5)

                    toolPathRow(name: "yt-dlp", path: $manager.ytdlpPath, status: toolManager.status[.ytdlp], isReady: manager.isYtdlpReady, type: .ytdlp)

                    toolPathRow(name: "FFmpeg", path: $manager.ffmpegPath, status: toolManager.status[.ffmpeg], isReady: manager.isFFmpegReady, type: .ffmpeg)

                    Button("重新檢查依賴狀態") { manager.checkDependencies() }
                        .padding(.top, 5)
                }

                Section("檔案儲存") {
                    HStack {
                        TextField("預設下載目錄", text: $manager.downloadPath).textFieldStyle(.roundedBorder)
                        Button("選擇...") { selectFolder() }
                    }
                }

                Section("通知") {
                    Toggle("下載完成時顯示系統通知", isOn: $manager.notifyOnDownloadComplete)
                    Text("下載完成後會跳出系統通知並播放提示音；點擊通知可切換回 MediaFetch。若收不到通知，請在「系統設定 › 通知」中允許 MediaFetch。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(30)
            .navigationTitle("偏好設定")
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
                            Text("目前版本: \(version)").font(.caption).foregroundColor(.secondary)
                        case .updateAvailable(let current, let latest):
                            HStack {
                                Text("版本: \(current)").font(.caption).foregroundColor(.secondary)
                                Text("→").font(.caption).foregroundColor(.blue)
                                Text("最新: \(latest)").font(.caption).fontWeight(.bold).foregroundColor(.blue)
                            }
                        case .updating(let progress):
                            ProgressView(value: progress, total: 1.0)
                                .progressViewStyle(.linear)
                                .frame(width: 100)
                            Text("更新中...").font(.caption).foregroundColor(.blue)
                        case .error(let msg):
                            Text("錯誤: \(msg)").font(.caption).foregroundColor(.red)
                        case .updateCheckFailed(let current, let message):
                            HStack {
                                Text("目前版本: \(current)").font(.caption).foregroundColor(.secondary)
                                Text(message).font(.caption).foregroundColor(.orange)
                            }
                        case .missing:
                            Text("尚未安裝").font(.caption).foregroundColor(.secondary)
                        }
                    }

                    Spacer()

                    Button("檢查更新") {
                        manager.checkToolUpdate(type)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isUpdating)

                    Button("安裝/修復") {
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
        @State private var status = "尚未選擇檔案"

        @EnvironmentObject var manager: DownloadManager

        @State private var isProcessing = false
        @State private var progress: Double = 0
        @State private var logs = ""

        let formats = ["mp3", "m4a", "wav", "mp4", "mkv"]

        var body: some View {
            VStack(spacing: 20) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 50))

                Text("檔案轉檔")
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

                        Text(selectedFile?.lastPathComponent ?? "將檔案拖到這裡")
                            .foregroundColor(.secondary)

                        Text("或點擊下方按鈕選擇檔案")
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
                            status = "已選擇：\(url.lastPathComponent)"
                        }
                    }

                    return true
                }

                Button("選擇檔案") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK {
                        selectedFile = panel.url
                        status = "已選擇：\(panel.url?.lastPathComponent ?? "")"
                    }
                }

                Picker("輸出格式", selection: $outputFormat) {
                    ForEach(formats, id: \.self) { format in
                        Text(format.uppercased()).tag(format)
                    }
                }
                .frame(width: 250)

                Button("開始轉檔") {
                    startConversion()
                }
                .disabled(isProcessing || selectedFile == nil)
                .buttonStyle(.borderedProminent)

                if isProcessing {
                    VStack(spacing: 8) {

                        ProgressView(value: progress, total: 100)
                            .progressViewStyle(.linear)

                        HStack {
                            Text("轉檔中")
                                .font(.caption)
                                .foregroundColor(.secondary)

                            Spacer()

                            Text(String(format: "%.1f%%", progress))
                                .font(.caption.monospacedDigit())
                        }
                    }
                    .frame(width: 300)
                }

                Text(status)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("轉檔工具")
        }

        private func startConversion() {
            guard let file = selectedFile else {
                status = "錯誤：請先選擇檔案"
                return
            }

            isProcessing = true
            progress = 0
            status = "準備轉檔..."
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
                                status = "轉檔中 \(String(format: "%.1f", value))%"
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
                        status = "成功：\(output.lastPathComponent)"
                    }

                } catch {

                    await MainActor.run {
                        isProcessing = false
                        status = "失敗：\(error.localizedDescription)"
                    }
                }
            }
        }
    }
}
