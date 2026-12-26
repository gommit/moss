# Moss

A music tool for one young pianist with an Akai MPK Mini IV and a Mac. He plays a part, hears it
come back as a loop, and adds the next one on top. One screen, four lanes: Beats, Bass, Harmony and
Melody. It opens ready to play the piano.

## Download

**[Download Moss.zip](https://github.com/gommit/moss/raw/claude/lucid-curie-f68cdk/download/Moss.zip)**
(1.3 MB). It runs on any Mac with macOS 14 or newer, Apple silicon or Intel, and needs nothing else
installed.

1. Open `Moss.zip` in Downloads to unzip it, and drag **Moss** to Applications.
2. Double-click Moss. macOS says it cannot check the app, because it is not from the App Store or
   a registered developer. Click **Done**.
3. Open **System Settings > Privacy & Security**, scroll down to "Moss was blocked", and click
   **Open Anyway**. Confirm with your password or Touch ID.

This is needed only once. After that Moss opens like any other app.

Plug in a MIDI keyboard by USB and play: the keys are a piano at once. On an Akai MPK Mini IV the
Record, Play/Stop and Undo buttons and the encoder work too. On another keyboard, open Settings
(the gear), press **Teach** and then the button you want to use. See "Using it" below.

`download/Moss.zip` is made by `scripts/package.sh`; copy `dist/Moss.zip` over it to update it.

## Run it from source

You need macOS 14 or newer and Xcode 15 or newer.

- Open `Package.swift` in Xcode, pick the **Moss** scheme and "My Mac", and press Run; or
- run `swift run Moss` in Terminal.

With only the Command Line Tools (no Xcode) and the macOS 27 SDK, the build stops at
`plugin for module 'SwiftUIMacros' not found`: that SDK turns `@State` into a macro whose plugin
ships only with Xcode. Build against an older SDK that the tools also install:

    SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk swift run Moss

There is no app bundle or Info.plist yet, so the Dock shows a plain icon. Nothing in version 1 needs
one: MIDI input and sound output ask for no permission.

> **The app has not been compiled or run on a Mac.** The parts without sound or windows are built
> and tested on Linux. Everything in `Sources/MossApp` was only type-checked there against
> hand-written stand-ins for Apple's frameworks. Expect small fixes on the first build, then go
> through "First run on the Mac" below.

## Using it

| | MPK Mini IV | Computer keyboard |
|---|---|---|
| Record, and finish the take | Record | R |
| Play / Stop | Play/Stop | Space |
| Undo the last take | Undo | Command-Z |
| Change lane | turn the encoder | Up / Down |

- Record from silence counts in four beats. While the loop plays, it records at once.
- Changing lane, Stop, opening another song and quitting all keep the take being recorded.
- Undo while recording drops the take in progress. Undo after clearing a lane brings the lane back.
- Pads always play Beats. They are recorded only while Beats is the lane being recorded.
- Mute silences a lane's loop, not the keys. Recording on a muted lane unmutes it.
- 4 bars hides bars 5 to 8; going back to 8 brings them back.
- Export writes a new file to `Music/Moss` and shows it in Finder: 16 bars, without muted lanes.

## Where things are kept

- Songs: `~/Library/Application Support/Moss/Songs`, one `.moss` file (JSON) each, saved
  automatically. A new song is written at its first change.
- Learned buttons: `~/Library/Application Support/Moss/controls.json`. Delete it to start over.

## The MPK Mini IV

Plug it in by USB, before or after opening Moss. It appears as several MIDI ports. Moss plays notes
from "MIDI Port" and reads the buttons from "DAW Port". The button numbers come from other people's
published settings, not from our own keyboard. If one does nothing, open Settings (the gear), press
**Teach** and then the button. Any other MIDI keyboard also works for playing.

## Code

| | |
|---|---|
| `SongKit` | The song, its edits, files and autosave |
| `LoopKit` | Clock, transport, take recorder, scheduler, metronome |
| `ControlKit` | MIDI parsing, button mapping, learn mode |
| `ExportKit` | MIDI files |
| `StudioKit` | `Studio`: all the app's logic, in terms of the kits above |
| `MossApp/IO` | Sound, MIDI input and audio export (see its README) |
| `MossApp/App`, `MossApp/UI` | Connects the Studio to the Mac; the screen |

`Studio` is used from one serial queue, owned by `StudioRunner`. The views get snapshots on the main
thread and send back intents.

## Tests

`swift test` on a Mac, or on Linux:

    docker run --rm -v "$PWD":/work -w /work swift:6.0-noble swift test --scratch-path /work/.build-linux

## First run on the Mac

Search for `VERIFY ON MAC` to find the code behind each step. Do them in this order: each one
relies on those before it.

**It starts**
1. It builds. The window comes to the front, and Space works before any click (`MossMain`).
2. Every button shows its picture (`Theme` and the other views).

**It makes sound**
3. With the MPK plugged in, the light in the top bar is green and the keys play a piano at once.
4. Press Play with the metronome on. The playhead moves smoothly and the clicks are even. If the
   playhead stays put, look at `AudioEngine.readClock`.
5. Record a few notes. They come back in time. If the loop is silent or bunched up,
   check `audio.samplerClockOffset(lane:)`, which should be near 0, and set
   `audio.usesSampleAccurateScheduling = false` in `StudioRunner.start()` before `audio.start()`.
6. Record single notes exactly on the click and look at where they are drawn. If all are late by the
   same amount, set `outputLatency` in `Studio.Options` to that time. Bluetooth headphones are
   always late; use a cable.
7. The delay from key to sound feels immediate. The buffer should be 256 frames
   (`OutputBufferSize`).
8. Every sound loads and fits its name, above all the drum kits (`SoundBank`). Four busy lanes
   together do not distort.

**The keyboard drives it**
9. Record, Play/Stop, Undo and the encoder work, with the keyboard's PLUGIN/DAW button in either
   position. Teach any that do not.
10. Unplug the MPK while holding a key: the note stops and the light goes red. Plug it back in: it
    works again (`MIDIInput.start`).

**Nothing is lost**
11. While recording, plug in headphones, then change the output device. The loop carries on at the
    same speed and the take is kept (`AudioEngine.configurationDidChange`, `outputFormat`).
12. Quit with Command-Q while recording and open Moss again: the take is there.
13. Put the Mac to sleep and wake it: sound comes back.

**The rest**
14. Click the song name: the cursor is in the field. Type "r r" with a space: it is text, not commands.
    Outside the field, Command-Z undoes a take (`KeyCommands`).
15. Export audio and MIDI. No permission is asked, Finder shows the file, the m4a opens in QuickTime,
    and its first note is not clipped (`AudioExporter.render`). The fallback `.wav` appears only if
    m4a fails.
