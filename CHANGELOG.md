# Changelog / 版本變更紀錄

## [1.2.0] — 2027-01-02

### Added / 新增

- **Multilingual interface / 多語言介面**: Interface text now comes from JSON
  language packs. Traditional Chinese (`zh-Hant`) and English (`en`) are built
  in; the language can be switched instantly in Settings or set to follow the
  system language. Users can import, export, and remove external packs stored
  in `~/Library/Application Support/MediaFetch/Languages/`. Packs are validated
  on import (size/key limits, placeholder consistency, duplicate-key warnings)
  and use CLDR cardinal plural rules. See `LANGUAGE_PACKS.md`.
- **Safari Web Extension / Safari 擴充功能**: A toolbar button sends the
  current YouTube, Bilibili, or Threads page to MediaFetch through
  `mediafetch://open?url=...` and starts parsing automatically. Extension text
  is localized in Traditional Chinese and English, with English as the default.
- **Threads images / Threads 圖片**: Public single-image and carousel posts can
  be downloaded, with per-image selection and format (original/JPG/PNG/HEIC/AVIF),
  maximum size, and quality options.
- **Safari cookie guidance / Safari Cookie 指引**: Detects missing Full Disk
  Access or a missing Safari cookie database ahead of parsing/downloading and
  offers buttons to open the relevant System Settings pane and re-check.
- **Completion notifications / 下載完成通知**: Posts a local macOS notification
  with sound when a download finishes; clicking it activates the app. Can be
  disabled in Settings.
- **Smart media converter / 智慧媒體轉檔**: The Converter now automatically
  identifies images, videos, and audio from file contents (magic bytes,
  ImageIO, and FFmpeg stream probing) instead of trusting extensions. It shows
  image and video previews plus media information (resolution, duration,
  video/audio codecs, sample rate, and channel count), accepts multiple files
  by drag & drop for batch conversion with overall progress and per-file
  status, and dynamically offers output formats based on the installed
  FFmpeg's actual encoders and muxers (for example, WebP is hidden when no
  WebP encoder is available). Selected files stay in place when changing
  format, output names avoid source files, existing files, and other items in
  the same batch, unsupported files show a clear notice, and failed
  conversions display FFmpeg's reason and remove partial output files.

### Changed / 變更

- Download states, source and cookie pickers, error messages, logs, and
  notification text are localized through the language-pack system.
- The app declares `en` and `zh-Hant` localizations so macOS system menus follow
  the system language.
- Settings was rebuilt as a scrolling layout to fix a blank sidebar after
  opening Settings on macOS.
- Existing users keep Traditional Chinese after upgrading until they choose
  another language.
- The Converter was redesigned with a native macOS layout: an empty-state drop
  zone, a multi-file list, a preview/information pane with format choices
  grouped by media type, per-file progress and results, and buttons to reveal
  completed outputs in Finder. All Converter interface text is localized in
  both built-in language packs.
- The Converter's FFmpeg integration now passes explicit, capability-verified
  codec arguments, disables video streams for audio-only outputs, captures
  FFmpeg's error reason, and removes partial output files on failure while
  keeping the original `FFmpegService.convert` call compatible.

### Fixed / 修正

- A missing or invalid previously selected language pack now shows a localized
  warning instead of a raw key on cold start.
- External language packs with duplicate language IDs are de-duplicated, and
  removing a pack works even when its file was not named `<id>.json`.
- Language pack files are rejected by size before being read into memory, and
  the low-coverage warning is no longer shown twice in the import dialog.
- Views that display localized text (downloads list, converter, new-task sheet)
  now subscribe to language changes so they refresh when the language changes.
- The Safari extension no longer falls back to Traditional Chinese for
  languages other than English and Traditional Chinese.
- Corrected the CLDR cardinal plural rules for Romanian (`ro`) and Hebrew (`he`).
- `schemaVersion` now strictly requires a JSON integer; floating-point numbers
  such as `1.0` or `1e0` and booleans are rejected.
- Language pack metadata (`language.name`, `language.englishName`,
  `pack.author`, `pack.description`, `pack.homepage`, `pack.minAppVersion`) now
  rejects control characters and bidi override/isolate characters.
- Importing a language pack now validates and installs from a single file read
  instead of reading the file a second time.
- The Settings language picker shows the active fallback language when the
  stored external pack is missing, instead of an empty selection.
- The About window strings and language-pack labels are now localized, so
  English UI no longer shows hard-coded Chinese punctuation or English labels.
- README and the project website (`docs/index.html`) were updated for 1.2.0,
  and README now states that new installs start in Traditional Chinese.
- Removed the unused `threads.images.selected` key from the built-in packs.

## [1.1.0] — 2026-12

### Added / 新增

- Threads public video post support through a built-in resolver (no login,
  cookies, or private APIs; `blob:` URLs are ignored).
- Tool update hardening: SHA2-256 checksum verification for yt-dlp downloads,
  cached update checks, and in-app install/repair.
- Subscription downloads with per-subscription folders, enable/disable, and
  `archive.txt` de-duplication.
- Public Threads video/parse harness (`Tests/ThreadsHarness`).

### Changed / 變更

- Minimum supported macOS version lowered to macOS 14.0 (Sonoma).

## [1.0.0] — 2025

- Initial public release: YouTube/Bilibili downloads via yt-dlp, FFmpeg
  conversion, download progress and logs, tool detection, and README.
