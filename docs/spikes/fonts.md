# Chinese fonts in the reader (milestone 1, 2026-11-30)

Why the owner's installed Chinese fonts did not show in build 1, and what the font list offers now (PLAN §4.6). Measured with `-HBFontReport 1`, then `probe`, on the iOS 27.0 simulator (iPhone 17, languages en-US and zh-Hans-US).

## What an app can see

- `UIFont.familyNames` lists 87 families. The only ones with Chinese language tags are PingFang HK and PingFang MO (zh-Hant), PingFang SC (zh-Hans) and PingFang TC (zh-Hant); in this runtime they are present without a download.
- `CTFontCreateWithName("PingFangSC-Regular")` and `("PingFangTC-Regular")` resolve to those PostScript names, so the reader's "System Font" for a Chinese book (PingFang SC or TC) works as written.
- `kCTFontDownloadedAttribute` on a family-name descriptor is false for every catalog family, installed or not: it says nothing before a match, so the list uses `UIFont.familyNames` plus the families matched in the process.
- Fonts installed by font apps (or a configuration profile) are visible to an app only with the Fonts entitlement, which needs a paid developer team; the free personal team can't have it. The system font picker (`UIFontPickerViewController`) and Import Font cover the rest.

## Apple's downloadable Chinese families

Probe (each match canceled at `willBeginDownloading`; nothing was downloaded, and the app process opened no socket: the match runs in the system's font service):

- Downloadable (30): Songti SC, Kaiti SC, STFangsong, Yuanti SC, Heiti SC, Lantinghei SC, Hiragino Sans GB, Libian SC, Weibei SC, Xingkai SC, Hannotate SC, HanziPen SC, Wawati SC, Baoli SC, Yuppy SC, Songti TC, Kaiti TC, Yuanti TC, Heiti TC, Lantinghei TC, LiSong Pro, LiHei Pro, Libian TC, Weibei TC, Xingkai TC, Hannotate TC, HanziPen TC, Wawati TC, Baoli TC, Yuppy TC.
- Unknown (the match finished with no download offered): BiauKai and Hiragino Sans CNS, which were dropped from the catalog.
- The catalog has 16 Simplified and 17 Traditional families (with PingFang).
- A real download (Yuppy SC) took 2.0 s in the simulator; activating a downloaded family at launch took 202 ms with no download.

## On the owner's iPhone (after test build 3)

- Downloads stalled at a small percentage on cellular and finished on Wi-Fi (owner, decisions 32 and 34): fonts must download on any network, with no cellular or constrained-path rule in HereBook; whether iOS itself holds font assets on cellular is being checked.
- Kaiti showed as two families, "Huawen Kaiti" and "Kaiti"; they are two families as iOS reports them, and the list keeps them apart (decision 36).
