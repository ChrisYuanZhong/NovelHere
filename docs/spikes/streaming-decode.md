# M0 spike h — streaming MP3 decode

| | |
|---|---|
| Date | 2026-11-28 / 29, one session |
| Machine | Apple M3 Pro, macOS 27.2 (26B123), Xcode 27.1 (27A9275), Swift 6.4 |
| Where it ran | `swift test` on the Mac, and the same tests with `xcodebuild test` in the iOS 27.2 simulator (iPhone 18 Pro), which reads the spike audio from the Mac's disk. **Not run on a device.** |
| Decoder | The system's MP3 decoder through `AVAudioConverter` (`kAudioFormatMPEGLayer3` in, Float32 out), fed one frame per call; frames are cut by `AudioCodec`'s own header reader (`MP3Framer`). No `AudioFileStream`. |
| Reference | The same bytes written to a temporary file and decoded whole with `AVAudioFile.read(into:)` |
| Audio | The nine responses of spike a (`TestFixtures/local/spike-audio/`, gitignored): `A_80_run1/2`, `A_300_run1/2`, `A_700_run1`, `A_1000_run1`, `B_escaped_run1`, `B_punctuation_run1`, `B_single_run1`. All MPEG-2 Layer III, 24 kHz, 48 kbit/s, mono, 144-byte frames, no ID3 tag, no Xing/Info frame. |
| Code | `HereBookCore/Sources/AudioCodec` (`MP3StreamDecoder`), tests `SpikeAudioDecodeGate` and `MP3StreamDecoderTests` in `HereBookCore/Tests/AudioCodecTests` |

## Gate

> The spike MP3s decoded through the streaming path in 720-byte, 6,480-byte and 32 KB blocks match a whole-file decode sample for sample apart from one constant offset, with no silent buffers.

**Passed**, for all nine files at all three block sizes (32 KB = 32,768 bytes), on the Mac and in the iOS 27.2 simulator.

| File | Bytes | Frames | Samples (both decodes) | Constant offset | Samples that differ (720 / 6,480 / 32,768) |
|---|---|---|---|---|---|
| A_80_run1 | 97,056 | 674 | 388,224 | 0 | 0 / 0 / 0 |
| A_80_run2 | 97,056 | 674 | 388,224 | 0 | 0 / 0 / 0 |
| A_300_run1 | 327,024 | 2,271 | 1,308,096 | 0 | 0 / 0 / 0 |
| A_300_run2 | 327,024 | 2,271 | 1,308,096 | 0 | 0 / 0 / 0 |
| A_700_run1 | 821,520 | 5,705 | 3,286,080 | 0 | 0 / 0 / 0 |
| A_1000_run1 | 1,220,400 | 8,475 | 4,881,600 | 0 | 0 / 0 / 0 |
| B_escaped_run1 | 18,144 | 126 | 72,576 | 0 | 0 / 0 / 0 |
| B_punctuation_run1 | 2,736 | 19 | 10,944 | 0 | 0 / 0 / 0 |
| B_single_run1 | 11,232 | 78 | 44,928 | 0 | 0 / 0 / 0 |

- The comparison is `==` on `Float` arrays: bit-identical samples at identical indices. The constant offset is **zero**.
- Both decodes give exactly `frames × 576` samples: neither removes a priming delay (the files have no gapless information).
- "No silent buffers": every block of bytes was answered with samples, and no block's samples were zeros where the whole-file decode has sound. (The responses end in digital silence, which is zeros in both decodes.)
- On `A_80_run1` the same holds for blocks of 1, 7, 143, 144, 145, 1,000 and 4,096 bytes and for the whole file as one block.

The fallback named in the plan (partial audio used only for salvage after a drop) is not needed. Since decision 83 (2026-12-03) nothing plays while it arrives: the streaming path serves the analysis of an answer as its bytes come in and the windowed decoding of stored pieces, and salvage itself is gone (decision 81).

