# M0 spike a — Azure TTS measurements

| | |
|---|---|
| Date | 2026-11-28, 17:10–17:14 PST (2026-11-29 01:10–01:14 UTC), one session |
| Host | `westus.tts.speech.microsoft.com` (region `westus`), `POST /cognitiveservices/v1` |
| Voice | `zh-CN-XiaoxiaoMultilingualNeural`, no style, no pitch, no rate markup |
| Output format | `audio-24khz-48kbitrate-mono-mp3` |
| SSML | the config's template: `<speak><voice name="…">TEXT</voice></speak>`, text XML-escaped |
| Client | this Mac, `URLSession` (ephemeral, no cache), HTTP/2, one connection reused within a section |
| Network | about 25 ms round trip to the host (a rejected request completed in 36 ms, 11 ms of it server time) |
| Input text | 鲁迅《故乡》(1921, public domain), `Spikes/azure-measure/passages.txt` |
| Tool | `Spikes/azure-measure` (Swift package); raw results in `Spikes/azure-measure/out/` (gitignored) |
| Audio kept | `/tmp/nh_spike_audio/` — each `.mp3` with its exact input `.txt` and a `.json` (chars, seconds, bytes) |

The subscription key was read from the local fixture by the tool at run time and appears in no output file; all outputs were checked for it afterward.

**Sample size is small**: six latency requests from one network on one afternoon. Treat the numbers as seeds for run-time estimates, not as constants.

## A. Latency and streaming

"Chars" counts every character sent except the newlines between paragraphs (punctuation included); Han = CJK ideographs only. Times are milliseconds from `resume()`.

| Piece | Run | Chars (Han) | Status | Connection | Headers | First body byte | Last byte | Body bytes | Chunks | Audio (s) | RTF | s / char | bytes / char |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 80 | 1 | 80 (70) | 200 | new (158 ms DNS+TCP+TLS) | 854 | 855 | 1,194 | 97,056 | 15 | 16.176 | 0.074 | 0.2022 | 1,213 |
| 80 | 2 | 80 (70) | 200 | reused | 134 | 134 | 419 | 97,056 | 13 | 16.176 | 0.026 | 0.2022 | 1,213 |
| 300 | 1 | 264 (232) | 200 | reused | 396 | 396 | 2,698 | 327,024 | 53 | 54.504 | 0.050 | 0.2065 | 1,239 |
| 300 | 2 | 264 (232) | 200 | reused | 160 | 160 | 1,205 | 327,024 | 44 | 54.504 | 0.022 | 0.2065 | 1,239 |
| 700 | 1 | 679 (596) | 200 | reused | 411 | 412 | 6,181 | 821,520 | 126 | 136.920 | 0.045 | 0.2016 | 1,210 |
| 1000 | 1 | 1,014 (892) | 200 | reused | 516 | 516 | 8,639 | 1,220,400 | 179 | 203.400 | 0.043 | 0.2006 | 1,204 |

RTF = time to last byte ÷ audio duration. Audio duration is from a full decode with `AVAudioFile`; it equals the header-reported duration and `bytes ÷ 6000` in every case. The "300" piece is 264 characters because the next sentence end was further from 300.

**Streaming.** The body is streamed progressively, not delivered at once. Headers and the first body bytes arrive together; the rest follows as it is synthesized.

| Piece / run | 25% of bytes at | 50% at | 75% at | 100% at | Delivery speed (audio s per wall s) | Chunk size min / median / max (bytes) | Gap between chunks median / max (ms) |
|---|---|---|---|---|---|---|---|
| 80 / 1 | 955 | 1,010 | 1,077 | 1,194 | 48× | 1,440 / 6,480 / 16,560 | 7 / 108 |
| 80 / 2 | 235 | 287 | 354 | 419 | 57× | 2,160 / 7,200 / 15,840 | 8 / 71 |
| 300 / 1 | 1,013 | 1,499 | 2,372 | 2,698 | 24× | 720 / 6,480 / 15,840 | 8 / 358 |
| 300 / 2 | 462 | 681 | 864 | 1,205 | 52× | 1,440 / 7,200 / 24,480 | 8 / 141 |
| 700 / 1 | 1,987 | 3,202 | 4,625 | 6,181 | 24× | 720 / 6,480 / 30,960 | 7 / 479 |
| 1000 / 1 | 2,626 | 4,699 | 6,958 | 8,639 | 25× | 720 / 6,480 / 24,480 | 8 / 471 |

- Delivery is paced by synthesis (150–310 KB/s here), 24–57 times faster than playback. Longest stall inside a healthy response: 0.48 s.
- Chunk sizes are multiples of 720 bytes (5 MP3 frames = 120 ms of audio), except the final one.

**Response headers** (identical set on every 200):

