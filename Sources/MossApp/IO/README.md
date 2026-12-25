# MossApp/IO

Sound out, keyboard in, audio file export. Knows nothing about loops, recording or the UI.
Depends on AVFoundation, CoreAudio, CoreMIDI, and SongKit's model types.

**Never compiled against the macOS SDK or run on a Mac.** It was type-checked on Linux against
hand-written stand-ins for the Apple APIs, so a wrong memory of an Apple signature would not show.
Expect to fix small things on the first Xcode build, then work through the list at the end.

## Wiring

```swift
let audio = AudioEngine()
audio.onStateChange = { ... }              // main thread
audio.onRestart = { ... }                  // main thread: re-anchor the loop clock
audio.setLanes(song.lanes.map(LaneSetup.init))
audio.start()                              // also on wake and when the app becomes active

let midi = MIDIInput { message in          // CoreMIDI thread
    let playedAt = audio.sampleTime(forHostTime: message.hostTime) // for the recorder
    audio.noteOn(lane: id, pitch: 60, velocity: 100)               // sounds now
}
midi.onSourcesChanged = { names in ... }   // main thread
try midi.start()

let timer = LoopTimer(engine: audio) { tick in                     // timer thread
    // Schedule events in [previous horizon, tick.horizon) with noteOn(..., at: sampleTime).
    // Draw the playhead from tick.now.
}
timer.start()
```

"Sample time" is always an `Int64` on the output device's clock: the sample being *heard* at a
moment. It starts over when the engine restarts, and the rate can change then too.

## Types

| Type | Use | Threading |
|---|---|---|
| `MIDIInput` | `init(onMessage:)`, `start() throws`, `stop()`, `rescan()`, `connectedSourceNames`, `onSourcesChanged` | Methods on main. `onMessage` on a CoreMIDI thread: be quick, no UI. |
| `MIDIInputMessage` | `bytes` (one whole message, status first), `hostTime`, `sourceName` | |
| `SoundBank` | `sounds(for: LaneKind)`, `sound(id:for:)` (unknown id gives the first sound) | Any |
| `Sound` | `id`, `name`, `icon` (emoji), `program`, `isPercussion` | |
| `LaneSetup` | `init(_ lane: Lane)`; `id`, `sound`, `volume`, `isMuted` | |
| `AudioEngine` control | `start()`, `stop()`, `setLanes(_:completion:)`, `setVolume(_:lane:)`, `setMuted(_:lane:)`, `setMasterVolume(_:)` | Any; returns at once, runs in order in the background |
| `AudioEngine` playing | `noteOn(lane:pitch:velocity:at:)`, `noteOff(lane:pitch:at:)`, `controlChange(lane:controller:value:at:)`, `pitchBend(lane:value:at:)`, `allNotesOff(lane:)`, `allNotesOff()`, `click(accent:at:)` | Any; immediate |
| `AudioEngine` clock | `currentSampleTime()`, `sampleTime(forHostTime:)`, `sampleRate`, `tick(lookahead:)`; the first two and `tick` are `nil` when not running | Any |
| `AudioEngine` callbacks | `onStateChange`, `onRestart`, `onProblem`; set before `start()` | Called on main |
| `LoopTimer` | `init(engine:interval:lookahead:onTick:)`, `start()`, `stop()` | Methods on main. `onTick` on its own queue. |
| `AudioExporter` | `export(events:lanes:duration:tail:masterVolume:format:to:progress:) async throws` | Call from anywhere; `progress` on main |
| `RenderEvent` | `laneIndex`, `time` (seconds), `kind`, `pitch`, `velocity` | |

Internal: `UMPDecoder`, `SamplerVoice`, `InstrumentLoader`, `AudioClock`, `OutputBufferSize`.

## Good to know

- Leave out `at:` for live playing. With `at:`, a time that has already passed plays at once.
- On stop, stop scheduling first, then call `allNotesOff()`.
- Lanes play in silence until their sound is loaded. `State.running` means every sound is loaded.
- After `.failed` the engine retries every second by itself.
- Undo or stop during playback takes up to one lookahead (20 ms) to be heard.
- If two notes of the same pitch overlap on one lane, the first note off ends both, as in any
  MIDI instrument.
- The MPK Mini may appear as several sources. All are connected; use `sourceName` to tell them apart.
- Timing clock and active sensing are dropped. System exclusive messages are passed on whole.
- The exporter does not include the metronome. If AAC export fails, offer `.wav`.

## VERIFY ON MAC

In the order worth checking:

1. `AudioEngine.readClock`: `lastRenderTime` has a valid host time near `mach_absolute_time()`.
   If not, `currentSampleTime()` stays `nil` or drifts and the loop does not run.
2. `SamplerVoice.send`: notes scheduled ahead land on time. `audio.samplerClockOffset(lane:)` should
   be within a few samples of 0. If playback is silent or bunched up, set
   `audio.usesSampleAccurateScheduling = false` before `start()`; live playing is not affected.
3. `SoundBank`: every kit and sound loads and matches its name, especially kits 16, 25 and 40.
   A failure is reported through `onProblem`, and the lane's first sound is used.
4. `AudioEngine.configurationDidChange`: plugging in headphones and changing the output device
   restart the sound and call `onRestart`.
5. `AudioEngine.outputFormat`: the sample rate is the new device's right after such a change.
6. `MIDIInput.start`: unplugging and replugging the keyboard updates `onSourcesChanged`.
7. `OutputBufferSize`: the size in use is 256 frames on the built-in speakers.
8. `AudioExporter.render`: instruments load in offline mode, the first note is not clipped, and
   both the m4a and the wav open in QuickTime.
