# HereBook — Product & Technical Plan

Status: draft 8 (2026-11-30). **Milestone 1 is built and checked in the simulator**: Microsoft Azure working with every feature of the owner decisions of 2026-11-29 and 2026-11-30 (§0): speed as a synthesis setting with the speed popover, the request ladders, Add Voice and the voice editor, user themes, Apple's Chinese fonts, collapsible contents, the hold-to-scrub slider, haptics H1–H4, the status bar and the Dynamic Island tap, Downloads for offline listening with Play First, the Siri renames and the Siri Shortcuts page (§4–§12, and the measured numbers in §12). Test build 3 is on the owner's iPhone. Still to do on a device: the M8 checks (§12), Siri by voice, and the background driver of Downloads. After milestone 1: the OpenAI-Compatible provider (§5.7).
Revised after three independent reviews and two rounds of owner decisions; §6.2 and §6.7 made exact after the retry rules were implemented and simulated (`HereBookCore`, 865 tests). 2026-11-29: readings taken while building the listening layer added to §4.1 (re-import), §6.2 (保留旧音频), §6.6 (store losses, salvage after a kill), §6.7 rule 5 (is the answer whole) and §6.9 (joins); readings taken while building the first screens added to §2 (re-import question), §3 (one window), §4.1 (misnamed files), §6.6 (reminder not built yet), §6.7 step 5 (本地语音), §6.11 (opening a book to read), §10 (consent, 听书) and §11 (Keychain cleanup); readings taken while building M4 and M5 added to §4.1 (bookmarks), §4.5–4.7 (reader, appearance, search), §6.9 (lock-screen skip, artwork), §6.11 (回到朗读位置), §7 (memory release), §8 (launch, chapters, status), §10 (reader controls, consent), §11 (theme picture), §12 (open gaps) and §15 (Q4).
Toolchain on this Mac: Xcode 27.1, iOS 27.1 SDK, Swift 6.4, simulators iOS 26.2–27.2.

HereBook is a native iOS e-book reader for Chinese books whose main feature is listening: it reads any book aloud with a cloud neural voice (Microsoft Azure TTS, added in the app with a region and the user's own key, §5), falls back through a user-ordered list of cloud configs, and finally to on-device voices. Chinese UI, Liquid Glass, as few screens and dependencies as possible.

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
| Speed (2026-11-29, 11-30) | A free speed, 0.5x–2x on a 0.05 grid, set with a slider that follows the HIG (tortoise and hare, the value shown, a way back to 1x, a 1x detent). The speed is a **synthesis setting**: the server makes the audio at the new speed, so the change is applied when the slider is **released**, never while it moves (§6.9, §10). After test build 6 (decisions 49–50): **each voice has its own speed** (every cloud voice config, edited in the voice editor; the on-device voice in Settings → On-Device Voices); the player's speed control, Siri and the lock screen set the speed of the voice playing now, or the current voice while paused. **A release stops at once** and the current sentence starts again from its beginning at the new speed (20 characters, then the first request size, then the later size); audio stored at that speed plays instead (going back to a speed reuses its audio), and nothing is deleted. Closing the popover after a change asks whether to clear this book's audio buffered at other speeds of that voice (never downloads) (§6.9, §10). |
| First request (2026-11-29) | With an online voice and no audio stored at the play position, the first request is small: **"First Request" 100 characters**, a per-voice setting, then the voice's request size. After a speed change: **20, then 100**, then the request size (§6.2). |
| Skip steps (2026-11-29) | Every unit keeps its own amount, with a sensible default per unit (30 seconds, 1 sentence, 1 paragraph, …) (§8). |
| Themes (2026-11-29) | Users make their own themes: changing a built-in theme makes a draft, and a name prompt saves it. The five built-in themes are read-only (§4.6). |
| Fonts (2026-11-29) | Chinese fonts are listed: the installed ones and Apple's downloadable Chinese families (§4.6). |
| Contents (2026-11-29) | A nested contents (the test book's 卷 and chapters) shows its upper levels collapsible, **collapsed by default**; the one holding the current chapter opens so it can be shown (§10). |
| Adding a voice (2026-11-29, 11-30) | **Add Voice** is a provider list (Microsoft Azure only in milestone 1), then three pages: region (a picker) and key, checked by fetching the voice list; the voice (Xiaoxiao Multilingual by default) with Advanced (pitch, quality, request sizes, style and more); the name ("Microsoft Azure <voice>"). **JSON import is removed from the UI** (the package importer stays for tests and a DEBUG launch argument) (§5). |
| Voice editing (2026-11-29, 11-30) | Everything about a voice can be edited except its region and key (§5.6). After test build 4 (decision 46) the editor works like an iOS Contacts card: edits are a draft and nothing changes until the checkmark saves all of them at once; Back with changes asks "Are you sure you want to discard your changes?" (Discard Changes), and the swipe back is off while there are changes. |
| Reader chrome (2026-11-29, 11-30) | The status bar shows with the reader's bars in every page turn. No Contents button: the chapter-title capsule opens the contents and grows into the freed room. The contents segments are icons (list, bookmark, magnifying glass). The library's sort is in a More (`ellipsis`) menu (§10). |
| Scrubber (2026-11-29, 11-30) | Holding the bottom bar's center capsule turns it into a line-and-dot slider through the current chapter; the chapter buttons are pushed out; the text moves by page or scrolls; at an end, movement toward the end is ignored and reversing moves at once (§4.5). After test build 3 (decisions 28 and 31, built in 2ae2257): a tap acts as before, a 100 ms hold or a sideways swipe opens the slider at once, and the text follows the slider exactly. |
| Haptics (2026-11-29) | A haptic when the capsule turns into the slider, one per page step, and the app audited against the HIG: four haptics in all, H1–H4 (§10). |
| Dynamic Island tap (2026-11-29) | In Scroll and Scroll (Infinite), a tap on the status bar goes to the start of the chapter, never the book's start; only while the bars (and so the status bar) show (§4.5). |
| TXT parts (2026-11-29) | Scroll (Infinite) joins the parts of a long TXT chapter seamlessly, with no performance loss (low priority; built) (§4.5). |
| Downloads (2026-11-29, 11-30) | The proactive buffer is **Downloads / 离线下载**: from the library's long-press menu and 听书, a sheet asks how many hours (a slider to 20 h, and a typed number with no upper limit); it downloads without playing, in the background, pauses and resumes, and survives a lost link or a killed app. Each download is a record (a gray bar with the downloaded parts in blue, the voice, speed, length and size) in a list with swipe-to-delete. **Downloads never delete themselves**; a voice or speed change never deletes one. If the free characters run out, it **continues with the next voice** in the list (§9). |
| Play First (2026-11-30; decision 51 after test build 6) | **Play First / 优先播放 is a reorderable list again: Current, Short-term Buffer, Downloads** by default; the on-device voice is always last. Current is the current voice at its speed, from stored audio (the short-term buffer or a download made with them) or live; Short-term Buffer is audio buffered with another voice or speed; Downloads are downloads made with another voice or speed. Nothing is cleared on a voice or speed change; a short notice and a status line say when a change is not heard at once (§6.11). (FINAL v4 had two options, Current or Downloads.) |
| Keep Behind text (2026-11-29) | The "Keep Everything … audiobook" sentence is removed (§6.3). |
| Siri (2026-11-30) | Every action is named "Audiobook …" / "听书…" (one exception since requests-9, decision 62: the options of Move, Sleep Timer, Speed and Switch Voice are titled by the words alone); **Audiobook Continue** plays the last book with no parameter; the Siri sleep-timer length is a stored setting (5–60 min, step 5, default 15); Settings → **Siri Shortcuts** lists the actions with what to say, **with no create buttons** (owner: "Yes, no create buttons") (§8). |
| Providers (2026-11-30) | **Milestone 1 is Microsoft Azure working fully with every feature.** The OpenAI-Compatible provider (a form, not JSON: server, optional key, model, voice, and an "Extra fields" box under Advanced, owner: "agreed") is designed (design-4) and comes after milestone 1 (§5.7). |
| Full player voice row (2026-11-30, decision 29) | Tapping the voice in the full player opens the voice configurations, as on 听书, inside the player's sheet (built, 2ae2257). |
| Speed popover (2026-11-30, decision 30) | No − and + buttons: the slider (with its live value, the 1x detent haptic, commit on release, VoiceOver steps of 0.05x), Normal Speed and the footnotes (owner: "remove the -/+ buttons, keep it simple"; built, 2ae2257). |
| Scrub follows exactly (2026-11-30, decision 31) | The text follows the slider every frame in every page turn, with no per-frame cap or catch-up (paged turns show the target page directly); a brief blank slice is preferable to lag (built, 2ae2257). |
| Font downloads (2026-11-30, decision 32) | On the iPhone, Apple's Chinese font downloads stalled at a small percentage. The cause is iOS: it downloads Apple's font assets only over Wi-Fi, outside Low Data Mode, and CoreText reports no bytes while an asset downloads. Built (676378d): progress from the asset sizes, "Downloading 43.7 MB…" while it downloads (the ring's turning arc dropped by the owner, 1616fbb), a line that says what it waits for (Wi-Fi, Low Data Mode off, a connection), and no time limit while it waits. Kaiti stays two families (decision 36). |
| Default page turn (2026-11-30, decision 33) | Scroll (Infinite) is the default page turn (built, 8f88174). |
| Cellular data (2026-11-30, decisions 34–35) | HereBook puts no cellular, expensive or constrained-path rule on font downloads (built, 676378d). iOS itself holds Apple's font assets until Wi-Fi: only the undocumented CoreText attribute `kCTFontAllowCellularDownloadAttribute` lifts that, so Release builds don't use it and the font row says "Waiting for Wi-Fi" (owner question: ship it or not; DEBUG `-HBFontAllowCellular 1` tries it). Buffer on Wi-Fi Only defaults to off and a download's Use Cellular Data starts on (built, ae71f6b); a change made in the sheet is kept, and test build 3's saved default (off) is dropped. |
| Kaiti (2026-11-30, decision 36) | Kaiti stays two families in the font list ("Huawen Kaiti" and "Kaiti"), as iOS reports them. |
| Pinned volume (2026-11-30, decision 37) | In a nested contents, an open volume's row stays pinned at the top as its chapters scroll; its chevron closes it, and the other volumes are then a tap away (§10). |
| Play and the listening position (2026-11-30, decisions 38–39) | Play with no listening position starts at the first sentence of the reading page (as before); with one, every play (the reader, the players, 听书, the lock screen, Siri) resumes it wherever the reader is, and the reader goes there. Only 从这里朗读 moves it (§6.11, §8). |
| Paused highlight (2026-11-30, decisions 40–41) | While paused or stopped, the listening sentence keeps a lighter highlight of the same hue in every theme and page turn; the reader opens a book at the later of its reading and listening positions; 回到朗读位置 shows, paused or playing, while no part of the listening sentence is on screen (decision 47) (§6.11). |
| Auto-follow (2026-11-30, decisions 47–48, 53) | When playback moves to the next sentence the text follows only if the highlighted sentence is on screen and the reading surface has not been touched for 1 s; otherwise that move leaves the text where it is, with no catch-up. 回到朗读位置 works on the first tap, also while the text still moves from a fling (§6.11). (The follow test is replaced by decision 64.) |
| Same voice (2026-11-30, decision 52) | Two configs are the same voice when their fingerprints match: the same voice, style, role, style strength, speaking language, pitch, output format and speed; the key, region, host and name never count. Their stored audio and downloads are shared, and a switch between them (by hand or by quota failover) restarts nothing and buys nothing again (§5.5). |
| Cloud status (2026-11-30, decision 55) | The cloud status under the voice in 听书 and the full player, and a voice's status in its row and editor, show only what the listener can act on: key rejected, no key, key readable after unlock, quota (may be) used up, configuration error, storage full, no cloud voice available, and the consent still owed. **Network trouble is not shown** (offline, weak connection, reconnecting, service trouble, too many requests) and has no Try Again: HereBook retries it itself, and `degraded` ends only with the next text request, which a paused player never sends, so "Weak connection" stayed up on a good network and Try Again seemed to do nothing (owner: "limit it"). Nothing shows when all is well. The retry and back-off rules of §6.7 are unchanged. |
| Tried speeds (2026-11-30, decision 57) | When the speed popover closes at the speed it opened with, this book's short-term audio of that voice bought during the popover at the other speeds tried is deleted without asking (never downloads, older audio, other books or voices); when it closes at another speed, the clear question also covers the tried speeds (§6.11). |
| Back to Listening Position (2026-11-30, decision 58) | 回到朗读位置 always animates to the sentence in the same time, 0.35 s ease-in-out, however far it is, at rest or during a fling: the scrolling text glides there (from a screen short of it on the side it comes from when it is more than two screens away or in a chapter not laid out where the text is; Scroll (Infinite) shows the chapter it comes from beside it, so the glide crosses their join), and the pages play one turn toward its page. Under Reduce Motion it moves at once (§6.11). |
| Previous / next track (2026-11-30, decision 59) | The remote controls show ⏮ ⏭, not ±15: the skip commands are off (no `preferredIntervals`), so the lock screen, Control Center, CarPlay's Now Playing and the Dynamic Island show previous / next track, which do the **Previous / Next** step (Settings → Reading Aloud → Skip Steps → Previous / Next, renamed from Headphone Previous / Next). A car's fast-forward / rewind does one Previous / Next step per press or hold, on release. Every remote command received is logged (owner: "maybe you just simply change the +- 15s buttons to ⏮ ⏭ buttons?") (§6.9, §8). |
| Resume after short interruptions (2026-12-01, decision 60) | **Settings → Reading Aloud → Resume After Short Interruptions**, off by default: HereBook obeys the system's resumption recommendation unless it is turned on. On, an interruption that began while playing, lasted at most 3 s and ended without the recommendation resumes anyway, never when the audio would play from the phone's speaker or receiver; a pause during it is kept. The owner's drive (test build 8): opening the car door interrupted playback on AirPods for 0.3 s and iOS said not to resume, where iReadNote plays on (owner: "do obey by default, but make it an option in the settings") (§7). |
| Long-form audio session (2026-12-01, decision 61; **tried in test build 9 and reverted**) | Build 8's log of the owner's drive (CarPlay connected, audio on AirPods) holds no command from the car's physical buttons, which work in iReadNote and Music: they never reached the app. Test build 9 tried route sharing policy `.longFormAudio`, Apple's setting for audiobook and podcast players. The physical next and previous still never reached the app; while CarPlay was connected the output flipped between the car and the AirPods every few seconds (10 route changes in 49 s), activations landed on the car's speakers, and two resumes after short interruptions failed with `'!pla'`. The session is back on the default policy, which follows the output the listener chose, and a resume or play the system refuses with `'!pla'` is tried again for a few seconds (§7). The diagnostics log carries the output route (port types only) with every session event and remote command, a route change's raw reason and previous outputs, and what the system said about an interruption (§6.9). |
| Siri option titles are the spoken words (2026-12-01, decision 62, requests-9) | "Hey Siri, Audiobook Last Paragraph" did nothing on the phone while "Audiobook Continue" worked: Siri builds a phrase with an option from the option's **title** only, never its synonyms, and every title began with "Audiobook" (decision 22), so the phrase stored was "Audiobook Audiobook Last Paragraph" (seen in the build's `Metadata.appintents/root.ssu.yaml`). Every option of Move, Sleep Timer, Speed and Switch Voice is now titled by exactly the words said after the app name ("Last Paragraph" / 上一段, "Faster" / 加快, "On-device Voice" / 本地语音, "Automatic Voice" / 自动选择语音, "Timer Off" / 取消定时), never starting with Audiobook, HereBook or 听书; raw values are unchanged. The Shortcuts app's and Spotlight's option tiles therefore read "Last Paragraph" without the prefix (the one exception to decision 22; intent titles and short titles keep it). New phrase "Audiobook timer off" / "听书取消定时" (`\(.applicationName) \(\.$timer)`). A test reads the built phrase index (§8). The in-app diagnostics log records every intent that runs (`intent`: which, its option, done / failed / overdue, milliseconds), so a device report shows whether Siri ran one. |
| Skip and Siri steps (2026-12-01, decision 63, requests-9) | The buttons and Siri each have their own **Go Back / Go Forward** step (30 s) and **Jump Back / Jump Forward** step (5 min); Jump was Big Step (大步) and is **跳回 / 跳过** in Chinese ("Hey Siri, Audiobook Jump Back" / "听书跳回"). **Previous / Next always does the buttons' Go Back / Go Forward step**; the Previous / Next picker is gone. The full player's go-back and go-forward buttons use that step (30 s by default, numbered symbol when SF Symbols draws the seconds; until now fixed ±15 s), and a touch and hold offers Jump Back / Jump Forward. Siri's steps start as the buttons' (on an update, as the stored steps, so Siri moves as before). **Skip Steps** has two sections, Buttons and Siri Only, of summary rows ("Go Back / Go Forward — 30 seconds ›") that open a one-step editor (Amount "30 seconds", the five units listed). **Siri Shortcuts** gives Audiobook Move a section of its own with every option as a sub-item and its quoted phrase, the steps first: Go Back, Go Forward, Siri's Step, Jump Back, Jump Forward, Siri's Step, then the fixed moves (owner: "list every item as a sub-item under the Audiobook Move"). The decision 59 row stays as history (§6.9, §8). |
| Read-along following (2026-12-01, decision 64, requests-10) | The text follows the voice or is detached. While it follows, every change of the listening sentence, read aloud or moved while paused by a control, moves the text so the sentence's first line sits a fifth of the way down the visible text (below the top bar, above the bottom bar or the reader's player); a sentence between the top of the visible text and that line is left where it is, and a tall one is raised to fit. Under Reduce Motion or VoiceOver it moves only once the sentence passes 60% of the visible text. The user's own move (drag, page turn, status bar tap, scrub, VoiceOver's scroll, a jump from the contents or the chapter buttons) detaches it; Play, Read from Here, Back to Listening Position, the reader's headphones and the book opening at the sentence follow again, and so does a move of the user's that leaves the sentence in the upper third (not one back to re-read) or the voice reaching the part above the line. A finger on the text, the sentence menu, a scrub's hold or the second after a touch skip that one change (owner: "auto scroll on next sentence change so that the highlight sentence keeps being on the upper part of the screen") (§6.11). |
| Car buttons are track commands (2026-12-01, decision 67, requests-10) | The owner's sysdiagnose from the drive with test build 10 shows why the car's physical ⏮ ⏭ never worked: wireless CarPlay sends them as "in context" next / previous commands, and MediaRemote turns those into **next / previous chapter** commands whenever the now-playing info has a chapter count above 1. HereBook published the book's chapter count (576 for the test book), and `MPRemoteCommandCenter` has no public chapter command, so all 21 presses were rejected inside the app before any handler ran ("undeliverable", `MPErrorDomain` 5), on the AirPods and on the car's speakers alike; iReadNote publishes no chapter count, so the same presses reached it as next / previous track. Now Playing no longer carries `MPNowPlayingInfoPropertyChapterNumber` or `MPNowPlayingInfoPropertyChapterCount`, so the car's ⏮ ⏭ arrive as previous / next track and do the buttons' Go Back / Go Forward step (decisions 59, 63). Also seen: the car's pause is not a command but the car borrowing the main audio (an interruption), and its play is the car giving it back followed by a play command (§6.9). |

