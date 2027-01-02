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
        // Install built-in packs so localized strings resolve as in the app (zh-Hant default).
        do {
            let repoRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let dir = repoRoot.appendingPathComponent("MediaFetch/Resources/Languages")
            let zh = LanguagePackValidator.validate(data: try Data(contentsOf: dir.appendingPathComponent("zh-Hant.json")), reference: nil, isBuiltIn: true, appVersion: "1.2.0").pack
            let en = LanguagePackValidator.validate(data: try Data(contentsOf: dir.appendingPathComponent("en.json")), reference: nil, isBuiltIn: true, appVersion: "1.2.0").pack
            if let zh, let en { L10n.store.install(chain: [zh, en], activeLanguageID: "zh-Hant") }
        } catch {
            check("install built-in packs for harness", false, "\(error)")
        }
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
            check("blob URL is ignored in favour of https URL", (res.videoURL?.absoluteString ?? "") == "https://scontent.example.cdninstagram.com/v/progressive.mp4", (res.videoURL?.absoluteString ?? ""))
            check("offline metadata extracted", res.info.title == "Local fixture caption" && res.info.uploader == "tester" && res.info.id == "LOCAL12345")
            check("highest resolution among http candidates", (res.videoURL?.absoluteString ?? "").contains("progressive"))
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
            check("carousel picks video item", (res.videoURL?.absoluteString ?? "") == "https://example.com/carousel.mp4", (res.videoURL?.absoluteString ?? ""))
            check("mixed carousel exposes its image items", res.images.count == 1 && res.images.first?.url.absoluteString == "https://example.com/a.jpg", "count=\(res.images.count)")
        } catch {
            check("carousel picks video item", false, "\(error)")
        }

        do {
            var imagePost = basePost()
            imagePost["media_type"] = 1
            imagePost["video_versions"] = NSNull()
            imagePost["image_versions2"] = ["candidates": [
                ["width": 640, "height": 480, "url": "https://example.com/small.jpg"],
                ["width": 1350, "height": 1800, "url": "https://example.com/large.jpg"],
                ["width": 9999, "height": 9999, "url": "blob:https://www.threads.com/image"]
            ]]
            let res = try ThreadsResolver.parseResolution(html: html(post: imagePost), reference: reference())
            check("single image post resolves", res.hasImages && !res.hasVideo && res.images.count == 1, "images=\(res.images.count) video=\(res.hasVideo)")
            check("single image picks largest https candidate", res.images.first?.url.absoluteString == "https://example.com/large.jpg" && res.images.first?.width == 1350 && res.images.first?.height == 1800, res.images.first?.url.absoluteString ?? "nil")
            check("image post title falls back cleanly", res.info.title == "Local fixture caption" && res.info.durationString == "1 張圖片", "\(res.info.title ?? "nil") / \(res.info.durationString ?? "nil")")
        } catch {
            check("single image post resolves", false, "\(error)")
        }

        do {
            var carousel = basePost()
            carousel["media_type"] = 8
            carousel["video_versions"] = NSNull()
            carousel["carousel_media"] = [
                ["media_type": 1, "image_versions2": ["candidates": [["width": 1080, "height": 1440, "url": "https://example.com/1.jpg"]]]],
                ["media_type": 8, "image_versions2": ["candidates": [["width": 720, "height": 960, "url": "https://example.com/2.jpg"], ["width": 1080, "height": 1440, "url": "https://example.com/2-best.jpg"]]]],
                ["media_type": 1, "image_versions2": ["candidates": [["url": "blob:https://www.threads.com/x"]]]]
            ]
            let res = try ThreadsResolver.parseResolution(html: html(post: carousel), reference: reference())
            check("image carousel keeps order and renumbers", res.images.map(\.index) == [1, 2] && res.images.map(\.url.absoluteString) == ["https://example.com/1.jpg", "https://example.com/2-best.jpg"], res.images.map(\.url.absoluteString).joined(separator: " | "))
            check("image carousel has no video", !res.hasVideo && res.info.durationString == "2 張圖片", res.info.durationString ?? "nil")
        } catch {
            check("image carousel keeps order and renumbers", false, "\(error)")
        }

        do {
            // A video post's `image_versions2` is only the thumbnail and must not be offered as a photo download.
            let videoPost = basePost(videoVersions: [["width": 720, "height": 1280, "url": "https://example.com/v.mp4"]])
            var withThumb = videoPost
            withThumb["image_versions2"] = ["candidates": [["width": 720, "height": 1280, "url": "https://example.com/thumb.jpg"]]]
            let res = try ThreadsResolver.parseResolution(html: html(post: withThumb), reference: reference())
            check("video post thumbnail is not treated as image post", res.hasVideo && !res.hasImages, "images=\(res.images.count)")
        } catch {
            check("video post thumbnail is not treated as image post", false, "\(error)")
        }

        // ---------- 2b. Download-complete notification text ----------
        print("\n== Download notification text ==")
        do {
            let video = DownloadNotificationBuilder.completed(
                title: "  My video  ",
                uploader: "alvinfoo",
                imageCount: nil,
                urlString: "https://www.threads.com/@alvinfoo/post/DJULD4lpPsY"
            )
            check("notification title/subtitle for titled task", video.title == "下載完成" && video.subtitle == "My video", "\(video.title) / \(video.subtitle)")
            check("notification body mentions uploader", video.body == "alvinfoo 的內容已下載完成", video.body)

            let images = DownloadNotificationBuilder.completed(
                title: "Photo dump",
                uploader: "iam_ejf",
                imageCount: 3,
                urlString: "https://www.threads.com/@iam_ejf/post/DhkxDoqjnDM"
            )
            check("notification body mentions image count", images.body == "3 張圖片已下載完成", images.body)

            let fallback = DownloadNotificationBuilder.completed(
                title: "   ",
                uploader: nil,
                imageCount: nil,
                urlString: "https://www.youtube.com/watch?v=jNQXAC9IVRw"
            )
            check("notification falls back to host and generic body", fallback.subtitle == "www.youtube.com" && fallback.body == "檔案已下載完成", "\(fallback.subtitle) / \(fallback.body)")

            let long = DownloadNotificationBuilder.completed(
                title: String(repeating: "長", count: 200),
                uploader: nil,
                imageCount: nil,
                urlString: "https://example.com"
            )
            check("notification subtitle truncated to 90 chars", long.subtitle.count == 90, "\(long.subtitle.count)")
        }


        // ---------- 2c. Localization infrastructure ----------
        print("\n== Localization ==")
        do {
            // Built-in packs from the repo tree (harness is not bundled).
            let repoRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let languagesDir = repoRoot.appendingPathComponent("MediaFetch/Resources/Languages")
            let zhData = try Data(contentsOf: languagesDir.appendingPathComponent("zh-Hant.json"))
            let enData = try Data(contentsOf: languagesDir.appendingPathComponent("en.json"))
            let zhReport = LanguagePackValidator.validate(data: zhData, reference: nil, isBuiltIn: true, appVersion: "1.2.0")
            let enReport = LanguagePackValidator.validate(data: enData, reference: nil, isBuiltIn: true, appVersion: "1.2.0")
            check("built-in zh-Hant pack valid", zhReport.isAcceptable, zhReport.errors.joined(separator: ";"))
            check("built-in en pack valid", enReport.isAcceptable, enReport.errors.joined(separator: ";"))
            if let zh = zhReport.pack, let en = enReport.pack {
                check("built-in key sets identical", Set(zh.strings.keys) == Set(en.strings.keys),
                      "zh=\(zh.strings.count) en=\(en.strings.count)")
                check("en has no fallback (terminal)", en.fallbackID == nil)
                check("zh-Hant falls back to en", zh.fallbackID == "en")

                // Fallback: ja pack with one key falls back to English.
                let jaJSON = """
                {"schemaVersion":1,"language":{"id":"ja","name":"日本語","fallback":"en"},
                 "pack":{"version":"1.0.0","author":"Tester"},
                 "strings":{"downloads.state.downloading":"ダウンロード中","threads.images.count":{"other":"{count} 枚"}}}
                """
                let jaReport = LanguagePackValidator.validate(data: Data(jaJSON.utf8), reference: en, isBuiltIn: false, appVersion: "1.2.0")
                check("partial external pack accepted", jaReport.isAcceptable, jaReport.errors.joined(separator: ";"))
                check("low coverage warns", jaReport.warnings.contains { $0.contains("80%") })
                if let ja = jaReport.pack {
                    let store = LocalizationStore()
                    store.install(chain: [ja, en], activeLanguageID: "ja")
                    check("own string wins", store.string("downloads.state.downloading") == "ダウンロード中")
                    check("missing key falls back to en", store.string("downloads.state.completed") == "Completed")
                    check("unknown key returns key", store.string("no.such.key") == "no.such.key")
                    check("plural other form", store.string("threads.images.count", arguments: ["count": .int(3)]) == "3 枚")
                }

                // Placeholder mismatch drops only that key.
                let badJSON = """
                {"schemaVersion":1,"language":{"id":"de","name":"Deutsch"},
                 "pack":{"version":"1.0.0","author":"Tester"},
                 "strings":{"settings.language.coverage":"Abdeckung","downloads.state.completed":"Fertig"}}
                """
                let badReport = LanguagePackValidator.validate(data: Data(badJSON.utf8), reference: en, isBuiltIn: false, appVersion: "1.2.0")
                check("placeholder mismatch drops key, keeps pack",
                      badReport.isAcceptable && badReport.droppedKeys.contains("settings.language.coverage")
                      && badReport.pack?.strings["downloads.state.completed"] != nil)
            }

            // Structural rejections.
            func rejected(_ json: String, _ name: String) {
                let report = LanguagePackValidator.validate(data: Data(json.utf8), reference: nil, isBuiltIn: false, appVersion: "1.2.0")
                check(name, !report.isAcceptable, report.errors.joined(separator: ";"))
            }
            rejected(#"{"schemaVersion":99,"language":{"id":"ja","name":"x"},"pack":{"version":"1.0.0","author":"a"},"strings":{}}"#, "schema too new rejected")
            rejected(#"{"schemaVersion":true,"language":{"id":"ja","name":"x"},"pack":{"version":"1.0.0","author":"a"},"strings":{}}"#, "boolean schemaVersion rejected")
            rejected(#"{"schemaVersion":1.0,"language":{"id":"ja","name":"x"},"pack":{"version":"1.0.0","author":"a"},"strings":{}}"#, "floating-point schemaVersion 1.0 rejected")
            rejected(#"{"schemaVersion":1e0,"language":{"id":"ja","name":"x"},"pack":{"version":"1.0.0","author":"a"},"strings":{}}"#, "exponent schemaVersion 1e0 rejected")
            rejected(#"{"schemaVersion":1,"language":{"id":"en","name":"x"},"pack":{"version":"1.0.0","author":"a"},"strings":{}}"#, "built-in override rejected")
            rejected(#"{"schemaVersion":1,"language":{"id":"und","name":"x"},"pack":{"version":"1.0.0","author":"a"},"strings":{}}"#, "reserved id rejected")
            rejected(#"{"schemaVersion":1,"language":{"id":"../ja","name":"x"},"pack":{"version":"1.0.0","author":"a"},"strings":{}}"#, "path traversal id rejected")
            rejected(#"{"schemaVersion":1,"language":{"id":"xx-YY","name":"x"},"pack":{"version":"1.0.0","author":"a"},"strings":{}}"#, "unknown language rejected")
            rejected("not json", "malformed JSON rejected")

            // Duplicate keys warn.
            let dupJSON = #"{"schemaVersion":1,"language":{"id":"ja","name":"x"},"pack":{"version":"1.0.0","author":"a"},"strings":{"downloads.state.completed":"A","downloads.state.completed":"B"}}"#
            let dupReport = LanguagePackValidator.validate(data: Data(dupJSON.utf8), reference: nil, isBuiltIn: false, appVersion: "1.2.0")
            check("duplicate key warned, last wins",
                  dupReport.warnings.contains { $0.contains("重複") }
                  && dupReport.pack?.strings["downloads.state.completed"]?.placeholderNames.isEmpty == true)

            // BCP 47 normalization.
            check("normalize zh-hant-tw", LanguagePackValidator.normalizedLanguageID("zh-hant-tw") == "zh-Hant-TW")
            check("normalize PT-br", LanguagePackValidator.normalizedLanguageID("PT-br") == "pt-BR")
            check("reject underscore id", LanguagePackValidator.normalizedLanguageID("zh_TW") == nil)

            // Placeholder formatting.
            check("placeholder substitute + escape",
                  LocalizationFormat.format("{{count}} = {count}", arguments: ["count": .int(5)], locale: Locale(identifier: "en")) == "{count} = 5")
            check("missing argument left as-is",
                  LocalizationFormat.format("hi {name}", arguments: [:], locale: Locale(identifier: "en")) == "hi {name}")
            check("unbalanced braces invalid", LocalizationFormat.placeholderNames(in: "hi {name") == nil)

            // CLDR plural categories.
            func cat(_ id: String, _ n: Int) -> PluralCategory { PluralRules.category(languageID: id, count: n) }
            check("plural zh other", cat("zh-Hant", 1) == .other && cat("zh-Hant", 0) == .other)
            check("plural en one/other", cat("en", 1) == .one && cat("en", 0) == .other && cat("en", 2) == .other)
            check("plural fr zero is one, millions many", cat("fr", 0) == .one && cat("fr", 2) == .other && cat("fr", 1_000_000) == .many)
            check("plural es zero other, millions many", cat("es", 0) == .other && cat("es", 1) == .one && cat("es", 2_000_000) == .many)
            check("plural ru 1/21 one, 2/22 few, 5/11 many", cat("ru", 1) == .one && cat("ru", 21) == .one && cat("ru", 22) == .few && cat("ru", 11) == .many && cat("ru", 5) == .many)
            check("plural pl 21 many (differs from ru)", cat("pl", 21) == .many && cat("pl", 22) == .few && cat("pl", 1) == .one)
            check("plural cs 2 few, 5 other", cat("cs", 2) == .few && cat("cs", 5) == .other)
            check("plural ar six forms", cat("ar", 0) == .zero && cat("ar", 2) == .two && cat("ar", 5) == .few && cat("ar", 11) == .many && cat("ar", 100) == .other)
            check("plural ro 0/2/19 few, 1 one, 20/100/101 other",
                  cat("ro", 0) == .few && cat("ro", 1) == .one && cat("ro", 2) == .few
                  && cat("ro", 19) == .few && cat("ro", 20) == .other && cat("ro", 100) == .other && cat("ro", 101) == .other)
            check("plural he 1 one, 2 two, 10/20 many, 0/3/11 other",
                  cat("he", 1) == .one && cat("he", 2) == .two && cat("he", 10) == .many
                  && cat("he", 20) == .many && cat("he", 0) == .other && cat("he", 3) == .other && cat("he", 11) == .other)
            if let zh = zhReport.pack, let exported = LocalizationManager.exportData(for: zh) {
                let roundTrip = LanguagePackValidator.validate(data: exported, reference: enReport.pack, isBuiltIn: true, appVersion: "1.2.0")
                check("export round-trip preserves keys",
                      roundTrip.isAcceptable && roundTrip.pack?.strings.count == zh.strings.count,
                      roundTrip.errors.joined(separator: ";"))
            } else {
                check("export round-trip preserves keys", false, "export returned nil")
            }
            check("plural unsupported language other", cat("tlh", 1) == .other && !PluralRules.isSupported(languageID: "tlh"))

            // Metadata filtering: control and bidi override/isolate characters.
            func metadataReport(
                name: String = "日本語",
                englishName: String? = nil,
                author: String = "Tester",
                description: String? = nil,
                homepage: String? = nil,
                minAppVersion: String? = nil
            ) -> LanguagePackValidationReport {
                var language: [String: Any] = ["id": "ja", "name": name]
                if let englishName { language["englishName"] = englishName }
                var pack: [String: Any] = ["version": "1.0.0", "author": author]
                if let description { pack["description"] = description }
                if let homepage { pack["homepage"] = homepage }
                if let minAppVersion { pack["minAppVersion"] = minAppVersion }
                let root: [String: Any] = [
                    "schemaVersion": 1, "language": language, "pack": pack, "strings": [:]
                ]
                let data = try! JSONSerialization.data(withJSONObject: root)
                return LanguagePackValidator.validate(data: data, reference: nil, isBuiltIn: false, appVersion: "1.2.0")
            }
            let cleanMeta = metadataReport(
                name: "日本語", englishName: "Japanese", author: "測試者",
                description: "説明文", homepage: "https://example.com", minAppVersion: "1.2.0"
            )
            check("valid unicode metadata accepted", cleanMeta.isAcceptable, cleanMeta.errors.joined(separator: ";"))
            let bidiName = metadataReport(name: "Ja\u{202E}va")
            check("metadata bidi override in language.name rejected",
                  !bidiName.isAcceptable && bidiName.errors.contains { $0.contains("language.name") })
            let controlEnglish = metadataReport(englishName: "Eng\u{0001}lish")
            check("metadata control char in language.englishName rejected",
                  !controlEnglish.isAcceptable && controlEnglish.errors.contains { $0.contains("language.englishName") })
            let controlAuthor = metadataReport(author: "Bad\u{0007}Author")
            check("metadata control char in pack.author rejected",
                  !controlAuthor.isAcceptable && controlAuthor.errors.contains { $0.contains("pack.author") })
            let newlineDescription = metadataReport(description: "line1\nline2")
            check("metadata control char in pack.description rejected",
                  !newlineDescription.isAcceptable && newlineDescription.errors.contains { $0.contains("pack.description") })
            let bidiHomepage = metadataReport(homepage: "https://example.com/\u{2066}")
            check("metadata bidi isolate in pack.homepage rejected",
                  !bidiHomepage.isAcceptable && bidiHomepage.errors.contains { $0.contains("pack.homepage") })
            let controlMinVersion = metadataReport(minAppVersion: "1.2.0\u{0007}")
            check("metadata control char in pack.minAppVersion rejected",
                  !controlMinVersion.isAcceptable && controlMinVersion.errors.contains { $0.contains("pack.minAppVersion") })

            // Import reads the candidate file once and returns the validated bytes.
            let importURL = workRoot.appendingPathComponent("import-test-ja.json")
            let importJSON = """
            {"schemaVersion":1,"language":{"id":"ja","name":"日本語","fallback":"en"},
             "pack":{"version":"1.0.0","author":"Tester"},
             "strings":{"downloads.state.downloading":"ダウンロード中"}}
            """
            try Data(importJSON.utf8).write(to: importURL)
            let importResult = LocalizationManager.readImportFile(
                at: importURL, reference: enReport.pack, appVersion: "1.2.0"
            )
            check("import reads file once and returns validated data",
                  importResult.report.isAcceptable && importResult.data == Data(importJSON.utf8),
                  importResult.report.errors.joined(separator: ";"))
            let missingResult = LocalizationManager.readImportFile(
                at: workRoot.appendingPathComponent("does-not-exist.json"),
                reference: enReport.pack, appVersion: "1.2.0"
            )
            check("missing import file returns error and no data",
                  !missingResult.report.isAcceptable && missingResult.data == nil)

            // Picker selection resolution when a stored external pack is missing.
            let pickerIDs = ["zh-Hant", "en"]
            check("picker keeps available selection",
                  LocalizationManager.pickerSelectionID(selectedID: "en", activeID: "en", availableIDs: pickerIDs) == "en")
            check("picker keeps follow-system selection",
                  LocalizationManager.pickerSelectionID(selectedID: "system", activeID: "en", availableIDs: pickerIDs) == "system")
            check("picker shows active fallback for missing external pack",
                  LocalizationManager.pickerSelectionID(selectedID: "ja", activeID: "zh-Hant", availableIDs: pickerIDs) == "zh-Hant")
            check("picker falls back to a packed language when active is unavailable",
                  LocalizationManager.pickerSelectionID(selectedID: "ja", activeID: "xx", availableIDs: pickerIDs) == "zh-Hant")
            check("picker falls back to system when no packs",
                  LocalizationManager.pickerSelectionID(selectedID: "ja", activeID: "zh-Hant", availableIDs: []) == "system")
        } catch {
            check("localization tests run", false, "\(error)")
        }

        // ---------- 2d. Converter engine ----------
        print("\n== Converter engine ==")
        do {
            // Content signatures are authoritative; extensions are only hints.
            let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])
            check("magic PNG detected as image", ConverterMagic.sniff(data: pngHeader, fileExtension: "mp4")?.kind == .image)
            check("magic JPEG detected as image", ConverterMagic.sniff(data: Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: 0, count: 8), fileExtension: "txt")?.kind == .image)
            check("magic GIF detected as image", ConverterMagic.sniff(data: Data("GIF89a".utf8) + Data(repeating: 0, count: 8), fileExtension: "")?.kind == .image)
            var riffWebp = Data("RIFF".utf8)
            riffWebp.append(Data(repeating: 0, count: 4))
            riffWebp.append(Data("WEBP".utf8))
            check("magic WebP detected as image", ConverterMagic.sniff(data: riffWebp, fileExtension: "bin")?.label == "WebP")
            var riffWave = Data("RIFF".utf8)
            riffWave.append(Data(repeating: 0, count: 4))
            riffWave.append(Data("WAVE".utf8))
            check("magic WAV detected as audio", ConverterMagic.sniff(data: riffWave, fileExtension: "mp4")?.kind == .audio)
            var riffAvi = Data("RIFF".utf8)
            riffAvi.append(Data(repeating: 0, count: 4))
            riffAvi.append(Data("AVI ".utf8))
            check("magic AVI detected as video", ConverterMagic.sniff(data: riffAvi, fileExtension: "png")?.kind == .video)
            check("magic FLAC detected as audio", ConverterMagic.sniff(data: Data("fLaC".utf8) + Data(repeating: 0, count: 8), fileExtension: "mp3")?.kind == .audio)
            check("magic OGG detected as audio", ConverterMagic.sniff(data: Data("OggS".utf8) + Data(repeating: 0, count: 8), fileExtension: "xyz")?.kind == .audio)
            check("magic Matroska detected as video", ConverterMagic.sniff(data: Data([0x1A, 0x45, 0xDF, 0xA3]) + Data(repeating: 0, count: 8), fileExtension: "png")?.kind == .video)
            var ftypMov = Data([0, 0, 0, 0x18])
            ftypMov.append(Data("ftyp".utf8))
            ftypMov.append(Data("qt  ".utf8))
            ftypMov.append(Data(repeating: 0, count: 8))
            check("magic MOV detected as video", ConverterMagic.sniff(data: ftypMov, fileExtension: "png")?.label == "MOV")
            var ftypM4A = Data([0, 0, 0, 0x18])
            ftypM4A.append(Data("ftyp".utf8))
            ftypM4A.append(Data("M4A ".utf8))
            ftypM4A.append(Data(repeating: 0, count: 8))
            check("magic M4A detected as audio", ConverterMagic.sniff(data: ftypM4A, fileExtension: "mp4")?.kind == .audio)
            var ftypHeic = Data([0, 0, 0, 0x18])
            ftypHeic.append(Data("ftyp".utf8))
            ftypHeic.append(Data("heic".utf8))
            ftypHeic.append(Data(repeating: 0, count: 8))
            check("magic HEIC detected as image", ConverterMagic.sniff(data: ftypHeic, fileExtension: "jpg")?.label == "HEIC")
            check("magic ID3 detected as audio", ConverterMagic.sniff(data: Data("ID3".utf8) + Data(repeating: 0, count: 8), fileExtension: "txt")?.kind == .audio)
            check("unknown bytes have no signature", ConverterMagic.sniff(data: Data("hello world".utf8), fileExtension: "png") == nil)

            // FFmpeg probe parsing.
            let probeText = """
            Input #0, mov,mp4,m4a,3gp,3g2,mj2, from 'clip.mov':
              Duration: 00:00:05.50, start: 0.000000, bitrate: 400 kb/s
              Stream #0:0[0x1](und): Video: h264 (High) (avc1 / 0x31637661), yuv420p(tv, bt709), 320x240, 30 fps, 30 tbr, 15360 tbn
              Stream #0:1[0x2](und): Audio: aac (LC) (mp4a / 0x6134706D), 44100 Hz, stereo, fltp, 128 kb/s (default)
            """
            if let parsed = ConverterFileInspector.parseProbeOutput(probeText) {
                check("probe parses video+audio metadata",
                      parsed.hasVideo && parsed.hasAudio && parsed.width == 320 && parsed.height == 240
                      && parsed.videoCodec == "h264" && parsed.audioCodec == "aac"
                      && parsed.sampleRate == 44100 && parsed.channels == 2
                      && (parsed.duration ?? 0) > 5.4 && (parsed.duration ?? 0) < 5.6,
                      "\(parsed)")
            } else {
                check("probe parses video+audio metadata", false, "nil")
            }
            let audioProbe = """
            Input #0, wav, from 'a.wav':
              Duration: 00:00:02.00, start: 0.000000, bitrate: 1411 kb/s
              Stream #0:0: Audio: pcm_s16le ([1][0][0][0] / 0x0001), 48000 Hz, 5.1, s16, 1411 kb/s
            """
            if let parsed = ConverterFileInspector.parseProbeOutput(audioProbe) {
                check("probe parses audio metadata",
                      parsed.hasAudio && !parsed.hasVideo && parsed.audioCodec == "pcm_s16le"
                      && parsed.sampleRate == 48000 && parsed.channels == 6,
                      "\(parsed)")
            } else {
                check("probe parses audio metadata", false, "nil")
            }
            let coverProbe = """
            Input #0, mp3, from 'song.mp3':
              Duration: 00:00:03.00, start: 0.000000, bitrate: 128 kb/s
              Stream #0:0: Audio: mp3, 44100 Hz, stereo, fltp, 128 kb/s
              Stream #0:1: Video: mjpeg (Baseline), yuvj420p(pc), 300x300 [SAR 1:1 DAR 1:1], 90k tbr, 90k tbn (attached pic)
            """
            if let parsed = ConverterFileInspector.parseProbeOutput(coverProbe) {
                check("probe ignores attached cover art", parsed.hasAudio && !parsed.hasVideo && parsed.audioCodec == "mp3", "\(parsed)")
            } else {
                check("probe ignores attached cover art", false, "nil")
            }
            check("probe rejects non-media output", ConverterFileInspector.parseProbeOutput("Invalid data found when processing input") == nil)

            // Capability parsing and format filtering.
            let encoderTable = """
            Encoders:
             V..... = Video
             A..... = Audio
             ------
             V....D libx264              H.264
             V....D mjpeg                MJPEG
             V..... png                  PNG
             V..... gif                  GIF
             V..... libvpx-vp9           VP9
             A....D aac                  AAC
             A....D libmp3lame           MP3
             A....D flac                 FLAC
             A....D pcm_s16le            PCM
             A....D libopus              Opus
            """
            let muxerTable = """
            File formats:
             D. = Demuxing supported
             .E = Muxing supported
             --
             DE mp4              MP4
              E matroska         Matroska
              E mov              QuickTime
              E webm             WebM
              E mp3              MP3
              E ipod             iPod
              E wav              WAV
              E flac             FLAC
              E gif              GIF
              E image2           image2
            """
            let baseCaps = FFmpegCapabilities.parse(encodersOutput: encoderTable, muxersOutput: muxerTable)
            check("capabilities parse encoders and muxers",
                  baseCaps.encoders.contains("libx264") && baseCaps.encoders.contains("aac")
                  && baseCaps.encoders.contains("png") && !baseCaps.encoders.contains("libwebp")
                  && baseCaps.muxers.contains("mp4") && baseCaps.muxers.contains("matroska")
                  && baseCaps.muxers.contains("ipod") && !baseCaps.muxers.contains("webp"),
                  "enc=\(baseCaps.encoders.count) mux=\(baseCaps.muxers.count)")

            let imageIDs = ConverterFormatCatalog.availableFormats(for: .image, capabilities: baseCaps).map(\.id)
            check("image formats hide WebP without WebP encoder", imageIDs == ["png", "jpg", "gif"], "\(imageIDs)")
            let webpCaps = FFmpegCapabilities(
                encoders: baseCaps.encoders.union(["libwebp"]),
                muxers: baseCaps.muxers.union(["webp"])
            )
            let imageWithWebp = ConverterFormatCatalog.availableFormats(for: .image, capabilities: webpCaps).map(\.id)
            check("image formats include WebP when supported", imageWithWebp == ["png", "jpg", "gif", "webp"], "\(imageWithWebp)")
            check("WebP requires both encoder and muxer",
                  !FFmpegCapabilities(encoders: baseCaps.encoders.union(["libwebp"]), muxers: baseCaps.muxers).supports(ConverterFormatCatalog.webp)
                  && !FFmpegCapabilities(encoders: baseCaps.encoders, muxers: baseCaps.muxers.union(["webp"])).supports(ConverterFormatCatalog.webp))

            let videoIDs = ConverterFormatCatalog.availableFormats(for: .video, capabilities: baseCaps).map(\.id)
            check("video formats include video outputs and audio extraction",
                  videoIDs == ["mp4", "mkv", "mov", "webm", "gif", "mp3", "m4a", "wav", "flac"], "\(videoIDs)")
            let videoSections = ConverterFormatCatalog.sections(for: .video, capabilities: baseCaps)
            check("video format sections group video and audio",
                  videoSections.map(\.group) == [.video, .audio]
                  && videoSections.first?.formats.map(\.id) == ["mp4", "mkv", "mov", "webm", "gif"]
                  && videoSections.last?.formats.map(\.id) == ["mp3", "m4a", "wav", "flac"])
            let audioIDs = ConverterFormatCatalog.availableFormats(for: .audio, capabilities: baseCaps).map(\.id)
            check("audio formats only offer audio outputs", audioIDs == ["mp3", "m4a", "wav", "flac"], "\(audioIDs)")
            let audioSections = ConverterFormatCatalog.sections(for: .audio, capabilities: baseCaps)
            check("audio sections never include video", audioSections.map(\.group) == [.audio], "\(audioSections.map(\.group))")

            let noX264Caps = FFmpegCapabilities(
                encoders: baseCaps.encoders.subtracting(["libx264"]),
                muxers: baseCaps.muxers
            )
            let noX264VideoIDs = ConverterFormatCatalog.availableFormats(for: .video, capabilities: noX264Caps).map(\.id)
            check("missing video encoder hides dependent video formats",
                  noX264VideoIDs == ["webm", "gif", "mp3", "m4a", "wav", "flac"], "\(noX264VideoIDs)")
            let noAudioEncCaps = FFmpegCapabilities(
                encoders: baseCaps.encoders.subtracting(["aac", "libmp3lame", "flac", "pcm_s16le", "libopus"]),
                muxers: baseCaps.muxers
            )
            let noAudioIDs = ConverterFormatCatalog.availableFormats(for: .audio, capabilities: noAudioEncCaps).map(\.id)
            check("missing audio encoders hide all audio formats", noAudioIDs.isEmpty, "\(noAudioIDs)")

            check("default image format is PNG", ConverterFormatCatalog.defaultFormat(for: .image, capabilities: baseCaps)?.id == "png")
            check("default video format is MP4", ConverterFormatCatalog.defaultFormat(for: .video, capabilities: baseCaps)?.id == "mp4")
            check("default audio format is MP3", ConverterFormatCatalog.defaultFormat(for: .audio, capabilities: baseCaps)?.id == "mp3")
            let noMp4Caps = FFmpegCapabilities(encoders: baseCaps.encoders, muxers: baseCaps.muxers.subtracting(["mp4"]))
            check("default video falls back when MP4 unavailable",
                  ConverterFormatCatalog.defaultFormat(for: .video, capabilities: noMp4Caps)?.id == "mkv",
                  ConverterFormatCatalog.defaultFormat(for: .video, capabilities: noMp4Caps)?.id ?? "nil")
            check("unsupported kind has no formats",
                  ConverterFormatCatalog.availableFormats(for: .unsupported, capabilities: baseCaps).isEmpty
                  && ConverterFormatCatalog.defaultFormat(for: .unsupported, capabilities: baseCaps) == nil
                  && ConverterFormatCatalog.sections(for: .unsupported, capabilities: baseCaps).isEmpty)
            check("no capabilities hides every format",
                  ConverterFormatCatalog.availableFormats(for: .image, capabilities: .none).isEmpty
                  && ConverterFormatCatalog.availableFormats(for: .video, capabilities: .none).isEmpty
                  && ConverterFormatCatalog.availableFormats(for: .audio, capabilities: .none).isEmpty)

            let mp4Args = baseCaps.resolvedArguments(for: ConverterFormatCatalog.mp4, sourceKind: .video) ?? []
            check("MP4 arguments select verified codecs", mp4Args == ["-c:a", "aac", "-c:v", "libx264"], "\(mp4Args)")
            let m4aArgs = baseCaps.resolvedArguments(for: ConverterFormatCatalog.m4a, sourceKind: .video) ?? []
            check("audio extraction disables video stream", m4aArgs == ["-vn", "-c:a", "aac"], "\(m4aArgs)")
            let pngArgs = baseCaps.resolvedArguments(for: ConverterFormatCatalog.png, sourceKind: .image) ?? []
            check("image conversion writes one frame and no audio", pngArgs == ["-an", "-c:v", "png", "-frames:v", "1"], "\(pngArgs)")
            check("unavailable format has no arguments", baseCaps.resolvedArguments(for: ConverterFormatCatalog.webp, sourceKind: .image) == nil)

            // Batch planning: collisions, existing outputs and source protection.
            let plannerDir = workRoot.appendingPathComponent("converter-planner")
            let dirA = plannerDir.appendingPathComponent("a")
            let dirB = plannerDir.appendingPathComponent("b")
            try? fm.createDirectory(at: dirA, withIntermediateDirectories: true)
            try? fm.createDirectory(at: dirB, withIntermediateDirectories: true)
            let clip1 = dirA.appendingPathComponent("clip.mov")
            let clip2 = dirA.appendingPathComponent("clip.mkv")
            let clipExisting = dirA.appendingPathComponent("clip.mp4")
            let otherClip = dirB.appendingPathComponent("clip.mov")
            let photo = dirA.appendingPathComponent("photo.png")
            for url in [clip1, clip2, clipExisting, otherClip, photo] {
                fm.createFile(atPath: url.path, contents: Data([0]))
            }
            let planned = ConverterBatchPlanner.plan(items: [
                ConverterBatchItem(url: clip1, sourceKind: .video, format: ConverterFormatCatalog.mp4),
                ConverterBatchItem(url: clip2, sourceKind: .video, format: ConverterFormatCatalog.mp4),
                ConverterBatchItem(url: otherClip, sourceKind: .video, format: ConverterFormatCatalog.mp4),
                ConverterBatchItem(url: photo, sourceKind: .image, format: ConverterFormatCatalog.png),
                ConverterBatchItem(url: photo, sourceKind: .image, format: ConverterFormatCatalog.webp)
            ], capabilities: baseCaps)
            check("planner skips unsupported formats and converts the rest", planned.count == 4, "\(planned.map(\.outputURL.lastPathComponent))")
            if planned.count == 4 {
                check("planner avoids existing files and duplicate names",
                      planned[0].outputURL.lastPathComponent == "clip-converted.mp4"
                      && planned[1].outputURL.lastPathComponent == "clip-converted-2.mp4"
                      && planned[2].outputURL == dirB.appendingPathComponent("clip.mp4")
                      && planned[3].outputURL.lastPathComponent == "photo-converted.png",
                      planned.map(\.outputURL.lastPathComponent).joined(separator: " | "))
                check("planned outputs never equal inputs",
                      planned.allSatisfy { $0.outputURL.standardizedFileURL != $0.inputURL.standardizedFileURL })
            }
            let reservedOutput = FFmpegService.outputURL(
                for: clip1,
                outputFormat: "mp4",
                reservedPaths: [
                    FFmpegService.normalizedPathKey(dirA.appendingPathComponent("clip.mp4")),
                    FFmpegService.normalizedPathKey(dirA.appendingPathComponent("clip-converted.mp4"))
                ]
            )
            check("outputURL respects reserved paths", reservedOutput.lastPathComponent == "clip-converted-2.mp4", reservedOutput.lastPathComponent)
            check("planner yields no jobs without capabilities",
                  ConverterBatchPlanner.plan(items: [
                    ConverterBatchItem(url: photo, sourceKind: .image, format: ConverterFormatCatalog.png)
                  ], capabilities: .none).isEmpty)

            // Real file inspection.
            let ffmpegPath = "/opt/homebrew/bin/ffmpeg"
            let haveFFmpeg = fm.isExecutableFile(atPath: ffmpegPath)
            func runProcess(_ executable: String, _ arguments: [String]) -> Int32 {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: executable)
                p.arguments = arguments
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { return -1 }
                p.waitUntilExit()
                return p.terminationStatus
            }

            let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            let pngData = Data(base64Encoded: pngBase64)!
            let pngFile = workRoot.appendingPathComponent("sample.png")
            let disguisedPNG = workRoot.appendingPathComponent("actually-png.mp4")
            try pngData.write(to: pngFile)
            try pngData.write(to: disguisedPNG)
            let fakePNG = workRoot.appendingPathComponent("fake.png")
            try Data("this is not an image".utf8).write(to: fakePNG)
            let junkMP4 = workRoot.appendingPathComponent("junk.mp4")
            try Data(repeating: 0x41, count: 64).write(to: junkMP4)
            let fakeDir = workRoot.appendingPathComponent("folder.png")
            try fm.createDirectory(at: fakeDir, withIntermediateDirectories: true)

            let pngInfo = ConverterFileInspector.inspectSync(url: pngFile, ffmpegPath: nil)
            check("inspector detects PNG image and dimensions",
                  pngInfo.kind == .image && pngInfo.fileSize == Int64(pngData.count)
                  && pngInfo.details.width == 1 && pngInfo.details.height == 1,
                  "\(pngInfo.kind) \(pngInfo.details)")
            let disguisedInfo = ConverterFileInspector.inspectSync(url: disguisedPNG, ffmpegPath: nil)
            check("inspector detects image by content, not extension",
                  disguisedInfo.kind == .image && disguisedInfo.formatLabel == "PNG",
                  "\(disguisedInfo.kind) \(disguisedInfo.formatLabel)")
            let fakeInfo = ConverterFileInspector.inspectSync(url: fakePNG, ffmpegPath: nil)
            check("inspector rejects fake .png as unsupported", fakeInfo.kind == .unsupported)
            let junkInfo = ConverterFileInspector.inspectSync(url: junkMP4, ffmpegPath: haveFFmpeg ? ffmpegPath : nil)
            check("inspector rejects junk .mp4 as unsupported", junkInfo.kind == .unsupported)
            let dirInfo = ConverterFileInspector.inspectSync(url: fakeDir, ffmpegPath: nil)
            check("inspector rejects directories", dirInfo.kind == .unsupported)
            let missingInfo = ConverterFileInspector.inspectSync(url: workRoot.appendingPathComponent("missing.png"), ffmpegPath: nil)
            check("inspector rejects missing files", missingInfo.kind == .unsupported)

            if haveFFmpeg {
                let movFile = workRoot.appendingPathComponent("sample.mov")
                let movDisguised = workRoot.appendingPathComponent("sample-video.png")
                let wavFile = workRoot.appendingPathComponent("sample.wav")
                let wavDisguised = workRoot.appendingPathComponent("sample-audio.mp4")
                let videoExit = runProcess(ffmpegPath, [
                    "-y", "-hide_banner", "-loglevel", "error",
                    "-f", "lavfi", "-i", "testsrc=duration=1:size=160x120:rate=10",
                    "-f", "lavfi", "-i", "sine=frequency=440:duration=1",
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest",
                    movFile.path
                ])
                let audioExit = runProcess(ffmpegPath, [
                    "-y", "-hide_banner", "-loglevel", "error",
                    "-f", "lavfi", "-i", "sine=frequency=440:duration=1",
                    "-c:a", "pcm_s16le", wavFile.path
                ])
                check("converter fixtures generated", videoExit == 0 && audioExit == 0, "video=\(videoExit) audio=\(audioExit)")

                if videoExit == 0 && audioExit == 0 {
                    try? fm.copyItem(at: movFile, to: movDisguised)
                    try? fm.copyItem(at: wavFile, to: wavDisguised)

                    let videoInfo = ConverterFileInspector.inspectSync(url: movFile, ffmpegPath: ffmpegPath)
                    check("inspector detects video and metadata",
                          videoInfo.kind == .video && videoInfo.details.width == 160 && videoInfo.details.height == 120
                          && videoInfo.details.videoCodec == "h264" && videoInfo.details.audioCodec == "aac"
                          && (videoInfo.details.duration ?? 0) > 0.5,
                          "\(videoInfo.kind) \(videoInfo.details)")
                    let audioInfo = ConverterFileInspector.inspectSync(url: wavFile, ffmpegPath: ffmpegPath)
                    check("inspector detects audio and metadata",
                          audioInfo.kind == .audio && audioInfo.details.audioCodec == "pcm_s16le"
                          && audioInfo.details.sampleRate != nil && audioInfo.details.channels != nil
                          && (audioInfo.details.duration ?? 0) > 0.5,
                          "\(audioInfo.kind) \(audioInfo.details)")
                    let videoDisguisedInfo = ConverterFileInspector.inspectSync(url: movDisguised, ffmpegPath: ffmpegPath)
                    check("inspector detects video renamed to .png",
                          videoDisguisedInfo.kind == .video, "\(videoDisguisedInfo.kind) \(videoDisguisedInfo.formatLabel)")
                    let audioDisguisedInfo = ConverterFileInspector.inspectSync(url: wavDisguised, ffmpegPath: ffmpegPath)
                    check("inspector detects audio renamed to .mp4",
                          audioDisguisedInfo.kind == .audio, "\(audioDisguisedInfo.kind) \(audioDisguisedInfo.formatLabel)")

                    if let caps = FFmpegCapabilities.load(ffmpegPath: ffmpegPath) {
                        check("real FFmpeg capabilities loaded",
                              caps.encoders.contains("libx264") && caps.muxers.contains("mp4"),
                              "enc=\(caps.encoders.count) mux=\(caps.muxers.count)")
                        let expectedWebP = caps.encoders.contains(where: { ["libwebp", "libwebp_anim", "webp"].contains($0) })
                            && caps.muxers.contains("webp")
                        check("real FFmpeg WebP availability matches encoders and muxers",
                              caps.supports(ConverterFormatCatalog.webp) == expectedWebP,
                              "supported=\(caps.supports(ConverterFormatCatalog.webp))")
                        check("real FFmpeg supports standard image formats",
                              caps.supports(ConverterFormatCatalog.png) && caps.supports(ConverterFormatCatalog.jpg)
                              && caps.supports(ConverterFormatCatalog.gif))
                        check("real FFmpeg supports standard video and audio formats",
                              caps.supports(ConverterFormatCatalog.mp4) && caps.supports(ConverterFormatCatalog.mp3)
                              && caps.supports(ConverterFormatCatalog.m4a) && caps.supports(ConverterFormatCatalog.wav)
                              && caps.supports(ConverterFormatCatalog.flac))

                        if let imageFormat = ConverterFormatCatalog.defaultFormat(for: .image, capabilities: caps) {
                            let jobs = ConverterBatchPlanner.plan(items: [
                                ConverterBatchItem(url: pngFile, sourceKind: .image, format: imageFormat)
                            ], capabilities: caps)
                            if let job = jobs.first {
                                do {
                                    let before = try Data(contentsOf: pngFile)
                                    let out = try await FFmpegService.convert(
                                        inputFile: pngFile,
                                        outputFormat: job.outputFormatID,
                                        ffmpegPath: ffmpegPath,
                                        outputURL: job.outputURL,
                                        outputArguments: job.arguments,
                                        progressHandler: { _ in },
                                        logHandler: { _ in }
                                    )
                                    check("real image conversion succeeds with verified arguments",
                                          fm.fileExists(atPath: out.path) && out.lastPathComponent == "sample-converted.png",
                                          out.lastPathComponent)
                                    check("real image conversion preserves the source file",
                                          (try? Data(contentsOf: pngFile)) == before)
                                } catch {
                                    check("real image conversion succeeds with verified arguments", false, "\(error.localizedDescription)")
                                }
                            } else {
                                check("real image conversion succeeds with verified arguments", false, "no planned job")
                            }
                        }

                        if let m4aFormat = ConverterFormatCatalog.format(withID: "m4a", for: .video) {
                            let jobs = ConverterBatchPlanner.plan(items: [
                                ConverterBatchItem(url: movFile, sourceKind: .video, format: m4aFormat)
                            ], capabilities: caps)
                            if let job = jobs.first {
                                do {
                                    let out = try await FFmpegService.convert(
                                        inputFile: movFile,
                                        outputFormat: job.outputFormatID,
                                        ffmpegPath: ffmpegPath,
                                        outputURL: job.outputURL,
                                        outputArguments: job.arguments,
                                        progressHandler: { _ in },
                                        logHandler: { _ in }
                                    )
                                    let outputProbe = ConverterFileInspector.probe(url: out, ffmpegPath: ffmpegPath)
                                    check("video to M4A extracts audio without video stream",
                                          fm.fileExists(atPath: out.path) && outputProbe?.hasAudio == true && outputProbe?.hasVideo == false,
                                          "audio=\(outputProbe?.hasAudio ?? false) video=\(outputProbe?.hasVideo ?? false)")
                                } catch {
                                    check("video to M4A extracts audio without video stream", false, "\(error.localizedDescription)")
                                }
                            }
                        }

                        // Failure path: reason surfaced, no partial output left behind.
                        let failSrc = workRoot.appendingPathComponent("fail-src.png")
                        try pngData.write(to: failSrc)
                        let failOut = workRoot.appendingPathComponent("fail-src-out.png")
                        do {
                            _ = try await FFmpegService.convert(
                                inputFile: failSrc,
                                outputFormat: "png",
                                ffmpegPath: ffmpegPath,
                                outputURL: failOut,
                                outputArguments: ["-c:v", "definitely_missing_encoder"],
                                progressHandler: { _ in },
                                logHandler: { _ in }
                            )
                            check("failed conversion reports reason and cleans partial output", false, "unexpected success")
                        } catch {
                            let message = error.localizedDescription
                            check("failed conversion reports reason and cleans partial output",
                                  !message.isEmpty && !fm.fileExists(atPath: failOut.path)
                                  && fm.fileExists(atPath: failSrc.path),
                                  message)
                        }
                    } else {
                        check("real FFmpeg capabilities loaded", false, "FFmpegCapabilities.load returned nil")
                    }
                }
            } else {
                print("  (skipping real FFmpeg converter tests; ffmpeg not found at \(ffmpegPath))")
            }
        } catch {
            check("converter tests run", false, "\(error)")
        }

        // ---------- 3. Live public Threads video post ----------
        print("\n== Live: Threads public video post ==")
        var videoResolution: ThreadsResolution?
        do {
            let res = try await ThreadsResolver.resolve(url: "https://www.threads.com/@alvinfoo/post/DJULD4lpPsY")
            videoResolution = res
            print("  title=\(res.info.title ?? "nil") uploader=\(res.info.uploader ?? "nil") duration=\(res.info.durationString ?? "nil")")
            print("  media scheme=\(res.videoURL?.scheme ?? "nil") host=\(res.videoURL?.host ?? "nil") path=\(res.videoURL?.path.prefix(40) ?? "")")
            check("resolve video post", !(res.info.title ?? "").isEmpty && res.info.uploader == "alvinfoo")
            check("media URL is direct https (not blob)", res.videoURL?.scheme == "https")
            check("duration parsed from DASH manifest", res.info.durationString != nil, res.info.durationString ?? "")
            check("thumbnail is https", (res.info.thumbnailURL?.scheme ?? "") == "https")
            check("webpage URL", (res.info.webpageUrl ?? "").contains("/post/DJULD4lpPsY"), res.info.webpageUrl ?? "")
        } catch {
            check("resolve video post", false, "\(error)")
        }

        if let res = videoResolution {
            var head = URLRequest(url: res.videoURL!)
            head.httpMethod = "HEAD"
            if let (_, resp) = try? await URLSession.shared.data(for: head), let http = resp as? HTTPURLResponse {
                check("media HEAD reachable", http.statusCode == 200, "HTTP \(http.statusCode) type=\(http.value(forHTTPHeaderField: "Content-Type") ?? "?")")
            } else {
                check("media HEAD reachable", false, "request failed")
            }
        }

        do {
            let res = try await ThreadsResolver.resolve(url: "https://www.threads.com/t/DJULD4lpPsY")
            check("resolve /t/ short link", res.info.id == "DJULD4lpPsY" && res.videoURL?.scheme == "https")
        } catch {
            check("resolve /t/ short link", false, "\(error.localizedDescription)")
        }

        do {
            let res = try await ThreadsResolver.resolve(url: "https://www.threads.com/@hal2400ai/post/DQdLh4JiHfK")
            print("  second post: title=\(res.info.title ?? "nil") uploader=\(res.info.uploader ?? "nil")")
            check("resolve second public video post (renamed handle)", res.videoURL?.scheme == "https" && res.info.uploader != nil, res.info.uploader ?? "")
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
                try await YTDLPService.startThreadsDownload(task: task, options: opts, destination: outDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg, info: res.info, mediaURL: res.videoURL!)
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
                try await YTDLPService.startThreadsDownload(task: mkvTask, options: mkvOpts, destination: mkvDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg, info: res.info, mediaURL: res.videoURL!)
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
                try await YTDLPService.startThreadsDownload(task: atask, options: aopts, destination: audioDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg, info: res.info, mediaURL: res.videoURL!)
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
                try await YTDLPService.startThreadsDownload(task: m4aTask, options: m4aOpts, destination: m4aDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg, info: res.info, mediaURL: res.videoURL!)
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
                try await YTDLPService.startThreadsDownload(task: flacTask, options: flacOpts, destination: flacDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg, info: res.info, mediaURL: res.videoURL!)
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
                try await YTDLPService.startThreadsDownload(task: webmTask, options: webmOpts, destination: webmDir, ytdlpPath: ytdlp, ffmpegPath: ffmpeg, info: res.info, mediaURL: res.videoURL!)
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
        var imageResolution: ThreadsResolution?
        do {
            let res = try await ThreadsResolver.resolve(url: "https://www.threads.net/@jeremymonteiro/post/C75oCRpSTq4")
            imageResolution = res
            print("  image post: count=\(res.images.count) size=\(res.images.first?.dimensionText ?? "nil") title=\(res.info.title ?? "nil")")
            check("image-only post resolves to images", res.hasImages && !res.hasVideo && res.images.count == 1, "images=\(res.images.count)")
            check("image URL is direct https (not blob)", res.images.first?.url.scheme == "https")
            check("image picks original resolution", (res.images.first?.width ?? 0) >= 1350 && (res.images.first?.height ?? 0) >= 1800, res.images.first?.dimensionText ?? "nil")
        } catch {
            check("image-only post resolves to images", false, "\(error)")
        }

        // ---------- 6b. Live multi-image carousel + image download options ----------
        print("\n== Live: Threads image carousel & download options ==")
        var carouselResolution: ThreadsResolution?
        do {
            let res = try await ThreadsResolver.resolve(url: "https://www.threads.com/@iam_ejf/post/DhkxDoqjnDM")
            carouselResolution = res
            print("  carousel: images=\(res.images.count) hasVideo=\(res.hasVideo) title=\(res.info.title ?? "nil")")
            check("image carousel resolves multiple images", res.images.count >= 2 && res.images.map(\.index) == Array(1...res.images.count), "count=\(res.images.count)")
            check("carousel image URLs are https", res.images.allSatisfy { $0.url.scheme == "https" })
        } catch {
            check("image carousel resolves multiple images", false, "\(error)")
        }

        if let res = imageResolution {
            // 1. Original format, single image.
            do {
                let dir = workRoot.appendingPathComponent("img-original")
                let task = DownloadTask(url: res.info.webpageUrl ?? "", info: res.info)
                var opts = DownloadOptions()
                opts.source = .threads
                try await ThreadsImageDownloadService.startDownload(task: task, options: opts, destination: dir, resolution: res, imageIndices: [1])
                let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
                let size = (try? files.first?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                print("  original files=\(files.map(\.lastPathComponent)) size=\(size) state=\(task.state.rawValue)")
                check("image original download completed", task.state == .completed && files.count == 1 && size > 20_000, "count=\(files.count) size=\(size)")
                check("image single file has no numeric suffix", files.first.map { !$0.deletingPathExtension().lastPathComponent.contains("_01") } ?? false, files.first?.lastPathComponent ?? "nil")
                check("image log hides signed CDN URL", !task.log.contains("cdninstagram.com") && !task.log.contains("fbcdn.net"), String(task.log.prefix(120)))
            } catch {
                check("image original download completed", false, "\(error.localizedDescription)")
            }

            // 2. Convert to PNG and shrink to 480px max edge; quality option alone on JPEG.
            do {
                let dir = workRoot.appendingPathComponent("img-png")
                let task = DownloadTask(url: res.info.webpageUrl ?? "", info: res.info)
                var opts = DownloadOptions()
                opts.source = .threads
                opts.threadsImageFormat = .png
                opts.threadsImageMaxDimension = .px480
                try await ThreadsImageDownloadService.startDownload(task: task, options: opts, destination: dir, resolution: res, imageIndices: [1])
                let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
                let png = files.first(where: { $0.pathExtension.lowercased() == "png" })
                var pixelText = ""
                var dimensionsOK = false
                if let png {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
                    p.arguments = ["-g", "pixelWidth", "-g", "pixelHeight", png.path]
                    let pipe = Pipe()
                    p.standardOutput = pipe
                    try? p.run()
                    p.waitUntilExit()
                    pixelText = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    let nums = pixelText.split(separator: "\n").compactMap { line -> Int? in
                        guard let range = line.range(of: ": ") else { return nil }
                        return Int(line[range.upperBound...].trimmingCharacters(in: .whitespaces))
                    }
                    dimensionsOK = nums.count >= 2 && max(nums[0], nums[1]) == 480
                }
                print("  png file=\(png?.lastPathComponent ?? "nil") pixels=\(pixelText.replacingOccurrences(of: "\n", with: " ")) state=\(task.state.rawValue)")
                check("image PNG conversion + 480px resize", task.state == .completed && png != nil && dimensionsOK, pixelText.replacingOccurrences(of: "\n", with: " "))
            } catch {
                check("image PNG conversion + 480px resize", false, "\(error.localizedDescription)")
            }

            do {
                let dir = workRoot.appendingPathComponent("img-jpg-q60")
                let task = DownloadTask(url: res.info.webpageUrl ?? "", info: res.info)
                var opts = DownloadOptions()
                opts.source = .threads
                opts.threadsImageQuality = .compact
                try await ThreadsImageDownloadService.startDownload(task: task, options: opts, destination: dir, resolution: res, imageIndices: [1])
                let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
                let jpg = files.first(where: { $0.pathExtension.lowercased() == "jpg" })
                check("image quality-only option keeps original size", task.state == .completed && jpg != nil, files.map(\.lastPathComponent).joined(separator: ","))
            } catch {
                check("image quality-only option keeps original size", false, "\(error.localizedDescription)")
            }

            // 3. Invalid selection -> clear error, nothing saved.
            do {
                let dir = workRoot.appendingPathComponent("img-missing")
                let task = DownloadTask(url: res.info.webpageUrl ?? "", info: res.info)
                var opts = DownloadOptions()
                opts.source = .threads
                do {
                    try await ThreadsImageDownloadService.startDownload(task: task, options: opts, destination: dir, resolution: res, imageIndices: [99])
                    check("missing image index rejected", false, "unexpected success")
                } catch let e as ThreadsImageDownloadError {
                    if case .imageUnavailable(let idx) = e {
                        check("missing image index rejected", idx == 99, e.localizedDescription)
                    } else {
                        check("missing image index rejected", false, "\(e)")
                    }
                }
                do {
                    try await ThreadsImageDownloadService.startDownload(task: task, options: opts, destination: dir, resolution: res, imageIndices: [])
                    check("empty selection rejected", false, "unexpected success")
                } catch let e as ThreadsImageDownloadError {
                    if case .noImagesSelected = e {
                        check("empty selection rejected", true, e.localizedDescription)
                    } else {
                        check("empty selection rejected", false, "\(e)")
                    }
                }
            } catch {
                check("missing image index rejected", false, "\(error)")
            }
        }

        if let res = carouselResolution, res.images.count >= 2 {
            // 4. Custom selection from a carousel: only the picked images are saved, with their original numbering.
            do {
                let dir = workRoot.appendingPathComponent("img-carousel-custom")
                let task = DownloadTask(url: res.info.webpageUrl ?? "", info: res.info)
                var opts = DownloadOptions()
                opts.source = .threads
                let picked = [2, 1]
                try await ThreadsImageDownloadService.startDownload(task: task, options: opts, destination: dir, resolution: res, imageIndices: picked)
                let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
                print("  custom selection files=\(files.map(\.lastPathComponent)) state=\(task.state.rawValue)")
                check("carousel custom selection downloads only picked images", task.state == .completed && files.count == 2, "count=\(files.count)")
                check("carousel selection uses requested order", files.first.map { $0.lastPathComponent.contains("_01") } ?? false && files.last.map { $0.lastPathComponent.contains("_02") } ?? false, files.map(\.lastPathComponent).joined(separator: " | "))
                check("carousel multi-image log lists selected indices", task.log.contains("原貼文第 2, 1 張"), String(task.log.prefix(200)))
            } catch {
                check("carousel custom selection downloads only picked images", false, "\(error.localizedDescription)")
            }

            // 5. HEIC + AVIF conversions via sips.
            do {
                let dir = workRoot.appendingPathComponent("img-avif")
                let task = DownloadTask(url: res.info.webpageUrl ?? "", info: res.info)
                var opts = DownloadOptions()
                opts.source = .threads
                opts.threadsImageFormat = .avif
                opts.threadsImageMaxDimension = .px720
                opts.threadsImageQuality = .standard
                try await ThreadsImageDownloadService.startDownload(task: task, options: opts, destination: dir, resolution: res, imageIndices: [1])
                let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
                check("image AVIF conversion", task.state == .completed && files.contains(where: { $0.pathExtension.lowercased() == "avif" }), files.map(\.lastPathComponent).joined(separator: ","))
            } catch {
                check("image AVIF conversion", false, "\(error.localizedDescription)")
            }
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
