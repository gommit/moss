import LoopKit
import SongKit
import XCTest
@testable import StudioKit

final class RecordingTests: StudioTestCase {
    func testOpensReadyToPlayThePiano() {
        XCTAssertEqual(studio.snapshot.selectedLaneID, lane(.harmony).id)
        XCTAssertEqual(output.lanes.map(\.kind), [.beats, .bass, .harmony, .melody])
        press(60)
        XCTAssertEqual(output.events, [.on(lane(.harmony).id, 60, at: nil)])
        release(60)
        XCTAssertEqual(output.events.last, .off(lane(.harmony).id, 60, at: nil))
        XCTAssertEqual(state, .stopped)
        XCTAssertFalse(studio.snapshot.canUndo)
    }

    func testRecordCountsInThenRecordsSavesAndLoopsTheTake() throws {
        var countIn: [Int] = []
        studio.onPlayhead = { if let left = $0.countIn, countIn.last != left { countIn.append(left) } }
        studio.record()
        XCTAssertEqual(state, .countIn(lane: lane(.harmony).id))
        advance(samples: 4 * samplesPerBeat + lookahead + 144)
        XCTAssertEqual(countIn, [4, 3, 2, 1])
        XCTAssertEqual(state, .recording(lane: lane(.harmony).id))
        XCTAssertEqual(output.clicks, 5) // Count-in and the downbeat.

        advance(beats: 1)
        press(64)
        advance(beats: 0.5)
        XCTAssertEqual(studio.playhead.liveNotes.count, 1) // Drawn while still held.
        XCTAssertEqual(studio.playhead.liveNotes[0].length, 0.5, accuracy: 0.03)
        release(64)
        XCTAssertTrue(studio.snapshot.canUndo)
        advance(beats: 0.5)
        studio.record()

        XCTAssertEqual(state, .playing)
        let note = try XCTUnwrap(lane(.harmony).notes.first)
        XCTAssertEqual(note.start, 1, accuracy: 0.01)
        XCTAssertEqual(note.length, 0.5, accuracy: 0.01)
        XCTAssertEqual(note.velocity, 100)
        XCTAssertEqual(try savedSong(), song)

        XCTAssertEqual(scheduledStarts(lane(.harmony), 64), [])
        let playedAt = output.now! - samplesPerBeat
        advance(beats: 16)
        let starts = scheduledStarts(lane(.harmony), 64)
        XCTAssertEqual(starts.count, 1)
        XCTAssertEqual(Double(starts[0]), Double(playedAt + 16 * samplesPerBeat), accuracy: 200)
        studio.stop()
        assertNothingStuck()
    }

    func testNotesUseTheTimeTheyWerePlayedNotTheTimeTheyArrived() {
        recordFromStopped()
        advance(beats: 2)
        send([0x90, 60, 90], ago: 3_200) // A tenth of a beat late.
        advance(beats: 1)
        release(60)
        studio.record()
        XCTAssertEqual(lane(.harmony).notes[0].start, 1.9, accuracy: 0.01)
    }

    func testNoteJustBeforeTheDownbeatBelongsToTheTake() {
        studio.record()
        advance(beats: 3.98)
        play(60)
        studio.record()
        XCTAssertEqual(lane(.harmony).notes.map(\.start), [0])
    }

    func testTakeLoopsBackWhileStillRecording() {
        recordFromStopped()
        play(60)
        advance(beats: 16)
        XCTAssertEqual(scheduledStarts(lane(.harmony), 60).count, 1)
        XCTAssertTrue(studio.snapshot.isRecording)
    }

    func testOverdubAddsASecondTakeAtOnce() {
        recordOneNote(60)
        studio.record()
        XCTAssertEqual(state, .recording(lane: lane(.harmony).id)) // No second count-in.
        play(67)
        studio.record()
        XCTAssertEqual(lane(.harmony).takes.count, 2)
        output.events = []
        advance(beats: 16)
        XCTAssertEqual(scheduledStarts(lane(.harmony), 60).count, 1)
        XCTAssertEqual(scheduledStarts(lane(.harmony), 67).count, 1)
    }

