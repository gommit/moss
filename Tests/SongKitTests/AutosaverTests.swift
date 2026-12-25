import XCTest
@testable import SongKit

final class AutosaverTests: TemporaryFolderTestCase {
    private var timers: [() -> Void] = []
    private var delays: [TimeInterval] = []
    private var failures: [Song] = []

    private func makeAutosaver() -> Autosaver {
        Autosaver(
            library: library,
            delay: 2,
            schedule: { delay, work in
                self.delays.append(delay)
                self.timers.append(work)
            },
            onError: { song, _ in self.failures.append(song) }
        )
    }

    private func fireTimers() {
        let due = timers
        timers = []
        due.forEach { $0() }
    }

    func testChangesWithinTheDelayBecomeOneSaveOfTheLatest() throws {
        let autosaver = makeAutosaver()
        var song = fullSong()
        for tempo in [100.0, 110, 120] {
            song.setTempo(tempo)
            autosaver.songChanged(song)
        }
        XCTAssertEqual(delays, [2])
        XCTAssertTrue(try library.songs().isEmpty)
        XCTAssertTrue(autosaver.hasUnsavedChanges)
        fireTimers()
        XCTAssertEqual(try library.load(song.id), song)
        XCTAssertFalse(autosaver.hasUnsavedChanges)

        song.setTempo(130)
        autosaver.songChanged(song)
        XCTAssertEqual(delays, [2, 2])
        fireTimers()
        XCTAssertEqual(try library.load(song.id).tempo, 130)
    }

    func testFlushSavesNowAndTheOldTimerStillCoversLaterChanges() throws {
        let autosaver = makeAutosaver()
        var song = fullSong()
        autosaver.songChanged(song)
        XCTAssertTrue(autosaver.flush())
        XCTAssertEqual(try library.load(song.id), song)
        song.rename(to: "Later")
        autosaver.songChanged(song)
        fireTimers()
        XCTAssertEqual(try library.load(song.id).name, "Later")
        XCTAssertTrue(autosaver.flush())
    }

    func testSwitchingSongsSavesBoth() throws {
        let autosaver = makeAutosaver()
        autosaver.songChanged(fullSong(name: "A"))
        autosaver.songChanged(fullSong(name: "B"))
        fireTimers()
        XCTAssertEqual(Set(try library.songs().map(\.name)), ["A", "B"])
    }

    func testPendingSaveOutlivesTheOwner() throws {
        var autosaver: Autosaver? = makeAutosaver()
        autosaver?.songChanged(fullSong())
        autosaver = nil
        fireTimers()
        XCTAssertEqual(try library.songs().count, 1)
    }

    func testErrorsAreReportedAndTheSongIsKeptForRetry() throws {
        try Data().write(to: folder) // A file where the folder should be makes every save fail.
        let autosaver = makeAutosaver()
        let song = fullSong()
        autosaver.songChanged(song)
        fireTimers()
        XCTAssertEqual(failures, [song])
        XCTAssertTrue(autosaver.hasUnsavedChanges)
        XCTAssertFalse(autosaver.flush())
        XCTAssertEqual(failures.count, 2)

        try FileManager.default.removeItem(at: folder)
        XCTAssertTrue(autosaver.flush())
        XCTAssertEqual(try library.load(song.id), song)
    }

    func testDiscardedSongIsNotWrittenBack() throws {
        let autosaver = makeAutosaver()
        let song = fullSong()
        try library.save(song)
        autosaver.songChanged(song)
        autosaver.discard(song.id)
        try library.delete(song.id)
        fireTimers()
        XCTAssertTrue(try library.songs().isEmpty)
    }

    func testDefaultSchedulerFires() {
        let fired = expectation(description: "fired")
        Autosaver.mainQueue(0) { fired.fulfill() }
        wait(for: [fired], timeout: 5)
    }
}
