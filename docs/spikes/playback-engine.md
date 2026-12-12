# M0 spike c (engine part) — `AVAudioEngine` player → time-pitch → mixer

| | |
|---|---|
| Date | 2026-11-28 / 29 |
| Machine | Mac15,7 (Apple M3 Pro), macOS 27.2 (26B123), Xcode 27.1, Swift 6.4 |
| Graph | `AVAudioPlayerNode` → `AVAudioUnitTimePitch` → main mixer, connected at 24,000 Hz mono Float32 |
| Offline | The engine in manual rendering mode (`.offline`), output format 24,000 Hz mono Float32, quanta of 512 frames unless stated |
| Hardware | The same graph on this Mac's built-in output (48,000 Hz stereo), mixer volume 0, a tap on the time-pitch unit's output |
| iOS simulator | iPhone 18 Pro, iOS 27.2: the two player-clock probes of "Player time across a restart, by speed" below as command-line executables run with `simctl spawn`, and `PlaybackTests` through `xcodebuild test` |
| Not run | An iPhone, Bluetooth and other routes; no listening test (the time-pitch A/B of spike c is not part of this) |
| Signal | Generated: a ramp whose every sample value names its index, a 440 Hz sine, constants, a 10 ms burst |
| Code | `NovelHereCore/Sources/Playback` (the renderer) and `Tests/PlaybackTests`; the tables come from scratch executables |

"Player time" is `player.playerTime(forNodeTime: player.lastRenderTime).sampleTime`. "Node time" is `player.lastRenderTime.sampleTime`. "Output time" is the number of frames the engine has rendered (`manualRenderingSampleTime` offline).

## Offline engine

**Exactness at 1x.** With the time-pitch unit in the path at rate 1.0 the rendered frames equal the scheduled samples bit for bit, with offset 0, from frame 767 on. Frames 0 to 766 after the engine's first start are in place but scaled by a factor that rises from 2/3 to 1. The same shaping follows every `reset()` of the unit when audio is the first thing rendered after it. With the unit removed from the path every frame is exact.

**Look-ahead.** After each rendered quantum, player time minus (rate × output frames) was constant:

| Rate | 0.5 | 0.75 | 1.0 | 1.25 | 1.5 | 2.0 | 2.5 | 3.0 |
|---|---|---|---|---|---|---|---|---|
| Samples | 1,408 | 1,600 | 1,792 | 1,984 | 2,176 | 2,560 | 2,944 | 3,328 |

That is 1,024 + 768 × rate. With quanta that are not multiples of 512 the figure was up to 511 higher (1,912 after 5,000 frames in 512-frame quanta; 2,040 with 300-frame quanta). `latency` and `outputPresentationLatency` of both nodes report 0.

**Tail after the end of an item.** At 1x the unit is a delay: the last non-zero frame of an item came out with the player at most 2,036 samples past the item's end (quanta of 64 to 1,024 frames). At every other rate the unit goes on putting out non-zero frames after it has pulled the item's last sample. For a 440 Hz sine of amplitude 0.5 cut off at its end (1 s, 512-frame quanta), frames past the nominal end (length / rate) until the output stayed below the level given:

| Rate | 0.5 | 0.75 | 1.5 | 2.0 | 3.0 |
|---|---|---|---|---|---|
| below 0.005 (-40 dB) | 688 | 197 | 198 | 240 | 411 |
| below 0.0005 (-60 dB) | 1,618 | 1,310 | 770 | 680 | 544 |
| exactly 0 | 2,944 | 2,304 | 1,664 | 1,312 | 1,216 |

How far the player was past the item's end, in samples, at the end of the last quantum before the output became exactly 0 for good (worst of quanta of 64 to 2,048 frames, 12 item lengths, 5 amounts of audio played before; the signal a sine with a constant added):

