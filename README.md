# HereBook

A native iOS e-book reader whose main feature is listening. It reads TXT and EPUB books aloud with Microsoft Azure neural text-to-speech, using a key the user supplies, and falls back to the voices installed on the device when cloud audio cannot be had. The interface is in English and Simplified Chinese.

The product and technical plan is [PLAN.md](PLAN.md). It is the specification: read the relevant section before changing a module.

Status: early implementation. The app runs in the simulator: library with Files and "Open in" import; the paged reader (CoreText pages turned by slide, curl or no animation) with sentence highlight and 从这里朗读, contents, bookmarks and in-book search; reader appearance (themes, custom colors and pictures, system and imported fonts, size, spacing, margins); the mini and full player; 听书 with the usage meter; settings (voice configs, on-device voices, buffer, skip steps, privacy and consent, diagnostics, acknowledgments) and first run; Siri and Shortcuts (the v1 App Shortcuts and Shortcuts-app actions), all in English and Simplified Chinese. Below the screens, book import, storage, the Azure client, MP3 decoding with sentence timing, the audio store, the playback engine, the synthesis scheduler, the playback coordinator, page layout and font import are tested on the Mac. A short live session in the simulator played Azure audio with the highlight following. Also built (test builds 1 and 2, on a phone): the Scroll and Scroll (Infinite) page turns (one chapter, or the whole book as one scroll without loading it all), the floating reader top bar with the status bar, the Recently Read sort, the 听书 voice row opening the voice configs, the chapter title opening the contents, and the speed as a synthesis setting (0.5x–2x). Being built: the speed slider and request ramp, the Azure setup flow and voice editor, user themes, Apple's downloadable Chinese fonts, collapsible contents, the hold-to-scrub chapter slider, haptics, offline Downloads with Play First, and the Siri Shortcuts page. Not built yet: MOBI/AZW3, other voice providers. Siri has not been tried by voice yet.

## Layout

| Path | What it is |
|---|---|
| `PLAN.md` | Product and technical plan |
| `HereBookCore/` | Local Swift package with the UI-free logic, tested on macOS with `swift test` |
| `HereBook/`, `HereBook.xcodeproj` | The iOS app (SwiftUI), linking the `HereBookCore` product. `AppModel` mirrors the facade for the screens; one folder per area: `Library/`, `Reader/`, `Player/`, `Settings/`, `Onboarding/`, with shared wording in `Shared/`; App Intents, entities and the App Shortcuts in `Intents/` |
| `HereBookTests/` | App test target: the intent helpers (chapter naming and targets, play plan, deadline, option mapping, replies, status summary), run by the `HereBook` scheme's test action |
| `Spikes/` | Throwaway measurement tools |
| `docs/spikes/` | Written results of the spikes |
| `TestFixtures/` | Local-only files (`*.local.json`, gitignored) and their `*.example.json` templates; see "Secrets" below |

Modules in `HereBookCore` (one target each under `Sources/`, tests under `Tests/<Target>Tests`):

| Target | Role |
|---|---|
| `CoreModel` | Book and chapter model, text normalizer, sentence splitter, voice fingerprint, stable hashes, shared constants |
| `TXTImport` | TXT import: encoding detection, chapter detection |
| `EPUBImport` | EPUB 2/3 import |
| `TTSConfig` | Import and export of cloud voice configs, SSML, request building, character counting |
| `TTSControl` | `CloudGate` (the one place that decides whether anything may be sent to a cloud voice: no path, reachability check, sizes and gaps after a loss), rate limiter, usage ledger, per-config health, fallback rules |
| `TTSPlanning` | Text rules before synthesis, request planning (what to buy next, under the caps the gate hands out), coverage of stored audio, buffer policy, seeking |
| `ListeningContracts` | Protocols and value types shared by the listening modules: cloud speech provider, reachability probe, piece sink and index, PCM source, renderer, local voice, secret store, diagnostics |
| `Storage` | SQLite through GRDB: books, chapters, positions, configs without secrets, audio-piece index, usage and loss record, link memory, settings, diagnostics log |
| `AzureTTS` | URLSession client: streaming synthesis, keyless reachability check, one session per network epoch, transport evidence for the retry rules, path monitor |
| `AudioCodec` | Streaming MP3 decoding to 24 kHz mono PCM, silence analysis, sentence aligner (PLAN §6.4), silent-response verdict, frame-accurate truncation |
| `AudioStore` | Piece files under Application Support, crash-safe writes, reconciliation, coverage, pinning, retention and eviction |
| `Playback` | AVAudioEngine renderer with time-pitch speed, and on-device voices through AVSpeechSynthesizer |
| `BookLibrary` | Book import (TXT, EPUB) into Application Support and storage, re-import that keeps positions and audio, chapter text for the reader and the listening pipeline |
| `ReaderLayout` | CoreText pagination off the main thread, page frames and their drawing, sentence highlight rects, hit testing, Chinese detection for books with no language, the picture-theme veil |
| `ReaderFonts` | Font import into `Application Support/Fonts` and registration with the app |
| `ListeningShared` (`Sources/Listening/Shared`) | What the scheduler and the coordinator tell each other: the listening demand, chapter audio and coverage, link status, the book-text interface, a test clock |
| `ListeningScheduler` (`Sources/Listening/Scheduler`) | `SynthesisScheduler`: what to buy next and when, through the gate, limiter and ledger, into the audio store; salvage after a kill |
| `ListeningCoordinator` (`Sources/Listening/Coordinator`) | `PlaybackCoordinator` (`@MainActor`): play, pause, seeks, sleep timer, highlight, hand-off between cloud and on-device voices, the pause/resume lifecycle (PLAN §7), Now Playing and remote commands through adapters |
| `Listening` (`Sources/Listening/Facade`) | `HereBookServices`, the one object the app uses: library (import, replace with an updated file, delete), reading positions, configs, the cloud consent (no config reaches the scheduler before it), rules, settings, usage, diagnostics export, and the coordinator |
| `SystemAdapters` | The iOS side of the coordinator's adapters, made once at app start by `SystemEnvironment`: Keychain secret store, audio session and its notifications, Now Playing, remote commands, background tasks |

