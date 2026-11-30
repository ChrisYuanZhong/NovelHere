# HereBook — Product & Technical Plan

Status: draft 7 (2026-11-28); M4 and M5 built and checked in the simulator (2026-11-29). Still to do on a device: Siri voice and page-turn smoothness (M8). Being built, not built yet: the owner decisions of 2026-11-29 (§0, with the changes in §2, §3, §4.5, §10 and §12): American English throughout, the Scroll page turn in v1, the floating reader top bar, the Recently Read sort, the voice row in 听书 and a device test build.
Revised after three independent reviews and two rounds of owner decisions; §6.2 and §6.7 made exact after the retry rules were implemented and simulated (`HereBookCore`, 865 tests). 2026-11-29: readings taken while building the listening layer added to §4.1 (re-import), §6.2 (保留旧音频), §6.6 (store losses, salvage after a kill), §6.7 rule 5 (is the answer whole) and §6.9 (joins); readings taken while building the first screens added to §2 (re-import question), §3 (one window), §4.1 (misnamed files), §6.6 (reminder not built yet), §6.7 step 5 (本地语音), §6.11 (opening a book to read), §10 (consent, 听书) and §11 (Keychain cleanup); readings taken while building M4 and M5 added to §4.1 (bookmarks), §4.5–4.7 (reader, appearance, search), §6.9 (lock-screen skip, artwork), §6.11 (回到朗读位置), §7 (memory release), §8 (launch, chapters, status), §10 (reader controls, consent), §11 (theme picture), §12 (open gaps) and §15 (Q4).
Toolchain on this Mac: Xcode 27.1, iOS 27.1 SDK, Swift 6.4, simulators iOS 26.2–27.2.

HereBook is a native iOS e-book reader for Chinese books whose main feature is listening: it reads any book aloud with a cloud neural voice (Microsoft Azure TTS, configured by importing the JSON an iReadNote user already has), falls back through a user-ordered list of cloud configs, and finally to on-device voices. Chinese UI, Liquid Glass, as few screens and dependencies as possible.

Legend: **[V]** verified against a primary source or the local SDK; **[U]** unverified. Each [U] is measured in M0 (simulator), deferred to the device-validation milestone, or tolerated either way (§12).

---

## 0. Decisions made by the owner

| Topic | Decision |
|---|---|
| Distribution | Private use first, then the **US / worldwide App Store**; mainland China later. Patents, copyrights and licenses matter (§14). |
| Accounts | Personal Apple ID (already a developer account) and personal GitHub only. No company logins anywhere in this project. |
| iOS | Target the **latest iOS: deployment target 27.0.** |
| Testing | **Simulator first.** Device testing comes later, as its own milestone. |
| Quota | Running out of quota is the user's business, not the app's. The app must **never waste** quota and should show usage, but imposes no budget stops. |
| Cloud fallback | Several cloud configs with a **manual fallback order**, walked only when the current one hits its rate limit or quota (or is rejected). The on-device fallback is separate: it plays when the network is gone and the buffer is empty. |
| Request size | Never one sentence per request. User-selectable up to 1,000 characters; larger is better for quota, smaller is kinder to bad networks. |
| Siri | No numbers in phrases. Short named actions ("Go Back", "Last Chapter"); the step sizes are set in the app. **English is the primary Siri language**; Chinese is implemented too and both must work. |
| Pause | The app must stay resumable long after "Hey Siri, pause" (§7). |
| Languages | English and Chinese interfaces, following the per-app language in iOS Settings. |
| Spoken app name | "Audiobook" in English, "听书" in Chinese ("Hey Siri, Audiobook go back", "继续听书"). |
| On-device voices | List every voice installed on the device, grouped by language, with no quality badge. Send users to Settings to install more, and point to the "Piper – Neural TTS" app. No JSON format for these. |
| Offline audiobooks | Not an export feature: a **proactive long buffer** started from the book list, kept running in the background like a download. |
| Other apps | Nothing is reserved for other apps sharing the key. |
| Spelling (2026-11-29) | All English text is **American English**: code, comments, UI strings and docs (color, behavior, license, canceled, -ize). |
| Scrolling (2026-11-29) | Vertical scrolling moves from v1.x into **v1** as two more page turns, so there is no extra switch: **Scroll (滚动)**, one chapter at a time, and **Scroll (Infinite) (无限滚动)**, the whole book as one continuous scroll; the text runs under the Dynamic Island as in Photos (§4.5). |
| Reader top bar (2026-11-29) | No background, blur or edge effect: the glass buttons (close, bookmark, …) float over the page, as in Photos (§10). |
| Library sort (2026-11-29) | New sort **Recently Read (最近阅读)**, the default (§10). |
| 听书 voice row (2026-11-29) | Tapping the current-voice row opens the voice configurations page (§10). |
| Test build (2026-11-29) | A device-installable test build (IPA) once a good build is made, signed with the owner's personal team, never a company team (§3). |

Rows dated 2026-11-29 are built (test builds 1 and 2) unless the row says otherwise.

---

## 1. Findings that shape the design

1. **Azure's free tier has two limits, and the plan handles both.** A rate limit of 20 requests per 60 s, and a monthly allowance of 0.5 million characters (not 50 million) where each Chinese character counts as 2 and markup inside `<voice>` is counted too **[V]**. That is about 250,000 汉字 ≈ 15 hours of audio a month. Your test book (2.84M characters) is about 169 hours.
   - The rate limit is respected by a client-side limiter (§6.5). The monthly allowance is not policed; it is only displayed (§6.6).
