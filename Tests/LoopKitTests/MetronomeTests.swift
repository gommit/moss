import SongKit
import XCTest
@testable import LoopKit

final class MetronomeTests: XCTestCase {
    func testCountInClicksWithAccentThenSilence() {
        let clicks = Metronome().clicks(from: -4, to: 8)
        XCTAssertEqual(clicks.map(\.beat), [-4, -3, -2, -1])
        XCTAssertEqual(clicks.map(\.isAccented), [true, false, false, false])
    }

    func testClicksDuringPlayback() {
        let clicks = Metronome(clicksDuringPlayback: true).clicks(from: -1, to: 5)
        XCTAssertEqual(clicks.map(\.beat), [-1, 0, 1, 2, 3, 4])
        XCTAssertEqual(clicks.filter(\.isAccented).map(\.beat), [0, 4])
    }

    func testHalfOpen() {
        let m = Metronome(clicksDuringPlayback: true)
        XCTAssertEqual(m.clicks(from: 1, to: 2).map(\.beat), [1])
        XCTAssertEqual(m.clicks(from: 1.01, to: 2), [])
        XCTAssertEqual(m.clicks(from: -0.5, to: 0), [])
    }

    func testThreeFour() {
        let clicks = Metronome(beatsPerBar: 3).clicks(from: -3, to: 0)
        XCTAssertEqual(clicks.map(\.isAccented), [true, false, false])
    }

    func testConsecutiveRandomWindows() {
        var rng = SeededGenerator(seed: 5)
        let m = Metronome(clicksDuringPlayback: true)
        var clicks: [MetronomeClick] = []
        var from: Beats = -4
        while from < 200 {
            let to = min(200, from + .random(in: 0...1.7, using: &rng))
            clicks += m.clicks(from: from, to: to)
            from = to
        }
        XCTAssertEqual(clicks, m.clicks(from: -4, to: 200))
        XCTAssertEqual(clicks.count, 204)
    }
}
