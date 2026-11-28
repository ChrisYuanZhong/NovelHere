# HereBook — Product & Technical Plan

Status: plan stage, draft 2 (2026-11-28), revised after three independent reviews. Nothing is built yet.
Toolchain on this Mac: Xcode 27.1, iOS 27.1 SDK, Swift 6.4, simulators iOS 26.2–27.2.

HereBook is a native iOS e-book reader for Chinese books whose main feature is listening: it reads any book aloud with a cloud neural voice (Microsoft Azure TTS, configured by importing the JSON an iReadNote user already has) and can bridge with on-device voices when the cloud is unreachable. Chinese UI, Liquid Glass, as few screens and dependencies as possible.

Legend: **[V]** verified against a primary source or the local SDK; **[U]** unverified. Each [U] is either measured in M0 or the design tolerates both outcomes (§12).

---

## 1. Findings that change the brief

1. **The Azure free tier is a monthly budget problem, not a rate problem.** F0 gives 0.5M characters per month; each Chinese character is billed as 2, and SSML markup inside `<voice>` is billed too **[V]**. That is about **250,000 汉字 ≈ 15 hours of audio per month ≈ 30 minutes a day**. The request limit (20 per 60 s **[V]**) could burn the whole month in under an hour.
   - Your test book (天才俱乐部, 2.84M characters) is about 169 hours of audio, 3.7 GB of MP3, and **about 11 months of free quota**. On a paid key it would cost very roughly $85 (price **[U]**).
   - So a regular listener on F0 will hear the local voice for most of the month unless they add a paid key. "Generate an offline audiobook" must be range-based and budget-aware.
2. **Bad internet can spend quota for nothing.** A request can reach Azure and be billed while its response never arrives. Retry therefore has to be budgeted against the month, not only the rate limit (§6.7).
3. **Siri voices cannot be used by third-party apps.** `AVSpeechSynthesizer` exposes only system voices (default, plus Enhanced/Premium downloaded in Settings) **[V by Apple statement; confirm on an iOS 27 device in M0]**. The offline fallback is the best installed zh-CN voice.
4. **Azure's REST endpoint returns audio only, no sentence timings [V].** One request per sentence would give exact timings but needs ~11 requests/min at 1x and ~22 at 2x, over the limit. Requests must carry several sentences, and boundaries inside a piece are recovered on-device (§6.4).
5. **How long iOS keeps a stalled (silent) player alive in the background is unpublished [U].** A running audio engine with an active session should keep the app alive, but the tolerated duration must be measured (M0). The result decides how long HereBook can "wait for the cloud" before it must either use the local voice or stop.
6. **Starting playback from Siri with the app not running is supported by API shape but not guaranteed in writing [U].** Needs a device spike first (M0).
7. **Siri voice phrases cannot carry free numbers.** "后退三十秒" works only as a preset; arbitrary "X characters / seconds" is available in the Shortcuts app. Every phrase must contain the app name, so a speakable Chinese display name is needed.
8. **The iReadNote config format has no official schema.** The `@dyn:` script in your config deletes `&` and `<` from the text (a sanitizer). HereBook does not interpret `@dyn:`; it recognises this idiom and does proper XML escaping instead. `ratePercent` appears to be an app-side speed slider, not something sent to Azure.
9. **MOBI/AZW3 is in v1 but sequenced last**, because nothing else depends on it and its approach depends on how you distribute the app (Q1).

---

## 2. Scope

### v1
| Area | Included |
|---|---|
| Formats | TXT, EPUB 2/3 (reflowable), MOBI/AZW3 DRM-free (last milestone) |
| Library | Import via Files, share sheet ("Open in"), AirDrop; covers, sort, search, delete; re-import of an updated file keeps position and audio |
| Reader | Paged native rendering, themes/backgrounds, fonts (system + imported), size / spacing / margins, TOC, bookmarks, in-book search, resume |
| Listening | Azure via imported iReadNote JSON; sentence highlight, auto page-follow, tap a sentence → "从这里朗读"; speed; sleep timer; mini and full player; lock screen / AirPods / CarPlay Now Playing controls |
| Buffer | User-set ahead and behind sizes, rate limiter, quota ledger, health-aware retry, local-voice bridging with a user-chosen policy |
| Offline audio | Generate a chapter range with the cloud voice; resumable; budget-guarded |
| Siri / Shortcuts | §8 v1 set |
| Text rules | Built-in junk skipping and XML escaping from the first listening build; user replacement dictionary (多音字) editor |
| Config | Import (paste / file), export as iReadNote-compatible JSON, built-in Azure setup form, voice list and 试听 |
| Privacy & support | Key in Keychain; one-time notice that book text is sent to the TTS host; no analytics; on-device diagnostics log (no book text, no key) |

### v1.x
Generic HTTP TTS configs (non-Azure), QR / deep-link config import, Wi-Fi transfer, 繁简转换, vertical-scroll reading mode, Control Center controls widget, audio export (per-chapter MP3/M4A), per-book voice and speed, manual failover list of several cloud configs, listening statistics, iCloud sync of progress and settings, settings/config backup export, narration/dialogue voices, per-punctuation pause control, notes and highlights, more Shortcuts actions.

### Later
Vertical text (竖排), PDF/FB2/CBZ, WebDAV/OPDS, chaptered M4B, word-level highlight (Azure WebSocket), other providers, CarPlay app, Watch, auto-scroll without TTS.

### Excluded
Online book sources (书源); DRM removal (Kindle DRM/KFX are detected and refused); unofficial Edge "read aloud" endpoints; automatic multi-key quota rotation; volume-key page turn in App Store builds; other iReadNote JSON kinds (book sources, its rule files) and `.itts` archives (encrypted); migrating iReadNote reading progress (no public export).

---