Rows dated 2026-11-29 and 2026-11-30 are built (test builds 1 to 3) unless the row says otherwise.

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
| Listening | Azure voices added in the app (Add Voice, §5.6); several configs in a manual fallback order; sentence highlight, auto page-follow, tap a sentence → "从这里朗读"; speed 0.5x–2x made by the voice (§6.9); sleep timer; mini and full player; lock screen / AirPods / CarPlay Now Playing controls |
| Buffer | User-set ahead and behind sizes, user-set request size, rate limiter, usage meter, health-aware retry, final fallback to on-device voices with a user-chosen wait |
| Downloads (proactive buffering) | Long-press a book or 听书 → Download for Offline… → hours of listening (slider to 20 h, or typed with no limit); downloads with the cloud voice without playing; runs in the background like a download; pause, resume, survives a lost link or a kill; a Downloads list with records and swipe-to-delete; Play First (§9, §6.11) |
| On-device voices | Every installed voice iOS lists, grouped by language, with preview; guidance to install more in Settings; pointer to the Piper app |
| Siri / Shortcuts | §8 |
| Text rules | Built-in junk skipping and XML escaping from the first listening build; user replacement dictionary (多音字) |
| Config | Add Voice (provider list → Azure region and key → voice and Advanced → name), the voice editor, voice list and Play Sample. JSON import is not in the UI (decision 25); the package importer stays for tests and the DEBUG `-HBImportConfig` (§5.1) |
| Languages | English and Simplified Chinese UI, following the per-app language setting |
| Privacy & support | Key in Keychain; consent screen before the first cloud request; no analytics; on-device diagnostics log (no book text, no key) |