2. **Bad internet can spend quota for nothing.** A request can reach Azure and be counted while its response never arrives. The solution is §6.7: nothing is sent without a network path, a free reachability check precedes any text when the link is unproven, the first text after trouble is one small piece, received audio is kept after a drop, a response that is still arriving is never aborted, losses are counted separately, and there is a cap on losses per hour.
3. **Siri voices: you were right, with one distinction.**
   - The Siri-branded Mandarin voices **Li-mu (李牧) and Yu-shu (语舒)** are listed to third-party apps under Apple identifiers containing `siri_`, and can be used **[V from developer voice dumps and the iOS 27.2 runtime's voice table; device check pending]**. My earlier statement was too broad and is withdrawn.
   - The current assistant voices ("Siri 声音 1–4" in Settings) are not exposed to apps.
   - No public API installs a system voice from inside an app, so HereBook lists what is installed and sends users to Settings for more (§6.8). It also points to the "Piper – Neural TTS" app, whose voices appear in the same system list once installed.
4. **Azure's REST endpoint returns audio only, no sentence timings [V].** Sentence boundaries inside a multi-sentence request are recovered on-device from the pauses in the audio (§6.4). Accuracy at 300 / 700 / 1,000 characters is measured in M0.
5. **Every audio app is suspended within seconds of pausing in the background; what differs is whether it stays resumable.** HereBook treats suspension as certain and makes resume-from-suspended and resume-from-terminated first-class (§7). An optional extended keep-alive exists for parity with apps that stay running.
6. **Starting playback from Siri with the app not running** is supported by API shape (`AudioPlaybackIntent`) but only provable on a device **[U]**.
7. **The iReadNote config format has no official schema.** The `@dyn:` script in your config deletes `&` and `<` from the text; HereBook recognizes that idiom and does proper XML escaping instead. `ratePercent` appears to be an app-side speed slider.
8. **App Store IP review found no blocker outside mainland China.** The mainland storefront is deferred and audio export is not a feature (§14).

---

## 2. Scope

### v1
| Area | Included |
|---|---|
| Formats | TXT, EPUB 2/3 (reflowable), MOBI/AZW3 DRM-free (last milestone; own Swift parser) |
| Library | Import via Files, share sheet ("Open in"), AirDrop; covers, sort (Recently Read by default), search, delete; re-import of an updated file keeps position and audio (chapters are matched by their text hash, §4.1): when an imported book has the same format, title and author as one on the shelf, the app asks "Replace “X” with the new file?" (Replace / Keep Both) |
| Reader | Paged native rendering or vertical scrolling (Scroll and Scroll (Infinite) page turns, by chapter or through the whole book, §4.5), themes/backgrounds, fonts (system + imported), size / spacing / margins, TOC, bookmarks, in-book search, resume |
| Listening | Azure via imported iReadNote JSON; several configs in a manual fallback order; sentence highlight, auto page-follow, tap a sentence → "从这里朗读"; speed; sleep timer; mini and full player; lock screen / AirPods / CarPlay Now Playing controls |
| Buffer | User-set ahead and behind sizes, user-set request size, rate limiter, usage meter, health-aware retry, final fallback to on-device voices with a user-chosen wait |
| Proactive buffering | Long-press a book → buffer ahead (next chapters / whole book) with the cloud voice without listening; keeps running in the background like a download; resumable |
| On-device voices | Every installed voice iOS lists, grouped by language, with preview; guidance to install more in Settings; pointer to the Piper app |
| Siri / Shortcuts | §8 |
| Text rules | Built-in junk skipping and XML escaping from the first listening build; user replacement dictionary (多音字) |
| Config | Import (paste / file), export as iReadNote-compatible JSON, built-in Azure setup form, voice list and 试听 |
| Languages | English and Simplified Chinese UI, following the per-app language setting |
| Privacy & support | Key in Keychain; consent screen before the first cloud request; no analytics; on-device diagnostics log (no book text, no key) |

### v1.x
Generic HTTP TTS configs (non-Azure), QR / deep-link config import, Wi-Fi transfer, 繁简转换, Control Center controls widget, per-book voice and speed, listening statistics, iCloud sync of progress and settings, settings/config backup export, narration/dialog voices, per-punctuation pause control, notes and highlights, more Shortcuts actions.

### Later
Mainland China storefront (§14), HereBook's own downloadable offline voice pack (§6.8), vertical text (竖排), PDF/FB2/CBZ, WebDAV/OPDS, word-level highlight (Azure WebSocket), other providers, CarPlay app, Watch.

### Excluded
Online book sources (书源); audio export; DRM removal; unofficial Edge "read aloud" endpoints; automatic multi-key quota rotation; volume-key page turn; private APIs (including private voice-download calls and `prefs:` URLs); other iReadNote JSON kinds and `.itts` archives (encrypted).

---

## 3. Platform and project decisions

| Decision | Choice | Why |
|---|---|---|
| Deployment target | **iOS 27.0** | Owner's decision. One code path: `LongRunningIntent`, `allowedExecutionTargets`, the new audio-session lifecycle notifications, throwing `playAudio()`, AppIntentsTesting, UIScene lifecycle. |
| Signing | Personal Apple developer team; bundle ID and App Store name reserved under it at project creation. Once a good build is made, a device-installable test build (IPA) is exported, signed with the personal team, never a company team (2026-11-29; test builds 1 and 2 made) | Owner's instruction. |
| Devices | iPhone first; adaptive layout also runs on iPad, in one window (`UIApplicationSupportsMultipleScenes` = NO: the reader, full player and onboarding are app-wide routes) | Simplicity. |
| UI | SwiftUI; UIKit only for the paged text renderer | Standard components supply the glass. |
| Language mode | Swift 6 (changed from the template's 5); MainActor default isolation in the app target; core package nonisolated | Pipeline code lives in actors. |
| Structure | One app target + one local package `HereBookCore` (UI-free: formats, text pipeline, config codec, Azure client, limiter, usage ledger, scheduler, retry, audio index). All App Intents in the app target. | Core is testable with `swift test` on macOS, including deterministic network simulation. |
| Storage | GRDB (SQLite, WAL), MIT | Concurrent UI reads while the audio pipeline writes. |
| Dependencies | GRDB, ZIPFoundation (both MIT). XML/HTML via system libxml2. No GPL/LGPL code, no UI libraries, no Azure Speech SDK in the app. | Minimal and license-clean. |
| Networking | `https://` only | App Transport Security. |
| Localization | American English (development language) and Simplified Chinese, both complete, via String Catalogs. The app follows iOS's per-app language setting (设置 → HereBook → 语言), which appears once two localizations ship. Code, comments and docs use American spelling too (2026-11-29). | Owner's decision. |

---

## 4. Books: formats, text model, reader

### 4.1 One internal model
Every format is converted at import into chapters of **normalized plain text + style runs + image attachments**. Reader, TTS, search and bookmarks all work on this model.

- **Position** = `(bookID, chapterIndex, utf16Offset)` into the chapter's display text, stored with a chapter text hash. Page numbers and sentence indices are derived, never stored.
- **Re-import** matches old and new chapters by text hash only: chapters whose hash is unique on both sides are anchors, and only the longest run of anchors in order is kept; inside each gap, equal hashes are matched from both ends, and a gap with as many chapters on both sides is paired in order (a chapter edited in place). Positions, bookmarks and stored audio of matched chapters move with them in one transaction. Resume looks the chapter up by the stored text hash when the stored index no longer holds it (same offset), else starts that chapter, or the first chapter to listen. Chapters that swapped places, or a TXT split anew by other chapter rules, keep their rows at the old index.
  - Bookmarks are found by the same rule as the reading position. A bookmark whose chapter is gone and whose text is in no chapter is left out of the list, but its row is kept. Two bookmarks are at the same place when chapter and UTF-16 offset match.
- **Format** is told by content, except that a file named `.epub` that is not a ZIP holding an EPUB container is refused as damaged ("文件已损坏。"), never read as TXT. A failed download saved as `.epub` would otherwise become a TXT book of HTML.
- **Sentence splitter**: our own deterministic punctuation splitter (breaks after 。！？!?…… and newline; absorbs closing quotes/brackets; merges fragments under ~8 characters; splits sentences over ~150 characters at ，、：；). Not `NLTokenizer`, whose output can change between OS versions.

### 4.2 TXT
- Encoding: BOM → strict UTF-8 validation → `NSString.stringEncoding(for:…)` on a sample with GB18030 / Big5 / UTF-16 suggested → default GB18030, manual override.
- Transcode once to normalized UTF-8, memory-map, index chapters by offset, load one chapter at a time.
- Chapter detection: our own default regex list (第X章/回/卷/节…, 序章, 楔子, 番外, 后记…), user-editable with live TOC preview; title-less stretches are split by size.

### 4.3 EPUB 2/3
- ZIPFoundation reading entries **in memory by exact name** (the test book's internal names are 130-character strings of `*` and `:`); percent-decode hrefs.
- Own small parser: `container.xml` → OPF manifest/spine → nav.xhtml or NCX (nested TOC).
- Content documents: libxml2 **XML parser first** (recover mode, no network, no external entities), HTML parser only if that yields no body. Keep headings, paragraphs, emphasis, images (incl. WebP), line breaks; ignore publisher CSS beyond basic semantics.
- Front matter (cover, 制作说明, copyright pages) is flagged so listening can skip it.
- Fixed-layout or heavily styled books get a "简化排版" notice. DRM (`encryption.xml` beyond standard font obfuscation, `rights.xml`) → "此书受 DRM 保护，无法打开".

### 4.4 MOBI / AZW3 (last v1 milestone)
- A **pure-Swift PalmDB / MOBI / KF8 reader written from public format documentation only** (not from LGPL/GPL source), bounds-checked and fuzzed, feeding the same HTML converter. No libmobi in the binary.
- DRM check before parsing; KFX/Topaz refused as unsupported. Described as "DRM-free MOBI/AZW3 files"; "Kindle" never appears in the app name, subtitle, keywords or document-type names.

### 4.5 Reader rendering
- **First listening build**: a plain per-chapter scrolling text view (`UITextView`) with sentence highlight and tap-to-read. Enough to listen, and it kept the paginator off the critical path. The paged reader replaced it in M4.
- **Paged reader** (M4, built): CoreText — paginate with `CTFramesetter` + `CTFrameGetVisibleStringRange` off the main thread; cache page ranges per (chapter, font, size, spacing, insets, view size); highlight rects from `CTLine` offsets. `UIPageViewController` with ~3 live pages.
- **Page turns**: Slide (default), Curl, No Animation (无; in English "None" already names 向后保留's 不保留) Scroll (滚动) and Scroll (Infinite) (无限滚动), below.
- **Re-layout**: only a re-layout after a size, font, margin or rotation change re-anchors, starting the page at the line the reader was on. Opening the book, a contents entry, a bookmark, a search hit and following the voice all lay the chapter out from its start, so page breaks do not depend on how the reader arrived; the place may then sit mid-page rather than on the first line.
- **Scroll (滚动) and Scroll (Infinite) (无限滚动)** (decided 2026-11-29): two page-turn options beside Slide, Curl and No Animation, with no extra switch. Scroll moves through one chapter at a time; Scroll (Infinite) joins all chapters into one continuous scroll through the whole book. That scroll lays out only the chapters near the reading place, never the whole book, so it costs about as much as one chapter.
  - The text runs under the Dynamic Island and status-bar area, as in Photos. The start of a chapter, and of the book, leaves room so its first line is not under the island.
- **Language**: a book with no language (TXT import stores none) is judged per chapter from a 2,000-scalar sample: Chinese when Han characters are at least half of the letters and kana and hangul are rare. Simplified or traditional is decided by a fixed list of 40 common character pairs, not `NLLanguageRecognizer`. The codes `chi`, `zho` and `cn` are read as Chinese.
- **System font**: for a Chinese book the "system" font choice is PingFang SC or TC, not the UI system font, so “ ” and …… take their CJK forms. PingFang's taller lines give about 10% fewer lines per page at the same size.
- **Justification is capped**: a line that CoreText would spread by more than 0.15 em between characters (a digit run or 白…… that cannot fit) is left ragged at its natural spacing. Digit runs are not broken and punctuation is not compressed.
- Selection in v1: long-press selects the sentence or paragraph → 从这里朗读 / 拷贝 / 书签 / 查询.

### 4.6 Appearance
- Options: themes (纸张, 羊皮纸, 护眼绿, 深色, 纯黑, custom color or picture), font family (system list, font picker, imported TTF/OTF), size, line/paragraph spacing, margins, indent, justification, keep-screen-on while reading, page turn. Only system or OFL-licensed fonts are bundled.
- Defaults, chosen for Chinese text:

| Setting | Default | Range |
|---|---|---|
| Size | 19 pt | 12–40 pt |
| Line spacing | 0.45 em | 0–1.5 em |
| Paragraph spacing | 0.75 em | 0–2 em |
| Margins | 20 pt | 8–64 pt |
| First-line indent | on, 2 em | on / off |
| Justified | on | on / off |
| Keep screen on | off | on / off |
| Page turn | Slide | §4.5 |

- Reading text is set at the appearance's size and does not scale with Dynamic Type, which applies to the controls only (§10). Bold Text (iOS accessibility setting) sets the body one weight heavier: PingFang Medium, SF Medium, or the family's next weight or bold.
- Theme palettes:

| Theme | Background | Text | Sentence highlight |
|---|---|---|---|
| 纸张 | #F7F3EA | #1F1F1F | yellow, 35% |
| 羊皮纸 | #EEDFC2 | #3B2F22 | yellow, 35% |
| 护眼绿 | #CCE8CF | #1F3322 | yellow, 35% |
| 深色 | #1C1C1E | #CFCFD4 | yellow, 33% |
| 纯黑 | #000000 | #A6A6AB | yellow, 28% |

- **Sentence highlight**: each theme's highlight is an opaque tint chosen so the text keeps at least 4.5:1 against it; a mid-tone custom color gets a deep yellow. Under Increase Contrast or Differentiate Without Color the sentence being read is also underlined in the text color.
- **Page footer** (chapter title and page number): the least fade of the text color that reaches 4.5:1 (about 0.59–0.72 by theme); the full text color under Increase Contrast.
- **Custom color and picture themes** get dark or light text from the background's luminance (threshold 0.179). Custom-color text falls back to pure black or white where it would be below 4.5:1 (WCAG AA). While the color picker is dragged, the page takes the latest color at most every 100 ms.
- **Picture themes**: the picture is stored as a JPEG of at most 2732 px on the long side, with its average color (§11). Pages are drawn under a veil of the theme color, the least that reaches 4.5:1 on 98% of the picture, so a busy, bright picture looks washed out.
- **Imported fonts**: only `.ttf`, `.otf`, `.ttc` and `.otc` files are accepted; anything else is refused as not a font. Duplicates are judged by PostScript name. Removing one face of a collection removes the file and all its faces.

### 4.7 In-book search
- Search stops after 1,000 hits and says there may be more.
- Case and width folding covers Latin letters (ASCII, full-width, Latin-1 and Latin Extended-A/B where lower-casing stays one UTF-16 unit) and digits only; full-width punctuation is not folded to ASCII.
- Hits are shown in batches of at most 100 per 100 ms. The final status (finished, or stopped at the cap) appears once the last hits are shown.

---

## 5. TTS configuration (iReadNote-compatible)

### 5.1 Import and export
- Sources in v1: paste JSON, or pick a `.json` file. All parsing is local; the key goes only to the TTS host.
- Accept a single object or an array; require `_ClassName == "JxdAdvCustomTTS"`; tolerate string-or-number values and both key generations (`method` | `forGetMethod`).
- The import screen shows the destination host and voice and asks for confirmation.
- **Export** as iReadNote-compatible JSON: the original object is kept verbatim (unknown keys included) and re-emitted with only edited fields changed; secrets are re-inserted only on explicit export. A round-trip test guards this.
- Secrets live in the Keychain (accessible after first unlock, so locked-screen playback can read them).
- Written from files users export and public descriptions only; nothing is copied from the other app or from third-party generators (§14).

### 5.2 What v1 understands
The **Azure shape**: one `ttsHandles` entry, URL `https://{region}.tts.speech.microsoft.com/cognitiveservices/v1` (or the `*.azure.cn` equivalent), `parser.playData == "ResponseData"`, SSML template with `%@content&` / `%@` / `%@voiceName&`, optional `voiceList`.
- Parsed into the native Azure provider: region, key, output format, voice, style, pitch.
- `@dyn:`: only the sanitizer idiom in your config is recognized (and replaced by real XML escaping).
- `maxWordCount` (yours: 700) becomes that config's default request size (§6.2).
- `ratePercent` is not applied by default. 0.5 is treated as normal speed (1.0x); an optional "沿用原语速" on import maps 0 → 0.5x, 0.5 → 1.0x, 1 → 2.0x (so your 0.66 ≈ 1.25x).
- Anything else (non-Azure hosts, multi-step handles, `@json:` parsers, web view, login, WebSocket) is **saved but marked "暂不支持"** with the reason; generic HTTP configs come in v1.x.

### 5.3 Native Azure provider
- Always XML-escapes (`&amp; &lt; &gt;`) and strips XML-illegal control characters.
- Sends only the markup the config asks for. `<speak>` and `<voice>` are free; a style or pitch wrapper is counted on every request, which is one reason larger requests are cheaper.
- Never sends a piece with no letters or digits; a 200 with a near-empty body is a failed piece.
- **Streams the response** to a temp file so progress is observable.
- Fetches the voice list for a picker, validation and 试听.
- Per-config limits are two editable numbers: requests per minute (default 20, of which HereBook uses 18) and monthly allowance (default 500,000; used only for the usage display). A **tier** field (free F0 / paid S0 / unknown, default unknown) tells the retry logic whether a monthly quota exists (§6.7); the API cannot report it.
- Streaming playback supports MP3 output formats only in v1; other formats are marked 暂不支持.
- A built-in "Azure 快速配置" form (region + key + voice) creates the same provider without JSON.

### 5.4 Several configs and the fallback order
- 设置 → 语音配置 holds any number of cloud configs in a **user-ordered list**; the top one is primary. Each can be tested, reordered, disabled.
- **The online list is walked only for reasons that belong to a config**: its rate limit is hit and the buffer will not last the cooldown, its quota is exhausted or suspected, its key is rejected, or it is misconfigured. Playback then moves down one entry, and back up at a paragraph boundary once the higher config answers a probe (§6.7 limits how far ahead the lower config buys meanwhile).
- **Network trouble never walks the list.** When requests fail in transport (offline, weak link, captive portal), HereBook sends no text at all until a free reachability check on the current config passes (§6.7); trying the others would spend requests for the same outcome.
- **The on-device voice is a separate fallback, not a list entry.** It is what plays when the buffer is empty and no cloud audio can be had in time, after the "wait before local voice" time (§6.7).
- This is presented as a reliability feature. It is not described or automated as a way to multiply free quota (§14).

### 5.5 Voice fingerprint
Stored audio is tagged with **service family + voice + style + pitch + output format** — never the key, region or host. Rotating a key or moving regions keeps all audio. (Your key was shared in this chat and sits in a local gitignored fixture; rotate it after development.)

---

## 6. Listening pipeline: buffer, limits, retry

Units: at 1.0x a zh-CN neural voice speaks about 280 汉字/min (0.214 s per character) **[U — calibrated per voice at runtime]**. **Measured in M0 spike a** (`docs/spikes/azure-measurements.md`; six requests, one network, so seeds rather than constants): this voice speaks 0.200 s per character (~300 per minute) plus ~0.84 s of padding per request; a piece of n characters completes in about 0.2 s + 0.0085 s × n (plan with 0.5 s + 0.010 s × n), first audio after 0.13–0.52 s on a warm connection; responses are streamed 24–57× faster than playback; the MP3 is constant bit rate at exactly 6,000 bytes per second. The owner's key is on the free tier (F0, confirmed by the owner), yet it accepted 30 requests in 6 s with no 429. The documented 20 per 60 s is therefore enforced more loosely than stated, or not as a short-window limit; the limiter stays at 18 per rolling 60 s, and a real 429 has still not been observed **[U]**.

### 6.1 Arithmetic (Azure F0)

| Quantity | Value |
|---|---|
| Rate limit | 20 requests per 60 s, not adjustable on F0 |
| Monthly allowance | 500,000 counted = ~250,000 汉字 = ~14.9 h audio |
| One sentence per request (~25 汉字) | ~11 req/min at 1x, ~22 at 2x → not viable, and never done |
| 300-character request | ~64 s audio, ~390 KB MP3; ~0.9 req/min at 1x, ~2.8 at 3x |
| 700-character request (your config) | ~150 s audio, ~900 KB; ~0.4 req/min at 1x |
| 1,000-character request (maximum) | ~214 s audio, ~1.3 MB |
| 10 minutes of ahead buffer | 1.1% of the month × playback speed |
| Filling 10 minutes from empty | ~25–30 s with sequential 700-character requests (measured latency) |
| Storage (24 kHz / 48 kbps MP3) | 21.6 MB per hour, ~1.29 KB per character |
| 天才俱乐部 whole book | ~169 h, ~3.7 GB, ~5.7M counted characters |

Playback needs about 0.3–3 requests per minute, so the 20/60 s limit leaves a wide margin for retries and downloads. The limiter keeps those safe.

### 6.2 Request size, pieces and the coverage map
- **每次请求字数**: user setting, 50–1,000 characters, default from the config's `maxWordCount` (300 if absent). This is the steady-state size. A **piece** is one request: consecutive whole sentences, paragraph-aligned where possible, never above the setting.
- The size is reduced automatically only where a big request would hurt: the first pieces after a cold start or seek (so audio starts quickly), and while the link is doubtful (§6.7). It ramps back to the setting.
- **Coverage map**: for each (chapter, voice fingerprint) the index records which character ranges are covered by which stored pieces, with a hash of each sentence's TTS text. Lookup is "is this sentence covered by a valid piece". Playback and proactive buffering accept any covering set; the planner only ever synthesizes **holes**.
  - Consequences: a cold-start piece, a recovery piece and a bulk download never buy the same text twice; changing the request size, the splitter or the app version invalidates nothing.
  - A piece becomes invalid only if the TTS text of its sentences changes (a replacement-rule edit) or the voice changes. Before such a change takes effect, HereBook shows how much stored audio it invalidates and offers "保留旧音频": the old pieces stay on disk and serve again if the change is undone, while changed sentences are bought again as they are listened to. (Playing the old audio for the changed sentences is not done; it would need per-chapter rule snapshots.)
- **Cold start / seek into a hole — buy in proportion to how long you stay**: pieces start exactly at the target sentence.
  - At once (after the debounce): one piece worth ~12 s of listening at the current speed (~60 characters at 1x, ~120 at 2x). If whole sentences leave it under half that size it takes the next sentence too. Whenever less is queued than 2 s plus a first piece's latency, another first piece is requested.
  - After 3 s of playback at the new place: a second piece of ≤ 150 characters at 1x, growing with speed to 300 at 2x and above, sized so its expected latency fits inside the audio already queued minus a 2 s margin.
  - After that the ahead target grows as 4 × the time you have stayed, reaching the 5-minute figure of §6.3 at about 75 s. While the target grows, one piece is at most half the target. Synthesis runs 24–57× faster than playback (measured), so nothing audible is lost.
  - An abandoned seek costs ~160 counted characters at 3 s and ~1,200 at 20 s (simulated), instead of ~2,900–4,700. The same rule applies after a voice switch.
- **Seek debounce**: no request until the target has been stable for ~600 ms (1.5 s after three seeks within 10 s); superseded requests not yet sent are dropped. Five quick "下一章" presses cause at most one request.
- **A run of seeks** (the third within 10 s): first pieces are ≤ 100 characters and start at least 4 s apart. Every request in the 60 s after a seek shares a budget of 15 starts per minute, first pieces first, so the limiter always keeps 3 starts free; second and later pieces wait when the budget is full. Simulated: 20 seeks 3 s apart buy ~2,100 counted characters at 1x, ~3,700 at 2x, ~3,300 at 3x. The "wait before local voice" runs from the seek, so after a long run of seeks the on-device voice may speak the first sentence at the final position.
- **Back-fill on demand**: the sentences before a seek point (a run the size of a first piece) are bought only when "上一句" is first pressed there (about 0.5 s on a healthy link). When the behind setting is 本章 / 全部保留 they are bought at download priority once playback has stayed 3 s.

### 6.3 Buffer model (user-configurable)
- **向前缓冲 (ahead)**: 2 / 5 / **10** / 20 / 30 / 60 minutes of listening at the current speed. Each option shows what it uses ("每次定位约使用 x% 月额度").
  - To avoid buying audio you never hear, after a seek or cold start the target grows with the time you stay (§6.2) and is held to the first **5 minutes** until playback has run for ~75 s; the rest follows at download priority.
- **向后保留 (behind)**: 0 / 5 / **15** / 30 minutes (audio minutes at 1x) / 本章 / 全部保留. "全部保留" pins what you have heard, building the audiobook as you listen.
- **Resume reserve**: the next few minutes from each recent book's resume position are never evicted, so pressing play (or a Siri cold start) almost always begins from stored cloud audio.
- **Size cap** for unpinned audio (default 500 MB ≈ 23 h, least-recently-played first). Pinned audio is exempt and listed in storage management.
- Low Data Mode limits ahead to 5 minutes. Downloads default to Wi-Fi only.
- Named thresholds: `lowWater` = 60 s buffered, `urgent` = 30 s, `grace` = the "wait before local voice" setting.
- In flight while `healthy`: 1 playback request at steady state, 2 when below `lowWater` or refilling a deficit over 2 minutes, +1 for an interactive (seek / cold start) request. In every other health state: 1 (§6.7).

### 6.4 Sentence timing inside a piece
Needed for highlight, previous/next sentence, exact resume and voice switching.
1. A streaming analysis pass over the decoded audio finds silence runs (no full-piece PCM is held).
2. One monotonic alignment (dynamic programming) assigns the piece's N−1 sentence boundaries to silence runs, using character-proportional estimates as the prior, favoring longer silences and sentence-final punctuation. Each boundary gets a confidence.
3. **Audio is only ever entered at a detected silence** (≥ 120 ms, with a short fade-in), never at a bare estimate. Sentences separated by a low-confidence boundary merge into one skip/highlight unit.
4. Offsets and confidences are stored with the piece.

**M0 gate**: on ~2,000 characters of the test book at 300, 700 and 1,000 characters per request, compare against real `SentenceBoundary` events obtained once through Azure's Speech SDK on the Mac (spike only, not shipped). Pass = ≥ 95% of boundaries within ±200 ms at your request size. If it fails: (1) add one `<mstts:silence type="Sentenceboundary-exact">` element per request, which makes sentence pauses a fixed detectable length (its cost shrinks as requests grow: ~4% at 700 characters); (2) only if that also fails, a WebSocket backend with real boundary events moves into v1.

### 6.5 Rate limiter (per subscription key)
- **Sliding-window log**: at most **18** request starts in any rolling 60 s, minimum spacing 1 s. The margin of 2 is for clock and window-boundary error only (a sliding window is safe whether Azure counts fixed or sliding windows **[U]**); nothing is reserved for other apps using the same key.
- Two classes: **playback** (including interactive) before **downloads** (proactive buffering and the far part of the ahead buffer). Downloads may use at most 12 of the 18 slots, at most 2 in flight (1 while audio is playing), and yield when a playback request has waited 5 s.
- A slot is consumed when a request is sent and refunded only when the request was never sent (table in §6.7). Reachability checks carry no key and are outside the limiter; a voice-list fetch with the key takes a slot.

### 6.6 Usage ledger (information, not enforcement)
- Per key and month: counted characters (Han ideographs ×2; every other character inside `<voice>`, including spaces, newlines, punctuation and markup, ×1) are reserved when a request is sent. Each request ends with three figures: reserved, received (sentences whose audio was kept) and lost. Losses are shown as **"已发送未收到音频"** and are what §6.7's cap reads; the record survives restarts, and so do each host's loss gap level and size ceiling (§6.7 rule 4). Requests that were never sent release their reservation.
  - Audio the network delivered whole but the device's store could not keep counts as lost in the totals, but not in the persisted loss record: rule 6 and the next launch's careful start are about the link.
  - After a kill, what the relaunch salvages from unfinished pieces is credited back from lost to received (counted under the first config, in the user's order, with that piece's voice). The careful start the launch seeded before the salvage ran is kept: one conservative start (a check and pieces of at most 80 characters, for up to 10 minutes) after a kill.
- The counter errs high until the portal comparison (M0 spike i): it also counts kana, hangul and full-width punctuation twice.
- Shown in 听书 as a meter (已用 / 约剩余小时数) and in the download estimate sheet. An optional reminder at a user-chosen percentage is off by default (not built yet: the setting is stored, no screen offers it; it comes with the M6 estimate sheet).
- **Nothing is blocked by the ledger.** Whether quota remains is decided only by the server's answers (§6.7).
- Month keyed in UTC with a user-settable reset day; a "校准用量" field takes the figure from the Azure portal, since the key may also be used elsewhere.

### 6.7 Health states and retry

Two owner rules shape this section: **nothing is retried while there is no internet**, and **a retry is designed as something that can cost quota**. Azure has no resume and no idempotency: every request that carries text buys that text again.

#### What an attempt costs

Classification reads `URLSessionTaskMetrics` (delivered before the task completes), not just the error code, because one code can mean opposite things: a timeout while connecting sent nothing, a timeout after the body left may have been synthesized.

| Outcome | How it is recognized | Characters counted | Treated as |
|---|---|---|---|
| Never sent | no path (`-1009`), DNS, connection or TLS failure, or any failure whose metrics show the request never started | no | free; limiter slot refunded; no loss back-off (repeated rounds of passed check and unsent text follow rule 2's failed-check schedule) |
| Not fully sent | request started, body not completely written | no | free in characters; slot kept |
| Reachability check (no key, no text) | — | no: nothing identifies a key to count against | free; outside the limiter |
| 400 / 401 / 403 / 415 / 429 / 5xx | status received | no: Azure bills "successfully processed" requests (inferred from its billing note) **[U]** | free in characters; slot kept |
| Possibly sent | body fully written, then timeout, connection lost or our own cancel, no response | assumed the whole request **[U]** | **loss**, whole request |
| Response started, then dropped | 200 received, stream ends early | assumed the whole request **[U]** | **loss** for the sentences not recovered |
| 200, but silent or far too short | under ~0.5 s, or no sample above −50 dBFS | yes, in full (documented) | **loss**; never re-sent to the same voice; the range goes to the next config or the on-device voice |
| 200, complete | — | yes | used |

Sizes below are in characters of text. A piece of n Chinese characters counts about 2n plus markup: 80 → ~200, 700 → ~1,440, 1,000 → ~2,040.

#### States (per config, except `offline`)

| State | Entered on | Behavior |
|---|---|---|
| `healthy` | — | Normal scheduling at the user's request size, subject to rule 2's pre-flight check. A change of network keeps the state, owes a check and starts a new session. |
| `offline` (all configs) | the path monitor reports `.unsatisfied` | **Nothing is sent**: no text, no checks, no timers. Responses still delivering bytes are left alone. A path appearing leads to `degraded`. An `offline` spell under 5 s in which no request failed restores the previous state and size after one passed check. |
| `degraded` | a loss, a failed check, a TLS failure on a config that has worked before (captive portal, interception, wrong clock), or leaving `offline` | **No text is sent** until a reachability check passes (rule 2). Then one small piece (rule 3). One request in flight. The online list is not walked. |
| `recovering` | the first successful text request after `degraded` (never a check) | Piece size grows 80 → 150 → 300 → 600 → the user's size on clean successes, up to the size ceiling (rule 4), and drops to 80 on a loss. One request in flight. A clean success at the user's size leads to `healthy`. |
| `serverTrouble` | 5xx on a text request or on a check | Pieces ≤ 80, spaced 15, 30, 60, 120, 300 s, each preceded by a check as in every state but `healthy`. A 5xx on the check steps the spacing and no text is sent. The online list is not walked. |
| `rateLimited` | 429 | A 429 costs no characters, but each probe is a request. Probes are real pieces of ≤ 80 characters. Wait before the next one: (a) if more than one request was in flight, go to one in flight for 10 minutes and retry after 2 s; (b) if the limiter's log shows the per-minute limit was reachable (HereBook's own starts in the last minute are at least 9 of the 18), wait until the oldest send is 60 s old, plus 2 s; (c) otherwise treat it as server capacity: 30, 60, 120, 240, 240 s (±20%). `Retry-After` or a wait stated in the body wins if present (neither has been seen on this host), with a floor of 30 s and a cap of 1 hour. A probe is a real piece, so it waits until the buffer wants audio. Probing is deadline-aware (the earlier of the schedule and "shortly before the buffer runs out", never under 30 s except case a). If the buffer will not last the wait, playback moves down the online list (§5.4). While the on-device voice is audibly playing because of a rate limit (not a quota state), the top usable config is probed once per 60 s. |
| `quotaSuspected` | 429 on ≥ 4 consecutive probes spanning ≥ 10 min, on a config whose tier is F0 or unknown | Move down the fallback order. UI: "本月免费额度可能已用完，或服务繁忙". Probe (≤ 80 characters) every 5 min for an hour, then every 30 min for 6 hours, then only when the user starts playback or taps retry, plus once a day and on the reset day. First 200 → `healthy`. Never entered for a config marked S0 (no monthly quota: persistent 429 stays `rateLimited`). |
| `quotaExhausted` | a 429 or 403 whose body mentions quota or a replenish time (not expected on this host: Microsoft documents a plain 429 for both rate and quota, and error bodies seen so far are empty **[U]**) | As above; a stated time sets the next probe. |
| `authFailed` | 401 on a text request (never the check's 401), or a 403 without quota wording | Move down the fallback order; "密钥或区域无效" with a link to the config. Tried again after the config is edited or on the retry tap, not on a play command. |
| `configError` | malformed URL, ATS refusal, an undocumented status such as 404, or a TLS failure (on a text request or a check) — each only on a config that has **never** succeeded | Move down the fallback order; shown on the config, with "检查网络后重试" because a captive portal looks the same on a first import. Tried again after the config is edited or on the retry tap. |
| piece error | 400 / 415 for one piece, or an undocumented status on a config that has worked | Re-sanitize and retry once; then mark that range for the next config so the queue is never blocked. A silent 200 is not a piece error and is not retried. |

#### The rules

**Rule 1 — no internet, no requests.**
- `offline` means exactly: the latest update from one started, default `NWPathMonitor` has status `.unsatisfied`. `.requiresConnection` is not offline (a connection attempt is what brings such a path up); it goes to rule 2. Interface lists, "expensive", "constrained" and link quality never decide `offline`; Low Data Mode and Wi-Fi-only are enforced on the request itself, which then fails locally and sends nothing.
- The report is trusted in one direction only: "no path" stops everything; "path available" proves nothing and leads to rule 2.
- Guard against a stale report: the monitor is re-created on every resume from suspension, return to foreground and play command, which sends nothing. A retry tap or any playback command (play, resume, skip, seek, from the app, lock screen, headphones or Siri) forces one check even when the report says no path; with truly no path iOS refuses it before a packet leaves. If that forced check passes, the "no path" report is ignored until the monitor reports something different or iOS itself refuses a request for lack of a path. A monitor that has not reported yet counts as unproven (a check is owed), and the last reported network is remembered, so a change seen through a new monitor still counts as a change.
- The monitor sits behind a protocol with a fake for tests. The simulator's monitor can stick on "no path", so in simulator builds `.unsatisfied` is treated as `degraded`.
- The first network use after install is always attempted, so a system network-permission prompt can appear. When iOS gives a reason (cellular data off for HereBook, wireless data not permitted), the UI says so and links to Settings.

**Rule 2 — a free check comes before text whenever the link is unproven.**
- **The check**: an HTTPS `GET` (not `HEAD`) to the config's own host with no key and no text; for Azure `/cognitiveservices/voices/list`. Measured: `401`, empty body, ~85 ms; 40 in 1.4 s were not throttled. It passes on any HTTP status below 500 other than 429. A 5xx leads to `serverTrouble`; a 429 or a certificate failure is a failed check (a certificate failure on a config that has never succeeded is `configError`). Its result is never read as a verdict on the key. Microsoft documents no such endpoint, so the behavior is re-verified in device validation **[U]**. A pass means the host answers, not that a full response will arrive; rules 3–6 cover that.
- **When it is required**: (a) always in `degraded`; (b) in any state, before a text request when no byte has arrived from the host in the last 10 s on the session new requests use (bytes of a response finishing on an old network do not count; at steady state requests are 1–2 minutes apart, so nearly every request gets one; it adds ~0.1 s); (c) after a resume from suspension and on a cold start. A failed check moves to `degraded` with **no loss recorded**.
- **A slow check is a warning**: if its round trip is over three times the running median (over 500 ms until three round trips have been measured), a link at full size starts its next text request at the small-piece ladder **[U: thresholds need device data]**. The round trip is request start to response start, without connection set-up.
- **Connection**: on entering `degraded` or leaving `offline` the URLSession is retired (responses still arriving finish) and a new one is created. The check and the text request after it run on that same new session, so the check proves DNS, TCP and TLS from scratch and the text request reuses the connection it opened. Timeouts: 8 s to connect, 3 s for the answer on an open connection; a timed-out check does not tear the session down.
- **A passed check is valid for 5 s.** If nothing forbids a text request, the piece is sent at once. If rule 4 or rule 6 forbids one, checks stop and exactly one check is scheduled for the moment the gate opens, followed at once by the piece.
- **Schedule of failed-check retries in `degraded`**: at once on a trigger. Otherwise, while the on-device voice is playing or under 1 min is buffered: every 5 s for 30 s, every 10 s until 2 min, every 30 s until 10 min, then every 60 s. With more buffered: 10–30 s, then the same decay. Each interval runs from the end of the previous check. A trigger restarts the sequence.
- **When checks run at all**: only while audio is needed — playing, waiting for network (below), or an unfinished buffering job exists (jobs with nothing playing use 30 s, then 60 s). Never while paused by the user or with the buffer at its target.
- **Triggers**: path change, return to foreground, any playback command, any success on the same host, the retry tap. A trigger starts a check, never a text request.

**Rule 3 — the first text after trouble is small and useful.** One piece of ≤ 80 characters ending at a sentence end, for the sentences playback needs next (the buffer frontier, or just ahead of the on-device voice), and no larger than what the last response actually delivered: one sentence when it delivered nothing (a request canceled because its network went away does not count as delivering nothing). It is audio that gets played, not a test. Exactly one request is in flight in every state except `healthy`; this overrides the cold-start ramp and the in-flight numbers of §6.2–6.3.

**Rule 4 — a loss lowers the size ceiling and slows the next text request.**
- **Size ceiling**: after losing a piece of size S the ceiling is max(80, S/2) for 10 minutes, and the next piece is ≤ 80. The ladder 80 → 150 → 300 → … climbs only to the ceiling; the ceiling rises one step per three clean successes at it. If a piece above 80 is lost again before the user's size has been reached, the new, lower ceiling stays for its full 10 minutes without rising, so a link that carries small pieces and cuts larger ones is not asked for the failing size every three pieces. A *clean success* is a complete response delivered faster than playback. A request that was sent before a loss and completes after it is stored and counted and changes nothing else.
- **Gap**: after a loss at the smallest size (the check passes but the audio does not arrive), the minimum wait before the next text request is 15, 60, 300, 900, then 1,800 s for consecutive such losses. "Smallest size" is judged by the piece sent (≤ 80 characters). Any clean success opens the current gap; the level steps back one per clean success of a full small piece (80 characters, or the user's size if smaller). Passed checks do not shorten it. Level and ceiling survive an app restart.
- **One early attempt** (the ladder position is kept) is granted, at most once per 60 s, by: `offline` → path available, a change of network (Wi-Fi ↔ cellular, a different Wi-Fi network, VPN up or down), a playback command, the retry tap, a return to foreground, or three consecutive checks faster than twice the healthy median **[U]**. Each early attempt risks at most ~200 counted characters. The 60 s run from the attempt. An early attempt whose check fails is used up. A lost early attempt restarts the gap of the same level and never ends it sooner. It opens this rule's gap only, not strict mode's 5 minutes (rule 6).
- A request canceled because its network went away (rule 5) counts for rule 6 but not as a consecutive loss here.

**Rule 5 — the same text is not bought twice.**
- **A response is played through from its start while it is still arriving** (one streaming MP3 parser and decoder per response). A slow response therefore serves the urgent sentences itself, and no second request is sent alongside it. Highlight and skip inside an unfinished response use estimates and are finalized by §6.4 when it ends.
- **After a mid-transfer drop** the received part is aligned on its own and kept up to its last high-confidence sentence boundary. Only the sentences after it are requested again, under rule 3.
- **Is the answer whole?** Independently of the transport (a chunked HTTP/1.x answer cut on a chunk boundary looks complete), a 2xx whose audio ends in under 0.5 s of silence counts as a drop. Measured on the spike files (one voice, zh-CN-XiaoxiaoMultilingualNeural at default rate): whole answers end in 0.62–1.30 s of silence; 3.8% of simulated cuts still end in ≥ 0.5 s and are judged whole. Re-checked per voice in M8.
- A device store that cannot write publishes the cloud as unavailable: the on-device voice speaks at once, without the grace, until a free-space check passes. Nothing is bought that cannot be kept.
- A response that is still delivering bytes is never aborted. Idle timeout is 10 s with **no fixed total timeout**.
- **Network changes**: each URLSession belongs to one network epoch. When the primary interface changes, new requests use a new session and the old one finishes its running responses. A request on the old session is canceled only if the interface it started on is gone from the path **and** it has received nothing for 3 s; otherwise it is left to the idle timeout. A path update that leaves the primary interface unchanged cancels nothing.
- A range that is in flight counts as covered for every planner (playback, far-ahead, buffering jobs).
- URLSession never retries the POST by itself.

**Rule 6 — a cap on losses (waste governor).** A backstop on top of rules 3–4. Losses are summed in counted characters over a rolling hour.
- Above **3,000**: careful mode — pieces ≤ 150, far-ahead buffering and buffering jobs paused, also when nothing is playing (the mode then ends when the losses leave the rolling hour).
- Above **6,000**: strict mode — pieces ≤ 80, and 5 minutes after each loss before the next text request.
- Gaps attach to losses only: after a clean success the next size-capped piece may go at once, so a link that has become good is not held back.
- A mode ends after three clean successes in a row and 30 s without a loss, counted from the first clean success after the latest loss. Sizes then resume from the lower of rule 4's ceiling and the mode's cap (150 or 80), held for 10 minutes, not from the user's size.
- With every text request lost, the steady-state worst case under rule 4 is 2 requests an hour (~400 counted characters; ~1,200 in the first hour, plus the first piece if it was a full-size one). Links that deliver part of the time lose more, and the rules bound this rather than prevent it. Simulated per hour: 500–2,900 on a link that carries small pieces and cuts larger ones; 2,200–6,200 at 20 s up / 40 s down (the higher figure when nothing of a cut response is recovered); 1,200–5,000 with Wi-Fi/cellular flapping, depending on the period. Above 6,000 strict mode can leave gaps that the on-device voice fills. The usage screen shows losses as "已发送未收到音频".

**Buffering jobs** (proactive buffering, far-ahead buffer): at most 2 requests in flight at any time, 1 while audio is playing. They stop on the first loss and restart through the same path as playback: a check, one small piece, then the ladder under the ceiling. They send nothing while `offline`. After trouble, once playback's own 5 minutes are full again, the rest of the ahead buffer is refilled one request at a time at ladder sizes.

**Multipath TCP** is not used in v1: it needs server support that is unconfirmed for Azure. Device validation logs it once.

**Your elevator scenario** (3 minutes offline, 10-minute buffer, 1.5x): playback continues from the buffer. With no path, nothing is sent. If the phone still shows Wi-Fi with no real internet, the pre-flight check fails, so no text leaves and only free checks follow. At most the requests already in flight when the signal died can be lost: one at steady state, two if the buffer was below `lowWater`. On the path change or the first passed check, one small piece is requested, sizes grow, and the missing audio is restored in under a minute (simulated: ~25 s after the first passed check). No fallback voice is used.

**When the buffer does run out** — setting "缓冲用尽时":
- If the cause belongs to the config (rate limit, quota, rejected key), the next config in the online list takes over at the next sentence (§5.4). If the cause is the network, the list is not tried.
- **等待云端，多久后改用本地语音**: 0 / **4 s** / 10 / 30 s / 1 / 3 / 5 min / 永不使用本地语音. During the wait the state is **waiting for network**, which is not a user pause: checks keep running, and playback resumes by itself on the first cloud audio.
  - In the background iOS only keeps the app running while it plays. With the on-device voice playing, that is the case and recovery is automatic. With "永不使用本地语音" or a wait of a minute or more, after 60 s of silence the pause path runs (§7) and the session ends until you press play; the setting's text says so. Pressing play runs a check at once.
- **Hand-off when the local voice is used**:
  1. The cloud request is a rule-3 piece (≤ 80 characters, ending at a sentence end) that starts at a sentence ahead of the local playhead. Lead = the last check's round trip plus the expected latency for that size plus 2 s; the piece starts at the first sentence that begins at least that far from now (normally 1–2 sentences ahead). Failed requests are ignored when estimating latency.
  2. Local sentences are rendered ahead in memory, but at most one is queued in the player.
  3. If the cloud piece arrives late, it is entered at its first high-confidence boundary after the local playhead; otherwise it stays stored and the target is re-set once with doubled lead.
  4. Switch back at the first sentence boundary covered by cloud audio. There is no minimum amount of cloud audio to wait for.
  5. Local audio is gain-matched to the cloud voice. The mini-player and Now Playing show "本地语音" (the one name used everywhere, so it never reads like the network state 离线); on the lock screen it follows the author on the artist line ("作者 · 本地语音").
- **Returning to the cloud voice while the local voice plays**: rules 1–6 apply unchanged. With no path nothing is sent. With a path, free checks run on rule 2's schedule and on every trigger; the first that passes is followed at once by the piece from step 1, and the switch happens at its first sentence (typically 5–15 s after the internet really works, most of it the hand-off lead; simulated 4–14 s, and up to ~27 s when no path event arrives and every failed check runs to its 8 s timeout **[U: device]**). When the cause was a rate limit or quota, the 429 schedule applies instead, and the online list is re-checked from the top so the first config in the user's order is preferred again once it is usable.
- **While a lower config plays because a higher one is only rate-limited**, the lower one buys at most ~2 minutes ahead in pieces of ≤ 300 characters, for playback only: buffering jobs do not run on it. When the higher one is in a quota state the cap does not apply and jobs may run on the lower config (§9). On return, what it already stored is played out, and the higher config's first piece is aimed at the sentence after it.

### 6.8 On-device voices
- **Every installed voice is listed**: 设置 → 本地语音 is built at run time from `AVSpeechSynthesisVoice.speechVoices()`, grouped by language (中文（中国大陆）, 中文（台湾）, 粤语（香港）, English, …), each row showing the system's voice name exactly as iOS reports it, a preview button and a checkmark on the selection. No quality badge; variants of one voice are told apart by the name iOS gives them. Identifiers are stored, never a hard-coded list. On-device voices use no JSON config. Voices installed by other apps appear here too.
- Automatic choice within the book's language: the user's pick → Premium → Enhanced → compact (Li-mu, Yu-shu, Tingting) → super-compact. Novelty and Eloquence voices are never chosen automatically.
- A voice is always set by identifier (never `AVSpeechSynthesisVoice(language:)`, which has ignored user choices and has read Mandarin as Cantonese on recent systems).
- Preview button per voice. A watchdog switches to the next voice if a chosen one produces no audio (voices can stay listed but broken after an OS upgrade).
- **Getting more voices**: a "获取更多语音" row at the top of the list explains the path 设置 → 辅助功能 → 阅读与朗读 → 声音, recommends specific high-quality Chinese voices, and refreshes the list when you return. It also links to the **"Piper – Neural TTS"** app on the App Store (`https://apps.apple.com/app/id6759636010`, by Ihor Shevchuk, free, iOS 18+; looked up 2026-11-28), which installs additional neural voices system-wide; once installed they show up in this list. No private URL schemes and no private download calls.
- Rendering: `AVSpeechSynthesizer.write(_:toBufferCallback:)` per sentence into the same player as cloud audio, converting from each voice's own format.
- App Store text says "system voices", not "Siri voices".
- **Later, if wanted — HereBook's own in-app voice pack**: sherpa-onnx ≥ 2.0 (Apache-2.0; earlier builds statically link GPL code) with the Kokoro multi-lang v1.1 model (Apache-2.0, ~365 MB download). Not planned for v1; it would need a spike on speed, memory and Chinese text normalization first.

### 6.9 Playback engine
- One long-lived `AVAudioEngine`: `AVAudioPlayerNode` → `AVAudioUnitTimePitch` → mixer, behind a small protocol so the renderer can be swapped. Cloud MP3 and on-device speech are converted to one canonical PCM format and scheduled back-to-back; decoding is streamed in ~30 s windows. The graph is built by the first play, not at launch (§8).
- **Speed** 0.5x–2x, a synthesis setting (owner, 2026-11-29): Azure gets it as the SSML prosody rate (its documented range), on-device voices as their utterance rate, and the renderer plays at 1x. It is part of the voice fingerprint, so audio made at another speed is kept but not played at this one. A change restarts the sentence playing at the new speed. (Until 2026-11-29 the speed was the renderer's time-pitch, 0.5x–3x, with no re-synthesis; the M0 time-pitch gate no longer applies.) The slider, applying on release, and the 20 → 100 → request-size ramp after a change are being built.
- **Audio session**: `.playback`, mode `.spokenAudio`, background mode `audio`.
- **Now Playing** behind one interface, first on `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter` (works in the simulator); the iOS 27 NowPlaying framework (book content, explicit paused / buffering states) is evaluated in device validation. Commands: play/pause; skip back and forward in true seconds, landing on the nearest sentence start; next/previous track (AirPods, steering wheel) = user-configurable sentence / paragraph / chapter; rate. Artwork is a thumbnail of the cover, 900 px on the long side.
  - The lock screen's skip interval is the 后退/前进 step (§8) when that step is in seconds or minutes (30 s by default), and 15 s when it is in sentences, paragraphs or characters. The full player's own skip buttons stay at ±15 s, so by default the two surfaces disagree. Open: §15 Q4.
- **Sleep timer**: minutes, end of chapter, N chapters; short fade-out.
- **Joins**: between two cloud pieces inside a paragraph, the earlier piece keeps its own trailing pause when its last sentence ends in sentence-final punctuation (measured 0.67–0.70 s against the voice's 0.67–0.72 s); its trailing silence is trimmed to 0.35 s only after a sentence cut by length or ending in a comma. The later piece's lead is trimmed to 0.05 s. On-device sentences get the voice's own sentence pause (0.38 s measured, Tingting compact).

### 6.10 Text rules before synthesis
Display text → TTS text per sentence → XML escaping.
- Built-in, frozen from the first listening build (so later milestones never invalidate audio): skip URLs, ad lines, "本章完", punctuation-only lines, footnote markers, image alt text.
- User replacement dictionary (plain or regex), scope "仅朗读" or "显示 + 朗读", global or per book — for 多音字 and names.
- Positions are anchored on display text, so rules never shift bookmarks.

### 6.11 Playback behavior
- **Position**: the playhead is written at every sentence boundary; reading position and listening position are separate. Paging away during playback suspends page-follow and shows "回到朗读位置": a small opaque capsule centered on the page's footer band, in place of the footer's title and page number. Its Dynamic Type is capped at xLarge so it never covers a line of text, and it is hidden while any reader sheet is up.
- **Chapter titles** are spoken (setting, default on), followed by ~0.8 s of client-side silence (no counted markup).
- **Front matter** is skipped when listening from the start (setting).
- **End of book**: fade out, stop, position kept at the end.
- **Seek units**: 秒/分钟 are listening time at the current speed; landings snap to a sentence start; "词" is treated as 字 for Chinese and as a word for Latin text.
- **First run without a cloud config**: the app is fully usable with on-device voices and prompts to import a config.
- **Opening a book to read** does not change what plays: the reader opens its book for listening only when no book is open in the player. Its Play button opens its own book at that book's listening position, plays from there when that sentence is on screen, and otherwise from the top visible line (offset 0 while the chapter is scrolled to its top, so the title is spoken).

### 6.12 Components

| Component | Role |
|---|---|
| `PiecePlanner` | Sentences, holes, piece sizing and ramps. |
| `SynthesisScheduler` (actor) | Chooses what to fetch next from playhead, buffer targets, jobs and the fallback order. |
| `RateLimiter`, `UsageLedger` (actors) | §6.5, §6.6. Injected clock for tests. |
| `ProviderHealth` | §6.7 state machine, one per config. |
| `AzureProvider`, `LocalVoiceProvider` | Synthesis, behind one `SpeechProvider` protocol (a future embedded engine plugs in here). |
| `AudioStore` (actor) | Piece files, coverage map, retention, reconciliation. |
| `SentenceAligner` | §6.4. |
| `PlaybackEngine` | The audio graph. |
| `PlaybackCoordinator` (`@MainActor`) | The single entry point for UI, remote commands and App Intents; owns the pause/resume lifecycle (§7). |
| `AudioSessionController`, `NowPlayingController`, `SleepTimer`, `OfflineJobManager`, `DiagnosticsLog` | As named. |

---

## 7. Pause, suspension and resume

The goal: after "Hey Siri, pause" (or any pause), HereBook can be resumed hands-free minutes, hours or a day later.

**What iOS does.** Within seconds of audio stopping in the background, any app is suspended. A suspended app that is still the system's "Now Playing" app is woken by a remote command (lock screen, AirPods, CarPlay, "Hey Siri, resume/继续播放"). A terminated app is not reliably relaunched by those; the dependable route is an App Shortcut. Apps that stay running for a day while paused do so by keeping silent audio going, which costs battery and is something App Review can reject (2.5.4) when unbounded. Why one app you use fails and the other survives cannot be told from public sources; a short device log capture will show it (device validation).

**Lifecycle**

| Moment | What HereBook does |
|---|---|
| Pause (any route) | Save position; publish paused state; pause the player node and `engine.pause()` (never `stop()`); **leave the audio session active**; keep Now Playing metadata and command handlers registered; start one background task. |
| Grace window (default 20 s, no audio) | Let in-flight synthesis finish into the audio store so nothing already counted is lost; decoded audio and images are released when the scene goes to the background, not by this timer (below); end the background task before it expires. |
| Suspended | Nothing runs. Memory target under 50 MB. Everything needed to resume is on disk. |
| Resume by remote command or "Hey Siri, resume" | Activate session, start engine, `playAudio()`; audio starts from stored cloud audio (the resume reserve) or the on-device voice within a few seconds. |
| Resume by App Shortcut ("Audiobook continue" / "继续听书") | Works even after termination: state restored from SQLite, audio started inside the intent. |
| Opening the app | Shows paused; never autoplays. |

Decoded audio and images are released when the scene goes to the background and on a memory warning. In the background the reader's theme picture is dropped too and redrawn on return.

**Setting "暂停后保持就绪"**: 关 / **20 秒** / 延长 2 / 5 / 10 分钟. The extended options keep a silent engine running; they stay disabled until device validation shows whether they are needed, because they cost battery and carry review risk.

**Rules that prevent the failure you described**
- Never deactivate the session, clear Now Playing info, or remove command handlers on pause. Deactivate only on an explicit stop or closing the book.
- Command handlers and the audio controller are created at app start, not in a view, so they exist on a background launch with no window.
- Siri pause: on session deactivation by the system, remember "was playing"; a pause command during the interruption sets "user paused"; on the system's resumption recommendation, resume only if not user-paused.
- The play handler activates the session, starts the engine and checks it is running before playing; on failure it stays paused and reports, never crashes.
- Rebuild the audio graph on engine configuration change or media-services reset.
- Never leak a background task (the system terminates the app if one is never ended).

**Simulator coverage.** The simulator never suspends apps, so suspension is emulated by freezing the process (`kill -STOP` / `-CONT`); remote commands are injected by a scratch tool kept outside the app. Suspension timing, Siri voice, lock-screen behavior and relaunch after termination are device-only.

---

## 8. App Intents and Siri

**Rules**
- Every intent that plays, pauses, resumes, seeks, or changes rate or voice conforms to `AudioPlaybackIntent`, lives in the main app target with `allowedExecutionTargets = .main`, and calls `PlaybackCoordinator` only.
- Intents that can start audio use `supportedModes = [.background, .foreground(.dynamic)]`; they continue in the foreground only if background activation fails.
- `perform()` returns once playback is **committed** (session activated, engine started, first buffer scheduled), with a 5 s internal deadline. Source order: stored cloud audio → a cloud request under the `grace` setting → on-device voice.
- Cold start does not wait for library scanning or parsing. Launch does not build the audio graph (about 220 ms in the simulator); play builds it when it is not ready, so time to audio on a cold play is unchanged and launch fell from about 330 ms to about 110 ms. Retention, the Keychain cleanup and the orphan-directory cleanup (1–4 ms each) stay in the launch: retention must run before anything is planned, and the directory cleanup before the first import.
- Phrases contain the spoken app name and at most one enum or entity parameter; 3–5 variants per shortcut. **English is the primary Siri language and is tested first; Chinese phrases ship too and both must work.** No numbers are spoken: step sizes are configured in the app.
- Spoken app name: **"Audiobook"** in English and **"听书"** in Chinese, registered as alternative app names next to "HereBook". Whether Siri honors alternative names for App Shortcuts is **[U]**; it could not be checked in M5 (Siri is unavailable in the simulator) and moves to M8. The fallback is saying "HereBook".

**Step settings (设置 → 朗读 → 跳转步长)**

| Action | Default | Configurable as |
|---|---|---|
| 后退 / 前进 | 30 秒 | N × 秒 / 分钟 / 句 / 段 / 字 |
| 大步后退 / 大步前进 | 5 分钟 | same |
| Headphone / steering-wheel next & previous | 段 | 句 / 段 / 章 / the 后退·前进 step |

Open: the footer under 大步后退 / 大步前进 gives "Audiobook go back" as its example phrase, which belongs to 后退 / 前进.

**v1 App Shortcuts (voice, no setup; 7 of 10 slots)**

| # | Intent | Options | English phrases (examples) | Chinese phrases (examples) |
|---|---|---|---|---|
| 1 | Continue `PlayBook` | optional book (default: current) | "Audiobook continue", "Continue Audiobook" | "继续听书" |
| 2 | Pause `PausePlayback` | — | "Audiobook pause" | "听书暂停" |
| 3 | Navigate `Navigate` | Go Back · Go Forward · Big Step Back · Big Step Forward · Last Sentence · Next Sentence · Repeat Sentence · Last Paragraph · Next Paragraph · Last Chapter · Next Chapter | "Audiobook go back", "Audiobook last chapter" | "听书后退", "听书上一章" |
| 4 | Speed `SetRate` | Faster · Slower · Normal Speed · presets 0.75–2x (the 2.5x and 3x options clamp to 2x) | "Audiobook faster" | "听书加快" |
| 5 | Sleep Timer `SetSleepTimer` | 15 / 30 / 60 Minutes · End of Chapter · Off | "Audiobook stop at end of chapter" | "听书本章结束后停止" |
| 6 | Switch Voice `SwitchVoice` | Primary Cloud Voice · Next Cloud Voice · On-device Voice · Automatic | "Audiobook use on-device voice" | "听书用本地语音" |
| 7 | Status `GetReadingStatus` | — (book, chapter, progress, time left, buffer, usage) | "Audiobook where am I" | "听书读到哪了" |

Open: the sleep timer's Off option, combined with the phrase templates, generates odd phrases ("Audiobook stop at off", "听书关闭停止"). Harmless; a separate Off phrase would be cleaner.

**v1 Shortcuts-app actions (for automations; these do take numbers)**

| Intent | Parameters |
|---|---|
| `Seek` | amount, unit 句 / 段 / 字 / 词 / 秒 / 分钟 / 章, direction |
| `PlayBook` (full form) | book, from 继续 / 本章开头 / 全书开头 |
| `GoToChapter` | chapter or number |
| `TogglePlayPause`, `StopPlayback` | — |
| `SetRateValue` | number |
| `OpenBook` | book |
| `GetStatus`, `GetCurrentSentence` | return values |

**Chapters and status**
- Siri and Shortcuts name a chapter by its title. An untitled chapter is "Chapter N" by its place, as the shelf already shows.
- A chapter's number is the one its title gives: 第N章 / 回 / 节 / 话 / 集 / 篇 with Arabic, full-width or Chinese digits below 10,000; "Chapter N" or "Chapter XII"; or a title that is a number, or starts with one and a separator. A titled chapter without such a number (封面, 第一卷, 番外) has none.
- `GoToChapter` with a number picks the first chapter whose title gives it, else the untitled chapter at that place, else replies "That chapter isn't in the book."
- The status sentence gives no chapter count (the spine count, 576 in the test book, matches nothing the listener sees). English: "You're at %@ in %@, %@ through. About %@ left in this chapter.", with two variants for the cloud state; Chinese, for example: "读到《书》第1章 开场，已听 3%，本章还剩约 12 分钟。"
- Time left uses the current chapter's stored-audio pace (or the default pace) for later chapters, follows the skip-front-matter setting and leaves out title pauses. The usage figure is that of the active config's key, else the first config's.
- The `GetStatus` entity has Chapter Title and an optional Chapter Number taken from the title; it has no Chapter Count.
- `OpenBook` closes the full player before showing the reader. A first-run or consent sheet stays up, and the reader appears once it is closed.

Free with these: Action button, Back Tap, and automations such as "CarPlay 连接时 → 继续朗读".

**v1.x**: voice shortcuts for 添加书签 and 下载后面几章 (a `LongRunningIntent`); actions `SetVoice`, `SetBuffer`, `SetFallbackWait`, `GoToProgress`, `SpeakText`, `ImportBook`, `SearchBooks`; Control Center controls.

---

## 9. Proactive buffering (the "offline audiobook")

- **What it is**: the same buffer as §6.3, filled ahead of time without listening. Long-press a book in the library (or use the button in 听书) → **提前缓冲 / Buffer Ahead** → 接下来 N 章 / 本卷 / 全书. The audio is pinned, so the rolling size cap never evicts it. There is no export; the audio plays inside HereBook.
- Only holes are synthesized, nearest the playhead first, at the user's request size.
- **Before starting**, a sheet shows what the range needs: characters, hours, MB, and the share of the monthly allowance. It informs; it does not block.
- **Job queue**: persistent, piece-granular, checkpointed after every piece. Pauses on rate limiting, any non-healthy state, or loss of Wi-Fi (if Wi-Fi-only), and sends nothing without a network path. It restarts by the single rule in §6.7: a passed reachability check, one small piece, then growing sizes. If the server reports the quota exhausted, the job moves down the online list or waits.
- **Staying alive like a download**: the job runs under a `BGContinuedProcessingTask`, the iOS API for user-started long work such as downloads and exports. It starts from your tap, keeps running after you leave the app, and shows system progress with a cancel button. It also runs while the app is open and while you are listening. If iOS stops it, the job continues the next time HereBook is open.
  - This background driver cannot run in the simulator, so the job is built on the foreground and playback drivers first and the background driver is validated on a device (M8).
- Never plays silence to keep a job alive. Background `URLSession` is not used (iOS rate-limits chains of small background tasks).

---

## 10. UI (Liquid Glass, minimal)

- Glass comes only from standard components: `TabView`, toolbars, sheets with detents, menus. No custom bar or sheet backgrounds; `Glass.regular` only; the reading page is opaque content.
- **Root**: `TabView` with 书架 / 听书 / 设置, tab bar minimizing on scroll, mini-player in `.tabViewBottomAccessory`.
- **Reader**: full-screen cover; chrome toggled by a center tap (no glass on screen while reading, which keeps page turns smooth). The cover-zoom transition is used only if its built-in swipe-to-dismiss can be suppressed so page-turn gestures never close the book; otherwise a plain transition.
  - The top bar (close, bookmark, …) has no background, blur or edge effect: its glass buttons float over the page, as in Photos (decided 2026-11-29). The status bar shows while the bars are shown and hides with them, in every page turn (2026-11-30).
  - While the bars show, the page footer fades out under them. With VoiceOver on, the bars stay and the pages are laid out between them, with the footer above the bottom bar.
  - A jump from the contents sheet (TOC, bookmark, search hit) hides the bars, so the place and the marked hit are not under the top bar.
  - Open: the font list pushed inside the appearance sheet shows the standard opaque list background, while the sheet's root page is glass.

| Where | Screens |
|---|---|
| 书架 / Library | Book grid/list with search, sort and import; long-press a book → 提前缓冲 / Buffer Ahead, details, delete |
| 听书 | Now playing, buffer bar (played / buffered / target), current voice and health (tapping the voice row opens 语音配置), usage meter, buffering jobs |
| 设置 | 语音配置 (ordered list → config detail: import confirmation, Azure form, voice pickers, 试听, export); 本地语音; 缓冲与离线; 跳转步长; 朗读规则; TXT 目录规则; 存储管理; 隐私; 诊断日志; 致谢 |
| Sheets | Full player, reader appearance, TOC / bookmarks / search, buffer-ahead range + estimate |
| First run | Consent screen; "import a config or start with on-device voices" |

- **Consent** is enforced below the screens: until it is given, the scheduler receives no configs, so no text request and no reachability check is made; configs can still be imported and edited, and playback uses the on-device voice. Withdrawing takes the configs away at once; a response already arriving is kept. Only giving and withdrawing consent hand configs to the scheduler or take them away; the stored consent setting is not observed, since a late launch value could take the configs away after consent was given.
- **听书** shows the buffer bar only while a config is on and consent is given. A healthy config, or one never tried, reads "就绪 / Ready". Before anything plays, the on-device voice is named only when no cloud audio can be expected (no config, no consent, or the on-device voice chosen); while cloud audio is expected but no config is active yet, no voice is named.
- **Library sort** (decided 2026-11-29, being built): a new sort, Recently Read (最近阅读), is the default. It orders books by their latest activity: the last time each was read or listened to, or its import if that is later, so a book just added comes first (as Recent does in Apple Books).
- **"Open in"** closes the reader and the full player and shows 书架, where the import's progress, encoding question and failure alert appear.

Accessibility: Dynamic Type in chrome (the reading text follows the appearance's size, §4.6), VoiceOver labels, Reduce Transparency / Increase Contrast / Differentiate Without Color / Reduce Motion / Bold Text checked on every reading theme.

---

## 11. Data and storage

- **SQLite (GRDB)**: `book`, `chapter`, `position` (reading and listening), `bookmark`, `ttsConfig` (original JSON without secrets, order, enabled), `replacementRule`, `audioPiece` (book, chapter, character range, per-sentence TTS hashes, voice fingerprint, file, duration, sentence offsets + confidence, pinned, last played), `usage`, `offlineJob`, `settings`, `diagnostic`.
- **Audio**: one MP3 file per piece under `Application Support/Audio/<book>/<chapter>/`, excluded from backup. Written to a temp file, synced, renamed, then indexed in one transaction. Pinning is a flag; eviction is a file delete plus row delete.
  - Nothing that was counted against quota is stored in `Caches`, which iOS may purge.
  - At launch and on any read failure the index is reconciled with the files.
- **Books**: `Application Support/Books/<id>/`. **Fonts**: imported font files under `Application Support/Fonts/`, registered with the app (§4.6).
- **Theme picture**: one JPEG (at most 2732 px on the long side, average color stored), the one the saved appearance names. Saving the appearance deletes any other, including one imported but not yet applied.
- Saving the reader appearance and removing a bookmark do not report failure to the screen; a failed write is recorded in the diagnostics log.
- Database and audio use file protection "until first user authentication" so playback works while locked.
- **Backup position**: books, positions, bookmarks, rules and configs (without keys) are in device backups; audio is not.
- **Keys** are Keychain items (service `com.chrisyuanzhong.HereBook.config-secrets`, after first unlock, this device only, never synchronized), one per config. At launch, after the configs are read, items that no config names are removed; this also clears keys an earlier install left behind (iOS keeps Keychain items across a reinstall). Removing a config deletes its key first and keeps the config if that fails.

---

## 12. Testing and milestones

### Testing
- **Core unit tests** (`swift test`): splitter, piece planning, coverage map (incl. "changing request size or app version invalidates 0 bytes"), config codec and round-trip, SSML escaping, character counting, fallback-order logic.
- **Deterministic simulations** with an injected clock and scripted providers (latency is a parameter): 3 minutes with no path (zero requests of any kind); 30 minutes with the path "satisfied" but no internet (at most one text request in the first 10 s, zero after); a link where the check passes but responses are cut; 20 s up / 40 s down for an hour; Wi-Fi/cellular flapping; weak link with 20% loss; 20 seeks 3 s apart; captive-portal HTML; 429 bursts with and without `Retry-After`; quota exhaustion reported as 403 and as 429; rapid chapter skipping; primary config failing with a healthy secondary. Assertions: ≤ 18 request starts in any 60 s window per key; no fallback voice while the buffer covers the outage; no text request outside `healthy` without a passed check in the previous 5 s; lost characters per hour within a set figure for each scripted link, and cloud audio delivered above a set share; 20 seeks buy ≤ 4,000 counted characters and never empty the limiter; N rapid skips → ≤ 1 request.
- **Lifecycle tests**: the pause/resume state machine unit-tested with injected events; in the simulator, freeze/thaw plus injected remote commands; cold-start resume by terminating the app and running the App Shortcut.
- **Format tests**: the 天才俱乐部 EPUB as the torture fixture (referenced by path, never committed); an EPUB with `<title/>` and `<a id="x"/>`; TXT in GB18030 / Big5 / UTF-16.
- **Live Azure smoke tests**: opt-in by environment flag, using the gitignored fixture, a few hundred characters per run.
- **App Intents**: unit-test `perform()` with injected dependencies; AppIntentsTesting on the iOS 27 simulator. Open: the app test target `HereBookTests` (37 tests) covers the intent helpers (play plan, chapter target, deadline, option mapping, replies, status summary) but no `perform()` yet. The wrappers are thin and every intent was run by hand in the simulator, so these tests can follow.
- **Diagnostics log** in the app from the first listening build: request outcome, status, `Retry-After`, latency, state transitions, lifecycle events; no book text, no key; exportable.

### Milestones (simulator first)

| # | Milestone | Size | Done when |
|---|---|---|---|
| M0 | **Simulator and Mac spikes + skeleton** (table below) | M | Each gate has a recorded result; the plan is amended where a gate fails. |
| M1 | **Books + text core**: chapter model, GRDB schema, TXT + EPUB import, splitter, minimal list library, plain scrolling chapter view | M | Test EPUB imports with correct nested TOC and front matter flagged; TXT encodings pass. |
| M2 | **First usable build "能听"**: config import (paste/file) → Azure provider; built-in text rules; piece planner + coverage map; limiter; usage ledger; audio store; engine with speed; sentence highlight + tap-to-read; mini player; Now Playing; playhead persistence; pause/resume lifecycle; sleep timer; consent screen; diagnostics log | L | In the simulator a chapter plays from Azure with highlight; ≤ 1 audible seam per 50 joins; relaunch resumes at the same sentence; freeze/thaw + remote play resumes. |
| M3 | **Resilience**: health states, retry triggers and waste governor, several configs with fallback order, request-size and ahead/behind settings, usage meter, on-device voice picker and hand-off, simulation suite | L | Simulation suite green; with the Mac's network throttled or cut (Network Link Conditioner), playback behaves as §6.7 describes. |
| M4 | **Paged reader + appearance**: CoreText pagination, paging, themes, fonts, TOC, bookmarks, search, full player; the Scroll and Scroll (Infinite) page turns (added 2026-11-29) | L | Re-anchoring after a font change lands on the same sentence; smooth paging in the simulator. |
| M5 | **Siri / Shortcuts**: v1 set, step settings, English and Chinese phrases, spoken-name check | M | All shortcuts run from the Shortcuts app and by English phrase in the simulator, including from a terminated app; Chinese phrases verified too. |
| M6 | **Proactive buffering**: long-press entry, range + estimate sheet, job queue, progress UI, storage management (foreground and playback drivers) | M | A range buffers without listening, survives relaunch, and resumes after a simulated outage. |
| M7 | **MOBI/AZW3** (own parser), rule dictionary editor, TXT chapter-rule editor, config export, Azure setup form, voice list / 试听 | L | DRM-free samples open; DRM files refused cleanly; config round-trip passes. |
| M8 | **Device validation** (table below) and fixes | M | Each device item has a recorded result; settings defaults finalized. |
| M9 | **Release prep**: accessibility, performance profiling, iPad check, acknowledgments, privacy policy, name clearance | M | Private TestFlight build in daily use; then US / worldwide submission. |

**Status 2026-11-29**: M4 and M5 are built and checked in the simulator. Siri is unavailable in the simulator (locale en-US), so M5's phrase checks move to M8; every intent was run by hand in the simulator, and the static phrase tables are correct. M4's smoothness check is the 120 Hz item in M8. Not yet exercised by hand: VoiceOver custom actions, Increase Contrast, Reduce Transparency, Bold Text, quick taps during a curl turn, importing a TTF/OTF, the custom picture, 拷贝 and 查询, and memory release in the background.

**M0 — runs on the Mac and simulator**

| | Spike | Gate / output |
|---|---|---|
| a | Azure measurement with the real key (≤ ~8,000 characters total): first-byte and finish latency for 80 / 300 / 700 / 1,000 characters; whether the response is streamed; a real 429's status, headers and body (provoked with 1-character inputs); punctuation-only input; whether `voices/list` counts toward the limit | Latency model for §6.2/§6.7; §6.1 restated. |
| b | Sentence timing vs. Speech SDK ground truth at 300 / 700 / 1,000 characters (Mac, spike only) | ≥ 95% within ±200 ms at your request size, else the `mstts:silence` fallback is tested. |
| c | Engine in the simulator: gapless joins; time-pitch A/B at 1.25–3x vs `AVPlayer`, listened to through the Mac | Your verdict at your usual speed decides the renderer. |
| d | Pause/resume lifecycle prototype: freeze/thaw, injected remote commands, cold-start `PlayBook` from the Shortcuts app | State machine behaves as §7; error codes recorded. |
| e | On-device voice rendering with the simulator's voices via `write` | Confirms the shared-player path (voice quality itself is device-only). |
| f | UI prototypes: `tabViewBottomAccessory` mini-player; reader cover with zoom vs page-turn gestures | Decides the reader transition. |
| g | Project skeleton under the personal team: Xcode project, `HereBookCore`, Swift 6 + MainActor default compiling one audio intent, one entity + query, one enum, the shortcuts provider; `swift test` running | Builds clean. |
| h | Streaming MP3 decode (§6.7 rule 5): the six spike MP3s decoded through the streaming path in 720-byte, 6,480-byte and 32 KB blocks | Matches a whole-file decode sample for sample apart from one constant offset, with no silent buffers. If it fails, partial audio is used only for salvage after a drop. |
| i | Billing check against the Azure portal's "Synthesized Characters" metric: first for the spike-a window (no new requests), then one 1,000-character request canceled after its first chunk | Settles how newlines, full-width punctuation, silent 200s and dropped requests are counted; corrects the cost table in §6.7. Needs the owner's portal. |

**M8 — device only** (the simulator cannot show these)

| Item | Decides |
|---|---|
| Voices on an iOS 27 iPhone: whether Li-mu / Yu-shu are listed or downloadable, quality tiers, `write` with Premium voices, the Cantonese bug | Voice ranking and guidance copy |
| Pause → wait 1 min / 1 h / overnight → lock-screen play, AirPods, "Hey Siri, resume"; same after forced termination; Console logs, also captured for the two apps you compared | Default and availability of "暂停后保持就绪" |
| Silent stall with the screen locked for 1 / 3 / 10 minutes | Upper options of "wait before local voice" |
| Cold-start `PlayBook` by English and Chinese Siri phrase with the phone locked, by Action button and by automation | Intent deadline and fallback |
| Siri by voice in English and Chinese: the phrases, the alternative names Audiobook / 听书, and Chinese spoken and dialog replies (none could run in the simulator) | Phrase variants; whether "HereBook" must be said |
| `BGContinuedProcessingTask` for proactive buffering | Background driver |
| NowPlaying framework vs MediaPlayer path | Which Now Playing back end ships |
| Hours of real listening through outages | Final tuning |
| 120 Hz page turns in Instruments. In the simulator a turn costs 29–40 ms of main-thread time, with single stretches of 12–38 ms as it starts: Core Animation rasterizing the new page's glyphs and pictures. So 1–2 dropped frames are likely at the start of a turn, more at 120 Hz. The app's "Page drawn" log times only the display-list recording and understates the cost | Whether pages are pre-rendered off the main thread |

**Unknowns the design tolerates either way** (observed later through the diagnostics log): the exact quota-exhausted response (403 vs 429), the quota reset day, full-width punctuation counting, fixed vs sliding rate window, whether aborted requests are counted.

---

## 13. Risks

| Risk | Mitigation |
|---|---|
| Quota spent on audio never received (bad links) | No requests without a path; free reachability check before text; small first piece, size ceiling and loss back-off; play-through and salvage of partial responses; buy-as-you-stay after seeks; loss cap; simulation assertions. |
| Sentence timing not accurate enough at large request sizes | M0 gate b at 300 / 700 / 1,000; `mstts:silence` fallback; WebSocket backend as last resort. |
| App not resumable long after pause | §7 lifecycle and rules; App Shortcut cold start; optional extended keep-alive; device validation with log capture. |
| Simulator-first hides device-only failures (suspension, Siri, voices, background tasks) | Listed explicitly in M8; designs chosen to tolerate either outcome until then. |
| Cold-start audio from Siri unreliable or slow | Resume reserve; foreground continuation as fallback; M8. |
| Time-pitch quality at your speed | M0 gate c; renderer behind a protocol; server-side rate option. |
| On-device voice bugs (listed-but-broken voices, Cantonese bug, `write` formats) | Select by identifier; watchdog; convert from delivered format; M8. |
| Stored audio lost or orphaned | Coverage map, key-independent fingerprint, Application Support storage, reconciliation, invalidation warnings. |
| iReadNote JSON variants not seen | Tolerant parser; unsupported configs saved with a reason; fixture tests. |
| MOBI/KF8 own-parser effort and malformed files | Last feature milestone; public documentation only; fuzzing. |
| App Review | §14 rules; consent screen; fully usable with on-device voices so review needs no key. |

---

## 14. IP, licenses and store rules

This is an engineering checklist, not legal advice.

| Area | Rule for HereBook |
|---|---|
| Config-format interoperability | Implemented from user-exported files and public descriptions only. No decompilation; no copying of templates, sample configs, strings, or code from the other app or from unlicensed third-party generators; their URL scheme is not registered. A dated note records what was observed. |
| Naming the other app | Never in the app name, subtitle, keywords, icon or screenshots. At most once, as plain text, in the description body and on the import screen ("imports TTS configs exported from …"). Fallback wording: "imports Azure TTS JSON configs". |
| E-book formats | EPUB is royalty-free. MOBI/KF8 parser written from public documentation, not from LGPL/GPL source. "Kindle" / "Mobipocket" used only descriptively. |
| DRM | Detect and refuse; ship no decryption. Standard EPUB font de-obfuscation is supported. |
| Codecs and audio processing | Apple's system decoders, encoders and time-pitch unit only; no bundled codec. |
| Microsoft / Azure | Bring-your-own-key; no key shipped. One-line synthetic-voice disclosure in the voice picker and About. No Microsoft logos; nothing Microsoft in the app name. The multi-config list is not described as a way to multiply free quota. |
| Audio export | Not a feature. Buffered audio is an in-app playback cache only. |
| Apple | Consent screen before the first cloud request (5.1.2(i)); privacy label "Data Not Collected" with no analytics; background audio only for playback (2.5.4); no volume-button capture (2.5.9); no private APIs (2.5.1); "system voices" not "Siri voices" in store text. |
| Storefronts | Private testing first, then US / worldwide. **Mainland China later**: it may require an ICP filing, an answer on the AI-content declaration for a TTS app, and possibly a publishing permit. |
| Patents | Independent implementation with dated design notes. Text highlight synchronized with speech is long-standing prior art; the feature with live litigation is syncing professionally narrated audiobooks with e-book text across devices, which HereBook does not do. Not a clearance. |
| Name | Knockout searches for "HereBook" and the Chinese name (USPTO, EUIPO, WIPO, CNIPA; classes 9/41/42; App Store per storefront) before reserving. HERE Technologies holds "HERE" marks in software classes. |
| Open source | Acknowledgments screen with MIT notices (GRDB, ZIPFoundation). No GPL/LGPL/AGPL in the binary. Only system or OFL fonts bundled. No built-in books. |

Worth a lawyer's look before public submission: naming the other app and importing its format; name clearance (including the generic spoken names); the mainland storefront when it comes; and your employment agreement's outside-work and invention-assignment clauses, since the app ships under your personal account.

---

## 15. Open questions

| # | Question | Assumed until answered |
|---|---|---|
| Q1 | Should chapter titles be read aloud? | Yes. |
| Q2 | Bundle identifier and signing team | `com.chrisyuanzhong.HereBook`; the personal team is set when the app first runs on a device (the simulator needs none). |
| Q3 | Are you mostly on mainland-China networks, or elsewhere? | Elsewhere; affects latency expectations only. |
| Q4 | The lock screen skips by the 后退/前进 step (30 s by default) while the full player's buttons skip ±15 s (§6.9). Should the full player follow the step, or the lock screen go back to 15 s? | As built: the two differ. |

**Assumptions (tell me if wrong):** iPhone-first, also runs on iPad; no cross-device sync in v1; only iReadNote's TTS-source JSON is supported for cloud configs; sentence timing is estimated on-device, subject to the M0 gate.
