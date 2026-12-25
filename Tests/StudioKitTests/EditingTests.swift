import SongKit
import XCTest
@testable import StudioKit

final class EditingTests: StudioTestCase {
    func testUndoRemovesTheLastTakeAndNothingElse() {
        recordOneNote(60)
        studio.selectLane(lane(.bass).id)
        recordOneNote(40)
        studio.undo()
        XCTAssertEqual(state, .playing)
        XCTAssertEqual(lane(.bass).takes, [])
        XCTAssertEqual(lane(.harmony).takes.count, 1)
        studio.undo()
        XCTAssertFalse(studio.snapshot.canUndo)
        studio.undo() // Harmless.
        output.events = []
        advance(beats: 16)
        XCTAssertEqual(scheduledStarts(lane(.harmony), 60), [])
    }

    func testUndoWhileRecordingDropsTheTakeInProgress() {
        recordOneNote(60)
        studio.record()
        play(65)
        studio.undo()
        XCTAssertEqual(state, .playing)
        XCTAssertEqual(lane(.harmony).notes.map(\.pitch), [60])
    }

    func testUndoWhileRecordingNothingYetRemovesTheTakeBeforeAndGoesOnRecording() {
        recordOneNote(60)
        studio.record()
        studio.undo()
        XCTAssertTrue(studio.snapshot.isRecording)
        XCTAssertEqual(lane(.harmony).takes, [])
    }

    func testClearThenUndoBringsTheLaneBack() throws {
        recordOneNote(60)
        recordOneNote(62)
        let before = lane(.harmony).takes
        studio.clearLane(lane(.harmony).id)
        XCTAssertEqual(lane(.harmony).takes, [])
        XCTAssertTrue(studio.snapshot.canUndo)
        studio.undo()
        XCTAssertEqual(lane(.harmony).takes, before)
        XCTAssertEqual(try savedSong(), song)
        studio.undo()
        XCTAssertEqual(lane(.harmony).takes, [before[0]])
    }

    func testUndoGoesBackInOrderThroughClearsAndTakes() {
        recordOneNote(60)
        studio.clearLane(lane(.harmony).id)
        recordOneNote(62)
        studio.undo()
        XCTAssertEqual(lane(.harmony).takes, [])
        studio.undo()
        XCTAssertEqual(lane(.harmony).notes.map(\.pitch), [60])
        studio.undo()
        XCTAssertEqual(lane(.harmony).takes, [])
        XCTAssertFalse(studio.snapshot.canUndo)
    }

    func testMuteSilencesTheLoopButNotTheKeys() {
        recordOneNote(60)
        studio.setMuted(true, lane: lane(.harmony).id)
        output.events = []
        advance(beats: 16)
        XCTAssertEqual(scheduledStarts(lane(.harmony), 60), [])
        press(72)
        XCTAssertEqual(output.events.last, .on(lane(.harmony).id, 72, at: nil))
        studio.setMuted(false, lane: lane(.harmony).id)
        advance(beats: 16)
        XCTAssertEqual(scheduledStarts(lane(.harmony), 60).count, 1)
    }

    func testMutingWhileANoteSoundsEndsIt() {
        recordFromStopped()
        play(60, beats: 4)
        studio.record()
        advance(beats: 14) // Two beats into the note, on the next pass.
        XCTAssertEqual(output.stuck.count, 1)
        studio.setMuted(true, lane: lane(.harmony).id)
        advance(beats: 0.1)
        assertNothingStuck()
    }

    func testVolumeAndSoundReachTheOutputAndTheFile() throws {
        studio.setVolume(0.3, lane: lane(.bass).id)
        studio.setSound("bass-synth", lane: lane(.bass).id)
        XCTAssertEqual(output.lanes[1].volume, 0.3)
        XCTAssertEqual(output.lanes[1].soundID, "bass-synth")
        XCTAssertEqual(studio.snapshot.selectedLaneID, lane(.bass).id) // Ready to try it.
        XCTAssertEqual(try savedSong().lanes[1].soundID, "bass-synth")
    }

    func testPickingASoundDoesNotEndARecording() {
        recordFromStopped()
        studio.setSound("flute", lane: lane(.melody).id)
        XCTAssertEqual(state, .recording(lane: lane(.harmony).id))
    }

    func testShorterLoopHidesButKeepsTheEnd() {
        studio.setBars(8)
        recordFromStopped()
        play(60)
        advance(beats: 19.5)
        play(72) // Beat 20, in bar 6.
        studio.record()
        studio.setBars(4)
        output.events = []
        advance(beats: 16)
        XCTAssertEqual(scheduledStarts(lane(.harmony), 60).count, 1)
        XCTAssertEqual(scheduledStarts(lane(.harmony), 72), [])
        XCTAssertLessThan(studio.playhead.loopBeat, 16)
        studio.setBars(8)
        output.events = []
        advance(beats: 32)
        XCTAssertEqual(scheduledStarts(lane(.harmony), 72).count, 1)
    }

    func testTempoChangeKeepsThePlaceAndTheNotes() {
        recordOneNote(60)
        let before = studio.playhead.loopBeat
        studio.setTempo(180)
        advance(samples: 800)
        XCTAssertEqual(studio.playhead.loopBeat, before, accuracy: 0.1)
        advance(samples: samplesPerBeat) // Two beats at the new tempo.
        XCTAssertEqual(studio.playhead.loopBeat, before + 2, accuracy: 0.1)
        XCTAssertEqual(lane(.harmony).notes[0].start, 1, accuracy: 0.02)
        XCTAssertEqual(song.tempo, 180)
        advance(samples: 8 * samplesPerBeat)
        XCTAssertEqual(scheduledStarts(lane(.harmony), 60).count, 1)
    }

    func testDraggingTheTempoWhilePlayingNeverRepeatsOrSkipsClicks() {
        studio.play()
        for step in 0..<200 {
            studio.setTempo(60 + Double(step % 100))
            advance(samples: 1_000)
        }
        let times = output.events.compactMap { event -> Int64? in
            if case .click(_, let at) = event { return at } else { return nil }
        }
        XCTAssertEqual(times, times.sorted())
        XCTAssertEqual(times.count, Int(studio.currentBeat() + 0.05) + 1)
    }

    func testExtraLaneCanBeAddedRemovedAndBroughtBack() {
        studio.addLane(.melody)
        XCTAssertEqual(song.lanes.count, 5)
        let extra = song.lanes[4].id
        XCTAssertEqual(studio.snapshot.selectedLaneID, extra)
        XCTAssertEqual(output.lanes.count, 5)
        recordFromStopped()
        press(70)
        advance(beats: 1)
        studio.removeLane(extra) // Mid-take, with a key down.
        XCTAssertEqual(song.lanes.count, 4)
        XCTAssertEqual(state, .playing)
        studio.stop()
        assertNothingStuck()
        studio.undo()
        XCTAssertEqual(song.lanes.last?.takes.count, 1)
        XCTAssertEqual(output.lanes.count, 5)
    }

    func testTheFourPartsCannotBeRemoved() {
        XCTAssertFalse(studio.snapshot.canRemoveLane(lane(.bass).id))
        studio.removeLane(lane(.bass).id)
        XCTAssertEqual(song.lanes.count, 4)
    }

    func testLaneLimit() {
        for _ in 0..<10 { studio.addLane(.bass) }
        XCTAssertEqual(song.lanes.count, Studio.maximumLanes)
    }
}
