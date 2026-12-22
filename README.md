# NovelHere

Formerly HereBook: renamed on 2026-12-12 (PLAN decision 120).

A native iOS e-book reader whose main feature is listening. It reads TXT, EPUB, MOBI, AZW3, PDF, FB2, DOCX, RTF, HTML and Markdown books aloud with server voices, Microsoft Azure neural text-to-speech with a key the user supplies or any server with OpenAI's speech API (such as a Qwen3-TTS server the user runs), and falls back to the voices installed on the device when the server's audio cannot be had. The interface is in English and Simplified Chinese.

The product and technical plan is [PLAN.md](PLAN.md). It is the specification: read the relevant section before changing a module.

Status: **milestone 1 is built and checked in the simulator** (2026-11-30): Microsoft Azure working with every feature the owner asked for. Test builds go to the owner's iPhone. The app has the library (Files and "Open in" import, the Sort menu, a download ring per book); the reader (CoreText pages turned by slide, curl or no animation, and the Scroll and Scroll (Infinite) page turns, Scroll (Infinite) by default) with sentence highlight and 从这里朗读, the status bar with the bars, the chapter title opening collapsible contents with icon segments, bookmarks, in-book search, the hold-to-scrub chapter slider with haptics, and the Dynamic Island tap going to the chapter's start; appearance with user themes, Apple's downloadable Chinese fonts and imported fonts; the mini and full player with the speed popover (0.5x–2x, 0.25x–4x for an OpenAI-compatible voice, made by the voice and applied on release); 听书 with the usage of the server voice in use and Downloads; Downloads for offline listening (hours up to 20 or typed, background, pause and resume, quota failover, records with the gray-and-blue bar, swipe to delete) with Play First (Current or Downloads); settings (Add Voice: a provider list with Microsoft Azure, then region and key (with How to Get a Key: our English guide, or TTS Importer's Chinese page), voice and Advanced, name, and OpenAI-Compatible (自定义语音服务器 in Chinese), then server and key (with What's an OpenAI-Compatible Server?, an in-app guide in both languages, PLAN decision 124), model and voice, name; the voice editor; on-device voices; Buffer & Offline; skip steps per unit; Storage; Siri Shortcuts; privacy and consent, with the Privacy Policy; diagnostics; acknowledgments) and first run; Siri and Shortcuts with the "Audiobook" / 听书 names and Audiobook Continue; Home Screen quick actions (Continue Listening, Sleep Timer). Everything is in English and Simplified Chinese. Below the screens, book import, storage, the Azure client, MP3 decoding with sentence timing, the audio store, the playback engine, the synthesis scheduler with the request ladders and the download engine, the playback coordinator with the restart of the sentence after a speed change and Play First, page layout and font import are tested on the Mac. Voices are added with Add Voice only: the JSON import of voice configs and its secret scan are gone (decision 87); voices an earlier build imported keep working as stored. The OpenAI-Compatible provider is built (2026-12-06, decision 96): Add Voice offers Microsoft Azure or OpenAI-Compatible, and Azure's requests go up to 2,000 characters, an OpenAI-compatible server's up to 4,096. Decision 97 (2026-12-06): downloads always ask for background time (with the `processing` background mode) and keep going while a slow server works, Reading Aloud has Fall Back to On-Device Voice, and each server voice's page shows its usage. The owner's answers of 2026-12-08 (PLAN decisions 103–109): the next server voice is used only for a wrong setup or a stated outage (network trouble keeps retrying the same voice, and the on-device voice reads when the wait runs out), each saved voice's Advanced page has Usage Resets On and Calibrate Usage, books with no declared language get one at import, and the reader and the full player take hardware keyboard shortcuts. MOBI/AZW3, PDF, FB2, DOCX, RTF, HTML and Markdown import is built (2026-12-02, decisions 71 and 72). Replacements (2026-12-12, PLAN decision 121): the contents sheet's fourth segment holds the book's text replacements (plain text or a regular expression, across paragraphs within a chapter; an empty one deletes; shown on the page and read aloud) and pronunciations (read aloud only), each with its editor, a live match count and an in-app guide with examples to try. The imported text is never rewritten: the library serves each chapter with the rules applied and a map back to the stored text, so positions, bookmarks, downloads and stored audio stay valid and a rule is taken back at once. Not done yet: the device checks of PLAN M8 (Siri by voice, the background download driver, haptics and 120 Hz frame times), and for release a public URL for the privacy policy (published with GitHub Pages when the repository goes public). The app icon is set (PLAN decision 112).

## Layout

| Path | What it is |
|---|---|
| `PLAN.md` | Product and technical plan |
| `NovelHereCore/` | Local Swift package with the UI-free logic, tested on macOS with `swift test` |
| `NovelHere/`, `NovelHere.xcodeproj` | The iOS app (SwiftUI), linking the `NovelHereCore` product. `AppModel` mirrors the facade for the screens; one folder per area: `Library/`, `Reader/` (with `Bar/`, `Scrub/`, `Contents/` and its `Replacements/`, `Appearance/`, `Paged/`, `Scroll/`), `Player/`, `Downloads/`, `Settings/` (with `AddVoice/`, `AzureSetup/` and `OpenAICompatibleSetup/`), `Onboarding/`, with shared wording and the book covers in `Shared/` (a book's own cover, else one generated from its title and author: `GeneratedCover`, `GeneratedCoverLayout`, `GeneratedCoverView`, PLAN decision 117); App Intents, entities and the App Shortcuts in `Intents/`; the Home Screen icon's quick actions (Continue Listening, Sleep Timer) in `HomeScreen/`; the books of a fresh install, the sample books and the tutorial, in `SampleBooks/` (made by `scripts/samples/`; which ones for the app's language: `AppModel+SampleBooks.swift`). `PrivacyInfo.xcprivacy` is the privacy manifest |
| `NovelHereWidgets/` | The widget extension (`com.chriszhong.NovelHere.Widgets`, embedded in the app): the book's Live Activity and its Control Center control, for Play with Other Apps (PLAN decision 151). It links none of the packages |
| `NovelHereShared/` | The two files both targets compile: the Live Activity's attributes and `BookPlayPauseIntent`, which always runs in the app |
| `NovelHereTests/` | App test target (Swift Testing, 985 tests in 121 suites): the intent helpers (chapter naming and targets, play plan, Continue's plan, deadline, option mapping, replies, status summary, the Siri sleep-timer length), the app's pure logic (scrubbing, speed steps and commits, the Azure setup, download texts and the sheet's values, themes, fonts, scroll geometry, contents parts, the iPad's readable width, the search fields' committed text, stored and shown places under text replacements, the replacement editor's draft, the guide's examples, the Replacements page's commits and the wait for replacements, the books a fresh install adds for each app language and their files, the privacy policy's date and that `docs/privacy.html` says what the app says, the support mail's address, the generated covers' colors, type setting (word breaks, short and very long titles, how long it takes) and pictures, the cover cache, what a cover box shows before the lookup answers, and the cover the intents get) and that every sheet, cover and popover sets the app's environment itself, run by the `NovelHere` scheme's test action with `-parallel-testing-enabled NO` |
| `scripts/samples/` | The books a fresh install starts with (PLAN decisions 116 and 122): `make_sample_books.py` (Python standard library) builds the two public-domain sample books, `NovelHere/SampleBooks/AliceInWonderland.epub` and `JourneyToTheWest.epub`, from the first two chapters of each work (see `source/README.md`), and the tutorial, `NovelHereTutorial.epub` and `NovelHereTutorial-zh-Hans.epub`, from `source/tutorial-en.txt` and `tutorial-zh-hans.txt`, NovelHere's own text (all rights reserved). A tutorial source marks a NovelHere label `[[Label]]` and an Apple one `{{Label}}` (both bold) and a NovelHere Siri phrase `<<phrase>>`; the build fails, naming the book and the label, if a label is not a string the app shows in that language (`Localizable.xcstrings`) or a phrase is not one of its App Shortcut phrases. Run `python3 -I scripts/samples/make_sample_books.py` after changing it, a text or a label the tutorial names, and commit the .epub files with it (the app build runs no script). `--check` builds into memory and fails if the committed files differ |
| `scripts/release/` | The App Store release: `release.sh` (archive, check, export, upload with `--upload`), `check-binary.sh` (no coverage counters, no DEBUG-only code), `check-intents.py` (no App Intent description says Siri, iPhone or Apple), `check-privacy.py` (every required-reason API the app or the widget extension uses is in its privacy manifest, with valid reasons) and `ExportOptions.plist`; see "Release" below |
| `Spikes/` | Throwaway measurement tools |
| `docs/spikes/` | Written results of the spikes |
| `docs/index.html`, `docs/privacy.html`, `docs/support.html` | Drafts of the public pages (English and Chinese on each page, static HTML with inline CSS): the privacy policy, with the app's text and its effective date, and the support page. Not published yet (PLAN M9) |
| `TestFixtures/` | Local-only files (`*.local.json`, gitignored) and their `*.example.json` templates; see "Secrets" below |

Modules in `NovelHereCore` (one target each under `Sources/`, tests under `Tests/<Target>Tests`):

| Target | Role |
|---|---|
| `CoreModel` | Book and chapter model, text normalizer, sentence splitter, voice fingerprint, stable hashes, the legacy Chinese text encodings the importers read (`TextEncodings`), shared constants (request sizes, the retune ladder, Play First), the table of contents outline, the map between a chapter's stored and shown text (`OffsetMap`, PLAN §4.1), reader appearance and themes, and `ByteCountText` (every size the app shows: "0 KB", never "Zero KB") |
| `TXTImport` | TXT import: encoding detection, chapter detection |
| `EPUBImport` | EPUB 2/3 import, the HTML converter and CSS engine the HTML-based formats share (the book's own formatting) |
| `MOBIImport` | MOBI and AZW3 (KF8) import from NovelHere's own PalmDB reader |
| `PDFImport` | PDF import as reflowed text through PDFKit |
| `FB2Import` | FB2 and zipped FB2 import |
| `DOCXImport` | Word (DOCX) import |
| `RichTextImport` | RTF, single-file HTML and Markdown import |
| `TTSConfig` | Cloud voice configs (`CloudVoiceConfig`: the Azure model with the region table and voice list, and `OpenAICompatibleVoiceConfig`), Azure's per-request limits, the reader and writer of the stored rows (the stored-config JSON format), SSML with prosody rate and speaking language, request building, character counting, the Keychain item (`ConfigSecrets`), and the DEBUG loader of the local fixture (`LocalAzureFixture`) |
| `TTSControl` | `CloudGate` (the one place that decides whether anything may be sent to a cloud voice: no path, reachability check, sizes and gaps after a loss), rate limiter, usage ledger, per-config health, fallback rules |
| `TTSPlanning` | Text rules before synthesis (the built-in rules, pronunciations per sentence, and `TextReplacer`, which applies a book's text replacements to a chapter; both kinds of rule are applied in full, with no time limit, and stop when their task is canceled, also inside one regex match), request planning (what to buy next, under the caps the gate hands out), coverage of stored audio, buffer policy, seeking |
| `ListeningContracts` | Protocols and value types shared by the listening modules: cloud speech provider, reachability probe, piece sink and index, PCM source, renderer, local voice (with `VoiceIdentifierShape`, what a system voice's identifier says: its tier, Eloquence, old Mac voice, the same voice in another tier), secret store, diagnostics |
| `Storage` | SQLite through GRDB: books, chapters, positions, configs without secrets, audio-piece index, usage and loss record, link memory and each config's 429 evidence, downloads and their voices, settings, diagnostics log |
| `AzureTTS` | URLSession client: streaming synthesis, keyless reachability check, one session per network epoch, transport evidence for the retry rules, path monitor (a satellite-only path counts as none), the one-off client of the setup and editor (voice list, Play Sample; for an OpenAI-compatible server its model and voice lists), and the DEBUG-only `AzureSpendGuard` |
| `AudioCodec` | Streaming MP3 decoding to 24 kHz mono PCM, silence analysis, sentence aligner (PLAN §6.4), the format check of an answer's bytes (decision 81), frame-accurate truncation |
| `AudioStore` | Piece files under Application Support, crash-safe writes, reconciliation, coverage, pinning, retention and eviction |
| `Playback` | AVAudioEngine renderer and on-device voices through AVSpeechSynthesizer. **The voice makes the speed; the renderer plays at 1x**: Azure gets the speed as the SSML prosody rate, and on-device voices speak at it through the measured `LocalSpeechRate` table |
| `BookLibrary` | Book import (every format, told by content) into Application Support and storage, the restyle of books on the shelf when the importers' formatting changes, re-import that keeps positions and audio, chapter text for the reader and the listening pipeline: each chapter as shown, with the book's text replacements applied and the map back to the stored text, and what a rule change means for each book; whose turn it is when chapters wait for a slot to apply rules in (`ReplacementSlots`: by urgency, then by book) |
| `ReaderLayout` | CoreText pagination off the main thread, page frames and their drawing, sentence highlight rects, hit testing, Chinese detection for books with no language, the picture-theme veil |
| `ReaderFonts` | Font import into `Application Support/Fonts` and registration with the app |
| `ListeningShared` (`Sources/Listening/Shared`) | What the scheduler and the coordinator tell each other: the listening demand, chapter audio and coverage, link status, the book-text interface, a test clock |
| `ListeningScheduler` (`Sources/Listening/Scheduler`) | `SynthesisScheduler`: what to buy next and when (the start, seek and retune ladders), through the gate, limiter and ledger, into the audio store; the running download; ending what a killed process left |
| `ListeningCoordinator` (`Sources/Listening/Coordinator`) | `PlaybackCoordinator` (`@MainActor`): play, pause, seeks, sleep timer, highlight, the restart of the current sentence after a speed or voice change, Play First between current audio, the Short-term Buffer, downloads and the on-device voice, its notices, the pause/resume lifecycle (PLAN §7), Now Playing and remote commands through adapters |
| `Listening` (`Sources/Listening/Facade`) | `NovelHereServices`, the one object the app uses: library (import, replace with an updated file, delete), reading positions, configs (the Azure and OpenAI-compatible setup and editor API), the cloud consent (no config reaches the scheduler before it), rules, settings and themes, usage, the downloads (`DownloadRunner` and the app adapters it uses, planner and records), storage totals, diagnostics export, and the coordinator |
| `SystemAdapters` | The iOS side of the coordinator's adapters, made once at app start by `SystemEnvironment`: Keychain secret store, audio session and its notifications, Now Playing (with the app's generated cover as the artwork of a book without one, drawn by a closure the app passes in), remote commands, background tasks, `BGContinuedProcessingTask` for downloads, free space, background availability, download notifications |

`Tests/IntegrationTests` checks what one module hands to the next, and runs scripted-network simulations of the retry rules (PLAN §6.7) through the gate, the planner, the limiter and the ledger together; `NH_SIM_REPORT=1 swift test --package-path NovelHereCore --filter IntegrationTests` prints their figures. Numbers that several modules need are defined once in `CoreModel`: request size limits, buffer thresholds and default provider limits in `ListeningDefaults.swift`, the retry numbers in `RetryDefaults.swift`, the seek and hand-off numbers in `SeekBuyingDefaults.swift`. `CoreModel/PlanningCaps.swift` is the value the gate puts on every permit and the planner plans under.

## Requirements

Xcode 27.1 or later with the iOS 27 SDK (Swift 6.4). Deployment target iOS 18.0 (decision 127). Third-party dependencies: ZIPFoundation and GRDB (both MIT), fetched by Swift Package Manager.

## Build and test

Core package, on the Mac:

```
swift build --package-path NovelHereCore
swift test --package-path NovelHereCore
```

One module's tests: `swift test --package-path NovelHereCore --filter TTSPlanningTests`.

Core package for iOS:

```
cd NovelHereCore
xcodebuild -scheme NovelHereCore -destination 'generic/platform=iOS Simulator' build
```

The app, in a simulator:

```
xcodebuild -project NovelHere.xcodeproj -scheme NovelHere \
  -destination 'platform=iOS Simulator,name=<a simulator on iOS 27>' build
```

or open `NovelHere.xcodeproj` in Xcode and run. No signing team is set in the project; simulator builds need none, and a device build needs you to pick one in Xcode.

Debug builds read launch arguments for simulator runs; they are listed with their effects in `NovelHere/AppModel+Debug.swift` and do not exist in a Release build (`scripts/release/check-binary.sh` looks for them, and for the DEBUG-only types, in every archive it is given). The main ones:

| Argument | Effect |
|---|---|
| `-NHResetData 1`, `-NHImportBook <path>`, `-NHOpenFirstBook 1`, `-NHPlay 1`, `-NHInitialTab library\|listen\|settings`, `-NHShowFirstRun 1`, `-NHPageTurn slide\|curl\|none\|scroll\|infiniteScroll` | Launch automation: reset (as a fresh install, so the sample books and the tutorial are added again, the tutorial last: with no `-NHImportBook`, `-NHOpenFirstBook` opens the tutorial), import, open, play, the first tab, the page turn |
| `-NHAddAzureVoice <path>`, `-NHGrantConsent 1` | Adds each Azure voice of the local fixture file with Add Voice (none already listed with its key, host and voice) and gives consent. This spends real quota once a book plays: live runs only, under the spend guard |
| `-NHAzureBudget requests:characters`, `-NHAzureBudgetReset 1` | The DEBUG, simulator-only spend guard of live Azure runs: armed only when nothing is stored, persistent across launches (not reset by `-NHResetData`), refusing any keyed request beyond it before it is built |
| `-NHRequestSizeOverride n`, `-NHAheadTargetOverride s` | Smaller later requests and a shorter ahead buffer for live runs |
| `-NHVoiceListStub ok\|401\|offline\|429\|dns\|nonjson`, `-NHVerifyVoices 1`, `-NHSeedVoiceList 1` | The setup and editor without the network (a voice the setup adds under the stub is saved turned off; `-NHAddAzureVoice`'s voices stay on), one voice-list fetch, and the saved public voice list for the editor |
| `-NHSetRateAfter seconds:rate`, `-NHFakeActiveVoice fixed`, `-NHMeasureLocalRates 1`, `-NHLoseAudioOutput s[:stays]` | A speed release during playback, the Fixed Speed state, the on-device rate table, and an audio output lost behind the engine's back (as the simulator's when the Mac's output device changed) |
| `-NHDownloadCapCharacters n`, `-NHDownloadHours h`, `-NHInjectDownloadFault 429:n`, `-NHFakeContinuedTask 1`, `-NHFakePath offline\|satellite\|online@s,…`, `-NHPlayFirst current\|downloads\|<order>` | The download engine's harnesses: a capped range, a download at launch, synthetic 429s, a fake background task, a scripted path (the Mac's network is never touched), Play First's order |
| `-NHDownloadStates 1`, `-NHShowNotice <kind>`, `-NHShowNoticeHold 1`, `-NHNoticeAXProbe list\|invoke` | UI previews: fake downloads in every state (with `-NHFakeContinuedTask 0` background time is refused; with `-NHFakeContinuedTask none` the active ones run only while NovelHere is open, with Keep Downloading in Background), the Play First notice |
| `-NHOpenContents contents\|bookmarks\|search\|replacements[:new-text\|:new-pronunciation\|:first\|:guide]`, `-NHAddReplacement <kind>:<find>=<replacement>`, `-NHAddReplacementAfter s` | The contents sheet opened on a segment 3 s after the text shows (on the replacements, optionally with the editor or the guide); a replacement committed for the newest book after `-NHOpenFirstBook` (`<kind>` is `text`, `pronunciation`, `regex-text` or `regex-pronunciation`; nothing after the `=` deletes), at once or some seconds later |
| `-NHScrollBench 1`, `-NHScrollBenchScrub 1`, `-NHFontReport 1\|probe`, `-NHFontDownloadFail 1` | The scroll and scrub bench, the font report, a failing font download |

DEBUG logs (subsystem `com.chriszhong.NovelHere`) carry numbers, ids and states only, never book text or a key: categories `Startup` (the startup trace; `python3 -I <scripts>/startup-trace.py` makes a table of it), `Scrub`, `Haptics`, `Reader`, `Downloads`, `RemoteCommands` (every lock screen, headphone and car command received), `Playback` (an audio output lost while playing, logged in Release builds too), `DebugListening`, `DebugVoices`, `DebugDownloads`, `NoticeDebug`, `ScrollBench`, `FontReport`.

A few tests read a large EPUB that is not part of the repository and are skipped when it cannot be found. Its location comes from the environment variable `NOVELHERE_TEST_EPUB=/path/to/book.epub`, or else from the key `testEPUB` in `TestFixtures/paths.local.json` (gitignored; copy `TestFixtures/paths.example.json` and edit it). Book files are never added to the repository.

No test calls a network service unless asked to. `NOVELHERE_LIVE_AZURE=1` enables the live Azure tests (`LiveAzureTests`, `LiveServicesTests`); they read the voice and its key from `TestFixtures/azure-tts.local.json` with the DEBUG fixture loader (`LocalAzureFixture`), send at most two short requests per run and print sizes and timings only.

## Release

`scripts/release/release.sh <TEAM_ID> [--upload]` makes an App Store build from a clean tree (run it with bash or directly; it runs nothing when sourced and refuses to run under zsh):

1. Refuses an empty team ID and any team ID listed in `scripts/release/refused-teams.local.txt` (gitignored; the run stops when it is missing, lists no ID, or has a line that is not a team ID): NovelHere is released only under the owner's personal paid team (developer.apple.com/account > Membership details). Refuses a working tree with changes or untracked files.
2. Archives the Release configuration for `generic/platform=iOS` with automatic signing for that team. The version is the project's `MARKETING_VERSION`; the build number is the commit count (`git rev-list --count HEAD`), so commit before every new upload.
3. Checks the archive before it is exported: its team and bundle ID (`com.chriszhong.NovelHere`), the app's bundle ID, version, build and signing team, and `scripts/release/check-binary.sh` on the app: no `__llvm_prf` sections (coverage counters) and none of the DEBUG-only strings (every `-NH…` launch argument, the Azure fixture and spend guard, the debug types); and `scripts/release/check-intents.py` on the app: no App Intent description, in any language or variation, says Siri, iPhone or Apple (App Store Connect turns such a build down in processing with error 90626, after the upload succeeded, as it did build 219); and `scripts/release/check-privacy.py` on the app: every required-reason API its executable imports or names (system boot time, disk space, file timestamps, user defaults, active keyboards) has its category in the app's `PrivacyInfo.xcprivacy` (else ITMS-91053; builds 219 and 220 read `systemUptime` undeclared), and every reason there is one Apple lists for its category (else ITMS-91055). Both stop if the app gains a `Frameworks`, `PlugIns` or `Extensions` folder, which they do not read yet. It also refuses to run when the code reads a `"NH…"` launch argument that `check-binary.sh` does not list.
4. Exports a signed `NovelHere.ipa` with `scripts/release/ExportOptions.plist` (method `app-store-connect`, automatic signing, `manageAppVersionAndBuildNumber` false, its `teamID` filled from the argument) into `build/release/v<version>-build<N>/export/`, which is gitignored, with the archive and the logs.
5. Only with `--upload`: uploads the build to App Store Connect with the account signed in to Xcode (the app record must exist), then tags the commit `v<version>-build<N>` (a local tag: `git push origin <tag>` shares it). A run is refused when that tag already exists or the build's folder holds an upload (its archive keeps that build's dSYMs), since App Store Connect takes each build number once.

Without `--upload` the build is not uploaded (automatic signing still talks to Apple for the certificate and profile); run it again with `--upload` to upload that build and tag it.

## Secrets

`TestFixtures/azure-tts.local.json` holds a real API key for manual measurements. It is listed in `.gitignore` and must never be committed, copied into another file, printed or logged. Tests and fixtures in the repository use placeholder keys only.

## License notes

See LICENSE: all rights reserved, except in the public-domain texts it lists (the sample books' texts and the 《故乡》 excerpts). The tutorial books are NovelHere's own text and are not among them.

No GPL or LGPL code. Format support is written from public specifications.
