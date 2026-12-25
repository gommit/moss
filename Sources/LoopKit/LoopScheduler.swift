import Foundation
import SongKit

/// A note-on or note-off to send to a lane's instrument at an absolute beat.
public struct ScheduledEvent: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case noteOn(velocity: UInt8)
        case noteOff
    }

    public var beat: Beats
    public var lane: UUID
    public var pitch: UInt8
    public var kind: Kind

    public init(beat: Beats, lane: UUID, pitch: UInt8, kind: Kind) {
        self.beat = beat
        self.lane = lane
        self.pitch = pitch
        self.kind = kind
    }
}

/// What one lane should play. Leave a lane out to silence it.
public struct PlaybackLane: Hashable, Sendable {
    public var id: UUID
    public var notes: [Note]
    /// Notes of the take being recorded; each is first played one pass after he played it.
    public var liveNotes: [LiveNote]

    public init(id: UUID, notes: [Note], liveNotes: [LiveNote] = []) {
        self.id = id
        self.notes = notes
        self.liveNotes = liveNotes
    }

    /// The unmuted lanes of a song, with the notes of the take in progress on its lane.
    public static func lanes(of song: Song, transport: Transport? = nil) -> [PlaybackLane] {
        song.lanes.filter { !$0.isMuted }.map { lane in
            let live = transport?.recordingLane == lane.id ? transport?.recorder?.liveNotes : nil
            return PlaybackLane(id: lane.id, notes: lane.notes, liveNotes: live ?? [])
        }
    }
}

/// Finds the note events in consecutive windows of absolute beats.
///
/// Note-ons are worked out from the notes given for that window, so edits are heard straight away.
/// Note-offs are remembered from the moment the note started, so every note-on gets exactly one
/// note-off even if the note is undone, its lane muted or the loop shortened while it sounds.
///
/// One pitch on one lane sounds once at a time, like a piano key: striking it again ends the earlier
/// note, and of several notes at the very same beat only the loudest is struck.
public struct LoopScheduler: Sendable {
    /// Floor for the length of a played note, so its note-off always comes after its note-on.
    static let minimumLength: Beats = 1.0 / 128

    private struct Key: Hashable {
        var lane: UUID
        var pitch: UInt8
    }
    private struct Onset {
        var beat: Beats
        var key: Key
        var velocity: UInt8
        var length: Beats
    }

    /// Notes started and not yet ended: when they started and when they are due to end.
    private var sounding: [Key: (on: Beats, off: Beats)] = [:]

    public init() {}

    /// Events in `from ..< to`, ordered by beat with note-offs before note-ons.
    ///
    /// Call with consecutive windows (each `from` equal to the previous `to`) of any size. Nothing
    /// starts before beat 0. Notes that begin at or after `loopLength` are skipped.
    public mutating func events(
        from: Beats, to: Beats, lanes: [PlaybackLane], loopLength: Beats
    ) -> [ScheduledEvent] {
        precondition(loopLength > 0)
        guard from < to else { return [] }
        var events: [ScheduledEvent] = []

        // Lanes that were muted or removed go quiet now.
        let audible = Set(lanes.map(\.id))
        for key in sounding.keys where !audible.contains(key.lane) {
            end(key, at: from, into: &events)
        }

        for onset in onsets(from: from, to: to, lanes: lanes, loopLength: loopLength) {
            let off = onset.beat + max(onset.length, Self.minimumLength)
            if let current = sounding[onset.key] {
                if current.on == onset.beat {
                    sounding[onset.key]?.off = max(current.off, off)
                    continue
                }
                end(onset.key, at: max(from, min(current.off, onset.beat)), into: &events)
            }
            events.append(
                ScheduledEvent(
                    beat: onset.beat, lane: onset.key.lane, pitch: onset.key.pitch,
                    kind: .noteOn(velocity: onset.velocity)))
            sounding[onset.key] = (onset.beat, off)
        }

        for (key, note) in sounding where note.off < to {
            end(key, at: max(from, note.off), into: &events)
        }
        return events.sorted(by: Self.isBefore)
    }

    /// Convenience for a whole song: respects mute and includes the take being recorded.
    public mutating func events(
        from: Beats, to: Beats, song: Song, transport: Transport? = nil
    ) -> [ScheduledEvent] {
        events(
            from: from, to: to, lanes: PlaybackLane.lanes(of: song, transport: transport),
            loopLength: song.lengthInBeats)
    }

    /// Ends every sounding note (or those of one lane) at `beat`. Use on stop, or to mute a lane
    /// before the next window.
    public mutating func allNotesOff(at beat: Beats, lane: UUID? = nil) -> [ScheduledEvent] {
        var events: [ScheduledEvent] = []
        for key in sounding.keys where lane == nil || key.lane == lane {
            end(key, at: beat, into: &events)
        }
        return events.sorted(by: Self.isBefore)
    }

    private mutating func end(_ key: Key, at beat: Beats, into events: inout [ScheduledEvent]) {
        sounding[key] = nil
        events.append(ScheduledEvent(beat: beat, lane: key.lane, pitch: key.pitch, kind: .noteOff))
    }

    private func onsets(
        from: Beats, to: Beats, lanes: [PlaybackLane], loopLength: Beats
    ) -> [Onset] {
        var onsets: [Onset] = []
        // One pass of margin; the exact test below decides. A note's beat in a given pass is always
        // computed the same way, so it falls in exactly one of any set of consecutive windows.
        let firstPass = max(0, Int((from / loopLength).rounded(.down)) - 1)

        func add(_ note: Note, lane: UUID, after earliest: Beats?) {
            guard note.start >= 0, note.start < loopLength, note.velocity > 0 else { return }
            var pass = firstPass
            while true {
                let beat = Beats(pass) * loopLength + note.start
                guard beat < to else { return }
                if beat >= from, earliest.map({ beat > $0 }) ?? true {
                    onsets.append(
                        Onset(
                            beat: beat, key: Key(lane: lane, pitch: note.pitch),
                            velocity: note.velocity, length: note.length))
                }
                pass += 1
            }
        }

        for lane in lanes {
            for note in lane.notes { add(note, lane: lane.id, after: nil) }
            for live in lane.liveNotes {
                // Half a pass of slack keeps rounding away from both the pass he played and the next.
                add(live.note, lane: lane.id, after: live.playedAt + loopLength / 2)
            }
        }
        return onsets.sorted { ($0.beat, $1.velocity) < ($1.beat, $0.velocity) }
    }

    private static func isBefore(_ a: ScheduledEvent, _ b: ScheduledEvent) -> Bool {
        if a.beat != b.beat { return a.beat < b.beat }
        if (a.kind == .noteOff) != (b.kind == .noteOff) { return a.kind == .noteOff }
        if a.pitch != b.pitch { return a.pitch < b.pitch }
        return a.lane.uuidString < b.lane.uuidString
    }
}
