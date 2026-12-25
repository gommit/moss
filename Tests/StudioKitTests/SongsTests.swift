import ExportKit
import SongKit
import XCTest
@testable import StudioKit

final class SongsTests: StudioTestCase {
    func testAnUntouchedNewSongIsNotWritten() throws {
        XCTAssertEqual(song.name, "Song 1")
        studio.record()
        studio.stop()
        studio.newSong()
        studio.prepareToQuit()
        XCTAssertEqual(try library.songs(), [])
        XCTAssertEqual(studio.snapshot.songs.map(\.name), ["Song 1"])
    }

    func testReopensTheMostRecentSong() throws {
        recordOneNote(60)
        let first = song
        studio.newSong()
        XCTAssertEqual(state, .stopped)
        XCTAssertEqual(song.name, "Song 2")
        XCTAssertFalse(studio.snapshot.canUndo)
        XCTAssertEqual(studio.snapshot.songs.map(\.name), ["Song 2", "Song 1"])
        XCTAssertEqual(try library.load(first.id), first)

        launch() // Song 2 was never touched.
        XCTAssertEqual(song, first)
        XCTAssertEqual(studio.snapshot.selectedLaneID, lane(.harmony).id)
        press(60)
        XCTAssertEqual(output.events.last, .on(lane(.harmony).id, 60, at: nil))
    }

    func testSwitchingSongsKeepsTheTakeInProgressAndLetsGoOfKeys() throws {
        recordOneNote(60)
        let first = song.id
        studio.stop()
        studio.newSong()
        studio.rename("  Second ")
        XCTAssertEqual(song.name, "Second")
        let second = song.id
        recordFromStopped()
        press(62)
        advance(beats: 1)
        studio.openSong(first)
        assertNothingStuck()
        XCTAssertEqual(song.id, first)
        XCTAssertEqual(output.lanes.map(\.id), song.lanes.map(\.id))
        XCTAssertEqual(try library.load(second).lanes[2].takes.count, 1)
        release(62)
        assertNothingStuck()
        studio.openSong(second)
        XCTAssertEqual(lane(.harmony).takes.count, 1)
    }

    func testDeletingSongs() throws {
        recordOneNote(60)
        let first = song.id
        studio.newSong()
        recordOneNote(61)
        let second = song.id
        studio.deleteSong(second)
        XCTAssertEqual(song.id, first)
        XCTAssertEqual(state, .stopped)
        store.flush()
        XCTAssertEqual(try library.songs().map(\.id), [first]) // Not written back.
        studio.deleteSong(first)
        XCTAssertEqual(try library.songs(), [])
        XCTAssertEqual(studio.snapshot.songs.count, 1)
        XCTAssertEqual(song.name, "Song 1")
        XCTAssertNotEqual(song.id, first)
    }

    func testAFailedSaveIsShownAndTheTakeIsKeptUntilItWorks() throws {
        var statuses: [SongStore.SaveStatus] = []
        store.onSaveStatus = { statuses.append($0) }
        let songs = folder.appendingPathComponent("Songs")
        try Data().write(to: songs) // A file where the folder should be.
        recordOneNote(60)
        XCTAssertFalse(store.flush())
        studio.saveStatusChanged(try XCTUnwrap(statuses.last))
        XCTAssertNotNil(studio.snapshot.saveProblem)

        try FileManager.default.removeItem(at: songs)
        XCTAssertTrue(store.flush())
        studio.saveStatusChanged(try XCTUnwrap(statuses.last))
        XCTAssertNil(studio.snapshot.saveProblem)
        XCTAssertEqual(try library.load(song.id), song)
    }

    func testAutosaveRunsByItselfAndRetriesAfterAFailure() throws {
        let songs = folder.appendingPathComponent("Auto")
        try Data().write(to: songs)
        let store = SongStore(library: SongLibrary(directory: songs), saveDelay: 0.01, retryDelay: 0.05)
        let failed = expectation(description: "failed"), saved = expectation(description: "saved")
        failed.assertForOverFulfill = false
        store.onSaveStatus = { status in
            if case .failed = status {
                try? FileManager.default.removeItem(at: songs)
                failed.fulfill()
            } else {
                saved.fulfill()
            }
        }
        store.songChanged(song)
        wait(for: [failed, saved], timeout: 5)
        XCTAssertEqual(try store.load(song.id), song)
    }

