# MediaFetch

**A native macOS video downloader built with SwiftUI.**

MediaFetch is an open-source macOS application designed to make downloading online videos more convenient through a native graphical interface. It provides a graphical alternative to using video downloading tools entirely through the command line.

Built with SwiftUI, MediaFetch combines video downloading, media conversion, and subscription-based downloading in an application designed specifically for macOS.

**Current version:** 1.2.0

## Screenshots｜應用程式展示

### Main Window｜主畫面

![MediaFetch 主畫面](主畫面.png)

### New Download Task｜新增下載任務

![新增下載任務](新增下載任務的畫面.png)

### Select Download Format｜選擇下載格式

![解析完成與格式選擇](解析完成要準備選擇格式開始下載的畫面.png)

### Downloading｜下載中

![下載進度](下載中.png)

### Download Completed｜下載完成

![下載完成](下載完成.png)

### Download Logs｜下載日誌

![下載完成與日誌介面](下載完成，然後打開日誌的介面.png)
## Features

- **Native macOS interface** — Built with SwiftUI for a familiar macOS experience.
- **Video downloading** — Supports video downloading workflows through yt-dlp.
- **YouTube, Bilibili, and Threads support** — Provides source selection and URL detection for supported platforms, including public Threads video and image posts.
- **Video and audio options** — Configure video quality, output format, and audio-only downloads.
- **Playlist downloads** — Supports downloading entire playlists.
- **Browser cookies** — Supports browser cookie options and importing a `cookies.txt` file for compatible downloads. When using Safari cookies, grant MediaFetch Full Disk Access in **System Settings → Privacy & Security → Full Disk Access**; the app detects this and offers buttons to open Settings and check again.
- **Download progress** — View task status, progress, speed, remaining time, and logs.
- **Completion notifications** — Shows a macOS system notification (with sound) when a download finishes; clicking it brings MediaFetch back to the front. Can be turned off in Settings.
- **Smart media conversion** — The Converter automatically identifies images, videos, and audio from file content (not just the extension), previews images and video frames, and shows media information such as resolution, duration, video/audio codecs, sample rate, and channel count. Drop multiple files for batch conversion with overall progress and per-file status; output formats are offered dynamically based on your installed FFmpeg build's actual capabilities. Selected files stay in place when you change format, conversions automatically avoid overwriting source or existing files, unsupported files show a clear notice, and failed conversions display FFmpeg's reason and remove partial output.
- **Automatic tool setup** — Detects yt-dlp and FFmpeg, shows their installed versions, and can install, repair, or update them directly from Settings, with download progress and verification.
- **Checksum-verified downloads** — yt-dlp downloads are verified against the published SHA2-256 checksum before installation.
- **Cached update checks** — Update checks are cached so MediaFetch does not query the release servers on every launch.
- **Subscriptions** — Subscribe to channels or playlists, enable or disable each subscription, choose a per-subscription download folder, and skip already-downloaded videos using a download archive. MediaFetch also records the last-updated time and validates subscription URLs (including duplicate detection).
- **Configurable tool paths** — Set custom executable paths for yt-dlp and FFmpeg in Settings.
- **Configurable download directory** — Choose where downloaded files are saved.
- **Modern Swift concurrency** — Download, conversion, and tool management code uses Swift concurrency with explicit main-actor isolation.
- **Multilingual interface** — Built-in Traditional Chinese and English, switchable instantly in Settings (or follow the system language). Anyone can create and share JSON language packs; see [LANGUAGE_PACKS.md](LANGUAGE_PACKS.md).
- **Threads images** — Download single images and multi-image carousels with per-image selection, format (original/JPG/PNG/HEIC/AVIF), size, and quality options.
- **Safari extension** — Send the current YouTube, Bilibili, or Threads page to MediaFetch from Safari's toolbar; parsing starts automatically.
- **Open source** — The source code is available for users to study, modify, and contribute to.

## Requirements

