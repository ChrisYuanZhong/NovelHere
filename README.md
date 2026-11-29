# HereBook

A native iOS e-book reader whose main feature is listening. It reads TXT and EPUB books aloud with Microsoft Azure neural text-to-speech, using a key the user supplies, and falls back to the voices installed on the device when cloud audio cannot be had. The interface is in English and Simplified Chinese.

The product and technical plan is [PLAN.md](PLAN.md). It is the specification: read the relevant section before changing a module.

Status: early implementation. The core logic modules and an app shell exist; playback, storage and Siri are not built yet.

## Layout

| Path | What it is |
|---|---|
| `PLAN.md` | Product and technical plan |
| `HereBookCore/` | Local Swift package with the UI-free logic, tested on macOS with `swift test` |
| `HereBook/`, `HereBook.xcodeproj` | The iOS app (SwiftUI), linking the `HereBookCore` product |
| `Spikes/` | Throwaway measurement tools |
| `docs/spikes/` | Written results of the spikes |
| `TestFixtures/` | Local-only files (`*.local.json`, gitignored) and their `*.example.json` templates; see "Secrets" below |

Modules in `HereBookCore` (one target each under `Sources/`, tests under `Tests/<Target>Tests`):

| Target | Role |
|---|---|
| `CoreModel` | Book and chapter model, text normaliser, sentence splitter, voice fingerprint, stable hashes, shared constants |
| `TXTImport` | TXT import: encoding detection, chapter detection |
| `EPUBImport` | EPUB 2/3 import |
| `TTSConfig` | Import and export of cloud voice configs, SSML, request building, character counting |
| `TTSControl` | `CloudGate` (the one place that decides whether anything may be sent to a cloud voice: no path, reachability check, sizes and gaps after a loss), rate limiter, usage ledger, per-config health, fallback rules |
| `TTSPlanning` | Text rules before synthesis, request planning (what to buy next, under the caps the gate hands out), coverage of stored audio, buffer policy, seeking |

`Tests/IntegrationTests` checks what one module hands to the next, and runs scripted-network simulations of the retry rules (PLAN §6.7) through the gate, the planner, the limiter and the ledger together; `HB_SIM_REPORT=1 swift test --package-path HereBookCore --filter IntegrationTests` prints their figures. Numbers that several modules need are defined once in `CoreModel`: request size limits, buffer thresholds and default provider limits in `ListeningDefaults.swift`, the retry numbers in `RetryDefaults.swift`, the seek and hand-off numbers in `SeekBuyingDefaults.swift`. `CoreModel/PlanningCaps.swift` is the value the gate puts on every permit and the planner plans under.

## Requirements

Xcode 27.1 or later with the iOS 27 SDK (Swift 6.4). Deployment target iOS 27.0. The only third-party dependency is ZIPFoundation (MIT), fetched by Swift Package Manager.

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

A few tests read a large EPUB that is not part of the repository and are skipped when it cannot be found. Its location comes from the environment variable `HEREBOOK_TEST_EPUB=/path/to/book.epub`, or else from the key `testEPUB` in `TestFixtures/paths.local.json` (gitignored; copy `TestFixtures/paths.example.json` and edit it). Book files are never added to the repository.

No test calls a network service.

## Secrets

`TestFixtures/azure-tts.local.json` holds a real API key for manual measurements. It is listed in `.gitignore` and must never be committed, copied into another file, printed or logged. Tests and fixtures in the repository use placeholder keys only.

## Licence notes

No GPL or LGPL code. Format support is written from public specifications.
