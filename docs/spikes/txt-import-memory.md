# M3 measurement — memory of a large TXT import

| | |
|---|---|
| Date | 2026-11-29, one session |
| Machine | Apple M3 Pro (Mac15,7), 36 GB, macOS 27.2, Swift 6.4, debug build. **Not run on a device.** |
| Code | `BookLibrary.importBook` with `TXTBook` (no `cacheDirectory`: the normalized text is held in memory), Storage on an in-memory database |
| Probe | `ReviewRobustLibraryTests.theMemoryOfALargeTXTImport` in `NovelHereCore/Tests/BookLibraryTests`, opt-in: `NH_REVIEW_MEMORY=1`, size `NH_REVIEW_MEMORY_MB`, chapter length `NH_REVIEW_MEMORY_CHAPTER`, encoding `NH_REVIEW_MEMORY_ENCODING` |
| Text | Generated: a heading `第N章 山路`, then the test's own paragraphs (`SampleText.simplified`) repeated to the chapter length, chapter after chapter up to the size |
| Measure | Peak `phys_footprint` (`task_info` `TASK_VM_INFO`), sampled every 5 ms during the import, minus the footprint just before it |

## Results

| File | Encoding | Characters per chapter | Chapters | Import time | Peak rise | Rise / file size |
|---|---|---|---|---|---|---|
| 40 MB | GB18030 | ~5,000 | 4,231 | 18.0 s | +269 MB | 6.7 |
| 64 MB | GB18030 | ~5,000 | 6,770 | 28.0 s | +418 MB | 6.5 |
| 64 MB | UTF-8 | ~5,000 | 4,533 | 18.0 s | +201 MB | 3.1 |
| 40 MB | GB18030 | ~100 | 149,659 | 20.6 s | +440 MB | 11.0 |
| 64 MB | GB18030 | ~100 | 239,217 | 33.0 s | +711 MB | 11.1 |

A first run of the 40 MB GB18030 file with ~5,000-character chapters gave +269 MB in 21.4 s.

## Facts

- The rise grows linearly with the file's size for a given encoding and chapter length.
- Per byte of file, GB18030 costs about twice what UTF-8 costs: GB18030 Chinese text takes 2 bytes a character in the file and 3 in the decoded UTF-8 copies.
- Short chapters cost more: about 11 times the file's size with ~100-character chapters.
- At 64 MB the largest rise measured is 711 MB. At the former limit of 256 MB the same ratios give about 1.7 GB (6.5x) and 2.8 GB (11x); that is an extrapolation, not a measurement.