## 3. Platform and project decisions

| Decision | Choice | Why |
|---|---|---|
| Deployment target | **iOS 26.1**, or 27.0 if all your devices run iOS 27 (Q2) | Every Liquid Glass API needed exists at 26.1 **[V]**. A 27.0 floor removes the availability branches for `LongRunningIntent`, `allowedExecutionTargets`, the new audio-session notifications and AppIntentsTesting, and removes the need for an iOS 26 test device. |
| Devices | iPhone first; adaptive layout also runs on iPad | Simplicity. |
| UI | SwiftUI; UIKit only for the paged text renderer | Standard components supply the glass. |
| Language mode | Swift 6 (changed from the template's 5); template defaults kept for MainActor isolation in the app target; core package nonisolated | Pipeline code lives in actors. |
| Structure | One app target + one local package `HereBookCore` (UI-free: formats, text pipeline, config codec, Azure client, limiter, ledger, scheduler, retry, cache index). All App Intents in the app target. | Core is testable with `swift test` on macOS, including deterministic network simulation. |
| Storage | GRDB (SQLite, WAL) | Concurrent UI reads while the audio pipeline writes. |
| Dependencies | GRDB, ZIPFoundation (confined to one actor). XML/HTML via system libxml2. No UI libraries, no Azure Speech SDK in the app. | Minimal. |
| Networking | `https://` only in v1; `http://` configs are rejected at import | App Transport Security. |
| Localisation | Development language zh-Hans, String Catalogs | Chinese-first. |

---

## 4. Books: formats, text model, reader

### 4.1 One internal model
Every format is converted at import into chapters of **normalised plain text + style runs + image attachments**. Reader, TTS, search and bookmarks all work on this model.

- **Position** = `(bookID, chapterIndex, utf16Offset)` into the chapter's display text, stored with a chapter text hash. Page numbers and sentence indices are derived, never stored.
- **Sentence splitter**: our own deterministic punctuation splitter (breaks after 。！？!?…… and newline; absorbs closing quotes/brackets; merges fragments under ~8 characters; splits sentences over ~150 characters at ，、：；). Not `NLTokenizer`, whose output can change between OS versions.

### 4.2 TXT
- Encoding: BOM → strict UTF-8 validation → `NSString.stringEncoding(for:…)` on a sample with GB18030 / Big5 / UTF-16 suggested → default GB18030, manual override.
- Transcode once to normalised UTF-8, memory-map, index chapters by offset, load one chapter at a time.
- Chapter detection: our own default regex list (第X章/回/卷/节…, 序章, 楔子, 番外, 后记…), user-editable with live TOC preview; title-less stretches are split by size.

### 4.3 EPUB 2/3
- ZIPFoundation reading entries **in memory by exact name** (the test book's internal names are 130-character strings of `*` and `:`); percent-decode hrefs.
- Own small parser: `container.xml` → OPF manifest/spine → nav.xhtml or NCX (nested TOC).
- Content documents: libxml2 **XML parser first** (recover mode, no network, no external entities), HTML parser only if that yields no body. Keep headings, paragraphs, emphasis, images (incl. WebP), line breaks; ignore publisher CSS beyond basic semantics.
- Front matter (cover, 制作说明, copyright pages) is flagged so listening can skip it.
- Fixed-layout or heavily styled books get a "简化排版" notice. DRM (`encryption.xml` beyond font obfuscation, `rights.xml`) → "此书受 DRM 保护，无法打开".

### 4.4 MOBI / AZW3 (last v1 milestone)
- Approach depends on Q1. **Personal-use builds**: libmobi (LGPL; no distribution issue), a few days of work. **App Store release**: a pure-Swift PalmDB/MOBI/KF8 reader written from the public format documentation, fuzzed and bounds-checked — weeks of work. Both feed the same HTML converter.
- DRM check before parsing; KFX/Topaz refused as unsupported. Document types declared without "Kindle" in display names.

### 4.5 Reader rendering
- **First listening build**: a plain per-chapter scrolling text view (`UITextView`) with sentence highlight and tap-to-read. This is enough to listen and removes the paginator from the critical path.
- **Paged reader** (later milestone): CoreText — paginate with `CTFramesetter` + `CTFrameGetVisibleStringRange` off the main thread; cache page ranges per (chapter, font, size, spacing, insets, view size); highlight rects from `CTLine` offsets. `UIPageViewController` with ~3 live pages (slide default; curl / none optional). Re-paginate on any size or font change and re-anchor by character offset.
- Selection in v1: long-press selects the sentence or paragraph → 从这里朗读 / 拷贝 / 书签 / 查询.
- Appearance: themes (纸张, 羊皮纸, 护眼绿, 深色, 纯黑, custom colour or image), font family (system list, font picker, imported TTF/OTF), size, line/paragraph spacing, margins, indent, justification, keep-screen-on while reading.

---

## 5. TTS configuration (iReadNote-compatible)

### 5.1 Import and export
- Sources in v1: paste JSON, or pick a `.json` file. All parsing is local; the key goes only to the TTS host.
- Accept a single object or an array; require `_ClassName == "JxdAdvCustomTTS"`; tolerate string-or-number values and both key generations (`method` | `forGetMethod`).
- The import screen shows the destination host and voice and asks for confirmation.
- **Export** as iReadNote-compatible JSON: the original object is kept verbatim (unknown keys included) and re-emitted with only edited fields changed; secrets are re-inserted only on explicit export. A round-trip test (import → export → equal apart from secrets) guards this.
- Secrets live in the Keychain (accessible after first unlock, so locked-screen playback can read them).

### 5.2 What v1 understands
The **Azure shape**: one `ttsHandles` entry, URL `https://{region}.tts.speech.microsoft.com/cognitiveservices/v1` (or the `*.azure.cn` equivalent), `parser.playData == "ResponseData"`, SSML template with `%@content&` / `%@` / `%@voiceName&`, optional `voiceList`.
- Parsed into the native Azure provider: region, key, output format, voice, style, pitch.
- `@dyn:`: only the sanitizer idiom in your config is recognised (and replaced by real XML escaping).
- `maxWordCount` (yours: 700) is treated as an **upper bound** on request size, not the target (§6.2).
- `ratePercent`: on import HereBook offers "沿用原语速" using a heuristic mapping (Q4 asks what 0.66 sounds like), otherwise 1.0x.
- Anything else (non-Azure hosts, multi-step handles, `@json:` parsers, web view, login, WebSocket) is **saved but marked "暂不支持"** with the reason; generic HTTP configs come in v1.x.

### 5.3 Native Azure provider
- Always XML-escapes (`&amp; &lt; &gt;`) and strips XML-illegal control characters.
- Sends minimal SSML (`<speak><voice>text</voice></speak>`) because all other markup is billed.
- Never sends a piece with no letters or digits; a 200 with a near-empty body is a failed piece.
- **Streams the response** to a temp file so progress is observable.
- Fetches the voice list for a picker, validation and 试听.
- Limits are two editable numbers per config: requests per minute (default 20, of which HereBook uses 16) and monthly billable characters (default 500,000; "unlimited" for a paid key, with an optional self-imposed cap).
- A built-in "Azure 快速配置" form (region + key + voice) creates the same provider without JSON.

### 5.4 Voice fingerprint
Cached audio is tagged with **service family + voice + style + pitch + output format** — never the key, region or host. Rotating the key or moving regions keeps all audio. (Your key was shared in this chat and sits in a local gitignored fixture; rotate it after development.)

---

## 6. Listening pipeline: buffer, limits, retry

Units: at 1.0x a zh-CN neural voice speaks about 280 汉字/min (0.214 s per character) **[U — calibrated per voice at runtime]**. Synthesis latency is **[U]**; all timing claims below are restated after M0 measures it.

### 6.1 Arithmetic (F0)

| Quantity | Value |
|---|---|
| Monthly free budget | 500,000 billable = ~250,000 汉字 = ~14.9 h audio |
| Request limit | 20 per 60 s, not adjustable on F0 |
| One sentence per request (~25 汉字) | ~11 req/min at 1x, ~22 at 2x → not viable |
| 300-character piece (default target) | ~64 s audio, ~390 KB MP3; ~0.9 req/min at 1x, ~2.8 at 3x |
| 700-character piece (your cap) | ~150 s audio, ~900 KB |
| 10 minutes of ahead buffer | 1.1% of the month × playback speed (2.2% at 2x) |
| Filling 10 minutes from empty | ~0.5–2.5 min depending on synthesis latency |
| Storage (24 kHz / 48 kbps MP3) | 21.6 MB per hour, ~1.29 KB per character |
| 天才俱乐部 chapter (avg 4,900 汉字) | ~2% of the month |
| 天才俱乐部 whole book | ~169 h, ~3.7 GB, ~5.7M billable = ~11.4 months |

Playback needs about 1–3 requests per minute, so the 20/60 s limit leaves a wide margin. The limiter exists to make retries and bulk generation safe; the ledger and the retry-spend rules exist to protect the month.

### 6.2 Pieces and the coverage map
- **Piece** = one synthesis request: consecutive whole sentences, paragraph-aligned where possible, default target **300 characters**, never above the config's cap. Lengths are measured on display text.
- **Coverage map**: for each (chapter, voice fingerprint) the index records which character ranges are covered by which stored pieces, with a hash of each sentence's TTS text. Lookup is "is this sentence covered by a valid piece". Playback, offline pinning and export accept any covering set; the planner only ever synthesizes **holes**.
  - Consequences: a cold-start piece, a recovery probe and a bulk download never buy the same text twice; changing the piece size, the splitter, or the app version invalidates nothing.
  - A piece becomes invalid only if the TTS text of its sentences changes (a replacement rule edit) or the voice changes. Before such a change takes effect, HereBook shows how much downloaded audio it invalidates and offers "保留旧音频".
- **Cold start / seek into a hole**: pieces start exactly at the target sentence and ramp in size (first ≤ ~60 characters, then each next piece sized so its expected latency fits inside the audio already queued, minus a 2 s margin), all requested at once. Latency expectations are seeded from M0 measurements, then learned.
- **Seek debounce**: no request until the target has been stable for ~600 ms; superseded requests that have not been sent are dropped. Five quick "下一章" presses cause at most one request.
- **Back-fill**: once playback at a new place has been stable for 60 s and the behind setting is above 0, the couple of sentences before the start point are fetched as one hole, so the first "上一句" presses are instant.

### 6.3 Buffer model (user-configurable)
- **向前缓冲 (ahead)**: 2 / 5 / **10** / 20 / 30 / 60 minutes of listening at the current speed. Each option shows its cost at the current speed ("每次定位约消耗 x% 月额度").
  - The first **5 minutes** ("near") are fetched at playback priority.
  - Anything beyond ("deep") is fetched at offline priority and obeys the same budget guard and Wi-Fi rules as downloads. After a seek or cold start only the near part is filled until 60 s of continuous playback.
- **向后保留 (behind)**: 0 / 5 / **15** / 30 minutes (audio minutes at 1x) / 本章 / 全部保留. "全部保留" pins what you have heard, building the audiobook as you listen; it is exempt from the size cap and shown in storage management.
- **Resume reserve**: the next few minutes from each recent book's resume position are never evicted, so pressing play (or a Siri cold start) almost always begins from stored cloud audio.
- **Size cap** for unpinned audio (default 500 MB ≈ 23 h, least-recently-played first).
- Low Data Mode shrinks ahead to the near part. Cellular does not, but deep buffer and downloads default to Wi-Fi only.
- Named thresholds used throughout: `lowWater` = 60 s buffered, `urgent` = 30 s, `grace` = the user's "wait before local voice" setting.
- In flight: 1 playback request at steady state, 2 when below `lowWater` or refilling a deficit over 2 minutes, +1 for an interactive (seek / cold start) request.

### 6.4 Sentence timing inside a piece
Needed for highlight, previous/next sentence, exact resume and local↔cloud switching.
1. A streaming analysis pass over the decoded audio finds silence runs (no full-piece PCM is held).
2. One monotonic alignment (dynamic programming) assigns the piece's N−1 sentence boundaries to silence runs, using character-proportional estimates as the prior, favouring longer silences and sentence-final punctuation. Each boundary gets a confidence.
3. **Audio is only ever entered at a detected silence** (≥ 120 ms, with a short fade-in), never at a bare estimate. Sentences separated by a low-confidence boundary merge into one skip/highlight unit.
4. Offsets and confidences are stored with the piece.

**M0 gate**: on ~2,000 characters of the test book, compare against real `SentenceBoundary` events obtained once through Azure's Speech SDK on the Mac (spike only, not shipped). Pass = ≥ 95% of boundaries within ±200 ms. If it fails: (1) add one `<mstts:silence type="Sentenceboundary-exact">` element per request, which makes sentence pauses a fixed detectable length for ~4–10% extra quota; (2) only if that also fails, a WebSocket backend with real boundary events moves into v1.

### 6.5 Rate limiter (per subscription key)
- **Sliding-window log**: at most **16** request starts in any rolling 60 s (80% of 20), minimum spacing 1 s. Safe whether Azure counts fixed or sliding windows **[U]**; the reserve covers the same key being used in iReadNote.
- Two classes: **playback** (including interactive) before **offline** (downloads and deep buffer). Offline may use at most 10 of the 16 slots, at most 1 in flight while audio is playing, and yields when a playback request has waited 5 s.
- A slot is consumed when a request is sent and refunded only on a definite pre-connection failure (no route, DNS failure, connection refused).

### 6.6 Quota ledger (per key, per month)
- **Accounting**: billable characters (CJK ×2, others ×1, plus markup inside `<voice>`) are reserved when a request is sent, committed on HTTP 200, released only on a definite pre-connection failure. Everything else is recorded as **"可能已计费（未收到音频）"** and shown separately.
- **What the ledger gates**: warnings at 80%; downloads and deep buffer stop at **90%** (keeps ~1.5 h for live listening); above 95% the ahead buffer shrinks to the near part.
- **What it does not gate**: on the free tier, live playback keeps using Azure until **the server** says the quota is gone. The ledger is an estimate (reset day and full-width punctuation billing are **[U]**; the key may be used elsewhere), so it never by itself forces the local voice. A hard local stop applies only to a self-imposed cap on a paid key.
- Month keyed in UTC with a user-settable reset day (default 1); a "校准用量" field takes the figure from the Azure portal.
- Meter in 听书: 已用 / 剩余小时数 / 可能已计费.

### 6.7 Health states and retry

| State | Entered on | Behaviour |
|---|---|---|
| `healthy` | — | Normal scheduling. |
| `degraded` | transport error, idle timeout, 5xx, non-audio body (captive portal) | Probe with **small pieces only** (≤ 80 characters at the buffer frontier). Probe interval scales with buffer health: every 30 s while > 5 min is buffered, 10 s below 3 min, 5 s below 1 min. |
| `recovering` | first success after `degraded` | Piece size grows 80 → 150 → 300 → target on consecutive clean successes and resets on any loss. Offline work resumes only after 3 clean successes or 30 s. |
| `rateLimited` | 429 | Cooldown for the key: `Retry-After` if present, else 10, 20, 40, 60, 120, 240 s (±20%). Probing is **deadline-aware**: next probe = the earlier of the backoff step and "shortly before the buffer runs out", never sooner than 30 s after the last 429. After a successful probe playback resumes at once; offline work restarts slowly (one request per 15 s, then 7.5 s, then 6 s) and halves its rate on any further 429. |
| `quotaSuspected` | 429 on ≥ 4 consecutive probes spanning ≥ 10 min | UI: "本月免费额度可能已用完，或服务繁忙" with 校准用量 and 重试. Probe every 5 min for an hour, then every 30 min (429s are not billed). First 200 → `healthy`. |
| `quotaExhausted` | 403, or an error body mentioning quota | Same probing as above; cross-month jobs resume on the first successful probe, not on the calendar. |
| `authFailed` | 401 | Stop; "密钥或区域无效" with a link to the config. |
| `configError` | ATS / TLS / malformed URL | Stop; shown on the config. |
| piece error | 400 / 415 for one piece | Re-sanitize and retry once; then mark that range local-only so the queue is never blocked. |

**Retry triggers** (cancel the wait and probe now, still through the limiter): any `NWPathMonitor` path change, return to foreground, any success on the same host, or the user tapping retry. On a trigger, requests that have received no bytes for 3 s are cancelled and re-issued on a fresh connection. `NWPathMonitor` is only a trigger, never a gate: the real request is the probe, which is what handles "connected but unusable" networks. Probes use `waitsForConnectivity = false` so failures are immediate and refundable.

**Timeouts**: 10 s idle timeout; **no fixed total timeout**. A response that is still delivering bytes is never aborted (it is already paid for). If its projected completion is later than the buffer will last, a small piece for the most urgent sentences is requested alongside it. After an idle timeout or a mid-transfer drop, the same text is retried at **half size** (floor ~80 characters), never re-sent whole.

**Retry-spend governor**: if "possibly billed, no audio" exceeds 1% of the month within an hour, deep buffer and offline work pause and probing drops to one small piece per minute until a clean success.

**Your elevator scenario** (3 minutes offline, 10-minute buffer, 1.5x): playback continues from the buffer. A handful of small probes fail; nothing reaches Azure, so nothing is billed. On the first path change or successful probe, the ~2–4 missing pieces are restored in roughly 0.5–1.5 minutes. The local voice is never used. If the outage starts with the buffer at 40%, the small urgent pieces are what keep cloud audio going on the weak link.

**When the buffer does run out** (in any non-healthy state) — setting "缓冲用尽时":
- **等待云端，多久后改用本地语音**: 0 / **4 s** / 10 / 30 s / 1 / 3 / 5 min / 永不使用本地语音. The engine keeps running during the wait (never paused or stopped, auto-shutdown off), which is what keeps the app alive in the background.
- The upper options and the default are confirmed by the M0 stall spike: if iOS suspends a silent player after some duration, longer waits are capped there, with the footer explaining why. If long waits prove safe, "wait" can become the default (Q5).
- **Hand-off when the local voice is used**:
  1. The cloud request starts exactly at a sentence a few sentences ahead of the local playhead (lead = enough for 1.5× the recent latency plus 2 s, minimum 2 sentences) and runs to the next paragraph end, so the switch point is a piece start with an exact offset.
  2. Local sentences are rendered ahead in memory, but at most one is queued in the player.
  3. If the cloud piece arrives late, it is entered at its first high-confidence boundary after the local playhead; otherwise it stays cached and the target is re-set once with doubled lead.
  4. Switch back only when ≥ 30 s of contiguous cloud audio is ready, to avoid flapping.
  5. Local audio is gain-matched to the cloud voice (calibrated once per voice). The mini-player and Now Playing show "离线语音".

### 6.8 Playback engine
- One long-lived `AVAudioEngine`: `AVAudioPlayerNode` → `AVAudioUnitTimePitch` → mixer, behind a small protocol so the renderer can be swapped. Cloud MP3 and on-device speech are converted to one canonical PCM format and scheduled back-to-back; decoding is streamed in ~30 s windows.
- **Speed** 0.5x–3x via time-pitch (instant, no re-synthesis, cache stays valid). **M0 gate**: blind A/B at 1.25–3x against the same clip through `AVPlayer`'s voice algorithm, judged by you at your usual speed. If time-pitch loses there, the engine is built on `AVSampleBufferAudioRenderer` from the start, or client speed is capped at the passing value with Azure's server-side rate above it.
- **On-device voice**: `AVSpeechSynthesizer.write(_:toBufferCallback:)` per sentence into the same node, with a watchdog for a missing final buffer. Voice picker lists installed zh voices by quality with a link to Settings; a readiness check warns before the local voice is first needed if no Enhanced/Premium zh-CN voice is installed.
- **Audio session**: `.playback`, mode `.spokenAudio`, background mode `audio`; never deactivated during a stall.
- **Now Playing** (`MPNowPlayingInfoCenter` + `MPRemoteCommandCenter`): play/pause; skip ±15 s in true seconds, landing on the nearest sentence start; next/previous track (AirPods, steering wheel) = user-configurable sentence / paragraph / chapter; rate. Elapsed and duration are per chapter, estimated from character count; rate is published as 0 whenever nothing is rendering.
- Interruptions, route changes (pause when headphones are unplugged) and engine configuration changes are handled explicitly.
- **Sleep timer**: minutes, end of chapter, N chapters; short fade-out.

### 6.9 Text rules before synthesis
Display text → TTS text per sentence → XML escaping.
- Built-in, frozen from the first listening build (so later milestones never invalidate audio): skip URLs, ad lines, "本章完", punctuation-only lines, footnote markers, image alt text.
- User replacement dictionary (plain or regex), scope "仅朗读" or "显示 + 朗读", global or per book — for 多音字 and names.
- Positions are anchored on display text, so rules never shift bookmarks.

### 6.10 Playback behaviour
- **Position**: the playhead is written at every sentence boundary; reading position and listening position are separate. Paging away during playback suspends page-follow and shows "回到朗读位置".
- **Chapter titles** are spoken (setting, default on), followed by ~0.8 s of client-side silence (no billed markup).
- **Front matter** (cover, 制作说明, copyright) is skipped when listening from the start (setting).
- **End of book**: fade out, stop, Now Playing cleared, position kept at the end.
- **Seek units**: 秒/分钟 are listening time at the current speed; landings snap to a sentence start; "词" is treated as 字 for Chinese and as a word for Latin text.
- **First run without a cloud config**: the app is fully usable with the local voice and prompts to import a config.

### 6.11 Components

| Component | Role |
|---|---|
| `PiecePlanner` | Sentences, holes, piece sizing and ramps. |
| `SynthesisScheduler` (actor) | Chooses what to fetch next from playhead, buffer targets and jobs. |
| `RateLimiter`, `QuotaLedger` (actors) | §6.5, §6.6. Injected clock for tests. |
| `ProviderHealth` | §6.7 state machine. |
| `AzureProvider`, `LocalVoiceProvider` | Synthesis. |
| `AudioStore` (actor) | Piece files, coverage map, retention, reconciliation. |
| `SentenceAligner` | §6.4. |
| `PlaybackEngine` | The audio graph. |
| `PlaybackCoordinator` (`@MainActor`) | The single entry point for UI, remote commands and App Intents. |
| `AudioSessionController`, `NowPlayingController`, `SleepTimer`, `OfflineJobManager`, `DiagnosticsLog` | As named. |

---

## 7. Offline audiobooks (cloud voice)

- **What it is**: pinning coverage for a range — 接下来 N 章 / 本卷 / 自选章节 / 全书. Only holes are synthesized, nearest the playhead first.
- **Estimate sheet before starting**, computed from the actual chapters: characters, hours, MB, % of the month, how many of the chapters fit before the 90% guard this month, and months of free quota (or approximate cost on a paid key).
- **Job queue**: persistent, piece-granular, checkpointed after every piece. Pauses on the budget guard, rate limiting, any non-healthy state, or loss of Wi-Fi (if Wi-Fi-only); resumes when conditions return while the app is running.
- **What drives it**:
  1. the app in the foreground;
  2. playback (the job continues while you listen, one request at a time);
  3. one `BGContinuedProcessingTask` per download you start, submitted only from a foreground tap, with system progress UI. If the next request is more than 20 s away (cooldown, guard, Wi-Fi) the task finishes itself with the job left pending; it is not re-acquired in the background. Identifier `…offline.*` with a fresh suffix per submission, registered exactly once.
- **Honest promise in the UI**: "下载会在 HereBook 打开或正在朗读时继续；你启动的下载可以在后台继续并显示进度，但系统可能会暂停它，回到 App 后继续。"
- Never play silence to stay alive while paused (App Review 2.5.4). Background `URLSession` is not used (iOS rate-limits chains of small background tasks).

---

## 8. App Intents and Siri

**Rules**
- Every intent that plays, pauses, resumes, seeks, or changes rate or voice conforms to `AudioPlaybackIntent`, lives in the main app target (with `allowedExecutionTargets = .main` on iOS 27), and calls `PlaybackCoordinator` only.
- Intents that can start audio use `supportedModes = [.background, .foreground(.dynamic)]`; they continue in the foreground only if background activation fails.
- `perform()` returns once playback is **committed** (session activated, engine started, first buffer scheduled), not once audio is audible, with a 5 s internal deadline. Source order: stored cloud audio (the resume reserve makes this the normal case) → a cloud request under the user's `grace` setting → local voice.
- Cold start must not wait for library scanning or parsing: resume position and stored pieces are read straight from SQLite. Launch before first unlock after a reboot fails with a clear spoken message.
- Simplified Chinese Siri uses App Shortcut phrases only **[V as of iOS 27.2]**. Each phrase carries at most one parameter, which must be an enum or entity; 3–5 phrase variants per shortcut; book suggestions refreshed after every import or delete.

**v1 App Shortcuts (voice, no setup; 8 of 10 slots)**

| # | Intent | Parameter | Example |
|---|---|---|---|
| 1 | 播放 / 继续朗读 `PlayBook` | optional book (default: current); starts at resume position | "用〈App名〉继续朗读" |
| 2 | 暂停 `PausePlayback` | — | "〈App名〉暂停" |
| 3 | 跳转 `Navigate` | 上一句 / 下一句 / 重读本句 / 上一段 / 下一段 / 上一章 / 下一章 | "〈App名〉下一章" |
| 4 | 快进快退 `SeekPreset` | 后退 / 前进 × 15 秒 / 30 秒 / 1 分钟 / 5 分钟 / 100 字 | "〈App名〉后退三十秒" |
| 5 | 语速 `SetRate` | presets 0.75–3x | "〈App名〉两倍速" |
| 6 | 睡眠定时 `SetSleepTimer` | 15 / 30 / 60 分钟 / 本章结束 / 关闭 | "〈App名〉三十分钟后停止" |
| 7 | 切换语音 `SwitchEngine` | 云端 / 本地 / 自动 | "〈App名〉用本地语音" |
| 8 | 阅读状态 `GetReadingStatus` | — (book, chapter, progress, time left, buffer, quota) | "〈App名〉读到哪了" |

**v1 Shortcuts-app actions**

| Intent | Parameters |
|---|---|
| `Seek` | amount (any number), unit 句 / 段 / 字 / 词 / 秒 / 分钟 / 章, direction — the brief's "last/next X characters/words/time" |
| `PlayBook` (full form) | book, from 继续 / 本章开头 / 全书开头 |
| `GoToChapter` | chapter entity or number |
| `TogglePlayPause`, `StopPlayback` | — |
| `SetRateValue` | number |
| `OpenBook` | book |
| `GetStatus` | returns book, chapter, progress, buffer seconds, engine, quota used |
| `GetCurrentSentence` | returns text |

Free with these: Action button, Back Tap, and automations such as "CarPlay 连接时 → 继续朗读".

**v1.x**: voice shortcuts for 添加书签 and 下载后面 N 章 (on iOS 26 this only enqueues; on iOS 27 it can run as a `LongRunningIntent`); actions `SetVoice`, `SetBuffer`, `SetFallbackPolicy`, `GoToProgress`, `SpeakText`, `ImportBook`, `SearchBooks`; Control Center play/pause and sleep-timer controls.

---

## 9. UI (Liquid Glass, minimal)

- Glass comes only from standard components: `TabView`, toolbars, sheets with detents, menus. No custom bar or sheet backgrounds; `Glass.regular` only; the reading page is opaque content.
- **Root**: `TabView` with 书架 / 听书 / 设置, tab bar minimising on scroll, mini-player in `.tabViewBottomAccessory`.
- **Reader**: full-screen cover; chrome toggled by a centre tap (no glass on screen while reading, which keeps page turns smooth). The cover-zoom transition is used only if its built-in swipe-to-dismiss can be suppressed so page-turn gestures never close the book (M0 prototype); otherwise a plain transition.

Screen inventory:

| Where | Screens |
|---|---|
| 书架 | Book grid/list with search and import |
| 听书 | Now playing, buffer bar (played / buffered / target), engine and health status, quota meter, downloads and jobs |
| 设置 | 语音配置 list → config detail (import confirmation, Azure form, voice pickers, 试听, export); 缓冲与离线; 朗读规则 (dictionary editor); TXT 目录规则; 存储管理; 隐私; 诊断日志 |
| Sheets | Full player, reader appearance, TOC / bookmarks / search, offline range + estimate |
| First run | Privacy notice; "import a config or start with the local voice" |

Accessibility: Dynamic Type in chrome, VoiceOver labels, Reduce Transparency / Increase Contrast / Reduce Motion checked on every reading theme.

---

## 10. Data and storage

- **SQLite (GRDB)**: `book`, `chapter`, `position` (reading and listening), `bookmark`, `ttsConfig` (original JSON without secrets), `replacementRule`, `audioPiece` (book, chapter, character range, per-sentence TTS hashes, voice fingerprint, file, duration, sentence offsets + confidence, pinned, last played), `quotaUsage`, `offlineJob`, `settings`, `diagnostic`.
- **Audio**: one MP3 file per piece under `Application Support/Audio/<book>/<chapter>/`, excluded from backup. Written to a temp file, synced, renamed, then indexed in one transaction. Pinning is a flag; eviction is a file delete plus row delete.
  - **Nothing that cost quota is stored in `Caches`**, which iOS may purge.
  - At launch and on any read failure the index is reconciled with the files (missing file → not cached; file without a row → removed).
- **Books**: `Application Support/Books/<id>/` (original + normalised text). **Fonts**: `Application Support/Fonts/`.
- Database and audio use file protection "until first user authentication" so playback works while locked.
- **Backup position**: books, positions, bookmarks, rules and configs (without keys) are in device backups; audio is not and must be regenerated after a restore.

---

## 11. Testing

- **Core unit tests** (`swift test`): splitter, piece planning, coverage map (incl. "changing piece size or app version invalidates 0 bytes"), config codec and round-trip (your JSON as a fixture with the key redacted), SSML escaping, billable counting.
- **Deterministic simulations** with an injected clock and scripted provider (latency is a parameter): 3-minute outage with the path still "satisfied"; 5 s up / 20 s down flapping for 10 minutes; weak link with 20% loss; captive-portal HTML; 429 bursts with and without `Retry-After`; quota exhaustion reported as 403 and as 429; rapid chapter skipping. Assertions: ≤ 16 request starts in any 60 s window; no local voice while the buffer covers the outage; "possibly billed, no audio" ≤ a set fraction of delivered audio; N rapid skips → ≤ 1 billable request; ledger reservations never exceed the guards.
- **Format tests**: the 天才俱乐部 EPUB as the torture fixture (576 chapters, nested TOC, `*`/`:` names, WebP, embedded fonts), referenced by path, never committed; an EPUB with `<title/>` and `<a id="x"/>`; TXT in GB18030 / Big5 / UTF-16.
- **Live Azure smoke tests**: opt-in by environment flag, using the gitignored fixture, a few hundred characters per run.
- **App Intents**: unit-test `perform()` with injected dependencies; AppIntentsTesting on the iOS 27 simulator.
- **Device checklist** (not possible in the simulator): the M0 matrices below, hours of locked-screen playback through outages, AirPods / CarPlay controls, Chinese Siri phrases, `BGContinuedProcessingTask`.
- **Diagnostics log** (in the app from the first listening build): request outcome, status, `Retry-After`, latency, state transitions; no book text, no key; exportable. This is how production-only unknowns get resolved.

---

## 12. Milestones

Sizes are relative (S / M / L). "FUB" = first usable build: you can listen to your EPUB with the Azure voice.

| # | Milestone | Size | Done when |
|---|---|---|---|
| M0 | **Spikes + skeleton** (table below) | M | Every gate below has a recorded result and the plan is amended where a gate fails. |
| M1 | **Books + text core**: chapter model, GRDB schema, TXT + EPUB import, splitter, minimal list library, plain scrolling chapter view | M | Test EPUB imports with correct nested TOC and front matter flagged; TXT encodings pass. |
| M2 | **FUB "能听"**: config import (paste/file) → Azure provider; built-in text rules; piece planner + coverage map; simple limiter; ledger; audio store; engine with speed; sentence highlight + tap-to-read in the scrolling view; mini player; Now Playing; playhead persistence; sleep timer; privacy notice; diagnostics log | L | A chapter plays from Azure with highlight, screen locked, ≤ 1 audible seam per 50 joins; relaunch resumes at the same sentence. |
| M3 | **Resilience**: health states, retry triggers and governor, ahead/behind settings, quota meter + calibration, local-voice bridging and hand-off, simulation suite | L | Simulation suite green; elevator and garage walks on a device show no local voice with a covering buffer; diagnostics confirm no billed-but-lost bursts. |
| M4 | **Paged reader + appearance**: CoreText pagination, paging, themes, fonts, TOC, bookmarks, search, full player | L | Page turns hold 120 Hz in Instruments on device; re-anchoring after a font change lands on the same sentence. |
| M5 | **Siri / Shortcuts** v1 set, zh-Hans phrases | M | All 8 shortcuts work by voice in Chinese; cold start reaches committed playback in ≤ 5 s in 20 of 20 trials. |
| M6 | **Offline audio**: job queue, estimate sheet, `BGContinuedProcessingTask`, downloads UI, storage management | M | A range downloads with the app backgrounded and the phone locked; cancel and swipe-away both leave a resumable job; the 90% guard holds. |
| M7 | **MOBI/AZW3**, rule dictionary editor, TXT chapter-rule editor, config export, Azure setup form, voice list / 试听 | M–L (depends on Q1) | DRM-free samples open; DRM files refused cleanly; config round-trip test passes. |
| M8 | **Polish**: accessibility, performance profiling, iPad layout check, TestFlight | S | v1 complete. |

**M0 spikes and gates**

| | Spike | Gate / output |
|---|---|---|
| a | Azure measurement with the real key (≤ ~5,000 characters total, at a time you agree): first-byte and finish latency for 80 / 300 / 700 characters; whether the response is streamed; a real 429's status, headers and body (provoked with 1-character inputs); punctuation-only input; whether `voices/list` counts toward the limit | Latency model that seeds §6.2/§6.7; numbers in §6.1 restated. |
| b | Sentence timing: Speech SDK boundary events as ground truth (Mac, spike only) vs. §6.4 alignment | ≥ 95% of boundaries within ±200 ms, else the `mstts:silence` fallback is tested the same way. |
| c | Cold-start intent matrix on a device: trigger {Shortcuts app, Chinese Siri phrase with device locked, Action button, automation} × state {suspended, system-terminated, swiped away, another app playing, during a call} × source {stored MP3, local voice, network} | Time to committed playback and every error code; ≤ 5 s for stored audio in all non-call cases. |
| d | Silent stall on a locked device: engine running, nothing scheduled, network off for 1 / 3 / 10 / 30 minutes, with a heartbeat and one request per 10 s | Longest stall after which the app still resumes on its own → sets the `grace` options and default (Q5). |
| e | Engine: gapless joins; time-pitch A/B at 1.25–3x (overlap 8/16/32) vs `AVPlayer` | Your verdict at your usual speed decides the renderer. |
| f | Local voice: `speechVoices()` dump on iOS 27; `write` with each zh voice, mid-session with the screen locked for 30 min, and in a background-launched process | Confirms no Siri voices; lists usable voices and formats. |
| g | `BGContinuedProcessingTask` on device with an artificial 60 s wait; whether the `processing` background mode is needed | Confirms §7 rules. |
| h | UI prototypes: `tabViewBottomAccessory` mini-player; reader cover with zoom vs page-turn / edge-swipe gestures | Decides the reader transition. |
| i | Project skeleton: Xcode project, `HereBookCore`, Swift 6 + MainActor default compiling one audio intent, one entity + query, one enum and the shortcuts provider; `swift test` running | Builds clean. |

**Unknowns the design tolerates either way** (observed later through the diagnostics log, not blocking): the exact quota-exhausted response (403 vs 429), the quota reset day, full-width punctuation billing, fixed vs sliding rate window, whether aborted requests are billed.

---

## 13. Risks

| Risk | Mitigation |
|---|---|
| ~15 h/month of free cloud audio is less than you listen | Clear meter and estimates; paid-key numbers; manual multi-config list in v1.x; good local-voice hand-off. |
| Quota spent on audio never received (bad links) | Small probes, half-size retries, never abort progressing responses, reserve-at-send ledger, retry-spend governor, simulation assertions. |
| Sentence timing not accurate enough | M0 gate b; `mstts:silence` fallback; WebSocket backend as last resort. |
| Cold-start audio from Siri unreliable or slow | M0 matrix c; resume reserve; foreground continuation as fallback. |
| iOS suspends a long silent stall | M0 spike d; engine never stopped; `grace` capped by the measured limit. |
| Time-pitch quality at your speed | M0 gate e; renderer behind a protocol; server-side rate option. |
| `AVSpeechSynthesizer.write` bugs; iOS 26 Mandarin regressions reported | M0 spike f; watchdog; convert from delivered format; test on 26.x and 27.x. |
| Paid-for audio lost or orphaned | Coverage map, key-independent fingerprint, Application Support storage, reconciliation, invalidation warnings. |
| iReadNote JSON variants not seen | Tolerant parser; unsupported configs saved with a reason; fixture tests. |
| MOBI/KF8 effort and malformed files | Last milestone; approach chosen by Q1; fuzzing if own parser. |
| App Store (if released) | No competitor names in metadata; first-run notice; fully usable with on-device voices for review; leave the mainland storefront out initially (ICP, publishing permit, AI-content declaration). |

---

## 14. Questions for you

**These change the design or block M0/M1:**

| # | Question | Assumed until answered |
|---|---|---|
| Q1 | Personal use only, or a public App Store release? And how will it be installed (paid developer account / TestFlight, or free 7-day provisioning)? | Personal first, built App-Store-clean. Decides the MOBI approach and naming rules. |
| Q2 | Which iOS versions are on your devices? | Floor 26.1; 27.0 if everything you own runs iOS 27. |
| Q3 | How many hours a day do you listen, and at what speed? With ~30 min/day of free cloud audio, do you want (a) the local voice for the rest, (b) a paid key, or (c) several configs in a manual failover list? | (a) for v1. |
| Q4 | What speed does `ratePercent` 0.66 sound like in iReadNote? | Unknown; HereBook starts at 1.0x unless you choose "沿用原语速". |
| Q5 | When the buffer is empty: prefer waiting in silence for the cloud (as long as iOS allows), or switching to the local voice after a few seconds? | Local voice after 4 s, back to cloud at a sentence boundary; revisited after spike d. |
| Q6 | Chinese display name for Siri phrases? | Needed before M5. |
| Q7 | Will you keep using iReadNote with the same key, and do you have Azure portal access to read usage? | Yes to both. |
| Q8 | Are you mostly on mainland-China networks? | Unknown; affects latency expectations. |
| Q9 | Should chapter titles be read aloud? | Yes. |
| Q10 | Is MOBI/AZW3 as the last v1 milestone acceptable? | Yes. |
| Q11 | Is a physical iPhone available for the M0 spikes (required for c, d, f, g)? | Yes. |

**Assumptions (tell me if wrong):** iPhone-first, also runs on iPad; no cross-device sync in v1; request size defaults to 300 characters with your 700 as the cap; only iReadNote's TTS-source JSON is supported, not its other export kinds; sentence timing is estimated on-device, subject to the M0 gate.
