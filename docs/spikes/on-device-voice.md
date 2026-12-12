# M0 spike e — on-device voices through `AVSpeechSynthesizer.write`

| | |
|---|---|
| Date | 2026-11-28 / 29 |
| Machine | Mac15,7 (Apple M3 Pro), macOS 27.2 (26B123), Xcode 27.1, Swift 6.4 |
| Where it ran | A command-line executable, and `swift test` (Swift Testing) on the same Mac, from a terminal inside a logged-in desktop session |
| iOS simulator | iPhone 18 Pro, iOS 27.2: the provider's tests only, through `xcodebuild test` (see the end) |
| Not run | An iPhone, a session without a logged-in desktop (SSH only) |
| Text | Two sentences written for the spike: 18 Chinese characters, 44 English characters |
| Code | `NovelHereCore/Sources/Playback/SystemVoiceProvider.swift` and its tests; the first table comes from a scratch executable that called `write` directly |

Each figure is one run unless a range is given.

## The voice list

- `AVSpeechSynthesisVoice.speechVoices()` returned 180 voices.
- Every one of them reported `quality == .default` (raw value 1). No enhanced or premium voice is installed on this Mac, so those tiers were not seen.
- Identifier shapes seen: `com.apple.voice.compact.<lang>.<name>`, `com.apple.voice.super-compact.<lang>.<name>`, `com.apple.eloquence.<lang>.<name>`, `com.apple.speech.synthesis.voice.<name>` (the old Mac voices).
- Super-compact voices report the same quality value as compact ones. Only the identifier tells them apart.
- `voiceTraits` contains `.isNoveltyVoice` for the old Mac novelty voices (Albert, Bad News, Bells, Zarvox, ...: 15 of the en-US ones). It is empty for all Eloquence voices (Eddy, Flo, Grandma, Grandpa, Reed, Rocko, Sandy, Shelley in every language).
- `AVSpeechSynthesisVoice(identifier:)` found every listed voice (180 of 180) and returned the same identifier.
- **An identifier changed during the spike.** At the first listing en-US Samantha was `com.apple.voice.super-compact.en-US.Samantha`. After one sentence had been rendered with it, later listings (about an hour on) showed `com.apple.voice.compact.en-US.Samantha` instead, and the super-compact identifier was no longer found by `AVSpeechSynthesisVoice(identifier:)`. The other super-compact voices (Daniel, Karen, Moira, Rishi, Tessa), which were not used, kept their identifiers.

## What `write` delivers

Measured with a scratch executable calling `write(_:toBufferCallback:)` on the main thread. Times are from the call to the first buffer and to the end marker.

| Voice | Format of every buffer | First buffer | End marker | Buffers | Frames |
|---|---|---|---|---|---|
| compact zh-CN Tingting, first use in the process | Float32, 22,050 Hz, mono, non-interleaved | 654 ms | 690 ms | 360 | 92,018 |
| compact zh-CN Tingting, second use | same | 277 ms | 318 ms | 360 | 92,018 |
| compact zh-TW Meijia | same | 204 ms | 241 ms | 341 | 87,230 |
| Eloquence zh-CN Flo | Float32, 16,000 Hz, mono, non-interleaved | 135 ms | 161 ms | 346 | 63,881 |
| super-compact en-US Samantha | Float32, 22,050 Hz, mono, non-interleaved | 327 ms | 354 ms | 231 | 58,890 |
| Eloquence en-US Eddy | Float32, 16,000 Hz, mono, non-interleaved | 25 ms | 49 ms | 300 | 55,479 |
| old Mac voice Fred | Float32, 22,050 Hz, mono, non-interleaved | 134 ms | 163 ms | 267 | 68,240 |
| old Mac novelty voice Zarvox | same | 17 ms | 47 ms | 267 | 68,239 |

- No voice delivered Int16. Two sample rates were seen, 22,050 Hz and 16,000 Hz; none delivered 24,000 Hz.
- Buffers are small (about 180 to 256 frames each). Once the first one arrives the whole sentence follows within 24 to 41 ms: 2.7 to 4.2 s of audio.
- The end of an utterance is a buffer with `frameLength == 0`.
- Every callback arrived on the main thread, in the executable and under `swift test`.
- The same sentence rendered twice with the same voice gave the same number of frames.
- An utterance of the single character "。" produced 63 buffers, 16,033 frames (0.73 s).
- **An empty string produced no callback at all**: no audio and no end marker within 8 s. Not every time: in one later `swift test` run two renders of an empty string, started while other renders were in progress, each returned several hundred samples that were all exactly 0, with an end marker.

## Through `SystemVoiceProvider` under `swift test`

`render` is called from a background thread there; the main thread is free.