- macOS 14.0 (Sonoma) or later.
- An Apple Silicon or Intel Mac.
- To build from source: a recent version of [Xcode](https://developer.apple.com/xcode/) with the Swift 6.2 toolchain (Xcode 26 or later recommended).
- yt-dlp and FFmpeg are required at runtime, but **Homebrew is optional**: MediaFetch can install, repair, and update both tools by itself from the Settings page.

## Installation

### Option A — Download (prebuilt)

1. Open the [GitHub Releases](https://github.com/jyps1090013-stack/MediaFetch/releases) page.
2. Download the latest `.dmg` file.
3. Open the `.dmg` and drag `MediaFetch.app` into your `Applications` folder.
4. Launch MediaFetch. On first launch, open **Settings** and let the app install or detect yt-dlp and FFmpeg (see [Settings](#settings)).

> **Note:** Releases are not notarized yet, so macOS Gatekeeper may block the first launch. If that happens, right-click `MediaFetch.app` and choose **Open**, or run the following command in Terminal:
>
> ```bash
> xattr -dr com.apple.quarantine /Applications/MediaFetch.app
> ```

### Option B — Build from source

```bash
git clone https://github.com/jyps1090013-stack/MediaFetch.git
cd MediaFetch
open MediaFetch.xcodeproj
```

In Xcode, select an appropriate macOS build destination, then build and run the application. See [Building from Source](#building-from-source).

### Optional — Install the tools manually with Homebrew

Homebrew is not required, but if you prefer to manage the command-line tools yourself:

```bash
brew install yt-dlp
brew install ffmpeg
```

MediaFetch automatically finds tools installed by Homebrew in `/opt/homebrew/bin` or `/usr/local/bin`.

## Settings

Open **Settings** (⌘,) to configure the core engine, the download folder, and tool updates.

### Tool path resolution

When MediaFetch looks for yt-dlp or FFmpeg, it checks the following locations in order and uses the first executable it finds:

1. The app-managed copy in `~/Library/Application Support/MediaFetch/bin/`
2. The user-configured path you entered in Settings
3. Homebrew paths: `/opt/homebrew/bin`, `/usr/local/bin`
4. System paths: `/usr/bin`, `/bin`

Each tool row shows its current version, or that it is not installed yet. The buttons work as follows:

- **檢查更新 (Check for Updates)** — queries the latest available version and shows whether an update is available.
- **安裝/修復 (Install/Repair)** — downloads the latest build into the app-managed `bin/` folder with progress and verification, then replaces the existing copy. Because the app-managed copy is checked first, it takes priority over Homebrew or system binaries.

### Subscriptions

Subscriptions are stored in `~/Library/Application Support/MediaFetch/subscriptions.json`. If an older version of the app kept subscriptions in the `YouTube Downloader` folder under Application Support, they are migrated automatically on first launch.

Each subscription supports:

- Enabling or disabling automatic updates.
- An optional per-subscription download folder (falls back to the default download folder plus the subscription name).
- A download archive (`archive.txt`) in the destination folder so already-downloaded videos are not downloaded again.
- A last-updated timestamp.

## Threads support and limitations

MediaFetch can download videos, single images, and image carousels from **public Threads posts**. Paste a post URL such as:

- `https://www.threads.com/@username/post/<shortcode>`
- `https://www.threads.net/@username/post/<shortcode>`
- `https://www.threads.com/t/<shortcode>`

MediaFetch detects Threads URLs automatically, fetches the publicly rendered post page with a mobile browser user agent, and extracts the progressive MP4 URL (`video_versions[].url`) embedded in the page. No login, cookies, or private API is used. Browser `blob:` URLs are never treated as download sources.

Current yt-dlp releases (including 2026.12.12) do not ship a Threads extractor, so MediaFetch uses its own resolver for the post page and then hands the resolved MP4 URL to yt-dlp for downloading. The signed CDN URL is refreshed right before download, written only to a private temporary info file, and the temporary file is deleted when the download finishes or fails. Signed media URLs are not logged or shown in the UI.

Supported options:

- **Video** — keep the original MP4 or remux to MKV.
- **Audio only** — MP3, M4A, or FLAC (via FFmpeg).
- **Images** — download single images or pick individual items from a carousel, with format (original/JPG/PNG/HEIC/AVIF), maximum size, and quality options.

Limitations and known compatibility issues:

- Only **public** Threads posts are supported. Private, login-walled, deleted, or region-restricted posts cannot be accessed and show an error instead.
- Text-only posts are rejected with a "no media" message. Image and carousel posts are supported with per-image selection.
- For carousel posts with multiple videos, only the first video item is downloaded.
- Posts that only expose a DASH manifest or Giphy media are not supported.
- Profile pages and playlists are not supported; pasting a profile URL returns an invalid-URL error. Threads URLs are not supported in Subscriptions.
- Only one video quality is available (the highest-resolution progressive MP4 embedded in the post); the quality picker is hidden for Threads.
- WebM is not offered for Threads videos because the source is H.264/AAC MP4, which cannot be losslessly remuxed to WebM.
- Threads parsing depends on the public post page structure and user-agent handling. Threads can change its markup or restrict unauthenticated access at any time, which may break parsing until MediaFetch is updated.
- Because yt-dlp has no Threads extractor, downloading requires MediaFetch's built-in resolver; running yt-dlp directly on a Threads post URL still reports `Unsupported URL`.

## Language

MediaFetch 1.2.0 adds a full multilingual system. The interface ships in
Traditional Chinese and English and switches instantly in **Settings >
Language** — no restart needed. You can also follow the system language.
New installs start in Traditional Chinese, and existing users keep Traditional
Chinese after upgrading until they choose otherwise.

Language packs are simple JSON files anyone can write and share. Import,
export, and remove packs in Settings, or export a translation template with
every key to start a new language. Missing translations fall back
automatically, and packs are validated on import (they are plain data and
are never executed). See [LANGUAGE_PACKS.md](LANGUAGE_PACKS.md) for the
format, placeholders, and plural rules. The Safari extension follows the
Safari/system language (Traditional Chinese and English; other languages
fall back to English). macOS-provided menu items follow the system language
through the app's declared localizations (English and Traditional Chinese),
independently of the in-app language setting.

## Building from Source

To build MediaFetch yourself:

1. Install a recent Xcode with the Swift 6.2 toolchain.
2. Clone this repository and open `MediaFetch.xcodeproj`.
3. Select an appropriate macOS build destination.
4. Build and run the application.
5. If either tool is not detected, open **Settings** and use **檢查更新 / 安裝/修復**, or point the path fields at your own yt-dlp and FFmpeg binaries.

Additional setup may be required depending on the project's current configuration.

## Contributing

Contributions, bug reports, and feature suggestions are welcome!

If you find a bug or have an idea for improving MediaFetch, feel free to open an issue or submit a pull request on [GitHub](https://github.com/jyps1090013-stack/MediaFetch).

## Disclaimer

Users are responsible for complying with applicable laws, copyright requirements, and the terms of service of the websites they use. Downloading content may be restricted by copyright or other legal requirements.

## License

MediaFetch is licensed under the **GNU General Public License v3.0 (GPL-3.0)**.

You may use, study, modify, and redistribute this software under the terms of the license. Distribution of copies or modified versions must comply with the applicable GPL-3.0 requirements.

See the [LICENSE](LICENSE) file for the full license text.

---

# MediaFetch（繁體中文）

**一款以 SwiftUI 打造的原生 macOS 影片下載應用程式。**

MediaFetch 是一個開源的 macOS 專案，希望透過簡潔、直覺的圖形介面，讓使用者更方便地操作影片下載工具，而不必完全依賴命令列。

本專案使用 SwiftUI 開發，整合影片下載、媒體轉檔與訂閱下載等工作流程，致力於提供符合 macOS 使用習慣的操作體驗。

**目前版本：** 1.2.0

## 功能特色

- **原生 macOS 介面** — 使用 SwiftUI 打造，提供符合 macOS 使用習慣的操作體驗。
- **影片下載** — 透過 yt-dlp 處理影片下載。
- **支援 YouTube、Bilibili 與 Threads** — 提供來源選擇，並可依影片網址辨識支援的平台，包含公開的 Threads 影片與圖片貼文。
- **影片與音訊選項** — 可設定影片畫質、輸出格式，以及僅下載音訊。
- **播放清單下載** — 支援下載整個播放清單。
- **瀏覽器 Cookie** — 提供瀏覽器 Cookie 選項，也支援匯入 `cookies.txt` 檔案，以供相容的下載情境使用。使用 Safari Cookie 時，需在「系統設定 → 隱私權與安全性 → 完全取得磁碟存取權」開啟 MediaFetch；應用程式會主動偵測並提供開啟設定與重新檢查的按鈕。
- **下載進度** — 查看任務狀態、下載進度、速度、剩餘時間及詳細日誌。
- **智慧媒體轉檔** — 轉檔工具會依檔案內容（而非只靠副檔名）自動辨識圖片、影片與音訊，提供圖片與影片畫面前置預覽，並顯示解析度、時長、視訊／音訊編解碼器、取樣率與聲道數等媒體資訊。可拖放多個檔案進行批次轉換，顯示整體進度與個別檔案狀態；輸出格式會依目前安裝的 FFmpeg 實際能力動態提供。切換格式不會清空已選檔案，轉換會自動避免覆寫原始檔與既有檔案，不支援的格式會有清楚提示，失敗時則顯示 FFmpeg 的錯誤原因並清除不完整的輸出檔。
- **自動化管理工具** — 自動偵測 yt-dlp 與 FFmpeg、顯示目前版本，並可直接在「設定」頁面安裝、修復或更新，過程包含下載進度與執行驗證。
- **下載檔案校驗** — 下載 yt-dlp 時會比對官方公布的 SHA2-256 校驗碼，確認無誤後才進行安裝。
- **更新檢查快取** — 更新檢查結果會被快取，避免每次啟動都重複向伺服器查詢。
- **訂閱功能** — 可訂閱頻道或播放清單，個別啟用或停用訂閱、設定各訂閱專屬的下載資料夾，並透過下載紀錄檔（archive）避免重複下載已抓過的影片；同時會記錄上次更新時間，並對訂閱網址進行格式驗證與重複檢查。
- **可自訂工具路徑** — 可在設定頁面修改 yt-dlp 與 FFmpeg 的執行檔路徑。
- **可自訂下載目錄** — 可選擇下載檔案的儲存位置。
- **現代 Swift 並行架構** — 下載、轉檔與工具管理工作流程採用 Swift 並行機制，並明確標示主執行緒隔離。
- **多語言介面** — 內建繁體中文與英文，可在設定中即時切換（或跟隨系統語言）；任何人都可以製作並分享 JSON 語言包，詳見 [LANGUAGE_PACKS.md](LANGUAGE_PACKS.md)。
- **Threads 圖片** — 下載單張圖片與多圖輪播，可逐張勾選，並選擇格式（原始/JPG/PNG/HEIC/AVIF）、尺寸與畫質。
- **Safari 擴充功能** — 從 Safari 工具列把目前的 YouTube、Bilibili 或 Threads 頁面送到 MediaFetch，自動開始解析。
- **開源專案** — 公開原始碼，歡迎使用者研究、修改及參與開發。

## 系統需求

- macOS 14.0（Sonoma）或以上版本。
- Apple Silicon 或 Intel 的 Mac。
- 若要從原始碼建置：需安裝近期版本的 [Xcode](https://developer.apple.com/xcode/)，並具備 Swift 6.2 工具鏈（建議使用 Xcode 26 或以上版本）。
- 執行時需要 yt-dlp 與 FFmpeg，但 **Homebrew 為選用項目**：MediaFetch 可以直接在「設定」頁面自行安裝、修復及更新這兩個工具。

## 安裝方式

### 方式一 — 下載預先建置版本

1. 前往 [GitHub Releases](https://github.com/jyps1090013-stack/MediaFetch/releases) 頁面。
2. 下載最新的 `.dmg` 檔案。
3. 開啟 `.dmg`，將 `MediaFetch.app` 拖曳到「應用程式」（Applications）資料夾。
4. 啟動 MediaFetch，首次使用時進入「設定」頁面，讓應用程式偵測或安裝 yt-dlp 與 FFmpeg（請參考下方「設定」章節）。

> **注意：** 目前發布的版本尚未經過公證（notarization），因此第一次開啟時可能會被 macOS Gatekeeper 阻擋。若遇到此情況，請在 `MediaFetch.app` 上按右鍵並選擇「打開」，或在「終端機」執行下列指令：
>
> ```bash
> xattr -dr com.apple.quarantine /Applications/MediaFetch.app
> ```

### 方式二 — 從原始碼建置

```bash
git clone https://github.com/jyps1090013-stack/MediaFetch.git
cd MediaFetch
open MediaFetch.xcodeproj
```

接著在 Xcode 中選擇適合的 macOS 建置目標，然後建置並執行應用程式。詳細步驟請見「從原始碼建置」章節。

### 選用 — 使用 Homebrew 手動安裝工具

Homebrew 並非必要，但如果你偏好自行管理命令列工具，可以執行：

```bash
brew install yt-dlp
brew install ffmpeg
```

MediaFetch 會自動尋找安裝在 `/opt/homebrew/bin` 或 `/usr/local/bin` 的 Homebrew 工具。

## 設定

開啟「設定」（⌘,）即可調整核心引擎、下載目錄與工具更新。

### 工具路徑解析順序

MediaFetch 尋找 yt-dlp 或 FFmpeg 時，會依下列順序檢查，並使用第一個找到的可執行檔：

1. 應用程式管理的版本：`~/Library/Application Support/MediaFetch/bin/`
2. 使用者在設定頁面填寫的路徑
3. Homebrew 路徑：`/opt/homebrew/bin`、`/usr/local/bin`
4. 系統路徑：`/usr/bin`、`/bin`

每個工具列都會顯示目前版本，或顯示尚未安裝。按鈕功能如下：

- **檢查更新** — 查詢最新版本，並判斷是否有更新可用。
- **安裝/修復** — 將最新版本下載到應用程式管理的 `bin/` 資料夾，過程中顯示下載進度並進行驗證，完成後替換原有檔案。由於應用程式管理的版本會最優先被檢查，因此它的優先順序高於 Homebrew 或系統內建的執行檔。

### 訂閱

訂閱資料儲存在 `~/Library/Application Support/MediaFetch/subscriptions.json`。如果舊版應用程式曾將訂閱資料放在 Application Support 下的 `YouTube Downloader` 資料夾，首次啟動時會自動遷移。

每個訂閱支援：

- 啟用或停用自動更新。
- 選擇性的訂閱專屬下載資料夾（若未設定，則使用預設下載目錄加上訂閱名稱）。
- 在下載資料夾中維護下載紀錄檔（`archive.txt`），避免重複下載已抓過的影片。
- 記錄上次更新時間。

## Threads 支援與限制

MediaFetch 可以從**公開的 Threads 貼文**下載影片、單張圖片與多圖輪播。請貼上貼文網址，例如：

- `https://www.threads.com/@username/post/<shortcode>`
- `https://www.threads.net/@username/post/<shortcode>`
- `https://www.threads.com/t/<shortcode>`

MediaFetch 會自動辨識 Threads 網址，以行動裝置瀏覽器 User-Agent 讀取公開貼文頁面，並擷取頁面內嵌的漸進式 MP4 網址（`video_versions[].url`）。整個流程不登入、不使用 Cookie，也不呼叫私有 API；瀏覽器產生的 `blob:` 網址絕不會被當成下載來源。

目前 yt-dlp（包含 2026.12.12）沒有 Threads extractor，因此 MediaFetch 先以自己的解析器讀取貼文頁，再把解析出的 MP4 網址交給 yt-dlp 下載。簽章 CDN 網址會在下載前重新解析刷新，只寫入私有的暫存 info 檔案，並在下載完成或失敗後刪除該暫存檔；簽章媒體網址不會出現在日誌或使用者介面。

支援的選項：

- **影片** — 保留原始 MP4，或轉封裝為 MKV。
- **僅下載音訊** — MP3、M4A 或 FLAC（透過 FFmpeg）。
- **圖片** — 下載單張圖片，或在多圖輪播中逐張勾選，並可選擇格式（原始/JPG/PNG/HEIC/AVIF）、最大尺寸與畫質。

使用限制與已知相容性問題：

- 僅支援**公開**的 Threads 貼文。私人、需要登入、已刪除或受地區限制的貼文無法存取，會顯示錯誤訊息。
- 純文字貼文會顯示「沒有可下載媒體」的錯誤；圖片與多圖輪播貼文支援逐張勾選下載。
- 多影片的 carousel 貼文目前只會下載第一個影片項目。
- 僅提供 DASH manifest 或 Giphy 媒體的貼文不支援。
- 不支援個人檔案頁面與播放清單；貼上個人檔案網址會回傳網址格式錯誤。訂閱功能不支援 Threads 網址。
- Threads 貼文僅提供單一影片畫質（貼文中解析度最高的漸進式 MP4），因此介面會隱藏畫質選項。
- Threads 影片不提供 WebM 格式，因為來源是 H.264/AAC MP4，無法無損轉封裝成 WebM。
- Threads 解析依賴公開貼文頁面的 HTML/JSON 結構與 User-Agent 處理方式；若 Threads 變更頁面格式或限制未登入存取，解析可能失效，需更新 MediaFetch 才能恢復。
- 由於 yt-dlp 沒有 Threads extractor，下載必須透過 MediaFetch 內建的解析器；直接以 yt-dlp 處理 Threads 貼文網址仍會回報 `Unsupported URL`。

## 語言

MediaFetch 1.2.0 加入完整的多語言系統。介面內建繁體中文與英文，在
「設定 → 語言」即可即時切換、不需重新啟動，也可以選擇跟隨系統語言。
全新安裝首次啟動預設使用繁體中文；現有使用者升級後預設維持繁體中文，
不會突然切換。

語言包是任何人都能撰寫與分享的簡單 JSON 檔案：可在設定中匯入、匯出、
移除，或匯出含全部 key 的翻譯範本開始製作新語言。缺少的翻譯會自動
fallback，匯入時會驗證語言包（純資料、不會被執行）。格式、佔位符與
複數規則詳見 [LANGUAGE_PACKS.md](LANGUAGE_PACKS.md)。Safari 擴充功能
跟隨 Safari／系統語言（繁體中文與英文，其他語言以英文顯示）。macOS
系統選單文字跟隨系統語言（英文與繁體中文），不受 App 內語言設定影響。

版本變更紀錄請見 [CHANGELOG.md](CHANGELOG.md)。

## 從原始碼建置

如果你想自行編譯 MediaFetch，可以依照以下流程操作：

1. 安裝具備 Swift 6.2 工具鏈的近期版本 Xcode。
2. 使用 Git 下載專案原始碼，並以 Xcode 開啟 `MediaFetch.xcodeproj`。
3. 選擇適合的 macOS 建置目標。
4. 建置並執行應用程式。
5. 如果工具未被辨識，請前往「設定」頁面使用「檢查更新 / 安裝/修復」，或手動填寫 yt-dlp 與 FFmpeg 執行檔的路徑。

實際建置流程仍可能依照專案目前的設定而需要額外步驟。

## 參與貢獻

歡迎提出功能建議、回報錯誤，或參與專案開發！

如果你發現程式有問題，或有想加入的功能與改進方向，可以前往 [GitHub](https://github.com/jyps1090013-stack/MediaFetch) 開啟 Issue，或提交 Pull Request。

## 免責聲明

使用者應自行確認並遵守適用法律、著作權規定，以及所使用網站的服務條款。下載某些內容可能受到著作權或其他法律規範限制。

## 開源授權

MediaFetch 採用 **GNU General Public License v3.0（GPL-3.0）** 授權。

你可以依照授權條款使用、研究、修改及散布本專案。散布本專案的副本或修改版本時，必須遵守適用的 GPL-3.0 規定。

完整授權內容請參閱專案中的 [LICENSE](LICENSE) 檔案。

---

## 專案連結

- [GitHub Repository — MediaFetch](https://github.com/jyps1090013-stack/MediaFetch)
- [GNU GPL-3.0 License](LICENSE)
