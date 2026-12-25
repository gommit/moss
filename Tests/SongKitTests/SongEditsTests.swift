import XCTest
@testable import SongKit

func note(_ start: Beats, pitch: UInt8 = 60, length: Beats = 1) -> Note {
    Note(pitch: pitch, start: start, length: length, velocity: 100)
}

final class SongEditsTests: XCTestCase {
    private let past = Date(timeIntervalSince1970: 1_000)
    private var song = Song.newSong(name: "Test")

    override func setUp() {
        song = Song.newSong(name: "Test")
        song.modifiedAt = past
    }

    /// Runs an edit and checks whether it bumped modifiedAt.
    private func edit(
        bumps: Bool = true, line: UInt = #line, _ body: (inout Song) -> Void
    ) {
        song.modifiedAt = past
        body(&song)
        XCTAssertEqual(song.modifiedAt > past, bumps, "modifiedAt", line: line)
    }

    func testNewSong() {
        let song = Song.newSong(name: "Hello")
        XCTAssertEqual(song.name, "Hello")
        XCTAssertEqual(song.lanes.map(\.kind), [.beats, .bass, .harmony, .melody])
        XCTAssertEqual(song.lanes.map(\.soundID), ["drums", "bass", "piano", "lead"])
        XCTAssertEqual(song.tempo, 90)
        XCTAssertEqual(song.bars, 4)
        XCTAssertEqual(song.lengthInBeats, 16)
        XCTAssertTrue(song.chords.isEmpty)
        XCTAssertNil(song.newestTake)
    }

    func testAddTakeAssignsSequencesAcrossLanes() {
        var ids: [UUID?] = []
        edit { ids.append($0.addTake([note(0)], to: $0.lanes[0].id)) }
        edit { ids.append($0.addTake([note(1)], to: $0.lanes[3].id)) }
        XCTAssertEqual(song.lanes[0].takes.map(\.sequence), [0])
        XCTAssertEqual(song.lanes[3].takes.map(\.sequence), [1])
        XCTAssertEqual(ids, [song.lanes[0].takes[0].id, song.lanes[3].takes[0].id])
        XCTAssertEqual(song.nextTakeSequence, 2)
    }

    func testEmptyTakeAndUnknownLaneChangeNothing() {
        let before = song
        edit(bumps: false) { XCTAssertNil($0.addTake([], to: $0.lanes[0].id)) }
        edit(bumps: false) { XCTAssertNil($0.addTake([note(0)], to: UUID())) }
        XCTAssertEqual(song, before)
    }

    func testAddTakeWrapsStartsAndDropsNoNotes() {
        song.addTake([note(16), note(-0.5), note(3, length: .nan)], to: song.lanes[0].id)
        XCTAssertEqual(song.lanes[0].notes.map(\.start), [0, 15.5, 3])
        XCTAssertEqual(song.lanes[0].notes[2].length, 0)
    }

    func testAddTakeStaysNewestWhenStoredCounterIsBehind() {
        song.lanes[1].takes = [Take(sequence: 7, notes: [note(0)])]
        let id = song.addTake([note(1)], to: song.lanes[0].id)
        XCTAssertEqual(song.undoLastTake()?.take.id, id)
        XCTAssertEqual(song.nextTakeSequence, 9)
    }

    func testUndoFollowsRecordingOrderAcrossLanes() {
        let lanes = song.lanes.map(\.id)
        let order = [0, 2, 0, 1]
        let ids = order.map { song.addTake([note(0)], to: lanes[$0])! }
        for (lane, id) in zip(order, ids).reversed() {
            edit {
                let removed = $0.undoLastTake()
                XCTAssertEqual(removed?.laneID, lanes[lane])
                XCTAssertEqual(removed?.take.id, id)
            }
        }
        XCTAssertTrue(song.lanes.allSatisfy(\.takes.isEmpty))
        edit(bumps: false) { XCTAssertNil($0.undoLastTake()) }
    }

    func testUndoChangesNothingElse() {
        song.addTake([note(0)], to: song.lanes[0].id)
        song.setVolume(0.3, lane: song.lanes[1].id)
        song.setMuted(true, lane: song.lanes[2].id)
        var expected = song
        song.addTake([note(1)], to: song.lanes[0].id)
        song.undoLastTake()
        expected.nextTakeSequence = 2 // Sequence numbers are never reused.
        expected.modifiedAt = song.modifiedAt
        XCTAssertEqual(song, expected)
    }