| Rate | 0.5 | 0.6 | 0.75 | 0.9 | 0.95 | 1.05 | 1.1 | 1.25 | 1.5 | 1.75 | 2.0 | 2.25 | 2.5 | 2.75 | 3.0 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Samples | 3,393 | 3,403 | 3,600 | 4,014 | 3,999 | 4,171 | 4,265 | 4,579 | 5,056 | 5,581 | 6,063 | 6,575 | 7,088 | 7,533 | 8,121 |

The renderer sends `finished` when the player is 3,072 + 1,920 × rate samples past the item's end (1,792 + 511 at exactly 1x), which lies 600 to 850 samples above every figure in the table.

**Speed.** A 2 s sine was still sounding (above 0.05) for 97,235 frames at 0.5x (96,000 expected), 24,431 at 2x (24,000) and 16,432 at 3x (16,000). The center of a 10 ms burst came out later than rate × frames by, in samples of the source: -145 and -165 (0.5x), -73 (0.75x), 0 (1x), +112 (1.25x), +166 and +252 (1.5x), +91 and +504 (2x), +664 and +209 (2.5x), +638 and +1,009 (3x); two bursts per rate. A constant input of 0.25 came out as 0.1667 at 2x; a sine kept its level.

**Player time.**
- `playerTime(forNodeTime:)` raises an Objective-C exception ("nodeTime.sampleTimeValid || nodeTime.hostTimeValid") for the `lastRenderTime` of an engine that has not rendered yet. It returns nil while the player is not playing. `lastRenderTime` is nil while the engine is paused, and is the old value again after `engine.start()`, before anything is rendered.
- Node time counts the samples the time-pitch unit has pulled from the player, not output frames: after 10,240 output frames it was 6,528 at 0.5x, 12,032 at 1x, 23,040 at 2x and 34,048 at 3x (rate × frames + look-ahead). It does not change when the player is stopped or started.
- After a `reset()` of a time-pitch unit that had rendered, the next rendered quantum sets node time to (output time at that quantum) + (samples pulled in it). On an engine that had not rendered yet a reset changed nothing: the first quantum of 512 frames moved player time by 2,304.
- `playAudio()` (no time) on a stopped player puts the player's time 0 at the current **output** time, read as a node time. Player time read right after it, before anything was rendered, was therefore node time minus output time: 1,792 at 1x, 12,800 at 2x, 23,808 at 3x and -3,712 at 0.5x, each after 10,240 output frames. It grows with every frame rendered at a rate above 1 and falls at a rate below 1.

**Player time across a restart, by speed.** One probe per row: play for 10,240 output frames (512-frame quanta), stop the player, schedule new audio in 32-sample buffers, start, render six quanta. "Delivered" is counted from the `.dataConsumed` callbacks of those buffers.

| Start | Reset of the unit | Rate | Player time right after the start | After each quantum |
|---|---|---|---|---|
| `playAudio()` | no | 1x, 2x, 3x | 1,792 / 12,800 / 23,808 | delivered = player time minus that first reading; the new audio is delivered from the first quantum on |
| `playAudio()` | no | 0.5x | -3,712 | **nothing delivered while player time was negative**: the player put out silence until node time reached its start. After 48,000 frames at 0.5x the reading was -22,528 and nothing was delivered in the 20 quanta rendered |
| `playAudio()` | yes | 0.5x, 1x, 2x, 3x | -3,712 / 1,792 / 12,800 / 23,808 (stale: node time has not been set to the output time yet) | delivered = player time exactly: 1,664 / 2,304 / 3,584 / 4,864 after the first quantum |
| `playAudio(at:)` with the node's own `lastRenderTime` | no | 0.5x, 1x, 2x, 3x | 0 | delivered = player time exactly, from the first quantum on (also with 300-frame quanta, where the count of whole 32-sample buffers was up to 28 behind) |
| the same after `engine.pause()` and `engine.start()` | no | 0.5x | 0 | delivered = player time exactly |

A start at the node's own time after a reset is wrong, because the reset moves node time afterward: after the first quantum player time was 5,376 with 1,664 delivered at 0.5x, and -9,216 (2x) and -18,944 (3x) with nothing delivered. In one case (2x, 1,024 frames played, reset) the stale reading and the first true one were the same number, 3,584.