    func testDamagedSongIsSkippedAndMentioned() throws {
        recordOneNote(60)
        let id = song.id
        studio.prepareToQuit()
        try Data("{}".utf8).write(to: library.directory.appendingPathComponent("\(UUID()).moss"))
        launch()
        XCTAssertEqual(song.id, id)
        guard case .problem? = studio.snapshot.notice?.kind else { return XCTFail("no message") }
    }

    func testMissingSongLeavesTheOpenOneOpen() throws {
        recordOneNote(60)
        let first = song.id
        studio.newSong()
        try FileManager.default.removeItem(at: library.url(for: first))
        let open = song.id
        studio.openSong(first)
        XCTAssertEqual(song.id, open)
        XCTAssertNotNil(studio.snapshot.notice)
    }

    // MARK: - Export

    func testExportPlanPlaysTheLoopFourTimesWithoutMutedLanes() throws {
        XCTAssertNil(studio.exportPlan())
        XCTAssertEqual(studio.snapshot.notice?.kind, .nothingToExport)
        recordOneNote(60)
        studio.selectLane(lane(.bass).id)
        recordOneNote(40)
        studio.setMuted(true, lane: lane(.bass).id)

        let plan = try XCTUnwrap(studio.exportPlan())
        XCTAssertEqual(plan.duration, 64 * 60 / 90, accuracy: 0.001)
        let ons = plan.events.filter(\.isNoteOn)
        XCTAssertEqual(ons.count, 4)
        XCTAssertEqual(plan.events.count, 8)
        XCTAssertTrue(plan.events.allSatisfy { $0.laneIndex == 2 && $0.pitch == 60 })
        XCTAssertEqual(ons[1].time - ons[0].time, 16 * 60 / 90, accuracy: 0.001)
        XCTAssertEqual(ons[0].velocity, 100)
        XCTAssertEqual(
            plan.midiFile,
            MIDIFileExporter.data(for: song, options: .init(includesMutedLanes: false, repeatCount: 4)))
        studio.setBars(8)
        XCTAssertEqual(studio.exportPlan()?.repeatCount, 2)
    }

    func testExportNeverReplacesAFile() throws {
        let first = ExportPlan.freeURL(in: folder, name: "My/Song", fileExtension: "m4a")
        XCTAssertEqual(first.lastPathComponent, "My-Song.m4a")
        try Data().write(to: first)
        XCTAssertEqual(
            ExportPlan.freeURL(in: folder, name: "My/Song", fileExtension: "m4a").lastPathComponent,
            "My-Song 2.m4a")
        XCTAssertEqual(
            ExportPlan.freeURL(in: folder, name: "..", fileExtension: "mid").lastPathComponent, "Moss.mid")
    }

    // MARK: - Drawing

    func testNoteBarsWrapAroundTheLoopEnd() {
        let bars = NoteLayout.bars(
            kind: .harmony,
            notes: [
                Note(pitch: 72, start: 0, length: 4, velocity: 127),
                Note(pitch: 48, start: 15, length: 2, velocity: 64),
                Note(pitch: 60, start: 20, length: 1, velocity: 64), // Hidden, in bar 6.
            ], loopLength: 16)
        XCTAssertEqual(bars.count, 3)
        XCTAssertEqual(bars[0].y, 0)
        XCTAssertEqual(bars[0].width, 0.25)
        XCTAssertEqual(bars[1].x + bars[1].width, 1, accuracy: 0.0001)
        XCTAssertEqual(bars[1].y + bars[1].height, 1, accuracy: 0.0001)
        XCTAssertEqual(bars[2].x, 0)
        XCTAssertEqual(bars[2].width, 1.0 / 16, accuracy: 0.0001)
    }

    func testDrawingRangeStretchesForUnusualNotes() {
        XCTAssertEqual(NoteLayout.pitchRange(kind: .bass, notes: []), 28...52)
        let note = Note(pitch: 90, start: 0, length: 1, velocity: 1)
        XCTAssertEqual(NoteLayout.pitchRange(kind: .bass, notes: [note]), 28...90)

        // Two sets drawn in one strip share one scale.
        let low = Note(pitch: 28, start: 0, length: 1, velocity: 1)
        let together = NoteLayout.bars(kind: .bass, notes: [low, note], loopLength: 16)
        let apart = NoteLayout.bars(kind: .bass, notes: [low], others: [note], loopLength: 16)
        XCTAssertEqual(apart, [together[0]])
    }
}
