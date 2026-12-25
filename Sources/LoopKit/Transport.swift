import Foundation
import SongKit

/// The stopped / count-in / playing / recording state machine. It owns the take being recorded.
///
/// Pure: commands and notes go in with their absolute beat, effects come out for the app to carry
/// out in order. Every way out of recording delivers the take.
public struct Transport: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        case stopped
        /// Counting in; recording starts by itself at beat 0.
        case countIn(lane: UUID)
        case playing
        case recording(lane: UUID)
    }

    public enum Command: Hashable, Sendable {
        /// Stopped: one-bar count-in, then record. Playing: record at once. Recording: end the take
        /// and keep playing. Counting in: ignored, so a double press does no harm.
        case record
        /// Stopped: play from the top, no count-in. Otherwise ignored.
        case play
        /// Ends everything, delivering any take.
        case stop
        /// Recording: ends the take on the old lane and keeps playing. Counting in: the take will go
        /// to the new lane.
        case selectLane(UUID)
    }

    public enum Effect: Hashable, Sendable {
        /// Start a new `LoopClock` with this `startBeat` (0, or negative for a count-in).
        case startClock(atBeat: Beats)
        /// Stop the clock and send `LoopScheduler.allNotesOff`.
        case stopClock
        /// Recording is running on this lane.
        case recordingStarted(lane: UUID)
        /// Add these notes to the lane as a new take. Never empty.
        case takeFinished(lane: UUID, notes: [Note])
        /// Recording ended without a single note. Tell the player rather than failing silently.
        case takeWasEmpty(lane: UUID)
    }

    public private(set) var state: State = .stopped
    public private(set) var selectedLane: UUID
    /// The take being recorded, armed from the start of the count-in so early notes are caught.
    public private(set) var recorder: TakeRecorder?
    public var beatsPerBar: Int
    /// May change at any time, also while recording.
    public var loopLength: Beats {
        didSet { recorder?.loopLength = loopLength }
    }

    public init(selectedLane: UUID, loopLength: Beats, beatsPerBar: Int = 4) {
        precondition(loopLength > 0 && beatsPerBar > 0)
        self.selectedLane = selectedLane
        self.loopLength = loopLength
        self.beatsPerBar = beatsPerBar
    }

    /// Lane being recorded right now, not counting the count-in.
    public var recordingLane: UUID? {
        if case .recording(let lane) = state { return lane }
        return nil
    }

    /// - Parameter beat: absolute beat at which the command was given. Ignored when stopped.
    public mutating func handle(_ command: Command, at beat: Beats) -> [Effect] {
        var effects = advance(to: beat)
        switch (command, state) {
        case (.record, .stopped):
            arm()
            state = .countIn(lane: selectedLane)
            effects.append(.startClock(atBeat: -Beats(beatsPerBar)))
        case (.record, .playing):
            arm()
            state = .recording(lane: selectedLane)
            effects.append(.recordingStarted(lane: selectedLane))
        case (.record, .recording):
            effects += endTake(at: beat)
            state = .playing
        case (.play, .stopped):
            state = .playing
            effects.append(.startClock(atBeat: 0))
        case (.record, .countIn), (.play, _), (.stop, .stopped):
            break
        case (.stop, _):
            effects += endTake(at: beat)
            state = .stopped
            effects.append(.stopClock)
        case (.selectLane(let lane), _):
            guard lane != selectedLane else { break }
            if case .recording = state {
                effects += endTake(at: beat)
                state = .playing
            } else if case .countIn = state {
                state = .countIn(lane: lane)
            }
            selectedLane = lane
        }
        return effects
    }

    /// Call regularly with the current beat: this is what turns the count-in into recording.
    public mutating func advance(to beat: Beats) -> [Effect] {
        guard case .countIn(let lane) = state, beat >= 0 else { return [] }
        state = .recording(lane: lane)
        return [.recordingStarted(lane: lane)]
    }

    /// Feed every note played, in any state. Returns whether it went to the recorder.
    @discardableResult
    public mutating func noteOn(pitch: UInt8, velocity: UInt8, at beat: Beats) -> Bool {
        recorder?.noteOn(pitch: pitch, velocity: velocity, at: beat)
        return recorder != nil
    }

    @discardableResult
    public mutating func noteOff(pitch: UInt8, at beat: Beats) -> Bool {
        recorder?.noteOff(pitch: pitch, at: beat)
        return recorder != nil
    }

    private mutating func arm() {
        recorder = TakeRecorder(loopLength: loopLength)
    }

    private mutating func endTake(at beat: Beats) -> [Effect] {
        guard let notes = recorder?.finish(at: beat) else { return [] }
        recorder = nil
        switch state {
        case .recording(let lane):
            return [notes.isEmpty ? .takeWasEmpty(lane: lane) : .takeFinished(lane: lane, notes: notes)]
        case .countIn(let lane):
            // Stopped before the downbeat: only worth mentioning if he had already come in.
            return notes.isEmpty ? [] : [.takeFinished(lane: lane, notes: notes)]
        case .stopped, .playing:
            return []
        }
    }
}
