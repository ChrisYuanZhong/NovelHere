# Playing the book together with other apps

Status: built 2026-12-22 (decision 151), with the automatic switching; not tried on a phone yet.
Owner: "research and design the option for the user to be able to listen to the audiobook while using other apps (music, video, games with audio)." Then: "build all what you recommended, with the switching automatically, I'll test".

The research and the proposal are below as they were written. **What was built differs** in this:

- The switching is automatic from the start: the book claims the audio while it is alone and mixes beside another app (PLAN.md §7 has the rules). So the switch's text no longer says that the Lock Screen's buttons are lost, only that they belong to the other app while it plays.
- The Live Activity shows from the play on, beside the system's player: iOS lets an app start one only while it is in the foreground.
- When interrupted, the book checks once after 0.3 s. If the other audio is not detected or iOS refuses mixing, the listener can press Play or wait for normal interruption recovery.
- In the background the book takes the buttons back only when iOS says that the interruption is over. Otherwise opening NovelHere does it, after 5 s without other audio.
- Book Volume is under the switch, not next to the speed, and shows only while the switch is on.

**[V]** verified in Apple's documentation or the SDK's headers; **[R]** reported by other apps or developers; **[U]** needs a real phone.

## Today

NovelHere's audio session is `.playback` / `.spokenAudio` without options, which claims the audio for itself:

- Starting the book stops the other app; starting music or a video stops the book. **[V]**
- Games differ. One whose sound is `ambient` already plays along with the book; one that claims the audio stops it. **[V]**

## What iOS allows

1. `mixWithOthers` lets the book and other apps play at once, in the background too. It is allowed with `.playback`. **[V]** (1, 2)
2. **A mixing app is not the Now Playing app.** Apple requires a non-mixable session for that (3). The Lock Screen, Control Center, headphone buttons and the car's buttons then go to the other app, or to nothing. QQ Music, NetEase and Blankie offer the same switch; two vendors tell users to turn it off to get the controls back. **[V]** for Now Playing, **[R]** for the buttons (4, 5, 6)
3. There is no supported way to have both.
4. Lowering the other app's sound while the book plays (`duckOthers`) is out: Apple says to use it "on a temporary basis only" (7), and a book plays for hours.
5. Phone calls and alarms still interrupt a mixing app. **[U]** in detail. Calls and voice messages in apps like WeChat may **not** stop the book, because they only interrupt apps that don't mix. **[U]**
6. App Intents that play audio run in the app's process from Siri, Shortcuts, Control Center controls and Live Activities (8), so they don't depend on Now Playing. **[V]**

The simulator can't test any of this: there, two apps that both claim the audio play over each other with no interruption (tried 2026-12-22 with two small apps).

## Proposal

### Step 1: a switch, off by default

**Settings → Reading Aloud → Play with Other Apps** (与其他 App 同时播放), and the same switch below the voice in the full player, where the need comes up.

> The book keeps playing while you listen to music, watch videos, or play games. The Lock Screen, Control Center, and headphone buttons don't control the book while this is on. Pause it in NovelHere or with Siri.

> 听音乐、看视频或玩游戏时，朗读不会停止。打开后，锁定屏幕、控制中心和耳机按键无法控制朗读；要暂停，请回到“书在”或使用 Siri。

Off by default, because the lost controls matter more to most listeners than mixing does.

| Case | With the switch on |
|---|---|
| Play | Other apps play on |
| Another app starts music, a video or a game | The book plays on |
| Switched while the book plays | Applies at once; turning it off stops the other app and brings back the Lock Screen controls |
| Switched while the book is paused | Applies at the next Play, and stops nothing now |
| Phone call, alarm, Siri | The book pauses and resumes by today's rules |
| A navigation prompt | The book pauses, as today (`.spokenAudio` stays) |
| Headphones disconnected | The book pauses, as today |
| Voice samples | Follow the switch |
| "Audiobook Pause", "Audiobook Continue" | Work as today; they are the hands-free controls |

Code:

- `ListeningSettings.playsWithOtherApps` (default false), through `ListeningSettingsValues` and the coordinator's preferences like `resumesAfterBriefInterruptions`.
- `AudioSessionControlling.activate(mixing:)`. `SystemAudioSession` compares `categoryOptions` too: today it sets the category again only when the category, mode or policy differs.
- A change while playing activates again with the new option and publishes Now Playing again.
- `SampleAudioHold` passes the same setting.
- The diagnostics log records whether an activation mixed.
- No change to the lifecycle, buffering, downloads or the sleep timer.

### Step 2: controls of our own

A widget extension with:

- **A Live Activity** while the book plays with other apps: title, chapter and one Play/Pause button on the Lock Screen and in the Dynamic Island. Apple's guidelines name music playback as a use for such a button, prefer a single one, and limit an activity to eight hours (9).
- **A Control Center control** for Play/Pause, which can also go on the Lock Screen or the Action button. Already planned for v1.x.

### Step 3: Book Volume

iOS has one volume for everything, so a voice can get lost under music. A Book Volume slider next to the speed would lower or raise the book alone. Raising needs a limiter after the player node, so that loud voices don't distort. Every voice goes through that one node.

### Later, only if a phone proves it: automatic (built with the rest)

The same switch could keep the Lock Screen controls while nothing else plays: claim the audio at first and, when another app interrupts, rejoin with mixing. It depends on three **[U]** points: that iOS lets an interrupted app rejoin from the background, that the book never rejoins over a call, and that the app can tell when it is alone again.

## Not proposed

- **Always mixing**: everyone would lose the Lock Screen and headphone controls.
- **Lowering other apps**: see point 4.
- **Turning mixing off in the car**: CarPlay can be recognized, but a Bluetooth car looks like headphones, so the switch would behave differently from car to car.

## To check on a phone

1. The book with Apple Music, a video app and a game, in the foreground and with the phone locked.
2. What the Lock Screen and the headphone button control, with and without the other app playing.
3. A phone call, an alarm, Siri, a WeChat call and a WeChat voice message.
4. A navigation prompt.
5. Turning the switch on and off while both play, and whether the Lock Screen controls come back.
6. With the book playing alone and the phone locked: do the Lock Screen and headphone buttons control it as before?
7. Starting music, then a video, then a game while the book plays: does the book go on within a few seconds? How long is the gap?
8. Stopping the other app and opening NovelHere: do the buttons come back after about 5 s?
9. The Live Activity's button and the Control Center control, with the phone locked and unlocked.
10. Book Volume at both ends with a cloud voice and an on-device voice.

Settings → Diagnostics Log exports the log that shows each decision (`otherAudioChecked`, `rejoinedOtherAudio`, `audioClaimed`).

## Sources

1. [mixWithOthers](https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/mixwithothers)
2. [Playing audio, Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/playing-audio): Playback "might mix with other audio. For example, an audiobook".
3. [WWDC22, Explore media metadata publishing and playback interactions](https://developer.apple.com/videos/play/wwdc2022/110338/)
4. [Blankie, Mix with Other Audio](https://blankie.rest/guides/mix-with-other-audio/)
5. [每日英语听力 support, lock screen controls](https://eusoft.kf5.com/hc/kb/article/1663245/)
6. [Where QQ Music and NetEase have the switch](https://weibo.com/2/detail/comos:nixpvva1673343)
7. [duckOthers](https://developer.apple.com/documentation/avfaudio/avaudiosession/categoryoptions-swift.struct/duckothers)
8. [Adding interactivity to widgets and Live Activities](https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities)
9. [Live Activities, Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/live-activities)