### v1.x
The OpenAI-Compatible provider after milestone 1 (§5.7; then an OpenAI preset and Gemini as more rows of the provider list), QR / deep-link config import, Wi-Fi transfer, 繁简转换, Control Center controls widget, per-book voice and speed, listening statistics, iCloud sync of progress and settings, settings/config backup export, narration/dialog voices, per-punctuation pause control, notes and highlights, more Shortcuts actions.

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
- **Page turns**: Slide, Curl, No Animation (无; in English "None" already names 向后保留's 不保留), Scroll (滚动) and Scroll (Infinite) (无限滚动), below. **Scroll (Infinite) is the default** (owner, decision 33, 2026-11-30): for anyone who has not chosen a page turn, and for an unknown stored value; a stored choice is kept. (Slide was the default until then.)
- **Re-layout**: only a re-layout after a size, font, margin or rotation change re-anchors, starting the page at the line the reader was on. Opening the book, a contents entry, a bookmark, a search hit and following the voice all lay the chapter out from its start, so page breaks do not depend on how the reader arrived; the place may then sit mid-page rather than on the first line.
- **Scroll (滚动) and Scroll (Infinite) (无限滚动)** (decided 2026-11-29): two page-turn options beside Slide, Curl and No Animation, with no extra switch. Scroll moves through one chapter at a time; Scroll (Infinite) joins all chapters into one continuous scroll through the whole book. That scroll lays out only the chapters near the reading place, never the whole book, so it costs about as much as one chapter.
  - The text runs under the Dynamic Island and status-bar area, as in Photos. The start of a chapter, and of the book, leaves room so its first line is not under the island.
- **Language**: a book with no language (TXT import stores none) is judged per chapter from a 2,000-scalar sample: Chinese when Han characters are at least half of the letters and kana and hangul are rare. Simplified or traditional is decided by a fixed list of 40 common character pairs, not `NLLanguageRecognizer`. The codes `chi`, `zho` and `cn` are read as Chinese.
- **System font**: for a Chinese book the "system" font choice is PingFang SC or TC, not the UI system font, so “ ” and …… take their CJK forms. PingFang's taller lines give about 10% fewer lines per page at the same size.
- **Justification is capped**: a line that CoreText would spread by more than 0.15 em between characters (a digit run or 白…… that cannot fit) is left ragged at its natural spacing. Digit runs are not broken and punctuation is not compressed.
- Selection in v1: long-press selects the sentence or paragraph → 从这里朗读 / 拷贝 / 书签 / 查询.
- **TXT parts join** (owner, 2026-11-29; built): the TXT importer cuts a long chapter into parts of about 6,000 characters. Scroll (Infinite) joins the parts of one chapter with no gap and no heading, and Scroll treats them as one text, with no performance loss (only the parts near the place are laid out). The contents list shows a part only where it has no heading of its own: the text before the first heading, or a whole file without headings, whose untitled parts read "Part 1", "Part 2", … (第1部分) (integration, 2026-11-30).
- **The hold-to-scrub slider** (owner's third request, 2026-11-29; built in every page turn):
  - Holding the bottom bar's center capsule (play/pause and Now Playing) stretches its glass into a full-width line with a dot, as Music's progress bar, and pushes the chapter buttons off the screen (same `glassEffectID`, spring 0.4 s, bounce 0.15; under Reduce Motion they dissolve in place). **How it opens** (decision 28, 2026-11-30): a tap on play/pause or Now Playing acts as before; a press held **100 ms** opens the slider (H1), and a lift within 250 ms of the touch-down with the finger never past 10 points is still that button's tap (a firm tap closes the slider it opened and plays, pauses or opens the player); a sideways drag past 10 points opens it at once and keeps scrubbing with the same finger (its travel since the touch went down counts); a vertical swipe never scrubs. (Test build 3 used a 0.5 s hold.)
  - The unit is the current chapter (for a long TXT chapter, the part). The dot follows the finger's travel, not its place; travel past an end is lost, so reversing moves at once. A short tap is a normal button tap.
  - **The text follows the slider exactly** (decision 31), every frame, in every page turn: paged turns show the target page directly (no turn animation, no intermediate pages), with the label "12 / 40"; scroll turns jump straight to the target offset with no per-frame cap or catch-up, drawing what is needed (a brief blank slice is preferable to lag), with the label the chapter's percent, rounded down. (Test build 3 capped scroll moves at a quarter screen per frame, so the text lagged a fast slider by about 0.57 s.)
  - Only the text moves: the voice plays on, and 回到朗读位置 appears once the listening sentence leaves the screen. Nothing is saved until the lift (one report, one save). Rotation, a font or theme change, Siri or a jump ends the scrub first, saved.
  - VoiceOver: no hold; the capsule holds an adjustable "Position in Chapter" (章节内位置) item. The capsule's two buttons have no Large Content Viewer (its own long press took the hold at AX5); the chapter buttons keep theirs.
- **The status bar** shows while the reader's bars show and hides with them, animated together, in every page turn (owner, 2026-11-29). The bars are made a second after the text first shows, so the status bar comes with them on the first show.
- **The Dynamic Island tap** (owner, 2026-11-29; built): in Scroll and Scroll (Infinite), a tap on the status bar scrolls, animated like the system's scroll to top, to the start of the place's chapter, its first line just below the island: never the book's start, never the previous chapter, never down. A long TXT chapter goes to its heading; text without headings goes to the start of the current part. Already there: nothing happens. Only while the bars (and so the status bar) show, as the owner agreed ("no tapping the status bar when UI was hidden"); not under a sheet or during a scrub. It is the user's own scroll: while playing, 回到朗读位置 appears. Built with `scrollsToTop = true` and `scrollViewShouldScrollToTop` returning false after the reader's own scroll. The paged turns are unchanged.

### 4.6 Appearance
- Options: themes (纸张, 羊皮纸, 护眼绿, 深色, 纯黑, and the user's own themes, below), font family (system font, Chinese families, the system font picker, imported TTF/OTF; below), size, line/paragraph spacing, margins, indent, justification, keep-screen-on while reading, page turn. Only system or OFL-licensed fonts are bundled.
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
| Page turn | Scroll (Infinite) (decision 33) | §4.5 |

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
- **User themes** (owner, 2026-11-29; design-2 §4): the five built-ins are read-only. Changing Page Color, Page Picture or Text Color while a built-in is in effect makes a draft based on it, shown on the page at once; the sheet can't be swiped away while a draft exists. Done, or tapping another theme, asks "Save Theme" with the default name ("My Theme", then "My Theme 2", …) selected, so typing replaces it: Save (trimmed; the default if empty) saves and selects it, Discard drops it, Cancel keeps editing. The alert is a `UIAlertController` (a SwiftUI alert ignored the text selection on iOS 27). A user theme is edited in place (the page follows every 100 ms; written at most twice a second and when the sheet closes) and has Rename… and Delete (long press, and VoiceOver actions); deleting the theme in use goes back to its base. Text Color has Automatic, and a chosen color under 4.5:1 adds "Text may be hard to read on this page." A theme holds colors only (owner question 9). Build 1's custom color or picture becomes an unnamed user theme.
- **Chinese fonts** (owner, 2026-11-29; design-2 §5): the font list has System Font; Chinese (Simplified) and Chinese (Traditional): the installed families that set Chinese, plus Apple's downloadable Chinese families (16 Simplified, 17 Traditional; `docs/spikes/fonts.md`), footer "Apple fonts are downloaded the first time you choose one, then work offline."; the family picked in the system font picker; Other Fonts…; Imported Fonts. An Apple font not on the device shows a download icon; a tap downloads it with a ring that cancels, and chooses it when it arrives. A family that went away reads "Not Downloaded" or "Unavailable", and the page uses the system font meanwhile. Fonts from font apps need the paid Fonts entitlement, which the free team can't have (owner question 12).
- **Imported fonts**: only `.ttf`, `.otf`, `.ttc` and `.otc` files are accepted; anything else is refused as not a font. Duplicates are judged by PostScript name. Removing one face of a collection removes the file and all its faces.

### 4.7 In-book search
- Search stops after 1,000 hits and says there may be more.
- Case and width folding covers Latin letters (ASCII, full-width, Latin-1 and Latin Extended-A/B where lower-casing stays one UTF-16 unit) and digits only; full-width punctuation is not folded to ASCII.
- Hits are shown in batches of at most 100 per 100 ms. The final status (finished, or stopped at the cap) appears once the last hits are shown.

---

## 5. TTS configuration (iReadNote-compatible)

### 5.1 Import and export
- **Not in the UI since milestone 1** (owner decision 25, 2026-11-30): voices are added with Add Voice (§5.6). The importer below stays in the package for tests and the DEBUG-only `-HBImportConfig`; configs imported earlier keep working and are edited in the voice editor (region and key fixed). There is no JSON export in the UI.
- Sources (package): paste JSON, or a `.json` file. All parsing is local; the key goes only to the TTS host.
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
- Add Voice (§5.6) creates the same provider without JSON.

### 5.4 Several configs and the fallback order
- 设置 → 语音配置 holds any number of cloud configs in a **user-ordered list**; the top one is primary. Each can be tested, reordered, disabled.
- **The online list is walked only for reasons that belong to a config**: its rate limit is hit and the buffer will not last the cooldown, its quota is exhausted or suspected, its key is rejected, or it is misconfigured. Playback then moves down one entry, and back up at a paragraph boundary once the higher config answers a probe (§6.7 limits how far ahead the lower config buys meanwhile).
- **Network trouble never walks the list.** When requests fail in transport (offline, weak link, captive portal), HereBook sends no text at all until a free reachability check on the current config passes (§6.7); trying the others would spend requests for the same outcome.
- **The on-device voice is a separate fallback, not a list entry.** It is what plays when the buffer is empty and no cloud audio can be had in time, after the "wait before local voice" time (§6.7).
- This is presented as a reliability feature. It is not described or automated as a way to multiply free quota (§14).

### 5.5 Voice fingerprint
Stored audio is tagged with **service family + voice + style (with role, style strength and speaking language) + pitch + output format + speed** — never the key, region, host or name. Rotating a key or moving regions keeps all audio. **Same voice** (decision 52): two configs whose fingerprints match are one voice, whatever their keys, regions or names: one entry in playback's voice order, one stored audio, downloads matched either way. A quota failover or a manual switch between them restarts nothing and buys nothing again; at different speeds they are different voices. (Your key was shared in this chat and sits in a local gitignored fixture; rotate it after development.)


### 5.6 Add Voice and the voice editor (owner, 2026-11-29 and 2026-11-30; built)
- **The provider list.** 语音配置's + and its empty state's Add Voice open a sheet whose first page lists the cloud providers, built from descriptors (`CloudProviderDescriptor`: name, symbol, one line, the flow it pushes). Milestone 1 has one row, **Microsoft Azure** ("Natural voices with your own Azure key."); another provider is one descriptor and one flow. The first-run screen's "Add an Azure Voice" pushes the Azure pages directly.
- **Page 1, Microsoft Azure:** Region (a searchable list in sections by geography: 33 global regions from Microsoft's text-to-speech region table and the three 21Vianet China regions, a Recent section, and Other Region… for a typed id) and Key (a `SecureField`, never prefilled). Next asks for consent first when it was never given, then checks the key by fetching the region's voice list (one keyed request, no characters billed). A failure shows under the field at fault: no connection; can't reach Azure; no such region (told apart by a keyless check of `eastus`); a blocking network; key not accepted in that region; resource refused (403); busy (429); server problem; bad request. No automatic retry. Back stops a check.
- **Page 2, Voice:** Xiaoxiao Multilingual (`zh-CN-XiaoxiaoMultilingualNeural`) by default. The picker searches names, languages and locales, has the scopes All / Chinese / Multilingual, puts Chinese first, lists Fixed Speed voices last with a badge. **Play Sample** sends one request only when tapped, at the listening speed, with "Uses about N characters of your monthly allowance."; a sample is replayed for free. **Advanced:** pitch (−50…+50 %), speaking style and strength, role, speaking language (multilingual voices; `<lang xml:lang>`, which Azure accepts, checked live), audio quality (Data Saver 32 kbit/s, Standard 48, High 96, with MB per hour), **First Request** (50–500, default 100) and **Later Requests** (50–1,000, default 1,000), each with a one-line why, and Pricing Tier.
- **Page 3, Name:** "Microsoft Azure <voice>" by default (the local name in zh-Hans), a summary, Add. The key lives only in the setup's memory (and, for one call, a transient secret store) until Add puts it in the Keychain; it is cleared when the setup closes.
- **The voice editor** (tap a voice; decision 46, like editing an iOS Contacts card): name, voice (options the new voice lacks are reset, with a note), Play Sample with the saved key, Advanced, and Use This Voice are a **draft**; nothing is saved while they change. While the draft differs from the saved voice a checkmark (the system's Done, top right) shows; it saves every change in one write (`saveAzureVoice`: one config write, one push, and one retune for an audio-affecting draft, like a speed change, §6.9) and goes back to the list. With changes, Back is the editor's own and asks in a small popover from the button, "Are you sure you want to discard your changes?" with a destructive Discard Changes; dismissing it keeps editing, and the swipe back (and a sheet's swipe down) is off. With no changes Back is the system's and there is no checkmark. Play Sample uses the draft, at the draft's speed. **Speed** (decision 49) is a row under the voice: the voice's own speed on the player's slider (tortoise and hare, 0.05 grid, sticky 1x; "1× (this voice has a fixed speed)" for a Fixed Speed voice), part of the draft; a speed-only change makes new audio like any audio-affecting edit (the earlier-audio question is never asked for it: the voice is the same). Account shows the region and "Saved · ID 3F9A" (the key's 4-hex ID), which can't change, and the status. After a save that leaves the earlier settings' audio unused by every voice, the editor asks "Delete 45 MB of audio made with the earlier settings? It can't be used again." with Delete or Keep before it goes back. A configuration this build can't use opens a read-only page with Remove.
- The voice list for a region is cached in `Application Support/VoiceLists/<host>.json` (public data, no key).

### 5.7 After milestone 1: the OpenAI-Compatible provider (owner decisions 26–27; designed, not built)
- Milestone 1 is Microsoft Azure working with every feature (owner, 2026-11-30: "Our first milestone would be to get Microsoft Azure working 100% with all of our features").
- Next: an **OpenAI-Compatible** row in the provider list (design-4.md). The OpenAI speech request is fixed (POST `<base>/v1/audio/speech`, bearer key, JSON body with model, input, voice, speed, response format), so it is a form, not JSON: server address, API key (optional, for local servers), model, voice (fetched when the server lists them, else typed), and under Advanced the audio format, whether the server honors speed, the request sizes, and an optional "Extra fields" JSON box merged into the request body for server-specific parameters (owner: "agreed"). A LAN server needs the Local Network permission and ATS `NSAllowsLocalNetworking`. Later rows: OpenAI (a preset of the compatible provider) and Gemini.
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
- **Two sizes per voice** (owner, 2026-11-29): **First Request / 首次请求** (50–500, step 10, default 100) and **Later Requests / 后续请求** (the old 每次请求字数, 50–1,000, default 1,000; a config imported with `maxWordCount` keeps it). The first size is never above the later size. The later size is the steady-state size. A **piece** is one request: consecutive whole sentences, paragraph-aligned where possible, never above the setting.
- The size is reduced automatically only where a big request would hurt: the first pieces after a cold start or seek (so audio starts quickly), and while the link is doubtful (§6.7). It ramps back to the setting.
- **Coverage map**: for each (chapter, voice fingerprint) the index records which character ranges are covered by which stored pieces, with a hash of each sentence's TTS text. Lookup is "is this sentence covered by a valid piece". Playback and proactive buffering accept any covering set; the planner only ever synthesizes **holes**.
  - Consequences: a cold-start piece, a recovery piece and a bulk download never buy the same text twice; changing the request size, the splitter or the app version invalidates nothing.
  - A piece becomes invalid only if the TTS text of its sentences changes (a replacement-rule edit) or the voice changes. Before such a change takes effect, HereBook shows how much stored audio it invalidates and offers "保留旧音频": the old pieces stay on disk and serve again if the change is undone, while changed sentences are bought again as they are listened to. (Playing the old audio for the changed sentences is not done; it would need per-chapter rule snapshots.)
- **Ladders (milestone 1; they replace build 1's "first piece worth about 12 s"):**
  - Play into text with no audio of the current voice: the first request size, then the later size after 3 s of playback.
  - A seek while listening, and the return from the on-device voice: the first size, then the grow-with-time ramp below.
  - **A speed commit, a switch to another voice or an audio-affecting voice edit: 20 (the current sentence, from its start), then the first size, then the later size** only after the restart (§6.9) and 3 s at the new setting (owner: "do 20 characters then 100 characters in that situation"). The 20 is skipped when the anchor sentence is already stored or in flight.
  - While a ladder runs its steps play from their first byte (never shrunk to the finish latency). A sentence longer than a step is sent whole. Play and a speed release are **not debounced** (F1); only a seek keeps the 0.6 s / 1.5 s debounce, and a ladder's steps count in the 15-starts-a-minute seek budget.
  - **Warming the connection** (F2): when the reader opens a book, or 听书 or the full player shows one, and the next audio would come from the cloud, the keyless check a Play would owe runs now (valid 5 s). With consent off nothing is sent.
  - **F3**: when Play needs cloud audio, the demand goes to the scheduler before the audio session and engine start, so the request leaves while they do.
- **Cold start / seek into a hole — buy in proportion to how long you stay** (the seek ramp; build 1's text, sizes now from the first request size): pieces start exactly at the target sentence.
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
- **向后保留 (behind)**: 0 / 5 / **15** / 30 minutes / 本章 / 全部保留 (Keep Everything pins what you have heard). Its footer is "Audio kept after you have heard it." / "听过之后保留的音频时长。": the sentence about building an audiobook as you listen is removed (owner, 2026-11-29).
- **Buffer & Offline / 缓冲与离线** has, in order: Buffer Ahead; Keep Behind; **Buffer on Wi-Fi Only** (仅在 Wi-Fi 下缓冲, the stored key `listening.downloadsOnWiFiOnly`; it governs only the short-term ahead buffer; Downloads have their own Use Cellular Data switch); Storage Limit ("Downloads, and audio kept with Keep Everything, don't count."); and **Play First** (§6.11).
- **Retention with speed as synthesis** (design-2 §1.8): groups whose fingerprint is not one of the usable configs' at its own speed (an old speed, old voice settings, a removed voice) get no resume reserve and no ahead spare and are evicted first under the size cap, least recently used first. While a retune waits for its cut, the fingerprints current before it count as current. Downloads (holds) and pins are exempt.
- **Resume reserve**: the next few minutes from each recent book's resume position are never evicted, so pressing play (or a Siri cold start) almost always begins from stored cloud audio.
- **Size cap** for unpinned audio (default 500 MB ≈ 23 h, least-recently-played first). Pinned audio and downloads are exempt and shown in Settings → Storage (§11).
- Low Data Mode limits ahead to 5 minutes. **Buffer on Wi-Fi Only is off by default, and a download's Use Cellular Data starts on** (owner, decision 35, 2026-11-30, "default to allow cellular downloading"); a choice already made is kept. (Until then both defaulted to Wi-Fi only.)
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
- **While a lower config plays because a higher one is only rate-limited**, the lower one buys at most ~2 minutes ahead in pieces of ≤ 300 characters, for playback only: buffering jobs do not run on it. When the higher one is in a quota state the cap does not apply and jobs may run on the lower config (§9). On return (requests-6 §3.2), Current is the higher config's voice: what the lower one stored is the Short-term Buffer, so with the default Play First order the higher config buys from the playhead and is heard at once; with Short-term Buffer ranked above Current what the lower one stored is played out first and the higher config's first piece is aimed after it. A lower config's audio is Current only in ranges handed on to it (what every voice above it gave nothing usable for).

### 6.8 On-device voices
- **Every installed voice is listed**: 设置 → 本地语音 is built at run time from `AVSpeechSynthesisVoice.speechVoices()`, grouped by language (中文（中国大陆）, 中文（台湾）, 粤语（香港）, English, …), each row showing the system's voice name exactly as iOS reports it, a preview button and a checkmark on the selection. No quality badge; variants of one voice are told apart by the name iOS gives them. Identifiers are stored, never a hard-coded list. On-device voices use no JSON config. Voices installed by other apps appear here too.
- Automatic choice within the book's language: the user's pick → Premium → Enhanced → compact (Li-mu, Yu-shu, Tingting) → super-compact. Novelty and Eloquence voices are never chosen automatically.
- A voice is always set by identifier (never `AVSpeechSynthesisVoice(language:)`, which has ignored user choices and has read Mandarin as Cantonese on recent systems).
- Preview button per voice; the preview speaks at the listening speed through the measured rate table (`LocalSpeechRate`, `docs/spikes/on-device-voice.md`: the zh-CN compact voice is 0.556x at its slowest rate and 2x at rate 0.68). A watchdog switches to the next voice if a chosen one produces no audio (voices can stay listed but broken after an OS upgrade).
- **Getting more voices**: a "获取更多语音" row at the top of the list explains the path 设置 → 辅助功能 → 阅读与朗读 → 声音, recommends specific high-quality Chinese voices, and refreshes the list when you return. It also links to the **"Piper – Neural TTS"** app on the App Store (`https://apps.apple.com/app/id6759636010`, by Ihor Shevchuk, free, iOS 18+; looked up 2026-11-28), which installs additional neural voices system-wide; once installed they show up in this list. No private URL schemes and no private download calls.
- Rendering: `AVSpeechSynthesizer.write(_:toBufferCallback:)` per sentence into the same player as cloud audio, converting from each voice's own format.
- App Store text says "system voices", not "Siri voices".
- **Later, if wanted — HereBook's own in-app voice pack**: sherpa-onnx ≥ 2.0 (Apache-2.0; earlier builds statically link GPL code) with the Kokoro multi-lang v1.1 model (Apache-2.0, ~365 MB download). Not planned for v1; it would need a spike on speed, memory and Chinese text normalization first.

### 6.9 Playback engine
- One long-lived `AVAudioEngine`: `AVAudioPlayerNode` → mixer, behind a small protocol so the renderer can be swapped. The renderer plays at 1x, so the graph has no time-pitch unit (removed 2026-12-01: at 1x it only delayed the events and the position by about 80 ms and made the graph about 3× as costly to render). Cloud MP3 and on-device speech are converted to one canonical PCM format and scheduled back-to-back; decoding is streamed in ~30 s windows. The graph is built by the first play, not at launch (§8).
- **Speed** 0.5x–2x on a 0.05 grid, **a synthesis setting** (owner, 2026-11-29; built): Azure gets it as the SSML prosody rate (`<prosody rate="1.35">`, +31 counted characters a request; nothing at 1x), on-device voices as their utterance rate through the measured table, and **the renderer plays at 1x**, so audio seconds are listening seconds. The speed is part of the voice fingerprint: audio made at another speed is kept, and plays as the Short-term Buffer or a download by Play First (§6.11). **Each voice has its own speed** (decision 49): every cloud config (`ttsConfig.speed`, NULL = 1x, edited in the voice editor) and the on-device voice (`listening.onDeviceSpeed`, Settings → On-Device Voices); schema v5 gave every config and the on-device voice the speed that was global. The player's control, Siri and the lock screen set the speed of the voice playing now (or the current voice while paused: `NowPlayingSnapshot.speedVoice`); a voice switch or failover plays at that voice's speed; a download freezes its voice's own speed. A **Fixed Speed** voice (a `:` in its name: MAI and Dragon HD voices) gets no prosody and always speaks at 1x ("This voice always speaks at 1×.").
  - **Applied on release** (owner: "change the speed (request) when the user releases the slider"): one commit per release through `CommitPump`; Siri, the lock screen's rates (0.5–2) and a speed saved as the setting act as a release.
  - **The release restarts the sentence** (decision 50; the lazy cut of design-2 §1.4 is gone): playback stops at once and the sentence the playhead is in starts again from its beginning at the new speed, with the ladder 20 characters (that sentence), the voice's first request size, then its later size after 3 s heard. Audio already stored at the new speed for that text plays at once instead (going back to an earlier speed reuses its buffer). Nothing is deleted; flights at the old speed finish and are stored as the Short-term Buffer. A Fixed Speed voice, or a speed the voice can't make, restarts nothing. The on-device voice re-renders the sentence at its new rate and a hand-off to it goes on (nothing is asked of the cloud for it). Paused, the next play restarts the paused sentence when what is queued was made with other settings (compared by fingerprint, so a switch to a same-voice config resumes mid-sentence). Expect a short silence until the 20-character piece arrives (about 0.5–1 s on a healthy link).
  - **Book time**: Now Playing and the player's chapter clock are book time at 1x with the real rate (owner question 11). Between sentence boundaries both move on at the speed of the audio heard (`NowPlayingSnapshot.audibleSpeed`: a download's or the buffer's own speed, the on-device rate, 1x for a Fixed Speed voice), the player's from when the snapshot arrived.
  - (Until 2026-11-29 the speed was the renderer's time-pitch, 0.5x–3x, with no re-synthesis; the M0 time-pitch gate no longer applies.)
- **Audio session**: `.playback`, mode `.spokenAudio`, route sharing policy `.default` (set again at each activation when the session reports another one), background mode `audio`. `.longFormAudio` was tried in test build 9 (decision 61) and reverted: in the car it made the output flip between the car and the AirPods and put activations on the car's speakers, and the car's physical buttons still did not reach the app. The diagnostics log records the output's port types (never device names) with the session's activation (with its attempt: 0, or the retry's number), interruptions (with the system's raw deactivation source and interruption reason), route changes (with the raw `AVAudioSession.RouteChangeReason`, 2 when the output in use went away, and the previous outputs; builds up to 9 wrote 1 for that and 0 for any other change) and every remote command, and each retry of a refused activation (§7).
- **Now Playing** behind one interface, first on `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter` (works in the simulator); the iOS 27 NowPlaying framework (book content, explicit paused / buffering states) is evaluated in device validation. Commands (decision 59): play/pause, stop; **previous / next track**, the ⏮ ⏭ of the lock screen, Control Center, CarPlay's Now Playing and the Dynamic Island, and what headphones and a steering wheel send: the buttons' **Go Back / Go Forward** step (§8, decision 63); **fast-forward and rewind** (`seekForwardCommand` / `seekBackwardCommand`, which cars often send from their physical buttons): one Go Back / Go Forward step when a press or a hold ends (`.endSeeking`), nothing at its start and no fast-forward; rate. Artwork is a thumbnail of the cover, 900 px on the long side. No chapter number or chapter count (decision 67): with a chapter count above 1, CarPlay's steering-wheel next / previous become chapter commands, which no public handler receives.
  - The skip commands (±N s) are off and have no `preferredIntervals` (decision 59): while they are on, iOS draws them in place of ⏮ ⏭ on every surface (CarPlay's Now Playing mirrors the lock screen). On the owner's drive (test build 7) the car's physical previous / next buttons did nothing; the fast-forward / rewind commands cars often send had no handler then. Until decision 59 the lock screen skipped by the 后退/前进 step (30 s by default) or 15 s. The full player's go-back and go-forward buttons use the same step as Previous / Next (decision 63; a numbered symbol when SF Symbols has the seconds, else the plain arrow), and a touch and hold offers Jump Back / Jump Forward (the buttons' Jump step); VoiceOver has the jump as an action of the button. Until decision 63 they were fixed at ±15 s.
  - Every remote command received is logged: DEBUG builds in the `RemoteCommands` log category, every build in the diagnostics log (`LifecycleDiagnostic` `remoteCommand` with a fixed code per command: 1–6 play, pause, toggle, stop, next, previous; 9 rate; 10–13 fast-forward begin and end, rewind begin and end; 7–8 were the skip commands), and `remoteCommandFailed` when one could not be carried out, so one export after a drive tells what the car sends.
- **Sleep timer**: minutes, end of chapter, N chapters; short fade-out.
- **Joins**: between two cloud pieces inside a paragraph, the earlier piece keeps its own trailing pause when its last sentence ends in sentence-final punctuation (measured 0.67–0.70 s against the voice's 0.67–0.72 s); its trailing silence is trimmed to 0.35 s only after a sentence cut by length or ending in a comma. The later piece's lead is trimmed to 0.05 s. On-device sentences get the voice's own sentence pause (0.38 s measured, Tingting compact).

### 6.10 Text rules before synthesis
Display text → TTS text per sentence → XML escaping.
- Built-in, frozen from the first listening build (so later milestones never invalidate audio): skip URLs, ad lines, "本章完", punctuation-only lines, footnote markers, image alt text.
- User replacement dictionary (plain or regex), scope "仅朗读" or "显示 + 朗读", global or per book — for 多音字 and names.
- Positions are anchored on display text, so rules never shift bookmarks.

### 6.11 Playback behavior
- **Position**: the playhead is written at every sentence boundary; reading position and listening position are separate. 回到朗读位置 shows while no part of the listening sentence is on screen, playing or paused (decisions 41, 47); it hides as soon as any part is visible again, also while the text is still moving, and its first tap works while the text still moves from a fling (decision 53), and it always animates there in 0.35 s however far the sentence is (decision 58, `ReturnGlide`: past two screens, or from another chapter, the text is first set a screen short of the sentence on the side it comes from; the pages play one turn). **Auto-follow** (read-along, decision 64, replacing decision 48's test): the reader follows the voice or is detached. While it follows, each change of the listening sentence (read aloud, or moved while paused by a control) moves the text so the sentence's first line sits a fifth of the way down the readable band, which ends at the reader's player sheet while that covers part of the text; a sentence already between the band's top and that line stays where it is, and one too tall to fit below the line is raised until it ends 12 points above the band's bottom. Under Reduce Motion or VoiceOver the text moves only once the sentence's first line passes 60% of the band. A finger on the surface, the sentence menu, a scrub's hold, or under a second since the last touch, skips that one change, with no catch-up. The user's own move (a drag or fling; a page turned by finger, tap or VoiceOver; the status bar's tap; a scrub that moves; VoiceOver's three-finger scroll or Position in Chapter; a jump from the contents, a bookmark, search or the chapter buttons) detaches it. It follows again on Play from any control, Read from Here, Back to Listening Position, the reader's headphones (while the book is heard, or paused with its sentence on screen), the book opening at the sentence, when a move of the user's comes to rest with the sentence's first line in the upper third of the band (unless that move carried it down the screen: a move back to re-read never resumes following), and when the voice reaches the part of the band above the line with the text at rest (not during the user's drag, fling, turn or jump, which its rest decides). In the paged turns the page turns when the sentence starts on another page, and a page holding the sentence's start counts as in place; a line of the page shown under the reader's player sheet still counts as on screen there, since no turn can bring it above the sheet. Play, Read from Here and the prompt always bring the sentence into view. The prompt is a small opaque capsule centered on the page's footer band, in place of the footer's title and page number; it hides once the sentence is back on screen, and a book with no listening position has none. Its Dynamic Type is capped at xLarge so it never covers a line of text, and it is hidden while any reader sheet is up.
- **Paused highlight** (decision 40): while paused or stopped, the listening sentence keeps a mark of the same hue at half strength (`ReaderPalette.pausedListeningHighlight`: halfway between the page and the playing mark, text at AA or better) in every page turn and theme, picture themes included; a book not open in the player shows its stored listening sentence the same way. The reader opens a book at the later of its reading and listening positions (`ReaderOpening`, the same-place window of 3,000 UTF-16 units): at the listening sentence, marked and followed, or where it was read on since, with 回到朗读位置.
- **Chapter titles** are spoken (setting, default on), followed by ~0.8 s of client-side silence (no counted markup).
- **Front matter** is skipped when listening from the start (setting).
- **End of book**: fade out, stop, position kept at the end.
- **Seek units**: 秒/分钟 are listening time at the current speed; landings snap to a sentence start; "词" is treated as 字 for Chinese and as a word for Latin text.
- **First run without a cloud config**: the app is fully usable with on-device voices and offers Add an Azure Voice.
- **Opening a book to read** does not change what plays: the reader opens its book for listening only when no book is open in the player. Its Play button opens its own book at that book's listening position and resumes it wherever the reader is, the text going there and following (decision 39; through test build 4 it played from the top visible line when the sentence was off screen). A book never listened to starts at the top visible line, or the page's first line (offset 0 while the chapter is scrolled to its top, so the title is spoken), from any play: the reader hands the coordinator its place (`setReadingPlace`), which a play uses only while the open book has no listening position (`NowPlayingSnapshot.hasListeningPosition`). Only 从这里朗读 moves the listening position.
- **Play First / 优先播放** (decision 51, after test build 6; FINAL v4 before it): which audio plays, decided sentence by sentence, from a **reorderable list** stored as `listening.playFirstOrder` (schema v5 turned FINAL v4's Downloads choice into Downloads, Current, Short-term Buffer). Buffer & Offline has a Play First row with the order ("Current, Short-term Buffer, Downloads" / "当前设置、短期缓冲、离线下载"); it opens the list (always in edit mode: drag handles, VoiceOver Move Up / Move Down, Reset to Default while it isn't the default), with the on-device voice as a fixed last row and one footer line per source. The notice's Play First button opens the same list (`PlayFirstSheet`).
  - **Current / 当前设置** (first by default): the current voice at its speed (the active config's fingerprint; a lower config only where a range was handed on to it), from stored audio of any origin (the short-term buffer, or a download made with that voice and speed, which plays as Current and buys nothing) or live from the cloud.
  - **Short-term Buffer / 短期缓冲** (second by default): audio buffered earlier with another voice or speed that no download holds. Nothing clears it on a voice or speed change; normal retention and the size cap still apply.
  - **Downloads / 离线下载** (third by default): downloads made with another voice or speed (within a source: same voice first, then same speed, then the newest).
  - A source above Current plays first wherever it covers, online too, and its text is not bought. Below Current: while the cloud can play, playback waits up to the "wait before local voice" grace; after it, or at once when the cloud can't play, the sources below Current play in order, then the on-device voice.
  - "The cloud can't play" means no consent or usable config, no path or a satellite-only path, every config out of free characters or rejected, the active config offline, `degraded` after a failed check, `serverTrouble`, or rate-limited longer than the audio buffered. **No second wait**: once a source below Current or the on-device voice has played, current audio takes over only where it covers the next sentence at an entry point; the end of a fallback's range waits once more.
  - **Nothing is cleared on a voice or speed change** (decisions 50, 52). The only clearing besides the storage settings: when the speed popover closes (a tap outside, or its sheet dismissed at large text sizes) after a change of a cloud voice's speed, and this book has audio of that voice buffered at other speeds, a small question anchored to the speed button asks "Clear audio buffered at other speeds?" with "12 MB of this book, before and after where you are. Downloads aren't affected.", **Clear Buffered Audio** or Keep. It removes this book's pieces of that voice at other speeds (pinned ones too, and the audio of every speed tried while the popover was open), never what a download holds, another voice's, another config's speed or what is queued. The on-device voice keeps nothing, so it is never asked.
  - **Tried speeds** (decision 57): the popover records every speed committed while it is open. When it closes at the speed it opened with (1× → 1.5× → 1×), this book's short-term audio of that voice at the tried speeds that was bought after the popover opened is deleted without a question (`HereBookServices.clearTriedSpeedsAudio`): never downloads, audio from before the popover opened, other books, other voices, another config's speed or what is queued; a response still arriving when it closes stays as the Short-term Buffer. When it closes at another speed (1× → 1.5× → 1.2×), the question above is asked, and the tried speeds' audio is part of what it clears.
  - **The notice** (6 s, or until the new settings are heard; never from the lock screen or Siri): after a speed or voice change that is not heard at once: "Your new speed starts after the downloaded part." / "Your new speed starts after the short-term buffer." (that source above Current; also "Your new voice …"); "Your download (Xiaoxiao 1.2×) plays only offline now. Online uses your new speed." (Downloads below Current, online, a download of the earlier settings covers what's next); "Offline: playing your download (Xiaoxiao 1.2×)." / "Offline: playing the short-term buffer (Xiaoxiao 1×)." and the "Out of free characters: …" forms. A voice switch's notice waits until the scheduler names the new voice, and a switch to a same-voice config says nothing. A small opaque capsule with a **Play First** button, shown in the full player, 听书 and the reader's footer band; under VoiceOver or Switch Control it stays until Dismiss.
  - **The status line**: "From download · Xiaoxiao 1.2×" / "来自离线下载 · Xiaoxiao 1.2×" or "From short-term buffer · Xiaoxiao 1×" / "来自短期缓冲 · Xiaoxiao 1×" under the voice in the voice row (听书 and the full player) while such audio plays; it goes when the current settings are heard again (no permanent badge).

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
| `AudioSessionController`, `NowPlayingController`, `SleepTimer`, `DiagnosticsLog` | As named. |
| `DownloadRunner` (actor), `DownloadMachine` (pure), `DownloadPlanner` | Downloads (§9): the runner carries out the machine's effects (writes, the scheduler's download demand, the background task, notifications); the planner makes the plan, estimate, range and records. |
| `AzureSpendGuard` (DEBUG, simulator only) | The live-test budget at `RequestFactory` (§12); not in Release. |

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
- Siri pause: on session deactivation by the system, remember "was playing"; a pause command during the interruption sets "user paused"; on the system's resumption recommendation, resume only if not user-paused. With Resume After Short Interruptions on (decision 60, default off), an interruption of at most 3 s that ends without the recommendation resumes too, unless the audio would play from the phone itself.
- The play handler activates the session, starts the engine and checks it is running before playing; on failure it stays paused and reports, never crashes.
- A resume the system refuses (test build 9, in the car: `'!pla'`, `AVAudioSessionErrorCodeCannotStartPlaying`, 0.2 s after an interruption ended while CarPlay moved the output) is tried again. A resume after an interruption (the recommendation, or Resume After Short Interruptions) that fails for any reason is paused and ready, as after a pause: background task and grace window, decoded audio kept. With `'!pla'` the activation and resume are tried again 0.5, 1, 2, 4 and 8 s after the failure, and 0.3 s after any route change other than the output going away, until 15 s have passed; then it stays paused and reports. An explicit play (in the app, a remote command) refused with `'!pla'` is tried again 0.5 and 1.5 s later before it reports; the command waits for that.
  - A play during a resume's retries does not end or shorten them: it tries at once, and when it is refused with `'!pla'` too, the resume's retries go on for it (their schedule, 15 s give-up and route-change retries, with the play's own two retries added); the command waits for them, and a remote play is reported failed only if they give up (build 9: a play 4.5 s into a refused resume was refused too).
  - A Siri or Shortcuts play that can come to the foreground is not retried: the refusal comes back at once and the foreground fallback plays (§8), because the intent's 5 s deadline also covers the launch and any open. One that cannot come forward (a locked phone in the car) is retried; past the deadline Siri says it will finish in the background, and the retries go on.
  - Every retry holds a background task of its own from the first failure until it succeeds, gives up or is ended, so the app is not suspended before the next try (a play from a cold pause or a stop holds no pause task, and a pause task ends with the grace window); the diagnostics log it as `backgroundTaskBegan` / `Ended` / `Expired` with code 1. When the system expires it, the retries give up and report.
  - Any other command, the output going away and closing the book end the retries. A new interruption during a resume's or a play's retries is an interruption of playback (the listener meant to listen): its end resumes by the rules above, Resume After Short Interruptions included; a play waiting for the retries returns as committed, and is reported failed (the error, and `remoteCommandFailed` for a remote play) only if playback then does not start. Any other failure pauses and reports at once.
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
- Phrases contain the spoken app name and at most one enum or entity parameter; 3–6 variants per shortcut. **English is the primary Siri language and is tested first; Chinese phrases ship too and both must work.** No numbers are spoken: step sizes are configured in the app.
- Spoken app name: **"Audiobook"** in English and **"听书"** in Chinese, registered as alternative app names next to "HereBook". Whether Siri honors alternative names for App Shortcuts is **[U]**; it could not be checked in M5 (Siri is unavailable in the simulator) and moves to M8. The fallback is saying "HereBook".

**Step settings (设置 → 朗读 → 跳转步长; decision 63)**

| Step | Used by | Default | Configurable as |
|---|---|---|---|
| Buttons: 后退 / 前进 Go Back / Go Forward | a tap on the full player's go-back and go-forward buttons; Previous / Next (⏮ ⏭ on the lock screen, Control Center, CarPlay, the Dynamic Island; headphones; a steering wheel; a car's fast-forward / rewind) | 30 秒 | N × 秒 / 分钟 / 句 / 段 / 字; **each unit keeps its own amount** (owner, 2026-11-29): defaults 30 seconds, 1 minute, 1 sentence, 1 paragraph, 100 characters |
| Buttons: 跳回 / 跳过 Jump Back / Jump Forward | a touch and hold on the full player's go-back and go-forward buttons | 5 分钟 | same; defaults 120 seconds, 5 minutes, 10 sentences, 3 paragraphs, 1,000 characters |
| Siri: 后退 / 前进 | "Audiobook Go Back / Go Forward" (also run from the Shortcuts app) | 30 秒 | same as the buttons' |
| Siri: 跳回 / 跳过 | "Audiobook Jump Back / Jump Forward" | 5 分钟 | same as the buttons' |

The page has two sections, **Buttons** and **Siri Only**, each with two summary rows ("Go Back / Go Forward — 30 seconds ›") that open a one-step editor: Amount, read as a distance ("30 seconds"; the stepper moves 5 seconds, 10 characters or 1, landing on whole multiples), and the five units listed with a checkmark ("Each unit keeps its own amount."). The editor's footer says who uses the step. Siri's steps start as the buttons' defaults; a stored row from before requests-9 (with `track`, without Siri's steps) gives Siri the buttons' steps as read, so Siri moves as before, and the first change writes all four.

**Names (owner decision 22, 2026-11-30).** Every action and App Shortcut is named with the "Audiobook" prefix in English and 听书 in Chinese, the Shortcuts-app-only actions too. Intent type names and enum raw values are unchanged, so a personal shortcut saved earlier keeps working (except one that used the removed 2.5x or 3x preset). **Exception (decision 62):** an option's title is the words said after the app name ("Last Paragraph" / 上一段), never the prefix: Siri fills a phrase with the option's title alone.

**App Shortcuts (voice, no setup; 7 of 10 slots), in the order people use them most:**

| # | Intent | Title (en / zh) | Options | English phrases (examples) | Chinese phrases (examples) |
|---|---|---|---|---|---|
| 1 | `ContinueListeningIntent` (new) | Audiobook Continue / 听书继续 | — | "Audiobook continue", "Continue Audiobook", "Audiobook resume" | "听书继续", "继续听书", "听书接着听" |
| 2 | `PausePlaybackIntent` | Audiobook Pause / 听书暂停 | — | "Audiobook pause" | "听书暂停" |
| 3 | `NavigateIntent` | Audiobook Move / 听书跳转 | Go Back · Go Forward · Jump Back · Jump Forward · Last/Next Sentence · Repeat Sentence · Last/Next Paragraph · Last/Next Chapter | "Audiobook go back", "Audiobook jump back", "Audiobook last paragraph" | "听书后退", "听书跳回", "听书上一段" |
| 4 | `SetSleepTimerIntent` | Audiobook Sleep Timer / 听书定时关闭 | none (the stored length) · 15/30/60 Minutes · End of Chapter · Timer Off | "Audiobook sleep timer", "Audiobook sleep timer 30 minutes", "Audiobook timer off" | "听书定时关闭", "听书本章结束后停止", "听书取消定时" |
| 5 | `SetRateIntent` | Audiobook Speed / 听书语速 | Faster · Slower · Normal Speed · 0.5× · 0.75× · 1.25× · 1.5× · 1.75× · 2× | "Audiobook faster" | "听书加快" |
| 6 | `GetReadingStatusIntent` | Audiobook Where Am I / 听书读到哪了 | — | "Audiobook where am I" | "听书读到哪了" |
| 7 | `SwitchVoiceIntent` | Audiobook Switch Voice / 听书切换语音 | Primary Cloud Voice · Next Cloud Voice · On-device Voice · Automatic Voice | "Audiobook use on-device voice" | "听书用本地语音" |

- **Option titles are the spoken words (decision 62).** The build expands a phrase with an option ("${applicationName} ${move}") with each option's **title** only, never its synonyms (`Metadata.appintents/root.ssu.yaml`; the compiled `nlu.appintents`). With the "Audiobook" prefix in the titles (decision 22 until requests-9) the stored phrase was "Audiobook Audiobook Last Paragraph", so "Hey Siri, Audiobook last paragraph" matched nothing on the phone while the parameterless "Audiobook continue" worked; every Move, Speed, Switch Voice and Sleep Timer phrase with an option was broken the same way, in Chinese too ("听书听书上一段"). Each title is now exactly the words said after the app name, in each language, and no option has synonyms. The Shortcuts app and Spotlight title an option's tile with the same words ("Last Paragraph", no longer cut off as "Audiobook Last Parag…"); a parameter presentation's summary does not change the tile (measured, iOS 27.1). The system indexes 33 tiles. `ShortcutCatalogTests` reads the built index: no option value may start with Audiobook, HereBook or 听书, and every Move phrase the Siri Shortcuts page shows is a phrase of the index in both languages. 321 phrases per language, none with two meanings.
- Faster and Slower step through 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2 (a free speed goes to the nearer step in that direction). The 2.5x and 3x presets are gone (speed is 0.5–2).
- The sleep timer's Off is "Timer Off" / 取消定时, never 关闭: "听书定时关闭" is the phrase with no option, which starts the timer, and would have meant two things. "Audiobook timer off" / "听书取消定时" (`\(.applicationName) \(\.$timer)`, zh "${applicationName}${timer}") is the natural phrase; "Audiobook stop at timer off" stays indexed and is harmless (the "stop at off" open item is closed).

**Audiobook Continue (owner decision 21).** Parameterless, so "Hey Siri, Audiobook continue" works with no setup. It plays the book read or listened to last (`ContinuePlan`): the book whose latest position save (reading or listening) is newest; it starts at the listening position whenever the book has one, wherever it was read since, and at the reading position for a book never listened to (requests-5 decisions 38–39; through test build 4 a later reading position elsewhere won). While audio plays it keeps playing what plays; with no book it says "Open a book first." "Hey Siri, continue listening" without the app name is impossible for an App Shortcut (Apple's rule) and needs a personal shortcut. Measured: from a killed app, playback committed 52 ms after the launch.

**The Siri sleep-timer length (owner decision 23).** Stored in the app's UserDefaults (`siri.sleepTimerMinutes`): 5 to 60 minutes in steps of 5, 15 by default. "Audiobook sleep timer" with no length uses it; the phrases with a length keep working.

**Settings → Siri Shortcuts / Siri 快捷指令 (owner decision 24; "Yes, no create buttons"; decision 63).** A row in its own section of Settings. The page lists Audiobook Continue and Pause; then **Audiobook Move in a section of its own**, with what it does and every option as an indented sub-item, its name and its quoted phrase ("“Hey Siri, Audiobook Go Back”" / "“嘿 Siri，听书后退”"), the steps first: Go Back, Go Forward, **Siri's Step** (30 seconds ›), Jump Back, Jump Forward, **Siri's Step** (5 minutes ›), then Last / Next Sentence, Repeat Sentence, Last / Next Paragraph and Last / Next Chapter; a Siri's Step row opens the same editor as Skip Steps → Siri Only, and the section's footer says Siri's steps are for Siri only and the buttons have their own in Skip Steps. A sub-item's phrase is built from the option's title, the words Siri indexes ("“Hey Siri, Audiobook %@”" / "“嘿 Siri，听书%@”"), so the page cannot show a phrase Siri does not know. Then Sleep Timer with the length slider (a system `Slider` 5–60 step 5 with its ticks, "15 min"), Speed, Where Am I and Switch Voice: each with its name, one line on what it does, and what to say ("“Hey Siri, Audiobook Continue”" / "“嘿 Siri，听书继续”"). At the end: the system `ShortcutsLink` and the explanation that these work as soon as HereBook is installed by saying "Hey Siri" and the phrase, that each phrase must include Audiobook, HereBook or 听书 (Apple's rule), and that other words need a personal shortcut. There are **no create buttons**: iOS has no API for an app to add a shortcut or a folder to the user's library.

**Shortcuts-app actions (for automations; these do take numbers):**

| Intent | Title | Parameters |
|---|---|---|
| `PlayBookIntent` | Audiobook Play Book / 听书播放图书 | book (empty: the current one), start 继续 / 本章开头 / 全书开头 |
| `SeekIntent` | Audiobook Skip / 听书按数量跳转 | direction, amount, unit 句 / 段 / 字 / 词 / 秒 / 分钟 / 章 |
| `GoToChapterIntent` | Audiobook Go to Chapter / 听书前往章节 | chapter or number |
| `TogglePlayPauseIntent` | Audiobook Play or Pause / 听书播放或暂停 | — |
| `StopPlaybackIntent` | Audiobook Stop / 听书停止 | — |
| `SetRateValueIntent` | Audiobook Set Speed / 听书设置语速 | number 0.5–2, rounded to the 0.05 grid |
| `OpenBookIntent` | Audiobook Open Book / 听书打开图书 | book |
| `GetStatusIntent` | Audiobook Get Listening Status / 听书获取收听状态 | returns the status |
| `GetCurrentSentenceIntent` | Audiobook Get Current Sentence / 听书获取当前句子 | returns the text |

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

## 9. Downloads for offline listening (proactive buffering; built in milestone 1)

The owner's words (2026-11-29): a separate download "for preparing a trip without internet for a long time", started from the library's long-press menu and 听书, asking how long; "when it begins, it doesn't start playing"; it keeps going in the background, pauses and resumes, and loses nothing if the internet drops or the app is killed. The UI calls it **Downloads / 离线下载** ("Download for Offline…" / "离线下载…" in menus), apart from the short-term ahead buffer (向前缓冲); "proactive buffering" stays the internal term.

- **Entry points.** The library's long-press menu: Download for Offline…; Pause Download or Resume Download while the book has an unfinished one; Show Downloads while it has any; Details; Delete ("and its downloads"). The book's Details sheet has a Downloads row ("2 · 640 MB"). 听书 has Download for Offline… for the open book and a Downloads section (up to three unfinished downloads with progress and Pause/Resume, then All Downloads with the total). Settings → Storage → Downloads opens the list. A 16 pt ring in the library row shows the first unfinished download (paused glyph, lighter while waiting; `arrow.down.circle.fill` when done).
- **The sheet.** Listening Time: the value in large type ("15 hr", or "Rest of Book"), a slider from 30 min to **20 h** (snapping to 0.5 h, no ticks), and a typed **Hours** field with **no upper limit** (the region's number format, rounded to 0.1 h; more than the rest of the book downloads the rest); Rest of Book. What's Downloaded: Starts At (the listening or reading position, the later first), Ends Near, Voice ("Xiaoxiao · 1.2×"). The estimate: Already Downloaded, Characters to Download, Monthly Allowance (≈ share of F0's 500,000 and what was used this month), Download Size, Free on iPhone, Download Time, with plain warnings (**15 hours of Chinese is about 101–108% of a month's free characters**, not half). Use Cellular Data (on the first time since decision 35, then the last change made in the sheet), Notify Me, and the background lines (Background App Refresh off, Low Power Mode, Low Data Mode). Download starts it **without playing** and closes the sheet; it informs, it never blocks.
- **The engine.** One download runs at a time in queue order (Download Next moves one up). Its voice and that voice's own speed (decision 49) are frozen when it starts (`downloadVoice` rows; a later voice edit or speed change never changes a running download). Pieces at the voice's later request size, at most 2 in flight (1 while audio plays), at most 12 of the key's 18 starts a minute; playback always goes first. It shares holes with playback (a sentence is bought once). It checkpoints after every stored piece; a launch writes active downloads as paused (app closed), and the first foreground continues them by themselves. It runs in the foreground, while audio plays, and in the background under a `BGContinuedProcessingTask` (system progress card "Downloading “…”", "3 h 10 min of 15 h downloaded"), which needs a tap each time (Download, Resume, Keep Downloading in Background). In the background without progress for 20 s (27 s with a request in flight) it pauses with "Download paused: open HereBook". It waits without sending on no path, a satellite-only path, Wi-Fi only, under 200 MB free, or a locked Keychain, and says why. Local notifications "Downloaded" and "Download paused" (on by default; permission asked at the first Download).
- **Quota failover** (owner: "if the quota was reached while downloading, try the next voice in the list"): when its voice's free characters run out (also a rejected key, or a long busy wait in the background), the download continues with the next usable cloud voice in the user's order, at the same speed and language; none left: it waits. The record shows each voice ("Xiaoxiao + Yunxi"; "Moved on to Yunxi: Xiaoxiao's free characters ran out.").
- **The record and the list** (owner: "show which part of the book was buffered … in a gray line representing the entire book and blue shows the part"): each download shows the gray bar with the downloaded parts in blue, the voices, speed, listening length and size ("Xiaoxiao + Yunxi · 1.2× · 15 hr · 324 MB"), its state line, and, when the current voice or speed differs, a note by Play First ("Plays when your voice and speed match, and whenever the cloud can't play." / "Plays first, whatever voice and speed you use."). The list: unfinished in queue order, then finished, newest first; the header "4 downloads · 1.2 GB" and "41 GB free on this iPhone"; **swipe left to delete** (confirmed with the size and what downloading it again costs); swipe right to pause or resume; a book's list has Delete All…. The detail adds the chapters at the bar's ends, the listening mark, Characters Used, Download Missing Parts, Cancel Download… (Keep or Delete the downloaded part). Text whose audio was already stored at the download's voice and speed (the ahead buffer, playback buying while it runs, an earlier download) counts as downloaded: a download starts from what it already holds, and a range with every sentence stored is complete, never "Some parts are missing" (review, 2026-11-30).
- **Never deleted automatically** (owner: "always stay until manual delete"): listening through a download does not unpin it, and a voice or speed change never deletes or changes one. Retention, the size cap, Kept/Other deletes and voice removal never touch a download's audio (its hold: the book's stored pieces of its voices over its range).
- **iPhone Storage.** No public API lets a third-party app list its items in Settings → General → iPhone Storage; it shows HereBook's total as Documents & Data. So Settings → Storage has Downloads (the total) and the list carries each size and delete. The audio stays under Application Support, excluded from backup.
- **The signing line** (free personal team): "This build can be opened until Dec 6."; in the last 3 days "This build stops opening on Dec 6. Refresh or reinstall it before your trip. Your downloads stay." (development profiles only; simulator and App Store builds show nothing).
- Measured (package simulation): 15 h of Chinese (270,000 characters) at 1,000 per request took 282 requests in 1,459 s (the sheet estimates 1,480 s), busiest minute 12 starts, nothing bought twice; playback of another book meanwhile waited at most 0.25 s for a request. On a link flapping 20 s up / 40 s down a running download roughly doubles the characters lost per hour (owner question in §15).
- The background driver can't run in the simulator: a DEBUG fake task (`-HBFakeContinuedTask`) covers the code paths, and the device checks D1–D12 (§12) cover the real one.

---

## 10. UI (Liquid Glass, minimal)

- Glass comes only from standard components: `TabView`, toolbars, sheets with detents, menus. No custom bar or sheet backgrounds; `Glass.regular` only; the reading page is opaque content. **One exception: the reader's bottom bar** is a custom glass bar (`GlassEffectContainer` with the previous- and next-chapter circles and the play/pause + Now Playing capsule), because its capsule turns into the scrubber (§4.5), which a system `.bottomBar` can't do. Its metrics match the system bar it replaced; it floats with no edge effect (owner question 2), and it is kept alive, hidden, once made.
- **Root**: `TabView` with 书架 / 听书 / 设置, tab bar minimizing on scroll, mini-player in `.tabViewBottomAccessory`.
- **Reader**: full-screen cover; chrome toggled by a center tap (no glass on screen while reading, which keeps page turns smooth). The cover-zoom transition is used only if its built-in swipe-to-dismiss can be suppressed so page-turn gestures never close the book; otherwise a plain transition.
  - The top bar (close, bookmark, …) has no background, blur or edge effect: its glass buttons float over the page, as in Photos (decided 2026-11-29). The status bar shows while the bars are shown and hides with them, in every page turn (2026-11-30).
  - While the bars show, the page footer fades out under them. With VoiceOver on, the bars stay and the pages are laid out between them, with the footer above the bottom bar.
  - A jump from the contents sheet (TOC, bookmark, search hit) hides the bars, so the place and the marked hit are not under the top bar.
  - Open: the font list pushed inside the appearance sheet shows the standard opaque list background, while the sheet's root page is glass.
  - **No Contents button** (owner, 2026-11-29): the chapter-title capsule opens the contents sheet, scrolled to the current chapter. The capsule asks for its title's one-line width, capped at the room between the side groups, so it shows more characters than in build 1 (10 against 6 in zh-Hans portrait; whole titles in landscape); an untitled chapter shows the book's title.
  - **Contents sheet segments are icons** (owner): `list.bullet` (目录 / Contents), `bookmark` (书签), `magnifyingglass` (搜索), each with an accessibility label, 56 points wide each.
  - **Collapsible contents** (owner, 2026-11-29): a nested contents shows its upper levels (卷) collapsed when the sheet opens, except the one holding the current chapter, which opens so the chapter is marked and scrolled to. A 卷 with a page of its own opens it when tapped, and its chevron shows or hides its chapters; a label-only parent toggles when tapped (owner question 10). An open volume's row is a pinned section header (decision 37): it stays at the top while its chapters scroll under it, its chevron closes it from anywhere in them, and closing it brings it back into view among the other volumes. A flat contents is the plain list it was.
- **Haptics** (owner: "audit the entire app for places where we should have haptic feedbacks"; built): only four exist, each owned by one view. **H1** `.impact(weight: .light)` when the hold turns the capsule into the scrubber; **H2** `.selection` for each page the scrubber steps to (at most one per 40 ms); **H3** a rigid impact (0.7) on arriving at the chapter's real first or last page; **H4** a light impact when the speed slider enters its 1x detent. Nothing on release, VoiceOver adjustments, routine taps, page turns, scrolling or anything automatic. They follow Settings → Sounds & Haptics → System Haptics (an in-app switch only if the device check says it is needed). DEBUG builds log each under the category Haptics.
- **The speed control** (owner, 2026-11-29; design-2 §1.10): the full player's speed button opens a popover "Playback Speed": the value, a slider from the tortoise to the hare whose fill grows from 1x (no ticks; the binding snaps to the 0.05 grid; a sticky 1x detent with H4), Normal Speed, and footnotes ("When you let go, the current sentence starts again at the new speed." while playing; "This voice always speaks at 1×." for a Fixed Speed voice, whose slider is then off at 1x; "Offline, downloads and buffered audio play at the speed they were made." while the cloud can't play). Under "Playback Speed" the name of the voice it sets (decision 49: the config's name, or the on-device voice's); the button shows that voice's speed. Closing it after a change may ask the clear question (§6.11), anchored to the button. One commit per release (`CommitPump`); VoiceOver adjusts in 0.05x steps with one commit 0.8 s after the last. No − and + buttons (decision 30; test build 3 had them).
- **The library's More menu** (owner: the sort icon looked too large): the toolbar has More (`ellipsis`) and Import (`plus`), the same size; More holds a "Sort By" section (Recently Read, Recently Added, Title) drawn with toggles, because an inline `Picker` in a menu draws no heading on iOS 27.

| Where | Screens |
|---|---|
| 书架 / Library | Book list with search, the More menu (Sort By) and import; long-press a book → Download for Offline…, Pause/Resume Download, Show Downloads, Details, Delete; a download ring per row |
| 听书 | Now playing, buffer bar (played / buffered / target), current voice and health (health only when the listener can act on it, decision 55; tapping the voice row opens 语音配置, in 听书 and in the full player; the "From download" status line), the Play First notice, usage meter, Download for Offline…, the Downloads section |
| 设置 | 语音配置 (ordered list; + → Add Voice: provider list → Azure pages; a voice → the editor); 本地语音 (with its speed); 缓冲与离线 (with the Play First row); 朗读 (跳转步长); 存储 (Downloads, Kept Audio, Other Stored Audio, Download Notifications); Siri 快捷指令; 隐私; 诊断日志; 致谢 |
| Sheets | Full player (speed popover, sleep timer, voice row), reader appearance (themes, fonts), contents / bookmarks / search, Download for Offline (hours + estimate), Downloads list and detail, Play First |
| First run | "Add an Azure Voice" (the Azure pages) or "Start with On-Device Voices"; consent before the first cloud request |

- **Consent** is enforced below the screens: until it is given, the scheduler receives no configs, so no text request and no reachability check is made; configs can still be imported and edited, and playback uses the on-device voice. Withdrawing takes the configs away at once; a response already arriving is kept. Only giving and withdrawing consent hand configs to the scheduler or take them away; the stored consent setting is not observed, since a late launch value could take the configs away after consent was given. "Review and Agree…" (听书, the full player, Voice Configurations, the voice editor) presents the consent from the view that asks, so it also appears inside the full player's sheet, where the root can't present a second sheet (integration fix, 2026-11-30).
- **听书** shows the buffer bar only while a config is on and consent is given. A healthy config, or one never tried, reads "就绪 / Ready". Before anything plays, the on-device voice is named only when no cloud audio can be expected (no config, no consent, or the on-device voice chosen); while cloud audio is expected but no config is active yet, no voice is named.
- **Library sort** (decided 2026-11-29, built): a new sort, Recently Read (最近阅读), is the default. It orders books by their latest activity: the last time each was read or listened to, or its import if that is later, so a book just added comes first (as Recent does in Apple Books).
- **"Open in"** closes the reader and the full player and shows 书架, where the import's progress, encoding question and failure alert appear.

Accessibility: Dynamic Type in chrome (the reading text follows the appearance's size, §4.6), VoiceOver labels, Reduce Transparency / Increase Contrast / Differentiate Without Color / Reduce Motion / Bold Text checked on every reading theme.

---

## 11. Data and storage

- **SQLite (GRDB)**: `book`, `chapter`, `position` (reading and listening), `bookmark`, `ttsConfig` (original JSON without secrets, order, enabled), `replacementRule`, `audioPiece` (book, chapter, character range, per-sentence TTS hashes, voice fingerprint, file, duration, sentence offsets + confidence, pinned, last played), `usage`, `settings`, `diagnostic`, and since milestone 1 `download`, `downloadVoice` and `configHealth`.
  - **Schema v3**: `ttsConfig.firstRequestSize` (NULL = 100). **Schema v4**: drops the never-written `offlineJob`; adds `download` (book → CASCADE, queue order, state active/paused/finished with the pause reason, requested seconds, speed, cellular, start/end/cursor chapter and offset, the start chapter's text hash, characters done and counted, top-ups, dates), `downloadVoice` (the frozen voice settings with no key, its fingerprint, where it took over and why: start, quota, rejected, busy, manual) and `configHealth` (each config's 429 run and quota state, saved with the link memory and aged at launch: dropped after 24 h, at a new usage month, or on any 200). A re-import moves a download's chapters with the other rows.
  - **Schema v5** (requests-6): `ttsConfig.speed` (REAL, NULL = 1x), filled from the global `listening.playbackRate`, which also gives `listening.onDeviceSpeed`; `listening.playFirst` = Downloads gives `listening.playFirstOrder` = Downloads, Current, Short-term Buffer. The two old rows stay and are never written again.
  - New settings rows: `reader.userThemes` (and `reader.appearance` theme `"user"` with a copy of the selected theme), `listening.steps` with an amount per unit and Siri's own steps (`siriSkip`, `siriBigSkip`, decision 63; `track` is no longer written or read), `listening.playFirst`, `downloads.notifications`, `downloads.lastHours`; in the app's UserDefaults, `downloads.allowsCellularChoice` (only a change made in the sheet; test build 3's `downloads.lastAllowsCellular` is removed unread) and `siri.sleepTimerMinutes`.
- **Audio**: one MP3 file per piece under `Application Support/Audio/<book>/<chapter>/`, excluded from backup. Written to a temp file, synced, renamed, then indexed in one transaction. Pinning is a flag; eviction is a file delete plus row delete.
  - Nothing that was counted against quota is stored in `Caches`, which iOS may purge.
  - At launch and on any read failure the index is reconciled with the files.
- **Books**: `Application Support/Books/<id>/`. **Fonts**: imported font files under `Application Support/Fonts/`, registered with the app (§4.6).
- **Theme pictures**: JPEGs (at most 2732 px on the long side, average color stored). A picture is kept while any user theme, the appearance or an unsaved draft names it; one held when the app ends goes at the next launch.
- **Voice lists**: `Application Support/VoiceLists/<host>.json` per region (public data, no key).
- Saving the reader appearance and removing a bookmark do not report failure to the screen; a failed write is recorded in the diagnostics log.
- Database and audio use file protection "until first user authentication" so playback works while locked.
- **Backup position**: books, positions, bookmarks, rules and configs (without keys) are in device backups; audio is not.
- **Keys** are Keychain items (service `com.chriszhong.HereBook.config-secrets`, after first unlock, this device only, never synchronized), one per config. At launch, after the configs are read, items that no config names are removed; this also clears keys an earlier install left behind (iOS keeps Keychain items across a reinstall). Removing a config deletes its key first and keeps the config if that fails.

---

## 12. Testing and milestones

### Testing
- **Core unit tests** (`swift test`): splitter, piece planning, coverage map (incl. "changing request size or app version invalidates 0 bytes"), config codec and round-trip, SSML escaping, character counting, fallback-order logic.
- **Deterministic simulations** with an injected clock and scripted providers (latency is a parameter): 3 minutes with no path (zero requests of any kind); 30 minutes with the path "satisfied" but no internet (at most one text request in the first 10 s, zero after); a link where the check passes but responses are cut; 20 s up / 40 s down for an hour; Wi-Fi/cellular flapping; weak link with 20% loss; 20 seeks 3 s apart; captive-portal HTML; 429 bursts with and without `Retry-After`; quota exhaustion reported as 403 and as 429; rapid chapter skipping; primary config failing with a healthy secondary. Assertions: ≤ 18 request starts in any 60 s window per key; no fallback voice while the buffer covers the outage; no text request outside `healthy` without a passed check in the previous 5 s; lost characters per hour within a set figure for each scripted link, and cloud audio delivered above a set share; 20 seeks buy ≤ 4,000 counted characters and never empty the limiter; N rapid skips → ≤ 1 request.
- **Lifecycle tests**: the pause/resume state machine unit-tested with injected events; in the simulator, freeze/thaw plus injected remote commands; cold-start resume by terminating the app and running the App Shortcut.
- **Format tests**: the 天才俱乐部 EPUB as the torture fixture (referenced by path, never committed); an EPUB with `<title/>` and `<a id="x"/>`; TXT in GB18030 / Big5 / UTF-16.
- **Live Azure smoke tests**: opt-in by environment flag, using the gitignored fixture, a few hundred characters per run.
- **App Intents**: unit-test `perform()` with injected dependencies; AppIntentsTesting on the iOS 27 simulator. Open: the app test target `HereBookTests` (349 tests in 38 suites after the milestone-1 review fixes) covers the intent helpers (play plan, chapter target, deadline, option mapping, replies, status summary, Continue's plan, the Siri sleep-timer length) and the milestone's pure UI logic (scrubbing, speed steps and commits, setup, download texts, themes, fonts, contents parts), but no `perform()` yet. The wrappers are thin and every intent was run by hand in the simulator, so these tests can follow.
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
| M6 | **Proactive buffering** (Downloads, §9; built in milestone 1): long-press entry, hours + estimate sheet, job queue, progress UI, storage management (foreground and playback drivers; the background driver is faked in the simulator) | M | A range buffers without listening, survives relaunch, and resumes after a simulated outage. |
| M7 | **MOBI/AZW3** (own parser), rule dictionary editor, TXT chapter-rule editor, config export, Azure setup form, voice list / 试听 | L | DRM-free samples open; DRM files refused cleanly; config round-trip passes. |
| M8 | **Device validation** (table below) and fixes | M | Each device item has a recorded result; settings defaults finalized. |
| M9 | **Release prep**: accessibility, performance profiling, iPad check, acknowledgments, privacy policy, name clearance | M | Private TestFlight build in daily use; then US / worldwide submission. |

**Status 2026-11-29**: M4 and M5 are built and checked in the simulator. Siri is unavailable in the simulator (locale en-US), so M5's phrase checks move to M8; every intent was run by hand in the simulator, and the static phrase tables are correct. M4's smoothness check is the 120 Hz item in M8. Not yet exercised by hand: VoiceOver custom actions, Increase Contrast, Reduce Transparency, Bold Text, quick taps during a curl turn, importing a TTF/OTF, the custom picture, 拷贝 and 查询, and memory release in the background.

**Milestone 1 (owner, 2026-11-30: "Microsoft Azure working 100% with all of our features"), built and checked in the simulator on 2026-11-30** in four stages (commits 632534f, d1fa1ca, 7931e57, eda1449; strings 529fd64; after test build 3: 8f88174, ae71f6b, 2ae2257 and the integration commit): every owner request of 2026-11-29 and 2026-11-30 in §0 except the OpenAI-Compatible provider (§5.7), MOBI/AZW3 and the device checks below. Package 2,553 tests in 21 runs, app 327 tests, Debug and Release 0 warnings; after the font fix (676378d) and the review fixes, package 2,559 and app 349. Live Azure was spent under a DEBUG, simulator-only spend guard (`AzureSpendGuard`: a stored budget of keyed requests and billed characters that refuses before a request is built; absent from Release): 24 requests and 5,500 billed characters for the whole build (about 1.1% of a month of F0), recorded per run in the build ledger, then one integration end-to-end run (§12 numbers).

**Measured in milestone 1** (simulator; numbers from noisy shared Macs; device numbers are M8 checks):

| What | Figure |
|---|---|
| Tap to audio, first Play after launch, cloud (run A, 87-character first request) | 741 ms (check on a new connection 125 ms; first byte 414 ms after the request) |
| Tap to audio from stored audio (run B) | 231 ms |
| On-device voice start (three Plays) | 873–902 ms (the first render about 600 ms) |
| Speed release to the cut (run B, 1.5x) | 401 ms, at the anchor, no gap; the 20 step 390 ms to its first byte |
| Aligner at 1.5x | every sentence start found at confidence 0.99 (thresholds divided by the speed above 1x); 1x→1.5x duration ratio 1.47 |
| On-device rate table (zh-CN compact voice) | 0.556x at rate 0, 1x at 0.5, 2x at 0.68, 4.03x at 1.0 (`docs/spikes/on-device-voice.md`) |
| Paged scrub | 0.47–1.50 ms per page made |
| Scroll scrub (decision 31: no cap) | the text 0 frames behind the slider (was 0.57 s behind with the quarter-screen cap); frame p95 2.79 ms (was 1.00), max 9.39 ms; 0 blank-slice frames. This misses design.md §10's frame budget (at most one slice drawn on the main thread per frame, p95 within 10% of the scroll phases; up to 4 slices drawn in one frame seen), the trade-off decision 31 chose; the bench reports the budget on its own line, and 120 Hz frame times are an M8 check |
| Bottom bar show | about 20 ms of main-thread work kept alive (23.5 ms made at each show) |
| Abandoned seek at 1x | 230 counted characters at 3 s, about 1,150 at 20 s; 20 seeks 3 s apart 2,754 in 14 requests |
| 15 h download simulation | 282 requests in 1,459 s; estimate within 1.4% |
| Apple Chinese font download (Yuppy SC, simulator) | 2.0 s; launch activation of a downloaded family 202 ms |
| Siri Audiobook Continue from a killed app | playback committed 52 ms after the launch |
| Integration end-to-end (live Azure, iPhone 17) | tap to audio 458 ms; a speed release to the cut 425 ms with the sentence playing finished (4.2 s lead) and no gap; 6 requests, 1,318 billed characters |
| `leaks` | 2 known roots (80 bytes) per process; on the iOS 27.2 runtime, sometimes 166 more 64-byte `ListenerBinding` roots, all allocated by AudioToolbox when `AVAudioEngine.mainMixerNode` and `AVAudioUnitTimePitch.rate` first build their parameter trees (once per audio graph, about 11 KB, not growing; measured while the graph had its time-pitch unit, until 2026-12-01); not HereBook's, and not seen on iOS 27.0 |

**M8 additions from milestone 1** (device only; the owner tries them on the iPhone):

| Item | Decides |
|---|---|
| The four haptics' feel and timing; whether System Haptics silences them | Whether an in-app switch is needed |
| The speed slider: momentum after release (one commit per release), the 1x detent, VoiceOver's three swipes = one commit | The 250 ms settle fallback |
| Scrubbing: rotation and a second finger mid-scrub; frame times at 120 Hz in every page turn; VoiceOver's "Position in Chapter" | Scrub fallbacks |
| The Dynamic Island tap in Scroll and Scroll (Infinite) on the iPhone | — |
| Voices on the iPhone at other rates (enhanced and premium voices may follow another curve than the measured table) | The rate table |
| Downloads D1–D12 (design-3 §14): `BGContinuedProcessingTask` attach, progress and expiry; kill and relaunch; airplane mode playing a download; a SideStore refresh or reinstall over the app keeps the downloads | The background driver; `processing` background mode only if D1 needs it |
| Play First P1–P3: VoiceOver announces a notice once and Dismiss removes it everywhere; the status line's "Play First" action; Reduce Motion fades | — |
| Siri S1–S5: "Hey Siri, Audiobook continue" with HereBook killed, then "嘿 Siri，听书继续"; "Audiobook sleep timer" uses the stored length; the Shortcuts gallery and Spotlight names; VoiceOver on the Siri page's slider; "Audiobook last paragraph" still matches (failed on the device 2026-12-01: the option titles began with "Audiobook", so the index held "Audiobook Audiobook Last Paragraph"; fixed by decision 62, to check again with "Audiobook jump back", "Audiobook faster", "Audiobook timer off" and "听书上一段", and the diagnostics log's `intent` lines) | Phrases |
| Apple's Chinese font downloads on the device (decision 32: they stalled on the owner's iPhone on cellular data): on Wi-Fi the size line shows; on cellular data only the row says "Waiting for Wi-Fi" and the download goes on when Wi-Fi comes back | The owner question on the CoreText cellular attribute |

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

**Audit, 2026-11-30 / 12-01.** A whole-app review in eight areas (coordinator, scheduler, facade and system adapters, TTS and Azure, storage and media, books and layout, reader UI, other app UI) found 167 issues: bugs, performance and cleanliness. Each was confirmed (code, a failing test or a measurement) before it was fixed; nearly all are fixed, with tests, in commits 27d3e62 to ddeb4d1. Notable fixes: deleting a running download no longer removes audio another download holds; the 60 s pause after silence applies only in the background; the second piece after a seek grows with the speed again; a download that fails over rescans from its start; Big5 EPUB text without a declared charset decodes; the audio graph no longer has a time-pitch unit (audio starts about 80 ms sooner); alignment, coverage, eviction and chapter timing are 4-800 times faster on large inputs; the player and reader no longer redraw every second while playing. CarPlay: the car's physical next/previous buttons did nothing; the most likely cause is that the car sends seek (fast-forward/rewind) commands, which HereBook did not register (not yet confirmed on the car); remote controls now show previous/next track (no ±15 s), track and seek commands both do the Previous / Next step, and every remote command is written to the diagnostics log (device check: one drive, then Settings → Diagnostics Log). Open owner questions from the audit are listed in the session notes (fixed-layout EPUB notice, scheduler-8 in-flight download cover, the replacement-rules API, the editor's delete of earlier audio).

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
| Codecs and audio processing | Apple's system decoders and encoders only; no bundled codec. |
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
| Q2 | Bundle identifier and signing team | `com.chriszhong.HereBook`; the personal team is set when the app first runs on a device (the simulator needs none). |
| Q3 | Are you mostly on mainland-China networks, or elsewhere? | Elsewhere; affects latency expectations only. |
| Q4 | The lock screen skipped by the 后退/前进 step (30 s by default) while the full player's buttons skip ±15 s (§6.9). | Answered by decision 59: the lock screen shows previous / next track (the Previous / Next step), no skip buttons. Since requests-9 (decision 63) the full player's buttons use the same Go Back / Go Forward step as Previous / Next. |

**Milestone 1 questions** (asked after implementation; the default is what was built; the full list is kept with the build notes):

| # | Question | Built default |
|---|---|---|
| Q5 | The scrubber's unit in long TXT chapters | One part at a time, in every page turn |
| Q6 | The bottom bar's soft edge | No edge effect |
| Q7 | The clock over scrolling text | Shows while the bars are up |
| Q8 | Untitled TXT parts in the contents | "Part N" / 第N部分 (not the first words) |
| Q9 | What a theme holds | Colors only |
| Q10 | Tapping a 卷 | Opens its title page; the chevron folds it |
| Q11 | Fixed Speed voices | 1x with "This voice always speaks at 1×." |
| Q12 | A speed release while playing | Since decision 50: stops at once and the sentence starts again at the new speed (a short silence until the 20-character piece arrives) |
| Q13 | Changing Audio Quality | New audio at the new quality; old-quality audio plays only inside a download |
| Q14 | A download after a kill or background stop | Continues the next time HereBook is open; background time needs a tap each time |
| Q15 | Download notifications | On; permission at the first Download |
| Q16 | Failover on a rejected key, and on a long busy wait in the background | Yes, both |
| Q17 | Play First: a download after the grace when the cloud is slow; the "plays only offline now" notice | Both kept |
| Q18 | Downloads on a link that keeps dropping (they double the loss per hour in simulation) | Keep going (leaning: pause while listening) |
| Q19 | Play First = Downloads: Play near a download's end buys the next piece at once | As is (gapless hand-over) |
| Q20 | Audiobook Continue; the 听书 prefix everywhere; the Siri sleep-timer length 5–60 by 5, 15 | As built |
| Q21 | The signing-expiry line | "Refresh or reinstall it before your trip. Your downloads stay." |
| Q22 | A play pressed during an interruption that the system refuses with `'!pla'` (§7) | Paused and ready with the play's own retries (0.5 and 1.5 s); the interruption's end then does not resume it (the alternative: stay interrupted, so its end resumes by the usual rules) |

**Assumptions (tell me if wrong):** iPhone-first, also runs on iPad; no cross-device sync in v1; cloud voices are Microsoft Azure only in milestone 1 (added in the app; the iReadNote importer stays in the package); sentence timing is estimated on-device, subject to the M0 gate.
