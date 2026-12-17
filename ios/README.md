# Lingua for iPhone

A native SwiftUI version of the Lingua PWA. It reads the same `.lpkg` lessons that
`package.py` makes, and it reads the PWA's backup file, so your vocab, study log,
folders, trims and flashcards come across.

> **Not built yet.** This code was written on Linux, where Xcode can't run. Every
> Swift file passes a syntax check, but nothing has been compiled or run. Expect a
> few compile errors on the first build; they should be small. Paste them back and
> they can be fixed.

## Build and run on your iPhone

You need a Mac with **Xcode 16 or later** and your Apple Developer account.

1. Clone the repo and switch to this branch:
   ```
   git clone https://github.com/jengineer1/lingua-pwa.git
   cd lingua-pwa
   git checkout ios-app
   open ios/Lingua.xcodeproj
   ```
2. In Xcode, select the **Lingua** project in the left sidebar, then the **Lingua**
   target, then the **Signing & Capabilities** tab.
   - Leave **Automatically manage signing** ticked.
   - Set **Team** to your developer team.
   - If Xcode says the bundle id `com.mechatronicmedia.lingua` is taken, change it
     to anything unique, such as `com.yourname.lingua`.
3. Plug the iPhone into the Mac with a cable and unlock it. Tap **Trust** if the
   phone asks.
4. On the iPhone, turn on **Settings → Privacy & Security → Developer Mode** and
   restart when asked. (It only appears after the phone has been plugged into Xcode
   once.)
5. In Xcode's toolbar, pick your iPhone as the run destination, then press **Run**
   (⌘R).
6. The first time, the phone may say the developer isn't trusted. Open
   **Settings → General → VPN & Device Management**, tap your developer account and
   tap **Trust**. Then run again.

After the first run the app stays on the phone. With a paid developer account the
build is good for a year; just run it again from Xcode when you change the code.
Once that works, you can also send builds over Wi-Fi: in Xcode, **Window → Devices
and Simulators**, select the phone and tick **Connect via network**.

### If the project won't open

`Lingua.xcodeproj` was written by hand. If Xcode refuses it, regenerate it:

```
brew install xcodegen
cd ios
xcodegen
open Lingua.xcodeproj
```

## First use on the phone

- **Lessons:** put `.lpkg` files in iCloud Drive (or AirDrop them), then either tap
  the file and choose Lingua, or use **Import** in the app.
- **Bring your history over from the PWA:** in the PWA's menu, tap **Export backup**
  and save the `.json`. In the app, use **Import** (or **••• → Import lesson or
  backup**) and pick that file. It merges: nothing already in the app is lost, and
  importing twice does no harm. Lessons themselves aren't in the backup, so import
  the `.lpkg` files too.
- **Keys:** **••• → Settings** takes your Claude API key and ElevenLabs key. They're
  kept in the iPhone Keychain, on this device only.
- **Claude model:** defaults to `claude-opus-5-5` and can be changed in Settings.
  If Claude declines a request, it automatically retries on a fallback model.

## What it does

| Area | Status |
| --- | --- |
| Library: folders, books/series, select & move, edit title/series/chapter, delete | written |
| Import `.lpkg` from Files, AirDrop or "Open in" | written |
| Player: video or audio, word-by-word highlight, sentence ‹ ↻ ›, loop, speed | written |
| Background audio and lock-screen controls (‹ › skip by sentence) | written |
| Captions (off / ES / EN / both), EN·1 peek, translation toggle, video sizes, immersive | written |
| Tap a word: gloss, lemma, notes, new/learning/known, ▶ word / ▶ sentence | written |
| Trim (per lesson, same rules as the PWA) | written |
| Study log, streak, CSV export, backup export/import, backup reminder | written |
| Claude: Explain, Ask about this bit, Practice (say / fix) | written |
| ElevenLabs voices, save audio, flashcards, Anki export | written |
| Compiled and tested on a device | **not yet** |

## Differences from the PWA

- Playback keeps going with the screen locked or the app in the background. Time
  spent that way counts as **listen** in the study log.
- Video lessons play as audio in the background and pick the picture back up when
  you return.
- Data lives in the app's own storage (Application Support/Lingua). Lesson media is
  excluded from iCloud backup to save space; your history and cards are not.

## Layout

```
ios/
  Lingua.xcodeproj      Xcode project (files in Lingua/App are picked up automatically)
  project.yml           XcodeGen fallback for the project
  Lingua/Info.plist     background audio, .lpkg file type, orientations
  Lingua/App/
    LinguaApp.swift     app entry, audio session, file opening
    Model/              lesson format, event log, AppStore
    Player/             player engine, transcript, captions, word sheet
    Services/           zip, Claude, ElevenLabs, Keychain, settings
    Views/              library, sheets, menu, study log, settings, tutor
```

The PC pipeline (`package.py`) and the `.lpkg` format are unchanged.