## How the decoder behaves (measured)

| Fact | Value |
|---|---|
| Samples returned for the first frame fed | 47 (576 − 529) |
| Samples returned for every later frame | 576 |
| Samples returned when the end of the stream is signaled | the 529 that were kept back |
| The first 47 samples a decoder returns | Zeros, also when it starts in the middle of speech |
| A frame whose bytes are not decodable (header kept, rest overwritten with `0xFF` or `0x55`) | Dropped without an error: the output is 576 samples shorter per dropped frame. `AudioCodec` puts 576 zeros in its place so that later positions do not move. |
| The same as the first frame of the stream | Dropped; the decoder starts with the second frame (47 samples, then 576 per frame). |
| Two or three such frames in a row, at the start, in the middle or at the end | Each dropped without an error. |
| A fourth such frame in a row | `AVAudioConverter` returns an error, code 1650549857 (`'bada'`, bad data). `AudioCodec` ends the decode with `MP3DecodeError.decoderFailed`. |
| 120 damaged copies of the first 120 frames of `A_80_run1` (fixed pseudo-random sequence: 1–40 bytes overwritten, the stream cut short, 1–300 stray bytes put in, 1–400 bytes taken out; blocks of 1–2,000 bytes) | No crash and no error; every sample finite; `frames found × 576` samples each time. |
| A stream cut off inside a frame | The whole frames decode; the last 1,105 samples differ from a decode that continued (the last frame overlaps into the missing one). Everything before is bit-identical. |

**Starting in the middle.** A decoder created at a frame boundary (no earlier frame fed) returns the right number of samples at once, with wrong values at first. Frames with at least one wrong sample, counted from the start frame:

| File | Start frames tried (every third) | Most frames wrong |
|---|---|---|
| A_80_run1, A_80_run2 | 219 each | 3 |
| A_300_run1, A_300_run2 | 752 each | 3 |
| A_700_run1 | 1,896 | 3 |
| A_1000_run1 | 2,820 | 3 |
| B_escaped_run1 | 37 | 3 |
| B_single_run1 | 21 | 3 |
| B_punctuation_run1 | 1 | 2 |

`AudioCodec` starts 10 frames early (1,024 bytes of earlier frames, plus two) and discards their samples. With that, a source positioned at any of nine sample offsets of `A_80_run1` (1, 575, 576, 577, 5,760, 5,761, 100,000, 240,000, 388,223) and at every fifth frame boundary returned exactly the samples of the decode from the start.

**Resampling.** No response at another rate was available. A 16 kHz stream was made by relabeling `A_80_run1` (header byte 3 from `0x64` to `0x48`: 32 kbit/s at 16 kHz keeps the 144-byte frames); it decodes to slowed speech. Measured with `AVAudioConverter` PCM-to-PCM, prime method `normal`:

| Input | Output samples for 2 s of a 440 Hz sine | Lag against the ideal 24 kHz sine | Largest error |
|---|---|---|---|
| 16 kHz | 48,000 (exact) | 0 samples | 8.8 × 10⁻⁶ |
| 48 kHz | 48,000 (exact) | 0 samples | 6.6 × 10⁻⁶ |
| 22.05 kHz | 48,000 (exact) | 0 samples | 9.2 × 10⁻⁶ |

- Prime method `none` gave 48,048 / 48,016 / 48,034 samples, the output about 24 / 8 / 72 samples late; `pre` gave 47,953 / 47,984 / 47,966 samples, the output tens of samples early. Only `normal` keeps output sample `n` at time `n / 24,000`.
- The output did not depend on the input block size (1,000 against 577 samples per block).
- The relabeled 16 kHz stream decoded through `MP3StreamDecoder` gave 674 × 864 samples, each within 10⁻⁴ of the system's one-call conversion of the whole 16 kHz decode; a source started at sample 200,001 was within 10⁻⁴ of the decode from the start.

## Time

