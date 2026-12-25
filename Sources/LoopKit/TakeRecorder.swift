import Foundation
import SongKit

/// A finished note of the take being recorded, plus when it was played.
/// The scheduler uses `playedAt` to keep silent until the *next* pass: he already heard it live.
public struct LiveNote: Hashable, Sendable {
    public var note: Note
    /// Absolute beat of the note's start (early notes: 0).
    public var playedAt: Beats

    public init(note: Note, playedAt: Beats) {
        self.note = note
        self.playedAt = playedAt
    }
}

/// Turns note-on / note-off events stamped in absolute beats into loop notes.
///
/// Timing is stored as played: nothing is quantised, and notes held over the loop end keep their
/// true length. The one adjustment is at the first downbeat, see `earlyWindow`.
public struct TakeRecorder: Hashable, Sendable {
    /// An eighth of a beat.
    public static let defaultEarlyWindow: Beats = 0.125
    /// A 128th note: short enough for any drum tap, long enough to sound.
    public static let defaultMinimumLength: Beats = 0.03125

    /// Changing this mid-take is safe: notes are kept in absolute beats and wrapped on the way out.
    public var loopLength: Beats {
        didSet { precondition(loopLength > 0) }
    }
    /// How far before beat 0 a note may begin and still belong to the take. It moves to beat 0 and
    /// keeps its length. A note struck earlier still counts if it is held past the downbeat by at
    /// least this much (then it lasts from beat 0 to its release); otherwise it was just noodling
    /// during the count-in and is left out.
    public let earlyWindow: Beats
    public let minimumLength: Beats

    private struct Played: Hashable, Sendable {
        var pitch: UInt8
        var velocity: UInt8
        var on: Beats
    }
    private var held: [UInt8: Played] = [:]
    private var finished: [Closed] = []

    private struct Closed: Hashable, Sendable {
        var pitch: UInt8
        var velocity: UInt8
        var start: Beats
        var length: Beats
    }

    public init(
        loopLength: Beats,
        earlyWindow: Beats = TakeRecorder.defaultEarlyWindow,
        minimumLength: Beats = TakeRecorder.defaultMinimumLength
    ) {
        precondition(loopLength > 0 && earlyWindow >= 0 && minimumLength > 0)
        self.loopLength = loopLength
        self.earlyWindow = earlyWindow
        self.minimumLength = minimumLength
    }

    /// Velocity 0 counts as a note-off. A second note-on for a held pitch ends the first note there.
    public mutating func noteOn(pitch: UInt8, velocity: UInt8, at beat: Beats) {
        noteOff(pitch: pitch, at: beat)
        guard velocity > 0 else { return }
        held[pitch] = Played(pitch: pitch, velocity: velocity, on: beat)
    }

    /// Ignored if the pitch is not held.
    public mutating func noteOff(pitch: UInt8, at beat: Beats) {
        guard let played = held.removeValue(forKey: pitch) else { return }
        if let note = close(played, at: beat) { finished.append(note) }
    }

    /// Notes finished so far, to loop back while recording goes on. Held notes are not included.
    public var liveNotes: [LiveNote] {
        finished.map { LiveNote(note: wrapped($0), playedAt: $0.start) }
    }

    /// The take as it would be if recording ended at `beat`: held notes are closed there. In the
    /// order played. Handy for drawing the take while it grows.
    public func notes(endingAt beat: Beats) -> [Note] {
        (finished + held.values.compactMap { close($0, at: beat) })
            .sorted { ($0.start, $0.pitch, $0.length) < ($1.start, $1.pitch, $1.length) }
            .map(wrapped)
    }

    /// Ends the take, closing held notes at `beat`, and empties the recorder.
    public mutating func finish(at beat: Beats) -> [Note] {
        let notes = notes(endingAt: beat)
        held = [:]
        finished = []
        return notes
    }

    private func close(_ played: Played, at off: Beats) -> Closed? {
        let start: Beats
        let length: Beats
        if played.on >= 0 {
            (start, length) = (played.on, off - played.on)
        } else if played.on >= -earlyWindow {
            (start, length) = (0, off - played.on)
        } else if off >= earlyWindow {
            (start, length) = (0, off)
        } else {
            return nil
        }
        return Closed(
            pitch: played.pitch, velocity: played.velocity,
            start: start, length: max(length, minimumLength))
    }

    private func wrapped(_ source: Closed) -> Note {
        Note(
            pitch: source.pitch, start: splitBeat(source.start, length: loopLength).position,
            length: source.length, velocity: source.velocity)
    }
}