    func testRestoreTakeRedoesUndo() {
        song.addTake([note(0)], to: song.lanes[0].id)
        song.addTake([note(1)], to: song.lanes[0].id)
        let lanes = song.lanes
        let second = song.undoLastTake()!
        let first = song.undoLastTake()!
        edit { XCTAssertTrue($0.restoreTake(second)) }
        edit { XCTAssertTrue($0.restoreTake(first)) }
        XCTAssertEqual(song.lanes, lanes)
        edit(bumps: false) { XCTAssertFalse($0.restoreTake(first)) }
        edit(bumps: false) { XCTAssertFalse($0.restoreTake(RemovedTake(laneID: UUID(), take: first.take))) }
    }

    func testUndoAfterClearRemovesNewestRemainingTake() {
        let kept = song.addTake([note(0)], to: song.lanes[0].id)
        let undone = song.addTake([note(0)], to: song.lanes[1].id)
        song.addTake([note(0)], to: song.lanes[2].id)
        song.addTake([note(1)], to: song.lanes[2].id)
        let full = song.lanes[2]

        var removed: [RemovedTake] = []
        edit { removed = $0.clearLane($0.lanes[2].id) }
        XCTAssertEqual(removed.map(\.take), full.takes)
        XCTAssertTrue(song.lanes[2].takes.isEmpty)
        edit(bumps: false) { XCTAssertTrue($0.clearLane($0.lanes[2].id).isEmpty) }

        XCTAssertEqual(song.undoLastTake()?.take.id, undone)
        XCTAssertEqual(song.newestTake?.take.id, kept)

        removed.forEach { song.restoreTake($0) }
        XCTAssertEqual(song.lanes[2], full)
    }

    func testLaneSettings() {
        let id = song.lanes[1].id
        edit { $0.setMuted(true, lane: id) }
        XCTAssertTrue(song.lanes[1].isMuted)
        edit { $0.setSound("synth", lane: id) }
        XCTAssertEqual(song.lanes[1].soundID, "synth")
        edit { $0.setVolume(3, lane: id) }
        XCTAssertEqual(song.lanes[1].volume, 1)
        edit { $0.setVolume(-3, lane: id) }
        XCTAssertEqual(song.lanes[1].volume, 0)
        edit(bumps: false) { $0.setVolume(.nan, lane: id) }
        edit(bumps: false) { $0.setMuted(true, lane: id) }
        edit(bumps: false) { $0.setMuted(true, lane: UUID()) }
    }

    func testAddAndRemoveLane() {
        var id = UUID()
        edit { id = $0.addLane(kind: .melody) }
        XCTAssertEqual(song.lanes.last?.id, id)
        XCTAssertEqual(song.lanes.last?.soundID, "lead")
        song.addLane(kind: .bass, soundID: "tuba")
        XCTAssertEqual(song.lanes.last?.soundID, "tuba")
        edit { XCTAssertEqual($0.removeLane(id)?.id, id) }
        XCTAssertEqual(song.lanes.count, 5)
        edit(bumps: false) { XCTAssertNil($0.removeLane(id)) }
    }

    func testRenameAndTempo() {
        edit { $0.rename(to: "  Dinosaur \n") }
        XCTAssertEqual(song.name, "Dinosaur")
        edit(bumps: false) { $0.rename(to: "   ") }
        XCTAssertEqual(song.name, "Dinosaur")
        edit { $0.setTempo(1000) }
        XCTAssertEqual(song.tempo, 200)
        edit { $0.setTempo(1) }
        XCTAssertEqual(song.tempo, 40)
        edit(bumps: false) { $0.setTempo(.nan) }
    }

    func testShrinkingBarsHidesNotesAndGrowingBringsThemBack() throws {
        edit { $0.setBars(8) }
        song.addTake([note(1), note(16), note(20)], to: song.lanes[0].id)
        edit { $0.setBars(4) }
        XCTAssertEqual(song.loopNotes(on: song.lanes[0]).map(\.start), [1])
        XCTAssertEqual(song.lanes[0].notes.count, 3)

        song = try SongFile.decode(SongFile.encode(song))
        song.setBars(8)
        XCTAssertEqual(song.loopNotes(on: song.lanes[0]).map(\.start), [1, 16, 20])
        for bars in [0, -4, 5, 16] { edit(bumps: false) { $0.setBars(bars) } }
        XCTAssertEqual(song.bars, 8)
    }

    func testWrapped() {
        XCTAssertEqual(song.wrapped(0), 0)
        XCTAssertEqual(song.wrapped(15.75), 15.75)
        XCTAssertEqual(song.wrapped(16), 0)
        XCTAssertEqual(song.wrapped(40.5), 8.5)
        XCTAssertEqual(song.wrapped(-1), 15)
        XCTAssertEqual(song.wrapped(-33), 15)
        XCTAssertEqual(song.wrapped(-1e-20), 0)
        XCTAssertEqual(song.wrapped(.infinity), 0)
    }
}