Release build (`swift test -c release -Xswiftc -enable-testing`), on the Mac, one file after the other, one run each, nothing else building at the time. Whole-file is `AVAudioFile` including writing the temporary file.

| File | Audio (s) | Whole-file (ms) | Streaming, 720-byte blocks (ms) | 6,480-byte blocks (ms) | 32,768-byte blocks (ms) |
|---|---|---|---|---|---|
| A_80_run1 | 16.2 | 16.8 (first decode of the process) | 6.8 | 6.6 | 6.6 |
| A_80_run2 | 16.2 | 6.5 | 6.6 | 6.5 | 6.5 |
| A_300_run1 | 54.5 | 19.0 | 21.5 | 21.0 | 21.0 |
| A_300_run2 | 54.5 | 18.9 | 21.1 | 20.9 | 20.9 |
| A_700_run1 | 136.9 | 46.6 | 53.1 | 53.2 | 53.0 |
| A_1000_run1 | 203.4 | 69.2 | 79.5 | 78.6 | 79.6 |
| B_escaped_run1 | 3.0 | 2.0 | 1.3 | 1.3 | 1.3 |
| B_punctuation_run1 | 0.5 | 1.0 | 0.3 | 0.3 | 0.3 |
| B_single_run1 | 1.9 | 1.5 | 0.9 | 0.8 | 0.9 |

- Streaming decode ran at about 2,500 times playback speed (203.4 s in 80 ms), 10–15% slower than the whole-file decode, and the block size made no measurable difference.
- The same run while the simulator tests were building took about twice as long for every figure.
- In the simulator (debug build, tests running in parallel) `A_1000_run1` took 96 ms whole-file and 119–154 ms streamed in the first run, 175–196 ms streamed in the second. No release-build figure was taken there.

## Is the response whole? (trailing silence) — superseded by decision 81

**Decision 81 (2026-12-02) removed this test.** Whether an answer arrived whole is now the connection's fact (a transfer that ended without an error is whole, whatever its audio sounds like), and its bytes are checked as a fact of their format (whole, contiguous frames, `AnalyzedAudio.check`; the format's own tags where encoders write them are part of it, `MP3Metadata`: an ID3v2 tag in front of the first audio frame, APE and ID3v1 tags behind the last; a tag between frames is stray bytes): `docs/cloud-audio-checks.md`. The closing silence decides nothing any more. Two drives showed why: Azure's voice breathed after the last syllable of a long quoted line, the −50 dBFS detector counted the breath as sound, and the 0.27–0.28 s of zeros after it were under the 0.32 s needed at 1.25x, so complete answers were judged cut, bought again and handed to the on-device voice. URLSession was re-measured for every way a body can end early (`docs/cloud-audio-checks.md`, "What the connection reports"): a chunked HTTP/1.1 answer that loses its last chunk to a close is still reported as a success, but only a sender closes so; the network's failures are errors. What follows is kept as the record of what the threshold was and why.

Measured 2026-11-29 for `AnalyzedAudio.verdict` (PLAN 6.7 "200 received, stream ends early"): on HTTP/1.1 URLSession reports a chunked answer that lost its last chunk as a success, so the audio has to say whether it ended. Same machine; release build; test `CompletenessMeasurement` in `HereBookCore/Tests/AudioCodecTests` (`HB_COMPLETENESS_REPORT=1`), through `PieceAnalyzer` as the app runs it. Silence is `SilenceDetector`'s: 10 ms windows at or below −50 dBFS, at least 60 ms.

**Whole responses.** Trailing silence = the silence run that reaches the last sample.