| Header | Value |
|---|---|
| `Content-Type` | `audio/mpeg` |
| `Date` | server time |
| `Server` | `istio-envoy` |
| `Strict-Transport-Security` | `max-age=31536000; includeSubDomains` |
| `x-envoy-upstream-service-time` | server milliseconds to first byte: 661, 106, 370, 136, 316, 380 (≈ first-byte time minus ~25 ms network) |

There is **no** `Content-Length`, no `Transfer-Encoding` (HTTP/2 data frames), no request id (`x-ms-*`, `apim-request-id`, `X-RequestId`), and no rate-limit or retry header of any kind.

**Audio facts.**

- The MP3 is constant bit rate: exactly 6,000 bytes per second, 144-byte frames of 24 ms. Byte offset ↔ time is exact.
- Every response starts with 0.12–0.14 s of silence and ends with 0.62–0.66 s of silence (below −50 dBFS).
- Synthesizing the same text twice gave the same length but different bytes: the output is not deterministic.
- Least-squares over the six requests: audio seconds = 0.84 + 0.2002 × chars; bytes = 5,063 + 1,201 × chars.

## B. Edge inputs

| Input | Chars | Status | Content-Type | Body bytes | Audio | Finished in | Notes |
|---|---|---|---|---|---|---|---|
| `……！？` (punctuation only) | 4 | 200 | `audio/mpeg` | 2,736 | 0.456 s, **all silent** (peak −61.7 dBFS) | 292 ms | One chunk. Looks like a success. |
| `好` | 1 | 200 | `audio/mpeg` | 11,232 | 1.872 s (0.10 s lead-in, 1.30 s trailing silence) | 320 ms | |
| `甲&乙，一<二，三>二。` sent as `&amp; &lt; &gt;` | 12 | 200 | `audio/mpeg` | 18,144 | 3.024 s | 417 ms | Escaped text is accepted. Not listened to. |
| Malformed SSML (`<voice>` never closed) | 1 | **400** | none | **0** | — | 36 ms | Empty body, no error text, no extra headers (`Date`, `Server`, `Strict-Transport-Security`, `x-envoy-upstream-service-time: 11`). HTTP/2 carries no reason phrase, so the client sees nothing but the number 400. |

## C. Voices list

`GET https://westus.tts.speech.microsoft.com/cognitiveservices/voices/list` with the key header.

| | |
|---|---|
| Status | 200, `application/json; charset=utf-8`, `Content-Length: 880777` |
| Total latency | 380 ms on a new connection (74 ms connection setup, first byte at 272 ms) |
| Voices | 912 in total, 55 with `Locale == "zh-CN"` |

zh-CN voices whose `ShortName` contains "Xiaoxiao":