    func testChangingLaneWhileRecordingKeepsTheTakeAndTheLoop() {
        recordFromStopped()
        press(60)
        advance(beats: 1)
        studio.selectLane(lane(.melody).id)
        XCTAssertEqual(state, .playing)
        XCTAssertEqual(lane(.harmony).notes.count, 1)
        release(60) // Still ends on the lane it began on.
        XCTAssertEqual(output.events.last, .off(lane(.harmony).id, 60, at: nil))
        press(72)
        XCTAssertEqual(output.events.last, .on(lane(.melody).id, 72, at: nil))
    }

    func testChangingLaneDuringTheCountInMovesTheTake() {
        studio.record()
        advance(beats: 3.95)
        press(60) // On the piano, just before the downbeat.
        studio.selectLane(lane(.bass).id)
        advance(beats: 0.2)
        release(60)
        advance(beats: 1)
        studio.record()
        XCTAssertEqual(lane(.bass).takes.count, 1)
        // The release was noticed although it came from the other lane.
        XCTAssertEqual(lane(.bass).notes[0].length, 0.2, accuracy: 0.05)
    }

    func testStopAndQuitWhileRecordingKeepTheTake() throws {
        recordFromStopped()
        press(60)
        advance(beats: 1)
        studio.playStop()
        XCTAssertEqual(state, .stopped)
        XCTAssertEqual(lane(.harmony).takes.count, 1)
        assertNothingStuck()
        XCTAssertEqual(studio.playhead, StudioPlayhead())
        release(60)

        recordFromStopped()
        press(62)
        advance(beats: 1)
        XCTAssertTrue(studio.prepareToQuit())
        XCTAssertEqual(try library.load(song.id).lanes[2].takes.count, 2)
    }

    func testEmptyRecordingGivesAHint() {
        recordFromStopped()
        advance(beats: 2)
        studio.record()
        XCTAssertEqual(studio.snapshot.notice?.kind, .noNotesHeard)
        XCTAssertFalse(studio.snapshot.canUndo)
        studio.dismissNotice(studio.snapshot.notice!.id)
        XCTAssertNil(studio.snapshot.notice)
    }

    func testRecordAndPlayWithoutSoundSaySo() {
        output.now = nil
        studio.record()
        XCTAssertEqual(state, .stopped)
        XCTAssertEqual(studio.snapshot.notice?.kind, .soundNotReady)
        let first = studio.snapshot.notice?.id
        studio.playStop()
        XCTAssertEqual(state, .stopped)
        XCTAssertNotEqual(studio.snapshot.notice?.id, first)
    }

    func testLaneRecordButtonMovesThereFirst() {
        recordFromStopped()
        play(60)
        studio.record(on: lane(.bass).id)
        XCTAssertEqual(lane(.harmony).takes.count, 1)
        XCTAssertEqual(state, .recording(lane: lane(.bass).id))
        play(40)
        studio.record(on: lane(.bass).id)
        XCTAssertEqual(state, .playing)
        XCTAssertEqual(lane(.bass).takes.count, 1)
    }

    func testRecordingUnmutesTheLane() {
        studio.setMuted(true, lane: lane(.harmony).id)
        studio.record()
        XCTAssertFalse(lane(.harmony).isMuted)
        studio.stop()
        studio.setMuted(true, lane: lane(.bass).id)
        studio.record()
        studio.selectLane(lane(.bass).id)
        XCTAssertFalse(lane(.bass).isMuted)
    }

    func testThePedalIsRecordedAsLongerNotes() {
        recordFromStopped()
        send([0xB0, 64, 127])
        play(60, beats: 0.25)
        advance(beats: 1.75)
        send([0xB0, 64, 0])
        advance(beats: 1)
        studio.record()
        XCTAssertEqual(lane(.harmony).notes[0].length, 2, accuracy: 0.02)
        XCTAssertTrue(output.events.contains(.cc(lane(.harmony).id, 64, 127)))
    }

    func testMetronomeCanBeTurnedOffButTheCountInAlwaysClicks() {
        studio.setMetronome(false)
        recordFromStopped()
        advance(beats: 4)
        XCTAssertEqual(output.clicks, 4)
        XCTAssertEqual(output.events.first, .click(accent: true, at: output.events.first.flatMap {
            if case .click(_, let at) = $0 { return at } else { return nil }
        }))
    }
}
