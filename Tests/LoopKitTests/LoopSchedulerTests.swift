import SongKit
import XCTest
@testable import LoopKit

final class LoopSchedulerTests: XCTestCase {
    private var scheduler = LoopScheduler()

    override func setUp() { scheduler = LoopScheduler() }

    private func run(
        _ from: Beats, _ to: Beats, _ notes: [Note], live: [LiveNote] = [], loop: Beats = 16
    ) -> [ScheduledEvent] {
        scheduler.events(
            from: from, to: to, lanes: [PlaybackLane(id: laneA, notes: notes, liveNotes: live)],
            loopLength: loop)
    }

    func testWindowIsHalfOpen() {
        let notes = [note(60, 1, 1)]
        XCTAssertEqual(run(0, 1, notes), [])
        XCTAssertEqual(run(1, 2, notes), [on(60, 1)])
        XCTAssertEqual(run(2, 3, notes), [off(60, 2)])
        XCTAssertEqual(run(3, 3, notes), [])
    }

    func testAcrossLoopWrap() {
        let notes = [note(60, 0, 0.5), note(62, 15.5, 0.25)]
        _ = run(0, 15, notes)
        XCTAssertEqual(run(15, 17, notes), [on(62, 15.5), off(62, 15.75), on(60, 16), off(60, 16.5)])
    }

    func testNoteRunningPastLoopEndIsReleasedInNextPass() {
        let notes = [note(60, 15, 3)]
        XCTAssertEqual(run(0, 16, notes), [on(60, 15)])
        XCTAssertEqual(run(16, 20, notes), [off(60, 18)])
    }

    func testWindowLongerThanLoop() {
        XCTAssertEqual(
            run(0, 10, [note(60, 1, 1)], loop: 4),
            [on(60, 1), off(60, 2), on(60, 5), off(60, 6), on(60, 9)])
    }

    func testNothingStartsDuringCountIn() {
        let notes = [note(60, 0, 1), note(62, 15, 1)]
        XCTAssertEqual(run(-4, 0, notes), [])
        XCTAssertEqual(run(0, 0.5, notes), [on(60, 0)])
    }

    func testNotesBeyondShortenedLoopAreIgnored() {
        XCTAssertEqual(run(0, 32, [note(60, 16, 1), note(61, 20, 1)], loop: 16), [])
    }

    func testSamePitchAgainRestrikes() {
        XCTAssertEqual(
            run(0, 8, [note(60, 0, 4), note(60, 2, 1)]),
            [on(60, 0), off(60, 2), on(60, 2), off(60, 3)])
    }

    func testDoubledNoteSoundsOnceAtItsLoudest() {
        XCTAssertEqual(
            run(0, 8, [note(60, 1, 2, 50), note(60, 1, 1, 90)]), [on(60, 1, 90), off(60, 3)])
    }

    func testNoteLongerThanLoopRestrikesEachPass() {
        XCTAssertEqual(
            run(0, 9, [note(60, 0, 20)], loop: 4),
            [on(60, 0), off(60, 4), on(60, 4), off(60, 8), on(60, 8)])
    }

