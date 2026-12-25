import SongKit
import XCTest
@testable import LoopKit

final class LoopClockTests: XCTestCase {
    /// 120 bpm at 48 kHz: 24 000 frames a beat.
    private func clock(start: Int64 = 1_000, startBeat: Beats = 0, tempo: Double = 120) -> LoopClock {
        LoopClock(tempo: tempo, loopLength: 16, sampleRate: 48_000, startSample: start, startBeat: startBeat)
    }

    func testStartIsBeatZero() {
        let p = clock().position(atSample: 1_000)
        XCTAssertEqual(p, LoopPosition(absoluteBeat: 0, loopBeat: 0, iteration: 0, bar: 0, beat: 0))
        XCTAssertFalse(p.isCountIn)
    }

    func testWrapsAndCountsPasses() {
        let p = clock().position(atSample: 1_000 + 24_000 * 37 + 12_000)
        XCTAssertEqual(p.absoluteBeat, 37.5)
        XCTAssertEqual(p.loopBeat, 5.5)
        XCTAssertEqual(p.iteration, 2)
        XCTAssertEqual(p.bar, 1)
        XCTAssertEqual(p.beat, 1)
    }

    func testLoopSeamBelongsToNextPass() {
        let c = clock()
        XCTAssertEqual(c.position(atSample: 1_000 + 24_000 * 16).iteration, 1)
        XCTAssertEqual(c.position(atSample: 1_000 + 24_000 * 16).loopBeat, 0)
        XCTAssertEqual(c.position(atSample: 1_000 + 24_000 * 16 - 1).iteration, 0)
        XCTAssertEqual(c.position(atSample: 1_000 + 24_000 * 16 - 1).bar, 3)
    }

    func testCountInRegion() {
        let c = clock(startBeat: -4)
        let first = c.position(atSample: 1_000)
        XCTAssertTrue(first.isCountIn)
        XCTAssertEqual([first.bar, first.beat, first.iteration], [-1, 0, -1])
        XCTAssertEqual(c.position(atSample: 1_000 + 24_000 * 3).beat, 3)
        XCTAssertEqual(c.position(atSample: 1_000 + 24_000 * 4).absoluteBeat, 0)
        XCTAssertEqual(c.sample(atBeat: 0), 1_000 + 24_000 * 4)
    }

    func testTinyNegativeBeatNeverReachesLoopLength() {
        let p = clock().position(atBeat: -1e-18)
        XCTAssertLessThan(p.loopBeat, 16)
        XCTAssertGreaterThanOrEqual(p.loopBeat, 0)
        XCTAssertLessThan(p.beat, 4)
    }

    func testThreeFour() {
        let c = LoopClock(tempo: 60, loopLength: 12, beatsPerBar: 3, sampleRate: 100, startSample: 0)
        let p = c.position(atSample: 700)
        XCTAssertEqual([p.bar, p.beat], [2, 1])
    }

    func testInverse() {
        let c = clock()
        XCTAssertEqual(c.sample(ofLoopBeat: 2.5, iteration: 3), 1_000 + Int64(24_000 * 50.5))
        XCTAssertEqual(c.sample(ofLoopBeat: 0, iteration: 0), 1_000)
    }

    func testRandomRoundTripWithTempoChanges() {
        var rng = SeededGenerator(seed: 1)
        var c = LoopClock(tempo: 93.7, loopLength: 32, sampleRate: 44_100, startSample: 0, startBeat: -4)
        var at: Int64 = 0
        for _ in 0..<40 {
            at += Int64.random(in: 1...400_000, using: &rng)
            c.setTempo(.random(in: 50...200, using: &rng), atSample: at)
        }
        var previous = -Beats.infinity
        for sample in stride(from: Int64(0), to: at + 1_000_000, by: 7_919) {
            let beat = c.absoluteBeat(atSample: sample)
            XCTAssertGreaterThan(beat, previous)
            previous = beat
            XCTAssertEqual(c.sample(atBeat: beat), sample)
            let p = c.position(atSample: sample)
            XCTAssertEqual(c.sample(ofLoopBeat: p.loopBeat, iteration: p.iteration), sample)
        }
    }

    func testTempoChangeKeepsPositionAndChangesRate() {
        var c = clock(start: 0)
        let s = Int64(24_000 * 21 + 777)
        let before = c.position(atSample: s)
        c.setTempo(60, atSample: s)
        XCTAssertEqual(c.position(atSample: s), before)
        XCTAssertEqual(c.tempo, 60)
        XCTAssertEqual(c.absoluteBeat(atSample: s + 48_000), before.absoluteBeat + 1, accuracy: 1e-9)
    }

    func testTimesBeforeTempoChangeKeepOldTempo() {
        var c = clock(start: 0)
        c.setTempo(60, atSample: 48_000)
        XCTAssertEqual(c.absoluteBeat(atSample: 24_000), 1)
        XCTAssertEqual(c.sample(atBeat: 1), 24_000)
    }

    func testRepeatedChangeAtSameOrEarlierSampleReplaces() {
        var c = clock(start: 0)
        c.setTempo(60, atSample: 48_000)
        c.setTempo(240, atSample: 48_000)
        XCTAssertEqual(c.absoluteBeat(atSample: 96_000), 6)
        c.setTempo(60, atSample: 24_000)
        XCTAssertEqual(c.absoluteBeat(atSample: 72_000), 2)
    }

    func testManyTempoChangesStayContinuous() {
        var c = clock(start: 0)
        for i in 1...10_000 {
            let s = Int64(i) * 480
            let before = c.absoluteBeat(atSample: s)
            c.setTempo(60 + Double(i % 120), atSample: s)
            XCTAssertEqual(c.absoluteBeat(atSample: s), before)
        }
        let s = Int64(10_000 * 480)
        XCTAssertEqual(c.sample(atBeat: c.absoluteBeat(atSample: s)), s)
    }

    func testNonsenseTempoIsClamped() {
        var c = clock(start: 0)
        c.setTempo(0, atSample: 0)
        XCTAssertGreaterThan(c.tempo, 0)
    }

    func testLoopLengthChangeKeepsAbsoluteBeatAndBarAlignment() {
        var c = clock(start: 0)
        c.loopLength = 32
        let p = c.position(atSample: 24_000 * 21)
        XCTAssertEqual(p.absoluteBeat, 21)
        XCTAssertEqual(p.loopBeat, 21)
        XCTAssertEqual(p.beat, 1)
    }
}
