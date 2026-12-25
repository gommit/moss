import SongKit
import XCTest
@testable import ExportKit

final class MIDIFileExporterTests: XCTestCase {
    private func note(_ pitch: UInt8, _ start: Beats, _ length: Beats, velocity: UInt8 = 100) -> Note {
        Note(pitch: pitch, start: start, length: length, velocity: velocity)
    }
    private func lane(_ kind: LaneKind, _ notes: Note..., muted: Bool = false) -> Lane {
        Lane(kind: kind, soundID: "x", takes: [Take(sequence: 0, notes: notes)], isMuted: muted)
    }
    private func song(_ lanes: Lane..., tempo: Double = 120, bars: Int = 4, beatsPerBar: Int = 4) -> Song {
        Song(name: "Tune", tempo: tempo, bars: bars, beatsPerBar: beatsPerBar, lanes: lanes)
    }
    private func read(_ song: Song, muted: Bool = true, times: Int = 1) throws -> SMFReader {
        try SMFReader(MIDIFileExporter.data(
            for: song, options: .init(includesMutedLanes: muted, repeatCount: times)))
    }
    private typealias Heard = SMFReader.Note

    func testExactBytes() {
        let data = MIDIFileExporter.data(for: song(lane(.beats, note(36, 0, 1)), bars: 1))
        let expected: [UInt8] = [
            0x4D, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 1, 0, 2, 0x01, 0xE0,
            // Conductor: name, 500000 us per beat, 4/4, end after 1920 ticks.
            0x4D, 0x54, 0x72, 0x6B, 0, 0, 0, 28,
            0x00, 0xFF, 0x03, 4, 0x54, 0x75, 0x6E, 0x65,
            0x00, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20,
            0x00, 0xFF, 0x58, 4, 4, 2, 24, 8,
            0x8F, 0x00, 0xFF, 0x2F, 0,
            // Beats: name, one beat of note 36 on channel 10, end 1440 ticks later.
            0x4D, 0x54, 0x72, 0x6B, 0, 0, 0, 23,
            0x00, 0xFF, 0x03, 5, 0x42, 0x65, 0x61, 0x74, 0x73,
            0x00, 0x99, 36, 100,
            0x83, 0x60, 0x89, 36, 0,
            0x8B, 0x20, 0xFF, 0x2F, 0,
        ]
        XCTAssertEqual(Array(data), expected)
    }

    func testVariableLengthQuantities() {
        // The examples in the MIDI file specification.
        let cases: [(Int, [UInt8])] = [
            (0, [0]), (0x40, [0x40]), (0x7F, [0x7F]), (0x80, [0x81, 0x00]), (0x2000, [0xC0, 0x00]),
            (0x3FFF, [0xFF, 0x7F]), (0x4000, [0x81, 0x80, 0x00]), (0x1F_FFFF, [0xFF, 0xFF, 0x7F]),
            (0x20_0000, [0x81, 0x80, 0x80, 0x00]), (0x0FFF_FFFF, [0xFF, 0xFF, 0xFF, 0x7F]),
        ]
        for (value, bytes) in cases {
            var data = Data()
            data.append(variableLength: value)
            XCTAssertEqual(Array(data), bytes, "\(value)")
        }
    }

    func testTracksNamesAndChannels() throws {
        let file = try read(song(lane(.beats, note(36, 0, 1)), lane(.bass, note(40, 0, 1)),
                                 lane(.harmony, note(60, 0, 1)), lane(.melody, note(72, 0, 1))))
        XCTAssertEqual(file.format, 1)
        XCTAssertEqual(file.division, 480)
        XCTAssertEqual(file.tracks.map(\.name), ["Tune", "Beats", "Bass", "Harmony", "Melody"])
        let channels = file.tracks.dropFirst().map { track in
            track.events.compactMap { timed -> UInt8? in
                if case let .noteOn(channel, _, _) = timed.event { return channel }
                return nil
            }
        }
        XCTAssertEqual(channels, [[9], [0], [1], [2]])
        XCTAssertEqual(file.tracks.map(\.endTick), Array(repeating: 16 * 480, count: 5))
    }

    func testTempoAndTimeSignature() throws {
        let conductor = try read(song(tempo: 90, beatsPerBar: 3)).tracks[0]
        XCTAssertEqual(conductor.events[1].event, .meta(type: 0x51, payload: [0x0A, 0x2C, 0x2B])) // 666667
        XCTAssertEqual(conductor.events[2].event, .meta(type: 0x58, payload: [3, 2, 24, 8]))
        XCTAssertEqual(conductor.endTick, 12 * 480)
        for tempo in [0, -5, .nan, .infinity, 0.001, 1e12] {
            XCTAssertNoThrow(try read(song(tempo: tempo)))
        }
    }

