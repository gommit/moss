import SongKit
import XCTest
@testable import LoopKit

final class TransportTests: XCTestCase {
    private var transport = Transport(selectedLane: laneA, loopLength: 16)

    override func setUp() { transport = Transport(selectedLane: laneA, loopLength: 16) }

    private func tap(_ pitch: UInt8, _ from: Beats, _ to: Beats) {
        transport.noteOn(pitch: pitch, velocity: 100, at: from)
        transport.noteOff(pitch: pitch, at: to)
    }

    private func startRecordingFromStopped() {
        _ = transport.handle(.record, at: 0)
        _ = transport.advance(to: 0)
    }

    func testRecordFromStoppedCountsInThenRecords() {
        XCTAssertEqual(transport.handle(.record, at: 99), [.startClock(atBeat: -4)])
        XCTAssertEqual(transport.state, .countIn(lane: laneA))
        XCTAssertEqual(transport.advance(to: -0.01), [])
        XCTAssertNil(transport.recordingLane)
        XCTAssertEqual(transport.advance(to: 0.02), [.recordingStarted(lane: laneA)])
        XCTAssertEqual(transport.state, .recording(lane: laneA))
        XCTAssertEqual(transport.advance(to: 0.04), [])
    }

    func testCountInFollowsBeatsPerBar() {
        transport.beatsPerBar = 3
        XCTAssertEqual(transport.handle(.record, at: 0), [.startClock(atBeat: -3)])
    }

    func testRecordAgainEndsTakeAndKeepsPlaying() {
        startRecordingFromStopped()
        tap(60, 1, 2)
        XCTAssertEqual(
            transport.handle(.record, at: 16), [.takeFinished(lane: laneA, notes: [note(60, 1, 1)])])
        XCTAssertEqual(transport.state, .playing)
        XCTAssertNil(transport.recorder)
    }

    func testOverdubStartsAtOnce() {
        XCTAssertEqual(transport.handle(.play, at: 0), [.startClock(atBeat: 0)])
        XCTAssertEqual(transport.handle(.record, at: 17.3), [.recordingStarted(lane: laneA)])
        tap(64, 17.5, 18)
        XCTAssertEqual(
            transport.handle(.record, at: 20), [.takeFinished(lane: laneA, notes: [note(64, 1.5, 0.5)])])
    }

    func testEachOverdubIsItsOwnTake() {
        startRecordingFromStopped()
        tap(60, 1, 2)
        _ = transport.handle(.record, at: 4)
        _ = transport.handle(.record, at: 5)
        tap(62, 6, 7)
        XCTAssertEqual(
            transport.handle(.record, at: 8), [.takeFinished(lane: laneA, notes: [note(62, 6, 1)])])
    }

    func testStopDeliversTakeIncludingHeldNotes() {
        startRecordingFromStopped()
        transport.noteOn(pitch: 60, velocity: 100, at: 3)
        XCTAssertEqual(
            transport.handle(.stop, at: 5),
            [.takeFinished(lane: laneA, notes: [note(60, 3, 2)]), .stopClock])
        XCTAssertEqual(transport.state, .stopped)
    }

    func testStopFromPlaying() {
        _ = transport.handle(.play, at: 0)
        XCTAssertEqual(transport.handle(.stop, at: 5), [.stopClock])
        XCTAssertEqual(transport.handle(.stop, at: 5), [])
    }

    func testSwitchingLaneMidRecordDeliversToOldLane() {
        startRecordingFromStopped()
        transport.noteOn(pitch: 60, velocity: 100, at: 3)
        XCTAssertEqual(
            transport.handle(.selectLane(laneB), at: 4),
            [.takeFinished(lane: laneA, notes: [note(60, 3, 1)])])
        XCTAssertEqual(transport.state, .playing)
        XCTAssertEqual(transport.selectedLane, laneB)
        XCTAssertEqual(transport.handle(.record, at: 5), [.recordingStarted(lane: laneB)])
    }

    func testReselectingSameLaneKeepsRecording() {
        startRecordingFromStopped()
        XCTAssertEqual(transport.handle(.selectLane(laneA), at: 1), [])
        XCTAssertEqual(transport.state, .recording(lane: laneA))
    }

    func testSwitchingLaneDuringCountInMovesTheTake() {
        _ = transport.handle(.record, at: 0)
        XCTAssertEqual(transport.handle(.selectLane(laneB), at: -2), [])
        tap(60, -0.1, 0.4)
        XCTAssertEqual(transport.advance(to: 0.5), [.recordingStarted(lane: laneB)])
        guard case .takeFinished(let lane, let notes)? = transport.handle(.stop, at: 1).first else {
            return XCTFail("take lost")
        }
        XCTAssertEqual(lane, laneB)
        XCTAssertEqual(notes.map(\.start), [0])
    }