| Voice | `render` returned after | Canonical samples (24 kHz) | Speech level (`SpeechLevelMeter`) | Peak |
|---|---|---|---|---|
| Tingting, first use in the process | 962 ms | 100,155 (4.17 s) | -17.8 dBFS | 0.73 |
| Tingting, second use | 443 ms | 100,155 | -17.8 dBFS | 0.73 |
| Eloquence zh-CN Flo | 196 ms | 95,821 (3.99 s) | -18.6 dBFS | 0.63 |
| Fred | 323 ms | 74,273 (3.09 s) | -19.9 dBFS | 0.41 |

- 92,018 frames at 22,050 Hz are 4.173 s; the converted 100,155 samples at 24,000 Hz are 4.173 s.
- `write` works headless under `swift test` on this Mac: the tests render a real voice, overlap two renders, and pass in about 1.8 s.
- Two overlapping `render` calls, each on its own synthesizer, both completed with their own audio.
- A render of an empty string ended with `producedNoAudio` after the watchdog time (0.2 s in the test) in the runs where the system gave no callback; canceling the calling task ended a render within the test's 1 s bound. The tests no longer use an empty string: the watchdog (no callback at all, and audio that stops without an end marker), an end marker without audio, Int16 delivery and cancellation in the middle are tested with a scripted voice (`SpeechRenderSessionTests`), and cancellation once more with a real voice and a 12-sentence text canceled 20 ms into the render.
- Conversion check with generated buffers (no voice): Float32 and Int16 at 22,050 Hz, Float32 at 16,000 Hz and Int16 at 48,000 Hz, fed as ten 0.1 s buffers, each came out as 24,000 samples within 64 with the level of the input.

## Not measured

- Whether a callback closure formed inside an actor traps. The provider forms it in a static function outside any isolation; the trap was not provoked.
- Enhanced and premium voices, voices installed by other apps, and personal voices.
- On the iOS simulator (iPhone 18 Pro, iOS 27.2) the three tests that render with an installed voice passed, one run: one sentence came back as canonical PCM between 1 and 30 s long at a speech level between -40 and 0 dBFS, two overlapping renders both completed and a repeated sentence had the same length, and a 12-sentence render canceled after 20 ms ended with `CancellationError` within 2 s. Which voice the simulator offered, its format and its times were not recorded.
- A device's voices, and whether `write` behaves the same in the background.

## The rate table (milestone 1, 2026-11-30)

Speed is a synthesis setting (PLAN §6.9): an on-device voice speaks at the listening speed through its utterance rate, so the app needs the speed each rate gives. Measured with `-NHMeasureLocalRates 1` on the iOS 27 simulator (iPhone 17), voice `com.apple.voice.super-compact.zh-CN.Tingting`, the 34-character `LocalSpeechRate.measurementSentence`, speech span only (silence at both ends left out). Multiplier = speech seconds at rate 0.50 (7.684 s) ÷ speech seconds at the rate.

| rate | speech s | multiplier | | rate | speech s | multiplier |
|---|---|---|---|---|---|---|
| 0.00 | 13.811 | 0.556 | | 0.55 | 5.944 | 1.293 |
| 0.05 | 13.044 | 0.589 | | 0.60 | 4.831 | 1.590 |
| 0.10 | 11.513 | 0.667 | | 0.65 | 4.205 | 1.827 |
| 0.15 | 10.747 | 0.715 | | 0.70 | 3.647 | 2.107 |
| 0.20 | 10.747 | 0.715 | | 0.75 | 3.092 | 2.486 |
| 0.25 | 9.980 | 0.770 | | 0.80 | 2.742 | 2.802 |
| 0.30 | 9.217 | 0.834 | | 0.85 | 2.466 | 3.117 |
| 0.35 | 9.217 | 0.834 | | 0.90 | 2.187 | 3.514 |
| 0.40 | 8.451 | 0.909 | | 0.95 | 2.187 | 3.514 |
| 0.45 | 8.451 | 0.909 | | 1.00 | 1.908 | 4.027 |
| 0.50 | 7.684 | 1.000 | | | | |

Fine steps 0.50–0.60: 0.51 1.037, 0.52 1.078, 0.53 1.182, 0.54 1.235, 0.55 1.293, 0.56 1.356, 0.57 1.426, 0.58 1.426, 0.59 1.504, 0.60 1.590.

- The voice has steps of its own (equal rows); each run of equal rows is one table point, at its first rate, and rates between points are interpolated linearly (`LocalSpeechRate`).
- The slowest this voice gets is 0.556x (rate 0), so a 0.5x setting speaks at about 0.56x. 2x is rate 0.68 and 1.5x about 0.59. The fastest is 4.03x, so the on-device range is the app's full 0.5–2.
- On-device start with this table (three Plays): audio 873–902 ms after the tap, the first sentence's render about 600 ms.
- Device check (PLAN M8): the iPhone's enhanced and premium voices may follow another curve.