    func testAllTakesAreExported() throws {
        var bass = lane(.bass, note(40, 0, 1))
        bass.takes.append(Take(sequence: 1, notes: [note(43, 1.5, 0.25, velocity: 60)]))
        XCTAssertEqual(try read(song(bass)).tracks[1].notes(), [
            Heard(pitch: 40, velocity: 100, start: 0, end: 480),
            Heard(pitch: 43, velocity: 60, start: 720, end: 840),
        ])
    }

    func testMutedLanes() throws {
        let song = song(lane(.bass, note(40, 0, 1), muted: true), lane(.melody, note(72, 0, 1)))
        XCTAssertEqual(try read(song).tracks.map(\.name), ["Tune", "Bass", "Melody"])
        let without = try read(song, muted: false)
        XCTAssertEqual(without.tracks.map(\.name), ["Tune", "Melody"])
        // Muting must not move the other lanes to new channels.
        XCTAssertTrue(without.tracks[1].events.contains {
            $0.event == .noteOn(channel: 1, pitch: 72, velocity: 100)
        })
    }

    func testLoopEdges() throws {
        let notes = try read(song(lane(
            .melody, note(60, 15, 3), note(61, 16, 1), note(62, 20, 1), note(63, -1, 2),
            note(64, .nan, 1), note(65, 15.9999, 1), note(66, 1, 0)))).tracks[1].notes()
        XCTAssertEqual(notes, [
            Heard(pitch: 66, velocity: 100, start: 480, end: 481),
            Heard(pitch: 60, velocity: 100, start: 7200, end: 7680),
            Heard(pitch: 65, velocity: 100, start: 7679, end: 7680),
        ])
    }

    func testRepeatsLetNotesRingIntoTheNextPass() throws {
        let file = try read(song(lane(.melody, note(60, 15, 3))), times: 3)
        XCTAssertEqual(file.tracks.map(\.endTick), [3 * 7680, 3 * 7680])
        XCTAssertEqual(try file.tracks[1].notes(), [
            Heard(pitch: 60, velocity: 100, start: 7200, end: 7200 + 1440),
            Heard(pitch: 60, velocity: 100, start: 7200 + 7680, end: 7200 + 7680 + 1440),
            Heard(pitch: 60, velocity: 100, start: 7200 + 15360, end: 23040),
        ])
    }

    func testCarriedNoteEndsWhenTheSamePitchStartsAgain() throws {
        let notes = try read(song(lane(.melody, note(60, 0, 1), note(60, 15, 3))), times: 2).tracks[1].notes()
        XCTAssertEqual(notes.map(\.start), [0, 7200, 7680, 14880])
        XCTAssertEqual(notes.map(\.end), [480, 7680, 8160, 15360])
    }

    func testOverlappingTakesOfOnePitch() throws {
        let notes = try read(song(lane(
            .harmony, note(60, 0, 4), note(60, 1, 1), note(62, 0, 1, velocity: 50), note(62, 0, 2)
        ))).tracks[1].notes()
        XCTAssertEqual(notes, [
            Heard(pitch: 60, velocity: 100, start: 0, end: 480),
            Heard(pitch: 62, velocity: 100, start: 0, end: 960),
            Heard(pitch: 60, velocity: 100, start: 480, end: 960),
        ])
    }

    func testNoteOffsComeFirstAtTheSameTick() throws {
        let events = try read(song(lane(.melody, note(72, 1, 1), note(60, 0, 1), note(60, 1, 1)))).tracks[1].events
        XCTAssertEqual(events.filter { $0.tick == 480 }.map(\.event), [
            .noteOff(channel: 0, pitch: 60),
            .noteOn(channel: 0, pitch: 60, velocity: 100),
            .noteOn(channel: 0, pitch: 72, velocity: 100),
        ])
    }

    func testOddValuesStayValid() throws {
        // Velocity 0 would read as a note-off; a pitch over 127 as a status byte.
        XCTAssertEqual(try read(song(lane(.bass, note(40, 0, 1, velocity: 0), note(41, 1, 1, velocity: 255),
                                          note(200, 2, 1)))).tracks[1].notes().map(\.velocity), [1, 127])
        XCTAssertEqual(try read(song(lane(.bass, note(40, 0, 1e300)))).tracks[1].notes().map(\.end), [7680])
        XCTAssertEqual(try read(song(lane(.bass, note(40, 0, 1)), bars: 0)).tracks[1].notes(), [])
        XCTAssertEqual(try read(song(), times: -2).tracks.count, 1)
    }

    func testLongNameUsesTwoByteLength() throws {
        var song = song()
        song.name = String(repeating: "é", count: 100)
        XCTAssertEqual(try read(song).tracks[0].name, song.name)
    }

    func testManyNotesRoundTrip() throws {
        var expected: [Heard] = []
        var bass = lane(.bass)
        for index in 0..<128 {
            let pitch = UInt8(index)
            bass.takes[0].notes.append(note(pitch, Beats(index) / 8, 0.5))
            expected.append(Heard(pitch: pitch, velocity: 100, start: index * 60, end: min(index * 60 + 240, 7680)))
        }
        XCTAssertEqual(try read(song(bass)).tracks[1].notes(), expected)
    }
}
