import Foundation
import SongKit

/// Everything the studio needs from the sound engine. The app's `AudioEngine` conforms to it.
///
/// "Sample time" is the output device's sample counter: the sample being heard at a moment. It
/// starts over when the engine restarts; the app then calls `Studio.engineRestarted()`.
public protocol AudioOutput: AnyObject {
    var sampleRate: Double { get }
    /// The sample being heard now, or nil while there is no sound.
    func currentSampleTime() -> Int64?
    /// Where a MIDI timestamp falls on the sample clock, or nil while there is no sound.
    func sampleTime(forHostTime hostTime: UInt64) -> Int64?

    /// Makes the instruments match the lanes: sounds and volumes. Must ignore `isMuted`: a mute
    /// silences a lane's loop (the studio stops scheduling it), never the keys he is playing.
    func useLanes(_ lanes: [Lane])
    func setVolume(_ volume: Double, lane: UUID)

    // `at` nil means now.
    func noteOn(lane: UUID, pitch: UInt8, velocity: UInt8, at sampleTime: Int64?)
    func noteOff(lane: UUID, pitch: UInt8, at sampleTime: Int64?)
    func controlChange(lane: UUID, controller: UInt8, value: UInt8, at sampleTime: Int64?)
    /// 0...16383, centre 8192.
    func pitchBend(lane: UUID, value: UInt16, at sampleTime: Int64?)
    func click(accent: Bool, at sampleTime: Int64?)
    /// Every lane, including notes scheduled ahead.
    func allNotesOff()
}