    func testSelectLaneWhileStoppedOrPlaying() {
        XCTAssertEqual(transport.handle(.selectLane(laneB), at: 0), [])
        XCTAssertEqual(transport.state, .stopped)
        _ = transport.handle(.play, at: 0)
        XCTAssertEqual(transport.handle(.selectLane(laneA), at: 2), [])
        XCTAssertEqual(transport.state, .playing)
    }

    func testDoublePressDuringCountInIsHarmless() {
        _ = transport.handle(.record, at: 0)
        XCTAssertEqual(transport.handle(.record, at: -3.9), [])
        XCTAssertEqual(transport.handle(.play, at: -3.8), [])
        XCTAssertEqual(transport.state, .countIn(lane: laneA))
    }

    func testStopDuringCountIn() {
        _ = transport.handle(.record, at: 0)
        XCTAssertEqual(transport.handle(.stop, at: -2), [.stopClock])
        XCTAssertEqual(transport.state, .stopped)
        XCTAssertNil(transport.recorder)
    }

    func testStopAfterDownbeatWithoutAdvanceStillDelivers() {
        _ = transport.handle(.record, at: 0)
        tap(60, 0.5, 1)
        XCTAssertEqual(
            transport.handle(.stop, at: 2),
            [
                .recordingStarted(lane: laneA),
                .takeFinished(lane: laneA, notes: [note(60, 0.5, 0.5)]), .stopClock,
            ])
    }

    func testEmptyTakeIsReported() {
        startRecordingFromStopped()
        XCTAssertEqual(transport.handle(.record, at: 16), [.takeWasEmpty(lane: laneA)])
    }

    func testNotesOutsideRecordingAreNotCaptured() {
        XCTAssertFalse(transport.noteOn(pitch: 60, velocity: 100, at: 0))
        _ = transport.handle(.play, at: 0)
        XCTAssertFalse(transport.noteOn(pitch: 60, velocity: 100, at: 1))
        _ = transport.handle(.record, at: 2)
        XCTAssertTrue(transport.noteOff(pitch: 60, at: 3))
        XCTAssertEqual(transport.handle(.record, at: 4), [.takeWasEmpty(lane: laneA)])
    }

    func testLoopLengthChangeWhileRecording() {
        startRecordingFromStopped()
        tap(60, 20, 21)
        transport.loopLength = 32
        XCTAssertEqual(
            transport.handle(.stop, at: 22).first,
            .takeFinished(lane: laneA, notes: [note(60, 20, 1)]))
    }

    /// Whatever buttons are mashed, every completed note reaches exactly one take.
    func testRandomCommandsNeverLoseNotes() {
        var rng = SeededGenerator(seed: 7)
        var beat: Beats = 0
        var captured: [UInt8] = []
        var delivered: [UInt8] = []
        var pitch: UInt8 = 0
        func collect(_ effects: [Transport.Effect]) {
            for effect in effects {
                switch effect {
                case .startClock(let start): beat = start
                case .takeFinished(_, let notes):
                    XCTAssertFalse(notes.isEmpty)
                    delivered += notes.map(\.pitch).sorted()
                default: break
                }
            }
        }
        for _ in 0..<20_000 {
            beat += .random(in: 0..<0.7, using: &rng)
            collect(transport.advance(to: beat))
            switch Int.random(in: 0..<12, using: &rng) {
            case 0, 1: collect(transport.handle(.record, at: beat))
            case 2: collect(transport.handle(.stop, at: beat))
            case 3: collect(transport.handle(.play, at: beat))
            case 4: collect(transport.handle(.selectLane(Bool.random(using: &rng) ? laneA : laneB), at: beat))
            default:
                pitch = (pitch + 1) % 128
                let taken = transport.noteOn(pitch: pitch, velocity: 100, at: beat)
                if taken && beat >= 0 { captured.append(pitch) }
                if taken && beat < 0 {
                    // Count-in noodling, checked in TakeRecorderTests: release before the downbeat window.
                    transport.noteOff(pitch: pitch, at: min(beat, -1))
                    if beat >= -0.125 { captured.append(pitch) }
                }
            }
        }
        collect(transport.handle(.stop, at: beat))
        XCTAssertGreaterThan(captured.count, 1_000)
        // Within one take equal starts may reorder pitches, so compare totals per pitch.
        let count = { (p: [UInt8]) in Dictionary(p.map { ($0, 1) }, uniquingKeysWith: +) }
        XCTAssertEqual(count(captured), count(delivered))
    }
}
