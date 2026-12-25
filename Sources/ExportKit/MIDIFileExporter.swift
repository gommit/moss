import Foundation
import SongKit

/// Writes a song as a Standard MIDI File, format 1, that any music program can open.
///
/// Track 1 holds the name, tempo and time signature. Each lane then gets its own track:
/// Beats on channel 10, the others on channels 1, 2, 3...
public enum MIDIFileExporter {
    public struct Options: Hashable, Sendable {
        public var includesMutedLanes: Bool
        /// How many times the loop plays through. Notes that run past the loop end ring on into
        /// the next pass, and are cut at the end of the last one.
        public var repeatCount: Int

        public init(includesMutedLanes: Bool = true, repeatCount: Int = 1) {
            self.includesMutedLanes = includesMutedLanes
            self.repeatCount = repeatCount
        }
    }

    public static let ticksPerBeat = 480
    /// The largest number a variable-length quantity can hold.
    static let maximumTicks = 0x0FFF_FFFF

    public static func data(for song: Song, options: Options = Options()) -> Data {
        let loopTicks = max(0, song.bars * song.beatsPerBar * ticksPerBeat)
        let longest = loopTicks > 0 ? max(1, maximumTicks / loopTicks) : 1
        let passes = min(max(1, options.repeatCount), longest)
        let endTick = loopTicks * passes

        var tracks = [conductorTrack(for: song, endTick: endTick)]
        var nextChannel: UInt8 = 0
        for lane in song.lanes {
            let channel: UInt8
            if lane.kind == .beats {
                channel = 9
            } else {
                channel = nextChannel
                nextChannel = (nextChannel + 1) % 16
                if nextChannel == 9 { nextChannel = 10 }
            }
            if lane.isMuted && !options.includesMutedLanes { continue }
            let notes = timedNotes(
                lane.notes, loopLength: song.lengthInBeats, loopTicks: loopTicks, passes: passes)
            tracks.append(track(for: lane, notes: notes, channel: channel, endTick: endTick))
        }

        var file = Data("MThd".utf8)
        file.append(bigEndian: 6, bytes: 4)
        file.append(bigEndian: 1, bytes: 2)
        file.append(bigEndian: tracks.count, bytes: 2)
        file.append(bigEndian: ticksPerBeat, bytes: 2)
        for track in tracks {
            file.append(contentsOf: "MTrk".utf8)
            file.append(bigEndian: track.count, bytes: 4)
            file.append(track)
        }
        return file
    }

    // MARK: - Notes

    struct TimedNote: Hashable {
        var pitch: UInt8
        var velocity: UInt8
        var start: Int
        var end: Int
    }

    static func timedNotes(
        _ notes: [Note], loopLength: Beats, loopTicks: Int, passes: Int
    ) -> [TimedNote] {
        let endTick = loopTicks * passes
        var timed: [TimedNote] = []
        for note in notes {
            guard note.start.isFinite, note.start >= 0, note.start < loopLength,
                  note.length.isFinite, note.pitch < 128 else { continue }
            // Rounding must not push the last sliver of the loop onto the next pass.
            let start = min(ticks(note.start), loopTicks - 1)
            let end = max(start + 1, ticks(min(note.start + note.length, Beats(maximumTicks / ticksPerBeat))))
            for pass in 0..<passes {
                let offset = pass * loopTicks
                timed.append(TimedNote(
                    pitch: note.pitch,
                    velocity: min(127, max(1, note.velocity)),
                    start: start + offset,
                    end: min(end + offset, endTick)
                ))
            }
        }
        return withoutOverlaps(timed)
    }

    /// A MIDI note-off names only the pitch, so the same pitch cannot sound twice at once on one
    /// channel. Notes that start together become one; otherwise the new note ends the old one,
    /// as when a key is struck again.
    private static func withoutOverlaps(_ notes: [TimedNote]) -> [TimedNote] {
        var result: [TimedNote] = []
        var latest: [UInt8: Int] = [:]
        for note in notes.sorted(by: { ($0.start, $0.pitch, $0.end) < ($1.start, $1.pitch, $1.end) }) {
            if let index = latest[note.pitch] {
                if result[index].start == note.start {
                    result[index].end = max(result[index].end, note.end)
                    result[index].velocity = max(result[index].velocity, note.velocity)
                    continue
                }
                result[index].end = min(result[index].end, note.start)
            }
            latest[note.pitch] = result.count
            result.append(note)
        }
        return result
    }

    private static func ticks(_ beats: Beats) -> Int {
        Int((beats * Beats(ticksPerBeat)).rounded())
    }

    // MARK: - Tracks

    private static func conductorTrack(for song: Song, endTick: Int) -> Data {
        var track = Data()
        track.appendMeta(0x03, Array(song.name.utf8), delta: 0)
        let tempo = song.tempo.isFinite && song.tempo > 0 ? song.tempo : 120
        let microseconds = Int(min(max((60_000_000 / tempo).rounded(), 1), 0xFF_FFFF))
        track.appendMeta(0x51, [
            UInt8(microseconds >> 16 & 0xFF), UInt8(microseconds >> 8 & 0xFF), UInt8(microseconds & 0xFF),
        ], delta: 0)
        // Beats are quarter notes: denominator 2^2, 24 clocks per click, 8 thirty-seconds per quarter.
        track.appendMeta(0x58, [UInt8(clamping: max(1, song.beatsPerBar)), 2, 24, 8], delta: 0)
        track.appendMeta(0x2F, [], delta: endTick)
        return track
    }

    private static func track(
        for lane: Lane, notes: [TimedNote], channel: UInt8, endTick: Int
    ) -> Data {
        struct Event {
            var tick: Int
            var isOn: Bool
            var pitch: UInt8
            var velocity: UInt8
        }
        var events: [Event] = []
        for note in notes {
            events.append(Event(tick: note.start, isOn: true, pitch: note.pitch, velocity: note.velocity))
            events.append(Event(tick: note.end, isOn: false, pitch: note.pitch, velocity: 0))
        }
        // Note-offs first at the same tick, so a repeated note is not cut off as it starts.
        events.sort {
            ($0.tick, $0.isOn ? 1 : 0, $0.pitch) < ($1.tick, $1.isOn ? 1 : 0, $1.pitch)
        }

        var track = Data()
        track.appendMeta(0x03, Array(lane.kind.rawValue.capitalized.utf8), delta: 0)
        var position = 0
        for event in events {
            track.append(variableLength: event.tick - position)
            track.append(contentsOf: [(event.isOn ? 0x90 : 0x80) | channel, event.pitch, event.velocity])
            position = event.tick
        }
        track.appendMeta(0x2F, [], delta: endTick - position)
        return track
    }
}

extension Data {
    mutating func append(bigEndian value: Int, bytes count: Int) {
        for index in (0..<count).reversed() {
            append(UInt8(truncatingIfNeeded: value >> (index * 8)))
        }
    }

    /// Seven bits per byte, high bit set on all but the last.
    mutating func append(variableLength value: Int) {
        let value = Swift.max(0, Swift.min(value, MIDIFileExporter.maximumTicks))
        for shift in [21, 14, 7] where value >> shift > 0 {
            append(UInt8(value >> shift & 0x7F) | 0x80)
        }
        append(UInt8(value & 0x7F))
    }

    mutating func appendMeta(_ type: UInt8, _ payload: [UInt8], delta: Int) {
        append(variableLength: delta)
        append(contentsOf: [0xFF, type])
        append(variableLength: payload.count)
        append(contentsOf: payload)
    }
}