| ShortName | LocalName | VoiceType | Status | SampleRateHertz | WordsPerMinute | StyleList | Other |
|---|---|---|---|---|---|---|---|
| `zh-CN-XiaoxiaoNeural` | 晓晓 | Neural | GA | 48000 | 274 | assistant, chat, customerservice, newscast, affectionate, angry, calm, cheerful, disgruntled, fearful, gentle, lyrical, sad, serious, poetry-reading, friendly, chat-casual, whispering, sorry, excited | |
| `zh-CN-XiaoxiaoDialectsNeural` | 晓晓 方言 | Neural | GA | 24000 | **absent** | **absent** | `SecondaryLocaleList`: 13 locales |
| `zh-CN-XiaoxiaoMultilingualNeural` (the config's voice) | 晓晓 多语言 | Neural | GA | 24000 | **absent** | affectionate, cheerful, empathetic, excited, poetry-reading, sorry, story | `SecondaryLocaleList`: 91 locales |

Each entry also has `Name`, `DisplayName`, `Gender`, `Locale`, `LocaleName`, `PreviewUrl` and a `VoiceTag` object (`Capabilities`, `ModelSeries`, `PersonaId`, `Source`, `TailoredScenarios`, `VoicePersonalities`).

## D. Rate limit

After 70 s with no requests, 30 single-character requests (`好`) were sent sequentially, each starting when the previous one finished.

| Index | Start offset (s) | Status | | Index | Start offset (s) | Status | | Index | Start offset (s) | Status |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 0.00 | 200 | | 11 | 2.34 | 200 | | 21 | 4.22 | 200 |
| 2 | 0.36 | 200 | | 12 | 2.49 | 200 | | 22 | 4.37 | 200 |
| 3 | 0.70 | 200 | | 13 | 2.80 | 200 | | 23 | 4.61 | 200 |
| 4 | 0.82 | 200 | | 14 | 2.95 | 200 | | 24 | 4.72 | 200 |
| 5 | 1.07 | 200 | | 15 | 3.17 | 200 | | 25 | 4.96 | 200 |
| 6 | 1.22 | 200 | | 16 | 3.32 | 200 | | 26 | 5.08 | 200 |
| 7 | 1.47 | 200 | | 17 | 3.53 | 200 | | 27 | 5.33 | 200 |
| 8 | 1.58 | 200 | | 18 | 3.65 | 200 | | 28 | 5.52 | 200 |
| 9 | 1.82 | 200 | | 19 | 3.88 | 200 | | 29 | 5.77 | 200 |
| 10 | 1.93 | 200 | | 20 | 3.99 | 200 | | 30 | 5.94 | 200 |

- **All 30 returned 200** in 6.20 s (4.8 requests per second; per-request latency 103–405 ms, median 214 ms). Each body was 11,232 bytes of audio.
- **No 429 or other throttle response was produced**, so the task's cap of 30 requests ended the test. No throttle headers, body, duration or window shape could be recorded, and the recovery probes were not needed.
- No response in the whole session carried a rate-limit or `Retry-After` header.
- The documented free-tier limit of 20 requests per 60 s was therefore not enforced against this key in this test. Why is unknown: the key may not belong to an F0 resource, or the limit may be enforced more loosely than documented. The API gives no way to tell.
- Whether a keyed `voices/list` call counts toward the limit could not be tested, because no limit was reached. The tool has commands for it (`E`) and for the window shape (`F`); neither was run. (Section E of this document is a different, keyless measurement.)

## E. Keyless reachability check

Measured with `curl` during the review of PLAN draft 6 (2026-11-28, about 18:35 PST, in several separate runs), not with the spike tool. No key and no text were sent, so nothing here spent characters. Not repeated since.

| Request (no `Ocp-Apim-Subscription-Key`, no body) | Result |
|---|---|
| `GET /cognitiveservices/voices/list` | `HTTP/2 401`, `content-length: 0`, `server: istio-envoy`, `x-envoy-upstream-service-time: 1` |
| Time for that `GET` | 85–110 ms typically. Single runs: 82–86 ms; 86, 109 and 174 ms on new connections; 185 ms including the first DNS, TCP and TLS; 24 ms for a second request on an open connection |
| 40 of them back to back on one HTTP/2 connection | all `401`, in 1.4 s (1.36 s); no `429`, no throttle or `Retry-After` header. 43 of 43 in all |
| `HEAD /cognitiveservices/voices/list` | `404` |
| `POST /cognitiveservices/v1`, empty body | `401` |
| `GET /` | `404` |

- No `WWW-Authenticate`, `Retry-After` or rate-limit header appeared on any of these responses.
- The check of PLAN §6.7 rule 2 is therefore a `GET` (a `HEAD` gets 404 and would say nothing about the route), it passes on the expected 401, and its result is never read as a verdict on the key.
- Nothing identifies a subscription in such a request, so it cannot be billed or counted against a key's rate limit. Microsoft documents no such endpoint and no such guarantee; the behavior is to be verified again in device validation (PLAN §6.7 **[U]**).
- A keyed `voices/list` call is a different matter: its documented statuses include 429, so it takes a limiter slot (PLAN §6.5).

## Characters synthesized

| Section | Requests | Characters | Han characters |
|---|---|---|---|
| A | 6 | 2,381 | 2,092 |
| B | 4 (one rejected with 400) | 18 | 8 |
| D | 30 | 30 | 30 |
| **Total** | **40** | **2,429** | **2,130** |

Plus 31 newline characters between paragraphs in section A, and one `voices/list` call (no text).

Estimated billable count: **4,559** (Han × 2 + punctuation and other characters × 1), or 4,590 if the newlines are billed. Upper bound if full-width punctuation also counts double: 4,858. That is under 1% of a 500,000 monthly allowance. Azure's own figure is in the portal; it was not checked.

## What this means for the design

1. **Latency model for the request planner.** Seed values, to be replaced by a running estimate per config:
   - Time to complete a piece of *n* characters: about **0.2 s + 0.0085 s × n** typical; plan with **0.5 s + 0.010 s × n**, which covers all six observations (1.3 / 3.1 / 7.3 / 10.6 s predicted for 80 / 264 / 679 / 1,014 characters against 0.4–1.2 / 1.2–2.7 / 6.2 / 8.6 s observed).
   - Time to first audio byte: 0.13–0.52 s on a warm connection, 0.85 s on a new one. Use 0.5 s warm, 1.0 s cold.
   - Add the network on top: these were taken about 25 ms from the host. The stream arrives at 1.2–2.5 Mbit/s when the server sets the pace; on a slower link the download time is roughly *n* × 1.2 KB ÷ bandwidth instead.
   - Synthesis runs 24–57× faster than 1x playback, so §6.1's "filling 10 minutes from empty" is about 25–30 s with sequential 700-character requests, not 0.5–2.5 min.
2. **Responses are streamed.** Bytes arrive from ~0.15–0.5 s onward in 120 ms-aligned chunks with gaps of up to ~0.5 s. Streaming to a temp file gives real progress (§5.3), a 10 s idle timeout is far above normal gaps (§6.7), and because the MP3 is constant bit rate with no `Content-Length`, progress is known as seconds of audio (`bytes ÷ 6000`) but the total is not known until the stream ends. Estimate the total from the character count.
3. **429 semantics were not observed.** 30 requests in 6.2 s all succeeded, so status, `Retry-After` and body wording remain **unverified**. PLAN §6.7 (`rateLimited`) therefore honors `Retry-After` or a wait stated in the body when present, and otherwise decides by what NovelHere itself was doing: one in flight and a retry after 2 s if several requests were in flight, the oldest send plus 60 s if the per-minute limit was reachable, else 30, 60, 120, 240, 240 s (±20%); never sooner than 30 s after a 429 except in the first case. The simulation tests cover both the with- and without-`Retry-After` cases. Do not expect an error body: the one error seen (400) had none.
4. **18 starts per rolling 60 s is under what was observed.** At least 30 starts within one 60 s window were accepted, and 18 is also under the documented 20. The actual limit, and whether the window is fixed or sliding, is still unknown; the sliding-window limiter is the safe choice either way.
5. **Punctuation-only input returns HTTP 200 with 2,736 bytes of silent audio.** It is not an error and not an empty body, and it is presumably billed. The provider must filter such pieces before sending (already the rule in §5.3). "Near-empty body" cannot be the failure test on its own: use "shorter than ~0.5 s or no sample above −50 dBFS".
6. **A 400 carries no explanation.** Empty body, no reason phrase over HTTP/2. The client can only treat it as a piece error (§6.7) and log the status. (Since PLAN decision 103, 2026-12-08, a 400 means the server rejects the voice or the model: the voice is a "Voice settings error" at the first one.)
7. **Calibration for this voice at 1.0x, 24 kHz / 48 kbit/s MP3:**
   - **0.200 s per character** (all characters, punctuation included) plus ~0.84 s per request; 0.228 s per Han character. That is ~300 characters per minute, slightly faster than §6's assumed 0.214 s.
   - **1,201 bytes per character** plus ~5 KB per request; exactly 6,000 bytes per second, 21.6 MB per hour.
   - §6.1 restated: 300 characters ≈ 61 s, 365 KB; 700 ≈ 141 s, 846 KB; 1,000 ≈ 201 s, 1.21 MB.
8. **Each response is padded with silence**: ~0.13 s at the start and ~0.64 s at the end. Two pieces played back to back have a ~0.77 s pause at the join, about one paragraph break. The engine can leave it at paragraph-aligned joins and should trim it at mid-paragraph joins. A one-character probe costs 1.87 s of audio, mostly padding.
9. **Output is not deterministic.** The same text gives different bytes on a second request (same duration both times here). Audio from two requests for the same sentence cannot be spliced sample-for-sample; switch only at silences (already §6.4).
10. **Nothing in the headers identifies a request.** The diagnostics log can record status, `Date` and `x-envoy-upstream-service-time` (server time to first byte, useful for separating server delay from network delay), but there is no request id to quote to Azure support.
11. **The service speaks HTTP/2.** Concurrent requests share one connection, so a stalled connection stalls everything on it, and a new task on the same `URLSession` would reuse it. PLAN §6.7 no longer re-issues a stalled request: a response that is still delivering bytes is never aborted and a silent one ends at the 10 s idle timeout (rule 5), and nothing is sent again until a free reachability check passes (rule 2). What does need a fresh connection is that check: on entering `degraded`, leaving `offline` or changing network, the session is retired (its running responses finish) and a **new session** is created, and the check and the text request after it run on that same new session. `CloudGate` signals this with a new `SessionGeneration` on its permits.
12. **`WordsPerMinute` and `StyleList` are optional in the voice list.** The config's voice has no `WordsPerMinute`, so speaking rate must be calibrated from received audio (seed 0.200 s per character). The list is 881 KB for 912 voices: fetch it on demand and cache it.

## Reproducing

```
swift build -c release --package-path Spikes/azure-measure --scratch-path /tmp/nh-build/azurespike
cd Spikes/azure-measure
/tmp/nh-build/azurespike/release/azure-measure plan --config ../../TestFixtures/azure-tts.local.json   # no network
/tmp/nh-build/azurespike/release/azure-measure A --config ../../TestFixtures/azure-tts.local.json      # then B, C, D
/tmp/nh-build/azurespike/release/azure-measure inspect /tmp/nh_spike_audio/*.mp3                       # levels and silence, no network
```

`D --limit <n>` raises the burst cap; `E` and `F` are the untested voices-list and window-shape probes. Every run spends characters from the key in the config file.