| File | Audio (s) | Lead silence (s) | Trailing silence (s) | Longest silence inside (s) |
|---|---|---|---|---|
| A_80_run1 | 16.176 | 0.130 | 0.616 | 0.720 |
| A_80_run2 | 16.176 | 0.130 | 0.616 | 0.720 |
| A_300_run1 | 54.504 | 0.140 | 0.644 | 0.720 |
| A_300_run2 | 54.504 | 0.140 | 0.644 | 0.720 |
| A_700_run1 | 136.920 | 0.140 | 0.620 | 0.720 |
| A_1000_run1 | 203.400 | 0.140 | 0.650 | 0.850 |
| B_escaped_run1 | 3.024 | 0.140 | 0.674 | 0.240 |
| B_single_run1 | 1.872 | 0.130 | 1.302 | none |
| B_punctuation_run1 | 0.456 | the whole file is one silence (no sample above −50 dBFS) | | |

Shortest trailing silence of an audible whole response: **0.616 s**.

**Cut responses.** Each of the six A files cut after every 7th frame from frame 5 to the second-last frame, once at the frame boundary and once 72 bytes into the next frame (which the framer drops): 5,730 cuts. No cut gave a decode error. Share of cuts whose audio still ends in a silence of at least the threshold, which the verdict would take for a whole response:

| File | Cuts | ≥ 0.30 s | ≥ 0.40 s | ≥ 0.45 s | ≥ 0.50 s | ≥ 0.55 s | ≥ 0.58 s | ≥ 0.60 s |
|---|---|---|---|---|---|---|---|---|
| A_80_run1 | 192 | 10 (5.2%) | 6 (3.1%) | 6 (3.1%) | 6 (3.1%) | 2 (1.0%) | 2 (1.0%) | 2 (1.0%) |
| A_80_run2 | 192 | 10 (5.2%) | 6 (3.1%) | 6 (3.1%) | 6 (3.1%) | 2 (1.0%) | 2 (1.0%) | 2 (1.0%) |
| A_300_run1 | 648 | 54 (8.3%) | 40 (6.2%) | 36 (5.6%) | 30 (4.6%) | 18 (2.8%) | 18 (2.8%) | 16 (2.5%) |
| A_300_run2 | 648 | 54 (8.3%) | 40 (6.2%) | 36 (5.6%) | 30 (4.6%) | 18 (2.8%) | 18 (2.8%) | 16 (2.5%) |
| A_700_run1 | 1,630 | 124 (7.6%) | 94 (5.8%) | 80 (4.9%) | 62 (3.8%) | 46 (2.8%) | 40 (2.5%) | 36 (2.2%) |
| A_1000_run1 | 2,420 | 160 (6.6%) | 126 (5.2%) | 102 (4.2%) | 82 (3.4%) | 66 (2.7%) | 52 (2.1%) | 46 (1.9%) |
| All | 5,730 | 412 (7.2%) | 312 (5.4%) | 266 (4.6%) | 216 (3.8%) | 152 (2.7%) | 132 (2.3%) | 118 (2.1%) |

- Trailing silence of the cuts (all six files), by tenth of a second: under 0.1 s: 5,002; 0.1–0.2: 206; 0.2–0.3: 110; 0.3–0.4: 100; 0.4–0.5: 96; 0.5–0.6: 98; 0.6–0.7: 94; 0.7–0.8: 24; 0.8 or more: 0.
- The cuts that end in a long silence are those inside a pause after a sentence (0.58–0.85 s in these files, `SpikeAudioAlignmentReport`) or inside the final padding, late enough. A cut late in a sentence pause loses the sentences after it and cannot be told from a whole response by its trailing silence.

**Threshold chosen: 0.5 s** (`AnalyzedAudio.minimumTrailingSilenceSeconds`, since removed): 0.116 s below the shortest whole response; 3.8% of these cuts end in at least that much silence and are judged whole.

### Re-measured at 96 kbit/s and the listening speeds (decision 80, 2026-12-02)