`Tests/IntegrationTests` checks what one module hands to the next, and runs scripted-network simulations of the retry rules (PLAN §6.7) through the gate, the planner, the limiter and the ledger together; `HB_SIM_REPORT=1 swift test --package-path HereBookCore --filter IntegrationTests` prints their figures. Numbers that several modules need are defined once in `CoreModel`: request size limits, buffer thresholds and default provider limits in `ListeningDefaults.swift`, the retry numbers in `RetryDefaults.swift`, the seek and hand-off numbers in `SeekBuyingDefaults.swift`. `CoreModel/PlanningCaps.swift` is the value the gate puts on every permit and the planner plans under.

## Requirements

Xcode 27.1 or later with the iOS 27 SDK (Swift 6.4). Deployment target iOS 27.0. Third-party dependencies: ZIPFoundation and GRDB (both MIT), fetched by Swift Package Manager.

## Build and test

Core package, on the Mac:

```
swift build --package-path HereBookCore
swift test --package-path HereBookCore
```

One module's tests: `swift test --package-path HereBookCore --filter TTSPlanningTests`.

Core package for iOS:

```
cd HereBookCore
xcodebuild -scheme HereBookCore -destination 'generic/platform=iOS Simulator' build
```

The app, in a simulator:

```
xcodebuild -project HereBook.xcodeproj -scheme HereBook \
  -destination 'platform=iOS Simulator,name=<a simulator on iOS 27>' build
```

or open `HereBook.xcodeproj` in Xcode and run. No signing team is set in the project; simulator builds need none, and a device build needs you to pick one in Xcode.

Debug builds read a few launch arguments for simulator runs (`-HBResetData 1`, `-HBImportBook <path>`, `-HBImportConfig <path>`, `-HBGrantConsent 1`, `-HBOpenFirstBook 1`, `-HBPlay 1`, `-HBInitialTab library|listen|settings`, `-HBShowFirstRun 1`); they are listed in `HereBook/AppModel+Debug.swift` and do not exist in a Release build. `-HBImportConfig` with the local Azure fixture spends real quota once consent is given and a book plays.

A few tests read a large EPUB that is not part of the repository and are skipped when it cannot be found. Its location comes from the environment variable `HEREBOOK_TEST_EPUB=/path/to/book.epub`, or else from the key `testEPUB` in `TestFixtures/paths.local.json` (gitignored; copy `TestFixtures/paths.example.json` and edit it). Book files are never added to the repository.

No test calls a network service unless asked to. `HEREBOOK_LIVE_AZURE=1` enables the live Azure tests (`LiveAzureTests`, `LiveServicesTests`); they read the key from `TestFixtures/azure-tts.local.json`, send at most two short requests per run and print sizes and timings only.

## Secrets

`TestFixtures/azure-tts.local.json` holds a real API key for manual measurements. It is listed in `.gitignore` and must never be committed, copied into another file, printed or logged. Tests and fixtures in the repository use placeholder keys only.

## License notes

No GPL or LGPL code. Format support is written from public specifications.
