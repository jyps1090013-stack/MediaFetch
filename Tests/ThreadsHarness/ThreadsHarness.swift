import Foundation

@main
struct ThreadsHarness {
    static var failures = 0

    static func check(_ name: String, _ condition: Bool, _ detail: String = "") {
        if condition {
            print("PASS  \(name)\(detail.isEmpty ? "" : "  [\(detail)]")")
        } else {
            failures += 1
            print("FAIL  \(name)\(detail.isEmpty ? "" : "  [\(detail)]")")
        }
    }

    static func main() async {
        await run()
        print(failures == 0 ? "\nALL TESTS PASSED" : "\n\(failures) TEST(S) FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - Offline fixtures

    static func html(post: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: ["data": post], options: [])
        let json = String(data: data, encoding: .utf8)!
        return "<html><head><script type=\"application/json\" data-sjs>\(json)</script></head><body></body></html>"
    }

    static func reference(_ code: String = "LOCAL12345") -> ThreadsPostReference {
        ThreadsPostReference(
            username: "tester",
            shortcode: code,
            canonicalURL: URL(string: "https://www.threads.com/@tester/post/\(code)")!
        )
    }

    static func threadsTempInfoFiles() -> Set<String> {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path)) ?? []
        return Set(files.filter { $0.hasPrefix("mediafetch-threads-") && $0.hasSuffix(".json") })
    }

    static func basePost(code: String = "LOCAL12345", videoVersions: [[String: Any]]? = nil) -> [String: Any] {
        var post: [String: Any] = [
            "code": code,
            "media_type": 2,
            "product_type": "feed",
            "caption": ["text": "Local fixture caption"],
            "user": ["username": "tester", "full_name": "Local Tester"],
            "permalink": "https://www.threads.com/@tester/post/\(code)"
        ]
        if let videoVersions { post["video_versions"] = videoVersions }
        return post
    }

    // MARK: - Tests

    @MainActor
    static func run() async {
        let fm = FileManager.default
        let workRoot = fm.temporaryDirectory.appendingPathComponent("mf-threads-harness-\(UUID().uuidString)")
        try? fm.createDirectory(at: workRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workRoot) }

        // ---------- 1. URL parsing ----------
        print("== URL parsing ==")
        for raw in [
            "https://www.threads.com/@alvinfoo/post/DJULD4lpPsY",
            "https://www.threads.com/@alvinfoo/post/DJULD4lpPsY?xmt=abc",
            "https://threads.net/@alvinfoo/post/DJULD4lpPsY/",
            "threads.com/@alvinfoo/post/DJULD4lpPsY",
            "https://www.threads.com/t/DJULD4lpPsY"
        ] {
            let ref = ThreadsResolver.parsePostReference(raw)
            check("parse \(raw.prefix(58))", ref?.shortcode == "DJULD4lpPsY" && ThreadsResolver.isThreadsURL(raw), "ref=\(ref != nil)")
        }
        for (raw, isThreadsHost) in [
            ("https://www.threads.com/@alvinfoo", true),
            ("https://www.youtube.com/watch?v=jNQXAC9IVRw", false),
            ("not a url", false),
            ("https://www.threads.com/@alvinfoo/post/", true),
            ("", false)
        ] {
            let ref = ThreadsResolver.parsePostReference(raw)
            let label = raw.isEmpty ? "<empty>" : String(raw.prefix(50))
            check("reject \(label)", ref == nil && ThreadsResolver.isThreadsURL(raw) == isThreadsHost, "isThreadsURL=\(ThreadsResolver.isThreadsURL(raw))")
        }

        // ---------- 2. Offline HTML extraction rules ----------
        print("\n== Offline extraction rules ==")
        do {
            let post = basePost(videoVersions: [
                ["width": 1080, "height": 1920, "url": "blob:https://www.threads.com/11111111-2222-3333-4444-555555555555"],
                ["width": 720, "height": 1280, "url": "https://scontent.example.cdninstagram.com/v/progressive.mp4"]
            ])
            let res = try ThreadsResolver.parseResolution(html: html(post: post), reference: reference())
            check("blob URL is ignored in favour of https URL", res.mediaURL.absoluteString == "https://scontent.example.cdninstagram.com/v/progressive.mp4", res.mediaURL.absoluteString)
            check("offline metadata extracted", res.info.title == "Local fixture caption" && res.info.uploader == "tester" && res.info.id == "LOCAL12345")
            check("highest resolution among http candidates", res.mediaURL.absoluteString.contains("progressive"))
        } catch {
            check("blob URL is ignored in favour of https URL", false, "\(error)")
        }

        do {
            let post = basePost(videoVersions: [
                ["width": 1080, "height": 1920, "url": "blob:https://www.threads.com/11111111-2222-3333-4444-555555555555"]
            ])
            do {
                _ = try ThreadsResolver.parseResolution(html: html(post: post), reference: reference())
                check("blob-only post -> unsupportedMedia", false, "unexpected success")
            } catch let e as ThreadsError {
                if case .unsupportedMedia = e {
                    check("blob-only post -> unsupportedMedia", true, e.errorDescription ?? "")
                } else {
                    check("blob-only post -> unsupportedMedia", false, "\(e)")
                }
            } catch {
                check("blob-only post -> unsupportedMedia", false, "\(error)")
            }
        }

        do {
            var textPost = basePost()
            textPost["media_type"] = 19
            textPost["product_type"] = "text_post"
            textPost["video_versions"] = NSNull()
            textPost["text_post_app_info"] = ["is_post_like": false]
            do {
                _ = try ThreadsResolver.parseResolution(html: html(post: textPost), reference: reference())
                check("offline text post -> noVideo", false, "unexpected success")
            } catch let e as ThreadsError {
                check("offline text post -> noVideo", e == .noVideo, e.errorDescription ?? "")
            } catch {
                check("offline text post -> noVideo", false, "\(error)")
            }
        }

        do {
            do {
                _ = try ThreadsResolver.parseResolution(html: "<html><body><div id=\"login\"></div></body></html>", reference: reference())
                check("login shell without post JSON -> inaccessible", false, "unexpected success")
            } catch let e as ThreadsError {
                check("login shell without post JSON -> inaccessible", e == .inaccessible, e.errorDescription ?? "")
            } catch {
                check("login shell without post JSON -> inaccessible", false, "\(error)")
            }
        }

        do {
            let other = basePost(code: "OTHERCODE1", videoVersions: [["width": 720, "height": 1280, "url": "https://example.com/v.mp4"]])
            do {
                _ = try ThreadsResolver.parseResolution(html: html(post: other), reference: reference())
                check("different post code -> postNotFound", false, "unexpected success")
            } catch let e as ThreadsError {
                check("different post code -> postNotFound", e == .postNotFound, e.errorDescription ?? "")
            } catch {
                check("different post code -> postNotFound", false, "\(error)")
            }
        }

        do {
            var carousel = basePost()
            carousel["media_type"] = 8
            carousel["carousel_media"] = [
                ["media_type": 1, "image_versions2": ["candidates": [["url": "https://example.com/a.jpg"]]]],
                ["media_type": 2, "video_versions": [["width": 720, "height": 1280, "url": "https://example.com/carousel.mp4"]]]
            ]
            let res = try ThreadsResolver.parseResolution(html: html(post: carousel), reference: reference())
            check("carousel picks video item", res.mediaURL.absoluteString == "https://example.com/carousel.mp4", res.mediaURL.absoluteString)
        } catch {
            check("carousel picks video item", false, "\(error)")
        }

        // ---------- 3. Live public Threads video post ----------
        print("\n== Live: Threads public video post ==")
        var videoResolution: ThreadsResolution?
        do {
            let res = try await ThreadsResolver.resolve(url: "https://www.threads.com/@alvinfoo/post/DJULD4lpPsY")
            videoResolution = res
            print("  title=\(res.info.title ?? "nil") uploader=\(res.info.uploader ?? "nil") duration=\(res.info.durationString ?? "nil")")
            print("  media scheme=\(res.mediaURL.scheme ?? "nil") host=\(res.mediaURL.host ?? "nil") path=\(res.mediaURL.path.prefix(40))")
            check("resolve video post", !(res.info.title ?? "").isEmpty && res.info.uploader == "alvinfoo")
            check("media URL is direct https (not blob)", res.mediaURL.scheme == "https")
            check("duration parsed from DASH manifest", res.info.durationString != nil, res.info.durationString ?? "")
            check("thumbnail is https", (res.info.thumbnailURL?.scheme ?? "") == "https")
            check("webpage URL", (res.info.webpageUrl ?? "").contains("/post/DJULD4lpPsY"), res.info.webpageUrl ?? "")
        } catch {
            check("resolve video post", false, "\(error)")
        }

        if let res = videoResolution {
            var head = URLRequest(url: res.mediaURL)
            head.httpMethod = "HEAD"
            if let (_, resp) = try? await URLSession.shared.data(for: head), let http = resp as? HTTPURLResponse {
                check("media HEAD reachable", http.statusCode == 200, "HTTP \(http.statusCode) type=\(http.value(forHTTPHeaderField: "Content-Type") ?? "?")")
            } else {
                check("media HEAD reachable", false, "request failed")
            }
        }

        do {
            let res = try await ThreadsResolver.resolve(url: "https://www.threads.com/t/DJULD4lpPsY")
            check("resolve /t/ short link", res.info.id == "DJULD4lpPsY" && res.mediaURL.scheme == "https")
        } catch {
            check("resolve /t/ short link", false, "\(error.localizedDescription)")
        }

        do {
            let res = try await ThreadsResolver.resolve(url: "https://www.threads.com/@hal2400ai/post/DQdLh4JiHfK")
            print("  second post: title=\(res.info.title ?? "nil") uploader=\(res.info.uploader ?? "nil")")
            check("resolve second public video post (renamed handle)", res.mediaURL.scheme == "https" && res.info.uploader != nil, res.info.uploader ?? "")
        } catch {
            check("resolve second public video post (renamed handle)", false, "\(error.localizedDescription)")
        }

        // ---------- 4. Threads download pipeline ----------
        print("\n== Live: Threads download pipeline ==")
        let ytdlp = "/opt/homebrew/bin/yt-dlp"
        let ffmpeg = "/opt/homebrew/bin/ffmpeg"
        if let res = videoResolution {
            let postURL = "https://www.threads.com/@alvinfoo/post/DJULD4lpPsY"

            // video (mp4 passthrough)
            let outDir = workRoot.appendingPathComponent("video")
            try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
            var opts = DownloadOptions()
            opts.url = postURL
            opts.videoQuality = "1080"
            opts.videoFormat = "mp4"
            let task = DownloadTask(url: postURL, info: res.info)
            do {
                try await YTDLPService.startThreadsDownload(task: task, options: opts, destination: outDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg, info: res.info, mediaURL: res.mediaURL)
                let files = (try? fm.contentsOfDirectory(at: outDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
                let mp4 = files.first(where: { $0.pathExtension.lowercased() == "mp4" })
                let size = (try? mp4?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                print("  state=\(task.state.rawValue) files=\(files.map(\.lastPathComponent)) size=\(size) progress=\(task.progress)")
                check("Threads video download completed", task.state == .completed)
                check("Threads video saved with post title", mp4?.lastPathComponent.contains("Men vs women") == true && size > 100_000, "size=\(size)")
                check("Threads task log does not leak signed CDN URL", !task.log.contains("cdninstagram.com") && !task.log.contains("fbcdn.net") && !task.log.contains("blob:"))
                check("progress updated", task.progress >= 99.0, "\(task.progress)")
            } catch {
                check("Threads video download completed", false, "\(error)")
            }

            // video remuxed to mkv
            let mkvDir = workRoot.appendingPathComponent("mkv")
            try? fm.createDirectory(at: mkvDir, withIntermediateDirectories: true)
            var mkvOpts = opts
            mkvOpts.videoFormat = "mkv"
            let mkvTask = DownloadTask(url: postURL, info: res.info)
            do {
                try await YTDLPService.startThreadsDownload(task: mkvTask, options: mkvOpts, destination: mkvDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg, info: res.info, mediaURL: res.mediaURL)
                let files = (try? fm.contentsOfDirectory(at: mkvDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
                let mkv = files.first(where: { $0.pathExtension.lowercased() == "mkv" })
                let size = (try? mkv?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                print("  mkv state=\(mkvTask.state.rawValue) files=\(files.map(\.lastPathComponent)) size=\(size)")
                check("Threads video remux to MKV", mkvTask.state == .completed && mkv != nil && size > 100_000, "size=\(size)")
            } catch {
                check("Threads video remux to MKV", false, "\(error)")
            }

            // audio-only mp3
            let audioDir = workRoot.appendingPathComponent("audio")
            try? fm.createDirectory(at: audioDir, withIntermediateDirectories: true)
            var aopts = DownloadOptions()
            aopts.url = postURL
            aopts.isAudioOnly = true
            aopts.audioFormat = "mp3"
            aopts.audioQuality = "128K"
            let atask = DownloadTask(url: postURL, info: res.info)
            do {
                try await YTDLPService.startThreadsDownload(task: atask, options: aopts, destination: audioDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg, info: res.info, mediaURL: res.mediaURL)
                let files = (try? fm.contentsOfDirectory(at: audioDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
                let mp3 = files.first(where: { $0.pathExtension.lowercased() == "mp3" })
                let size = (try? mp3?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                print("  audio state=\(atask.state.rawValue) files=\(files.map(\.lastPathComponent)) size=\(size)")
                check("Threads audio-only download completed", atask.state == .completed && mp3 != nil && size > 50_000, "size=\(size)")
            } catch {
                check("Threads audio-only download completed", false, "\(error)")
            }

            // audio-only m4a (another format offered by the UI)
            let m4aDir = workRoot.appendingPathComponent("m4a")
            try? fm.createDirectory(at: m4aDir, withIntermediateDirectories: true)
            var m4aOpts = DownloadOptions()
            m4aOpts.url = postURL
            m4aOpts.isAudioOnly = true
            m4aOpts.audioFormat = "m4a"
            m4aOpts.audioQuality = "0"
            let m4aTask = DownloadTask(url: postURL, info: res.info)
            do {
                try await YTDLPService.startThreadsDownload(task: m4aTask, options: m4aOpts, destination: m4aDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg, info: res.info, mediaURL: res.mediaURL)
                let files = (try? fm.contentsOfDirectory(at: m4aDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
                let m4a = files.first(where: { $0.pathExtension.lowercased() == "m4a" })
                let size = (try? m4a?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                print("  m4a state=\(m4aTask.state.rawValue) files=\(files.map(\.lastPathComponent)) size=\(size)")
                check("Threads audio-only m4a completed", m4aTask.state == .completed && m4a != nil && size > 50_000, "size=\(size)")
            } catch {
                check("Threads audio-only m4a completed", false, "\(error)")
            }

            // audio-only flac (another format offered by the UI)
            let flacDir = workRoot.appendingPathComponent("flac")
            try? fm.createDirectory(at: flacDir, withIntermediateDirectories: true)
            var flacOpts = DownloadOptions()
            flacOpts.url = postURL
            flacOpts.isAudioOnly = true
            flacOpts.audioFormat = "flac"
            flacOpts.audioQuality = "0"
            let flacTask = DownloadTask(url: postURL, info: res.info)
            do {
                try await YTDLPService.startThreadsDownload(task: flacTask, options: flacOpts, destination: flacDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg, info: res.info, mediaURL: res.mediaURL)
                let files = (try? fm.contentsOfDirectory(at: flacDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
                let flac = files.first(where: { $0.pathExtension.lowercased() == "flac" })
                let size = (try? flac?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                print("  flac state=\(flacTask.state.rawValue) files=\(files.map(\.lastPathComponent)) size=\(size)")
                check("Threads audio-only flac completed", flacTask.state == .completed && flac != nil && size > 50_000, "size=\(size)")
            } catch {
                check("Threads audio-only flac completed", false, "\(error)")
            }
        }

        // ---------- 5. Failure handling and temp JSON cleanup ----------
        print("\n== Failure handling and temp JSON cleanup ==")
        if let res = videoResolution {
            let before = threadsTempInfoFiles()
            let badDir = workRoot.appendingPathComponent("bad")
            try? fm.createDirectory(at: badDir, withIntermediateDirectories: true)
            let fakeInfo = YTDLPVideoInfo(
                id: "FAILTEST",
                title: "fail test",
                uploader: "alvinfoo",
                channel: nil,
                channelId: nil,
                thumbnail: res.info.thumbnail,
                webpageUrl: res.info.webpageUrl,
                durationString: nil
            )
            let secretURL = URL(string: "https://scontent-tpe1-1.cdninstagram.com/o1/v/t16/f2/m69/SECRET_TOKEN_TEST.mp4?oh=TOPSECRET&oe=DEAD")!
            var failOpts = DownloadOptions()
            failOpts.url = res.postURL.absoluteString
            failOpts.videoFormat = "mp4"
            let failTask = DownloadTask(url: failOpts.url, info: fakeInfo)
            do {
                try await YTDLPService.startThreadsDownload(task: failTask, options: failOpts, destination: badDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg, info: fakeInfo, mediaURL: secretURL)
                print("  failure state=\(failTask.state.rawValue) log=\(failTask.log.suffix(140).replacingOccurrences(of: "\n", with: " | "))")
                check("failed download marked failed", failTask.state == .failed)
                check("failure log mentions failure", failTask.log.contains("下載失敗"))
                check("failure log hides signed CDN URL/token", !failTask.log.contains("SECRET_TOKEN_TEST") && !failTask.log.contains("TOPSECRET") && !failTask.log.contains("cdninstagram.com") && !failTask.log.contains("fbcdn.net"))
                check("failure log hides temp info JSON path", failTask.log.contains("<threads-info-json>") && !failTask.log.contains("mediafetch-threads-"))
                let leftovers = (try? fm.contentsOfDirectory(atPath: badDir.path)) ?? []
                check("no partial output left after 403 failure", leftovers.isEmpty, "leftovers=\(leftovers)")
                check("temp info JSON removed after failed download", threadsTempInfoFiles() == before, "before=\(before.count) after=\(threadsTempInfoFiles().count)")
            } catch {
                check("failed download handled without throwing", false, "\(error)")
            }

            let beforeWebm = threadsTempInfoFiles()
            let webmDir = workRoot.appendingPathComponent("webm")
            try? fm.createDirectory(at: webmDir, withIntermediateDirectories: true)
            var webmOpts = DownloadOptions()
            webmOpts.url = res.postURL.absoluteString
            webmOpts.videoFormat = "webm"
            let webmTask = DownloadTask(url: webmOpts.url, info: res.info)
            do {
                try await YTDLPService.startThreadsDownload(task: webmTask, options: webmOpts, destination: webmDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg, info: res.info, mediaURL: res.mediaURL)
                check("WebM request rejected with clear error", false, "unexpected success")
            } catch let e as ThreadsError {
                check("WebM request rejected with clear error", e.errorDescription?.contains("僅支援 MP4 或 MKV") == true, e.errorDescription ?? "")
                check("unsupported format creates no temp info JSON", threadsTempInfoFiles() == beforeWebm)
                let leftovers = (try? fm.contentsOfDirectory(atPath: webmDir.path)) ?? []
                check("unsupported format creates no output file", leftovers.isEmpty, "leftovers=\(leftovers)")
            } catch {
                check("WebM request rejected with clear error", false, "\(error)")
            }
        }

        let rawLog = "ERROR: https://scontent-tpe1-1.cdninstagram.com/o1/v/abc.mp4?oh=TOKEN and https://scontent.xx.fbcdn.net/v/thumb.jpg?x=1 and https://www.threads.com/@alvinfoo/post/DJULD4lpPsY"
        let scrubbed = YTDLPService.redactSignedURLs(in: rawLog, secret: "https://scontent-tpe1-1.cdninstagram.com/o1/v/abc.mp4?oh=TOKEN")
        check("log redaction strips CDN URLs but keeps post URL", !scrubbed.contains("cdninstagram.com") && !scrubbed.contains("fbcdn.net") && scrubbed.contains("https://www.threads.com/@alvinfoo/post/DJULD4lpPsY"), scrubbed)
        let exactSecret = "https://media.example.test/video.mp4?token=SECRET123"
        let scrubbedExact = YTDLPService.redactSignedURLs(in: "before \(exactSecret) after", secret: exactSecret)
        check("log redaction strips exact signed media URL on any host", scrubbedExact == "before [已隱藏簽章媒體網址] after", scrubbedExact)

        let beforeParse = threadsTempInfoFiles()
        do {
            _ = try await ThreadsResolver.resolve(url: "https://www.threads.com/@alvinfoo/post/AAAAAAAAAAA")
            check("parse failure surfaces error", false, "unexpected success")
        } catch {
            let message = error.localizedDescription
            check("parse failure message hides CDN URLs", !message.contains("cdninstagram.com") && !message.contains("fbcdn.net") && !message.contains("blob:"), message)
            check("parse failure leaves no temp info JSON", threadsTempInfoFiles() == beforeParse)
        }

        // ---------- 6. Live non-video / invalid / inaccessible ----------
        print("\n== Live: non-video, invalid and unavailable posts ==")
        do {
            _ = try await ThreadsResolver.resolve(url: "https://www.threads.com/@honeejac77/post/DJUpj67Ru5f")
            check("text-only post -> noVideo", false, "unexpected success")
        } catch let e as ThreadsError {
            check("text-only post -> noVideo", e == .noVideo, e.errorDescription ?? "")
        } catch {
            check("text-only post -> noVideo", false, "\(error)")
        }
        do {
            _ = try await ThreadsResolver.resolve(url: "https://www.threads.net/@jeremymonteiro/post/C75oCRpSTq4")
            check("image-only post -> noVideo", false, "unexpected success")
        } catch let e as ThreadsError {
            check("image-only post -> noVideo", e == .noVideo, e.errorDescription ?? "")
        } catch {
            check("image-only post -> noVideo", false, "\(error)")
        }

        for raw in ["not a url", "https://www.youtube.com/watch?v=jNQXAC9IVRw", "https://www.threads.com/@alvinfoo"] {
            do {
                _ = try await ThreadsResolver.resolve(url: raw)
                check("invalid URL -> invalidURL: \(raw.prefix(36))", false, "unexpected success")
            } catch let e as ThreadsError {
                check("invalid URL -> invalidURL: \(raw.prefix(36))", e == .invalidURL, e.errorDescription ?? "")
            } catch {
                check("invalid URL -> invalidURL: \(raw.prefix(36))", false, "\(error)")
            }
        }

        for raw in ["https://www.threads.net/@millylin0117/post/C76iXhMSe0R", "https://www.threads.com/@alvinfoo/post/AAAAAAAAAAA"] {
            do {
                _ = try await ThreadsResolver.resolve(url: raw)
                check("unavailable post: \(raw.suffix(20))", false, "unexpected success")
            } catch let e as ThreadsError {
                check("unavailable post: \(raw.suffix(20))", e == .postNotFound || e == .inaccessible, e.errorDescription ?? "")
            } catch {
                check("unavailable post: \(raw.suffix(20))", false, "\(error)")
            }
        }

        // ---------- 7. YouTube regression ----------
        print("\n== Live: YouTube regression ==")
        do {
            var opts = DownloadOptions()
            opts.url = "https://www.youtube.com/watch?v=jNQXAC9IVRw"
            let info = try await YTDLPService.fetchInfo(url: opts.url, ytdlpPath: ytdlp, options: opts)
            check("YouTube fetchInfo", info.title == "Me at the zoo" && info.uploader != nil, "\(info.title ?? "nil") / \(info.uploader ?? "nil")")

            let outDir = workRoot.appendingPathComponent("yt")
            try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
            opts.videoQuality = "480"
            opts.videoFormat = "mp4"
            let task = DownloadTask(url: opts.url, info: info)
            try await YTDLPService.startDownload(task: task, options: opts, destination: outDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg)
            let files = (try? fm.contentsOfDirectory(at: outDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            let mp4 = files.first(where: { $0.pathExtension.lowercased() == "mp4" })
            let size = (try? mp4?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            print("  YouTube state=\(task.state.rawValue) files=\(files.map(\.lastPathComponent)) size=\(size)")
            check("YouTube download completed (original flow)", task.state == .completed && mp4 != nil && size > 50_000, "size=\(size)")
        } catch {
            check("YouTube regression", false, "\(error.localizedDescription)")
        }
    }
}