    func testZeroLengthNoteIsReleasedAfterItStarts() {
        let events = run(0, 4, [note(60, 1, 0)])
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0], on(60, 1))
        XCTAssertGreaterThan(events[1].beat, 1)
    }

    func testUndoWhileSoundingStillReleases() {
        XCTAssertEqual(run(0, 1, [note(60, 0, 2)]), [on(60, 0)])
        XCTAssertEqual(run(1, 4, []), [off(60, 2)])
    }

    func testShorteningLoopWhileSoundingStillReleases() {
        XCTAssertEqual(run(20, 21, [note(60, 20, 2)], loop: 32), [on(60, 20)])
        XCTAssertEqual(run(21, 24, [note(60, 20, 2)], loop: 16), [off(60, 22)])
    }

    func testLiveNoteIsFirstHeardOnNextPass() {
        let live = [LiveNote(note: note(60, 1, 0.5), playedAt: 1)]
        XCTAssertEqual(run(0, 17, [], live: live), [])
        XCTAssertEqual(run(17, 18, [], live: live), [on(60, 17), off(60, 17.5)])
    }

    func testSnappedEarlyNoteIsNotRepeatedOnFirstDownbeat() {
        let live = [LiveNote(note: note(60, 0, 0.1), playedAt: 0)]
        XCTAssertEqual(run(-0.05, 1, [], live: live), [])
        XCTAssertEqual(run(1, 16.05, [], live: live), [on(60, 16)])
    }

    func testAllNotesOff() {
        _ = scheduler.events(
            from: 0, to: 1,
            lanes: [
                PlaybackLane(id: laneA, notes: [note(60, 0, 4), note(64, 0, 0.5)]),
                PlaybackLane(id: laneB, notes: [note(60, 0, 4)]),
            ], loopLength: 16)
        XCTAssertEqual(scheduler.allNotesOff(at: 1, lane: laneB), [off(60, 1, lane: laneB)])
        XCTAssertEqual(scheduler.allNotesOff(at: 1), [off(60, 1)])
        XCTAssertEqual(scheduler.allNotesOff(at: 1), [])
    }

    func testSongMuteAndLiveTake() {
        var song = Song(
            name: "t",
            lanes: [
                Lane(id: laneA, kind: .beats, soundID: "a", takes: [Take(sequence: 0, notes: [note(36, 0, 4)])]),
                Lane(id: laneB, kind: .bass, soundID: "b", takes: [Take(sequence: 1, notes: [note(40, 0, 4)])]),
            ])
        XCTAssertEqual(scheduler.events(from: 0, to: 1, song: song), [on(36, 0), on(40, 0, lane: laneB)])
        song.lanes[1].isMuted = true
        XCTAssertEqual(scheduler.events(from: 1, to: 2, song: song), [off(40, 1, lane: laneB)])

        var transport = Transport(selectedLane: laneA, loopLength: 16)
        _ = transport.handle(.play, at: 0)
        _ = transport.handle(.record, at: 2)
        transport.noteOn(pitch: 38, velocity: 100, at: 3)
        transport.noteOff(pitch: 38, at: 3.5)
        XCTAssertEqual(scheduler.events(from: 4, to: 16, song: song, transport: transport), [off(36, 4)])
        XCTAssertEqual(
            scheduler.events(from: 16, to: 20, song: song, transport: transport),
            [on(36, 16), on(38, 19), off(38, 19.5)])
    }

    /// Finishing the take between passes must neither repeat nor skip a note.
    func testHandOverFromLiveToSongIsSeamless() {
        let n = note(60, splitBeat(37.123, length: 16).position, 0.5)
        let live = [LiveNote(note: n, playedAt: 37.123)]
        for cut in stride(from: 37.2, to: 60, by: 0.37) {
            scheduler = LoopScheduler()
            let events = run(37.2, cut, [], live: live) + run(cut, 60, [n])
            XCTAssertEqual(events.filter { $0.kind != .noteOff }.count, 1, "cut at \(cut)")
        }
    }

    // MARK: Properties

    private func randomNotes(_ rng: inout SeededGenerator, loop: Beats, count: Int) -> [Note] {
        (0..<count).map { _ in
            // A mix of raw and on-grid starts: grid positions hit window edges exactly.
            let raw = Beats.random(in: 0..<loop * 1.2, using: &rng)
            let start = Bool.random(using: &rng) ? raw : (raw * 4).rounded(.down) / 4
            return note(
                .random(in: 40..<60, using: &rng), start, .random(in: 0..<loop * 1.3, using: &rng),
                .random(in: 1...127, using: &rng))
        }
    }

    func testConsecutiveRandomWindowsMatchOneBigWindow() {
        var rng = SeededGenerator(seed: 42)
        for round in 0..<200 {
            let loop: Beats = [4, 12, 16, 32].randomElement(using: &rng)!
            let lanes = [laneA, laneB].map {
                PlaybackLane(id: $0, notes: randomNotes(&rng, loop: loop, count: 15))
            }
            let end = loop * 5
            var whole = LoopScheduler()
            let expected = whole.events(from: -4, to: end, lanes: lanes, loopLength: loop)

            var pieces = LoopScheduler()
            var events: [ScheduledEvent] = []
            var from: Beats = -4
            let largest: Beats = [0.02, 0.3, 3, loop * 2.5].randomElement(using: &rng)!
            while from < end {
                var to = min(end, from + .random(in: 0...largest, using: &rng))
                if Int.random(in: 0..<4, using: &rng) == 0 { to = min(end, (from * 4).rounded(.down) / 4 + 0.25) }
                let window = pieces.events(from: from, to: to, lanes: lanes, loopLength: loop)
                XCTAssertTrue(window.allSatisfy { $0.beat >= from && $0.beat < to })
                events += window
                from = to
            }
            XCTAssertEqual(events, expected, "round \(round)")
            XCTAssertEqual(pieces.allNotesOff(at: end), whole.allNotesOff(at: end))
        }
    }

    func testEveryDistinctOnsetFiresOncePerPass() {
        var rng = SeededGenerator(seed: 43)
        let notes = randomNotes(&rng, loop: 16, count: 60)
        var expected: [String: Int] = [:]
        for n in notes where n.start < 16 {
            for pass in 0..<10 { expected["\(n.pitch)@\(Beats(pass) * 16 + n.start)"] = 1 }
        }
        var actual: [String: Int] = [:]
        var from: Beats = 0
        while from < 160 {
            let to = min(160, from + .random(in: 0.001...0.2, using: &rng))
            for e in run(from, to, notes) where e.kind != .noteOff { actual["\(e.pitch)@\(e.beat)", default: 0] += 1 }
            from = to
        }
        XCTAssertEqual(actual, expected)
    }

    /// Edits, mutes and length changes at random: on and off must strictly alternate for every key.
    func testNoStuckOrOrphanNotesUnderRandomEdits() {
        struct Key: Hashable { var lane: UUID, pitch: UInt8 }
        var rng = SeededGenerator(seed: 44)
        var lanes = [laneA, laneB].map { PlaybackLane(id: $0, notes: randomNotes(&rng, loop: 32, count: 20)) }
        var muted: Set<UUID> = []
        var loop: Beats = 16
        var held: Set<Key> = []
        var last: Beats = 0
        func check(_ events: [ScheduledEvent]) {
            for e in events {
                XCTAssertGreaterThanOrEqual(e.beat, last)
                last = e.beat
                let key = Key(lane: e.lane, pitch: e.pitch)
                if e.kind == .noteOff {
                    XCTAssertNotNil(held.remove(key), "note-off without note-on")
                } else {
                    XCTAssertTrue(held.insert(key).inserted, "note-on while sounding")
                }
            }
        }
        var from: Beats = 0
        for _ in 0..<20_000 {
            switch Int.random(in: 0..<40, using: &rng) {
            case 0: lanes[0].notes = randomNotes(&rng, loop: 32, count: 20)
            case 1: muted = muted.isEmpty ? [laneB] : []
            case 2: loop = loop == 16 ? 32 : 16
            default: break
            }
            let to = from + .random(in: 0...0.4, using: &rng)
            check(scheduler.events(
                from: from, to: to, lanes: lanes.filter { !muted.contains($0.id) }, loopLength: loop))
            from = to
        }
        check(scheduler.allNotesOff(at: from))
        XCTAssertTrue(held.isEmpty)
    }
}