The owner's drive: one whole HTTP/2 answer (80,928 bytes, 47 characters, 1.25x) was judged cut five times with 0.5 s ÷ 1.25 = 0.40 s needed. Re-measured at the owner's settings: zh-CN-XiaoxiaoMultilingualNeural, `audio-24khz-96kbitrate-mono-mp3`, 12 synthetic one-sentence texts of 42–47 characters (periods, questions, exclamations, ellipses, quotes, a tone particle, laughter, no punctuation, a dash, and the chapter-end shape of the drive's sentence), at each of 1x (no prosody), 1.25x, 1.5x and 2x. Each request went through the app's own `AzureSpeechClient` (`RequestFactory`, `SynthesisTransfer`, `TransportEvidence`) with a `CloudGate` permit, and a `PieceAnalyzer` read the bytes while they arrived, as `SynthesisScheduler+Flights` does with the store's sink. 48 requests, 2,156 text characters (about 5,400 counted). Every answer was HTTP/2, `endOfBodyUnverified` false, decodable to its end. The streamed analysis gave the same silences as the analysis of the whole file for all 48.

| Speed | Whole answers: closing silence (s) | × speed (s) | Old need 0.5 ÷ speed (s) | New need 0.4 ÷ speed (s) | Cuts inside speech: longest closing silence (s) |
|---|---|---|---|---|---|
| 1x | 0.584–0.796 | 0.584–0.796 | 0.500 | 0.400 | 0.270 (7,828 cuts) |
| 1.25x | 0.470–0.630 | 0.587–0.787 | 0.400 | 0.320 | 0.228 (6,246 cuts) |
| 1.5x | 0.404–0.548 | 0.606–0.822 | 0.333 | 0.267 | 0.206 (5,190 cuts) |
| 2x | 0.300–0.424 | 0.600–0.848 | 0.250 | 0.200 | 0.144 (3,864 cuts) |

- The closing silence shrinks with the speed in proportion: × speed it is 0.58–0.85 s at every speed, so a threshold divided by the speed keeps its share. Below 1x it is longer (0.914–1.292 s at 0.6x, 48 kbit/s), and the 1x figure stands.
- The cuts: every answer cut after every frame from frame 5 to where its closing silence begins, at the frame boundary and 144 bytes into the next frame, analyzed whole. These one-sentence answers have comma pauses but no sentence pause; cuts inside speech or a comma pause ended in at most 0.31 s ÷ the speed. (A cut inside a pause between sentences is not told from a whole answer by any threshold below the pause, as above.)
- **Threshold chosen: 0.4 s at 1x, divided by speeds above 1x** (`AnalyzedAudio.minimumTrailingSilenceSeconds`, `minimumTrailingSilence(speed:)`; removed by decision 81, which no longer measures the closing silence): at most 0.68 of the shortest whole answer's silence at every speed, above every cut inside speech. With it, 5.4% of spike a's 5,730 cuts at 1x end in at least the threshold and are judged whole (3.8% at 0.5 s): cuts late in a sentence pause or in the final padding, which matter only where the transport cannot see a cut (HTTP/1.x without a length).
- Whether the drive's own sentence ends in a short silence or an end that does not decode was not known then: its text was not sent. Sent once for build 15's investigation, it decoded to its end and ended in a breath and 0.284 s of zeros (decision 81).
- Azure gave the same audio for the same text: the 12 answers at 1.25x had the r13 answers' lengths and silences to the frame.

## Not measured

- A device (the decoder is a system component and may differ there). The simulator runs the Mac's decoder.
- Stereo streams, MPEG-1 streams (32 kHz and above), streams with padding frames, VBR streams, and real responses at 16 or 48 kHz: no such audio was at hand.
- Memory use.
- The trailing silence of other voices, languages, speaking styles and output formats: every figure above is one zh-CN voice (at the default rate at 48 kbit/s, and at 1x to 2x at 96 kbit/s). Since decision 81 nothing depends on it.
- What a response cut on HTTP/2 or by a proxy looks like in its audio: the cuts above are made by truncating the files. Since decision 81 a cut is the transfer's error, not its audio's (measured on loopback for HTTP/1.1 and HTTP/2, `docs/cloud-audio-checks.md`).
