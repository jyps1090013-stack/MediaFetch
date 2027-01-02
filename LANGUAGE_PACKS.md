# MediaFetch 語言包 / Language Packs

MediaFetch 的介面語言由 JSON 語言包提供。除了內建的繁體中文與英文，
任何人都可以製作自己的語言包，在「設定 → 語言 → 匯入語言包」匯入使用，
也可以匯出分享給其他人。語言包只是純文字資料，不會被執行。

MediaFetch interface text comes from JSON language packs. Besides the
built-in Traditional Chinese and English, anyone can make a pack, import it
in Settings > Language, and share it with others. Packs are plain data and
are never executed.

## 快速開始 / Quick start

1. 在「設定 → 語言」按「匯出翻譯範本」，得到一份含全部 key 的 `ja.json`
   （內容先以英文填入）。
2. 把 `language.id` 改成你的語言代碼、`language.name` 改成語言名稱、
   `pack.author` 改成你的名字，逐條翻譯 `strings` 的值。
3. 回到設定匯入。匯入時會顯示翻譯覆蓋率與警告；低於 80% 仍可匯入，
   缺少的字串會以 fallback 語言（預設英文）顯示。

## 格式 / Format

```json
{
  "schemaVersion": 1,
  "language": {
    "id": "ja",
    "name": "日本語",
    "englishName": "Japanese",
    "direction": "ltr",
    "fallback": "en"
  },
  "pack": {
    "version": "1.0.0",
    "author": "Your Name",
    "description": "Optional short description",
    "homepage": "https://example.com",
    "minAppVersion": "1.2.0"
  },
  "strings": {
    "sidebar.downloads": "ダウンロード",
    "threads.images.count": { "other": "{count} 枚の画像" }
  }
}
```

- `schemaVersion`：目前為 `1`，必須是 JSON 整數（`1.0`、`1e0` 或布林值會被拒絕）。
  比 App 支援版本新會被拒絕。
- `language.id`：BCP 47 語言代碼（如 `ja`、`pt-BR`、`zh-Hant`）。
  不得與內建語言（`zh-Hant`、`en`）相同，也不得使用保留字
  `system`、`und`。
- `language.direction`：`ltr` 或 `rtl`（v1 保留此 metadata，
  不保證 RTL 版面鏡像）。
- `language.fallback`：缺字串時改用的語言代碼，省略時預設 `en`。
- `pack.version`：`x.y.z` 格式；`pack.homepage` 只接受 https。
- `strings`：key 與譯文的對照。只翻譯一部分也可以，缺少的 key
  會 fallback；未知 key 會被忽略並警告。

## Key 與佔位符 / Keys and placeholders

- Key 是點號分隔的小寫識別碼（如 `downloads.state.downloading`），
  請勿更改 key 本身，只翻譯值。
- `{count}`、`{name}` 等具名佔位符會在執行時被實際值取代。
  譯文必須保留與英文原文相同的佔位符集合，否則該條會被丟棄並 fallback。
- 字面上的大括號寫成 `{{` 與 `}}`。

## 複數 / Plurals

需要依數量變化的字串，值可以是複數物件，至少必須包含 `other`：

```json
"threads.images.count": { "one": "{count} image", "other": "{count} images" }
```

可用形式：`zero`、`one`、`two`、`few`、`many`、`other`。
App 依語言的 CLDR 整數複數規則自動選形（支援 zh/ja/ko、en/de/fr/es、
ru/pl/cs、ro/he、ar 等多種語言）；未支援的語言一律使用 `other` 形並在匯入時警告。
各複數形式的佔位符必須一致。

## 限制與安全 / Limits and safety

- 檔案上限 2 MB、最多 5000 條、單一譯文最多 2000 字元。
- 譯文不得含控制字元（換行與 tab 除外）或 bidi 覆寫／隔離字元，
  違規的條目會被丟棄並警告，不會拒絕整份語言包。
- Metadata（`language.name`、`language.englishName`、`pack.version`、
  `pack.author`、`pack.description`、`pack.homepage`、`pack.minAppVersion`）
  不得含任何控制字元或 bidi 覆寫／隔離字元，違規會拒絕整份語言包並指出欄位。
- 結構錯誤（不是 JSON、缺 `language.id`、代碼無效、覆蓋內建語言等）
  會拒絕整份語言包，並在匯入時列出原因。
- 匯入的語言包存放在
  `~/Library/Application Support/MediaFetch/Languages/<id>.json`，
  檔名由語言代碼衍生；可在設定中匯出或移除。