The same probe built for the iOS simulator (iPhone 18 Pro, iOS 27.2, offline engine) printed the same numbers in every row it ran (0.5x, 1x, 2x and 3x, with and without a reset, start at the node's time unless reset).

**Player time on a restart before these measurements (kept for the record).**
- Read right after a start at 1x it was 1,912 after 5,000 frames, not 0: node time minus output time at that moment.
- After a reset the unit pulled more than the difference between two player-time readings showed, by exactly the reading taken right after the start (1,792 to 2,040 in seven runs at 1x). That reading was the stale one of the table above.

**Scheduling.**
- A buffer scheduled at an explicit sample time T came out when the output reached T. One scheduled in the past lost its head. One scheduled at exactly the current player time while playing lost its first 904 to 1,024 samples.
- Buffers scheduled with no time on a stopped player, then `playAudio()`: the first sample followed exactly what the player had delivered before the stop. What the time-pitch unit held was played first, then the new audio, with no gap and no repeated sample.
- `player.stop()` called the completion handler (type `.dataRendered`) of the buffer that was scheduled, at once.
- **A buffer appended to a running player** does not always reach the render in time. Probe: buffers of N samples scheduled with no time; after each 512-frame quantum one more is appended when fewer than K buffers are queued behind the one being played; a gap is a frame of 0 in the output (the signal never is 0). 600 runs per row, one at a time ("serial") and 600 at once on 12 cores in one process ("parallel"):

| Start | N | Append when fewer than K queued behind | Gaps, serial | Gaps, parallel |
|---|---|---|---|---|
| 1 buffer | 2,400 | K = 1 (the player is on its last buffer) | 597 | 600 |
| 2 buffers | 2,400 | K = 1 | 17 | 600 |
| 2 buffers | 2,400 | K = 2 | 0 | 0 |
| 3 buffers | 2,400 | K = 2 | 0 | 0 |
| 1 buffer | 12,000 | K = 1 | 0 | 140 |
| 2 buffers | 12,000 | K = 2 | 0 | 0 |

  Every gap lay at the end of the buffer that was being played when the append was made; the appended audio followed it late, nothing was lost. When every append came with 96 samples of the player's single buffer left (a gap in 996 of 1,000 parallel runs), a pause of 100 µs after each append left 4 gaps in 1,000: the append takes effect after some wall-clock time, which an offline render outruns. No call made right after the append helped: reading `isPlaying`, `lastRenderTime` or the player's time, `prepare(withFrameCount:)`, setting `volume`, a completion callback (996 to 1,000 gaps each); `sched_yield()` left 874. A player started on two or more buffers and topped up while a buffer was still queued behind the current one had no gap in 1,500 parallel runs for each of four ways to split the first buffer (a second buffer of 64, 512, 6,000 or 12,000 samples).

**Pause.**
- `player.pause()` then `playAudio()` with the time-pitch unit behind the player: the buffer in progress was played again from its first sample after a silence (6,000 frames for a buffer that had been scheduled at 6,000), and player time jumped from 6,912 to 8,824. The same with the deprecated `play()`, with buffers scheduled with and without times, and with `engine.pause()` in between. Without the time-pitch unit in the path the same sequence was exact.
- `engine.pause()` then `engine.start()` with the player left playing: exact, nothing lost.
- `renderOffline` on a paused engine throws (code -80802).

**Mixer.** A change of `mainMixerNode.outputVolume` between two quanta was applied as a linear ramp over the next quantum (0.5 to 0.125 over 512 frames; largest step between two frames 0.0008).

**Errors instead of exceptions.** `enableManualRenderingMode` with a maximum frame count of 0 throws -10851. `playAudio()` on a player whose engine is not running throws -10863.

**The renderer on top of this** (`swift test --filter PlaybackTests`): two items join with every sample once and in order; pause and resume (also after a seek, at render positions that are not multiples of 512), a truncation inside the scheduled second, and a seek are sample-exact in the same sense; `position()` was within 248 samples of the rendered frame at 1x and within 124 / 372 / 496 / 744 samples at 0.5x / 1.5x / 2x / 3x on a graph whose player was never restarted.

The renderer starts the offline player at the node's own last render time, and with `playAudio()` only when the unit was flushed since its last render or has never rendered. With that, after 3 to 4 s of playing at 0.5x, 0.75x, 1.5x, 2x and 3x: a seek, a seek while paused, three pauses in a row, a truncation inside the scheduled second and audio after an underrun each continued without a hole in the output, `position()` stayed within 2,400 samples, and `finished` came. With `playAudio()` for every start, a review's probes had measured 8,953 (1.5x), 25,197 (2x) and 40,551 (3x) silent frames in the middle of the new item after a seek that followed 4 s of playing, and 90,473 after a pause at 0.5x.

The renderer schedules the first audio on a stopped player as two buffers. Before that, a test process running 600 renderers at once (20 s item, three pauses and plays after 4 s) had 400 frames of silence after the third start in 25 of 400 and 15 of 600 runs (two sessions), always at item sample 136,018, the end of the single buffer that start had scheduled, with the rest of the item 400 frames late; the default `PlaybackTests` run failed in 2 of 4 runs, and in 1 of 12 under CPU load (ten busy processes). With two buffers: 0 of 600, and 15 of 15 runs of the suite under the same load passed. A source fed 2,400 samples at a time, about 600 samples ahead of the player (each top-up appended to the player's last buffer, an actor hop before the next render), had no gap in 3,000 runs at once under CPU load (twelve busy processes).

`finished` was sent after the last non-zero frame of the item in every case tried: 359 to 743 frames after it at 1x (quanta of 64, 300 and 512 frames), 320 to 2,560 frames after it at 0.5x to 3x, which is 1,677 to 5,582 frames after the nominal end (length / rate), most at 0.5x.

## This Mac's audio hardware

Three runs of each sequence; the tap delivers what the time-pitch unit puts out.

- Player time read right after `playAudio()` was -512 every time. Audio scheduled on the stopped player began at player time 0.
- **Restart in mid-stream** (read player time, `stop()`, schedule from that sample, `playAudio()`): no sample lost and none repeated in 6 of 6 restarts; 768 or 1,024 samples of silence (32 or 43 ms) lay between the old audio and the new.
- **Pause as the renderer does it** (read player time, `player.stop()`, `engine.pause()`, 300 ms, `engine.start()`, schedule from that sample, `playAudio()`): the audio continued at the right sample in 3 of 3 runs, after 768 or 1,024 samples of silence. In all three the tap is missing 288 samples at the point where the engine was paused. Whether they were lost or only not delivered to the tap was not determined.
- **Seek, then restart** (`stop()`, `reset()` of the time-pitch unit, schedule a new ramp, `playAudio()`, 0.5 s, then a restart in mid-stream at the sample player time gave): no sample lost and none repeated in 3 of 3 runs. Player time alone was right; nothing was delivered beyond it as in the offline engine. 2,816 or 3,072 samples of silence came out between the old ramp and the new one.
- `player.pause()`, 300 ms, `playAudio()`: 512 samples were played twice (two runs).
- `engine.pause()`, 300 ms, `engine.start()` with the player left playing: the audio jumped ahead by 7,884 and 7,878 samples (two runs); what was scheduled for the paused time was not played.
- **Player time across a restart, by speed** (the probe of the offline section, 2 s of playing instead of 10,240 frames, readings every 10 ms and then every 200 ms; `playAudio()` only): at 0.5x, 1x, 2x and 3x, with and without a reset of the unit, player time read -256, -512 or -960 right after the start and was within 28 samples above the count of delivered 32-sample buffers at all 14 readings of each of the 8 runs. Node time jumped at a reset (for example from 117,736 to 59,860 at 2x) and player time was not disturbed by it. The stale reading and the silent player of the offline engine did not occur.
- The same probe on the iOS simulator (iPhone 18 Pro, iOS 27.2, playing through this Mac's output at level 0), at 0.5x and 2x with and without a reset: -256 or -1,024 right after the start, then within 24 samples above the count of delivered buffers at every reading.
- The renderer's device tests (output level 0, `NOVELHERE_AUDIO_HARDWARE_TESTS=1`) pass on this hardware: an item starts and finishes by itself, the engine stops rendering on pause and renders again on play, and an underrun is reported. After 2.5 s of playing at 0.5x, 2x and 3x (two runs each): a seek gave `started` after 0.21 / 0.09 to 0.10 / 0.08 to 0.10 s, the position then moved at 0.50 / 1.98 to 2.00 / 3.02 to 3.03 times real time, and a 1.5 s item gave `finished` after 1.89 / 1.68 / 1.64 to 1.66 s; after a pause and `play` the position had moved 0.34 to 0.35 / 1.35 to 1.37 / 2.05 to 2.08 s of the item in 0.70 to 0.71 s.

- **Without the time-pitch unit** (2026-12-01, player -> mixer, as the renderer has it since; the tap on the player node, output level 0, three runs each): a restart in mid-stream put 1,024 samples (42.7 ms) of silence between the old audio and the new, a pause as the renderer does it 768 samples (32 ms) with the tap missing 128 samples at the pause point; no sample lost or repeated after either. The renderer's four device tests pass at 1x.

## iOS simulator

- `xcodebuild test -scheme NovelHereCore-Package -only-testing:PlaybackTests` on iPhone 18 Pro, iOS 27.2: 94 tests in 11 suites passed, the 4 hardware tests skipped (93 of 93 before the two-buffer start and its test). That includes every offline renderer test (sample-exact joins, pauses, seeks and truncations at 1x; restarts at 0.5x to 3x; event timing at quanta of 64 to 1,000 frames).
- The 4 hardware tests there with `TEST_RUNNER_NOVELHERE_AUDIO_HARDWARE_TESTS=1` (output level 0): passed, one run before and one after the two-buffer start. Their bounds: `started` within 0.4 s of a seek made after 2.5 s at 0.5x, 2x and 3x, the position moving at the speed within 15 %, `finished` of a 1.5 s item between 1.45 and 2.2 s; after a pause and `play` the position within 0.2 s × rate of where real time puts it.

## Pauses at joins (listening coordinator)

Measured on this Mac through the offline renderer, from the coordinator's own join rule (PLAN §6.9 "Joins"):

- Between two cloud pieces inside a paragraph, with the earlier piece keeping its trailing pause after sentence-final punctuation and the later piece's lead trimmed to 0.05 s: 0.666 / 0.694 / 0.670 / 0.700 s for the A_80 / A_300 / A_700 / A_1000 answers, against the voice's own sentence-pause medians of 0.72 / 0.68 / 0.67 / 0.68 s inside one answer. Rendered chapter joins at 1x: 0.67–0.68 s; between paragraphs 0.75 s; at 2.5x 0.27 s against 0.28 s. No clicks found.
- On-device voice (Tingting, compact), sentence by sentence with the padding the coordinator adds: 0.390 s between sentences against 0.380 s inside one utterance. (Then the padding topped the measured ending up to 0.38 s; since decision 86 it is a fixed 0.19 s after the voice's own ending, which for Tingting is 0.19 s.) Premium and enhanced voices were not measured.
- One voice only (zh-CN-XiaoxiaoMultilingualNeural, default rate and style). Other voices and `prosody` rates are re-checked on a device (M8).

## Not measured

- How far `position()` is from the rendered sample on hardware (the tap shows the audio, not the clock's error).
- The look-ahead and the tail of the time-pitch unit on hardware and at hardware quantum sizes.
- Player time on an iPhone. The iOS simulator plays through this Mac's audio hardware, so its device path says little about an iPhone's.
- An engine configuration change or a media-services reset with real hardware.
