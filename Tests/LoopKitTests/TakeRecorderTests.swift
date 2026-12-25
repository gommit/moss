import SongKit
import XCTest
@testable import LoopKit

final class TakeRecorderTests: XCTestCase {
    private var recorder = TakeRecorder(loopLength: 16)

    override func setUp() { recorder = TakeRecorder(loopLength: 16) }

    private func play(_ pitch: UInt8, _ from: Beats, _ to: Beats, _ velocity: UInt8 = 100) {
        recorder.noteOn(pitch: pitch, velocity: velocity, at: from)
        recorder.noteOff(pitch: pitch, at: to)
    }

    func testStoresRawTiming() {
        play(60, 1.0371, 1.5129, 77)
        let notes = recorder.finish(at: 4)
        XCTAssertEqual(notes, [note(60, 1.0371, 1.5129 - 1.0371, 77)])
    }

    func testLaterPassesWrap() {
        play(60, 33.5, 34)
        XCTAssertEqual(recorder.finish(at: 40), [note(60, 1.5, 0.5)])
    }

    func testHeldAcrossLoopEndKeepsLength() {
        play(60, 15, 18)
        XCTAssertEqual(recorder.finish(at: 20), [note(60, 15, 3)])
    }

    func testHeldLongerThanLoopKeepsLength() {
        play(60, 1, 21)
        XCTAssertEqual(recorder.finish(at: 22), [note(60, 1, 20)])
    }

    func testStillHeldAtEndIsClosedThere() {
        recorder.noteOn(pitch: 60, velocity: 90, at: 2)
        recorder.noteOn(pitch: 64, velocity: 91, at: 2.5)
        XCTAssertEqual(recorder.finish(at: 5), [note(60, 2, 3, 90), note(64, 2.5, 2.5, 91)])
    }

    func testEarlyNoteSnapsToDownbeatWithItsLength() {
        play(60, -0.125, 0.875)
        play(62, -0.05, -0.01)
        let notes = recorder.finish(at: 4)
        XCTAssertEqual(notes.map(\.start), [0, 0])
        XCTAssertEqual(notes[0].length, 1)
        XCTAssertEqual(notes[1].length, 0.04, accuracy: 1e-12)
    }

    func testCountInNoodlingIsLeftOut() {
        play(60, -3, -2)
        play(60, -0.5, -0.1)
        play(60, -0.5, 0.05)
        XCTAssertEqual(recorder.finish(at: 4), [])
    }

    func testNoteStruckEarlyButHeldIntoTheLoopIsKept() {
        play(60, -0.5, 2)
        XCTAssertEqual(recorder.finish(at: 4), [note(60, 0, 2)])
    }

    func testEarlyNoteInLaterPassIsNotSnapped() {
        play(60, 15.95, 16.5)
        XCTAssertEqual(recorder.finish(at: 17)[0].start, 15.95, accuracy: 1e-12)
    }

    func testDuplicateNoteOnEndsFirstNote() {
        recorder.noteOn(pitch: 60, velocity: 90, at: 1)
        recorder.noteOn(pitch: 60, velocity: 80, at: 2)
        recorder.noteOff(pitch: 60, at: 4)
        XCTAssertEqual(recorder.finish(at: 5), [note(60, 1, 1, 90), note(60, 2, 2, 80)])
    }

    func testStrayNoteOffIsIgnored() {
        recorder.noteOff(pitch: 60, at: 1)
        XCTAssertEqual(recorder.finish(at: 2), [])
    }

    func testMinimumLength() {
        play(60, 1, 1)
        play(61, 2, 1.9) // stamps out of order
        recorder.noteOn(pitch: 62, velocity: 100, at: 4)
        let notes = recorder.finish(at: 4)
        XCTAssertEqual(notes.map(\.length), Array(repeating: TakeRecorder.defaultMinimumLength, count: 3))
    }

    func testVelocityZeroIsNoteOff() {
        recorder.noteOn(pitch: 60, velocity: 100, at: 1)
        recorder.noteOn(pitch: 60, velocity: 0, at: 2)
        recorder.noteOn(pitch: 61, velocity: 0, at: 3)
        XCTAssertEqual(recorder.finish(at: 4), [note(60, 1, 1)])
    }

    func testFinishEmptiesAndOrdersByTimePlayed() {
        recorder.noteOn(pitch: 40, velocity: 100, at: 1)
        play(60, 17, 17.5)
        XCTAssertEqual(recorder.finish(at: 18).map(\.pitch), [40, 60])
        XCTAssertEqual(recorder.finish(at: 19), [])
    }

    func testLiveNotesAndSnapshot() {
        play(60, 17, 18)
        recorder.noteOn(pitch: 62, velocity: 100, at: 18)
        XCTAssertEqual(recorder.liveNotes, [LiveNote(note: note(60, 1, 1), playedAt: 17)])
        XCTAssertEqual(recorder.notes(endingAt: 19), [note(60, 1, 1), note(62, 2, 1)])
        XCTAssertEqual(recorder.finish(at: 20).last, note(62, 2, 2))
    }

    func testLoopLengthChangeMidTakeRewraps() {
        play(60, 20, 21)
        recorder.loopLength = 32
        XCTAssertEqual(recorder.notes(endingAt: 22), [note(60, 20, 1)])
    }

    func testStartsAlwaysInsideLoop() {
        var rng = SeededGenerator(seed: 3)
        for _ in 0..<5_000 {
            let start = Beats.random(in: 0..<500, using: &rng)
            play(60, start, start + .random(in: 0..<3, using: &rng))
        }
        let notes = recorder.finish(at: 600)
        XCTAssertEqual(notes.count, 5_000)
        XCTAssertTrue(notes.allSatisfy { (0..<16).contains($0.start) && $0.length > 0 })
    }
}
