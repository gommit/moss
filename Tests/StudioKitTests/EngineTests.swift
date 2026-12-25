import SongKit
import XCTest
@testable import StudioKit

/// Restarts, stalls and stopping: the loop goes on and nothing hangs.
final class EngineTests: StudioTestCase {
    /// Restarts with a new sample clock, as when headphones are plugged in.
    private func restart(rate: Double = 48_000, noticeFirst: Bool) {
        output.now = nil
        output.sampleRate = rate
        if noticeFirst { studio.engineRestarted() }
        output.now = 0
        advance(samples: 1_000)
        if !noticeFirst { studio.engineRestarted() }
    }

    private func checkRestartWhileRecording(noticeFirst: Bool, line: UInt = #line) {
        recordOneNote(60) // At beat 1; now at beat 2.
        studio.record()
        play(64) // Beat 2 to 2.5.
        let before = studio.playhead.loopBeat
        restart(noticeFirst: noticeFirst)
        XCTAssertTrue(studio.snapshot.isRecording, line: line)
        XCTAssertEqual(studio.playhead.loopBeat, before, accuracy: 0.1, line: line)
        output.events = []
        advance(beats: 1)
        play(67) // Around beat 3.5.
        studio.record()
        XCTAssertEqual(lane(.harmony).takes.count, 2, line: line)
        XCTAssertEqual(lane(.harmony).takes[1].notes.map(\.pitch), [64, 67], line: line)
        XCTAssertEqual(lane(.harmony).takes[1].notes[1].start, before + 1, accuracy: 0.1, line: line)
        advance(beats: 15)
        XCTAssertEqual(scheduledStarts(lane(.harmony), 60).count, 1, line: line)
        studio.stop()
        assertNothingStuck(line: line)
    }

    func testRestartNoticedByTheApp() { checkRestartWhileRecording(noticeFirst: true) }
    func testRestartNoticedByTheClockFirst() { checkRestartWhileRecording(noticeFirst: false) }

    func testRestartAtAnotherSampleRateKeepsTheTempo() {
        studio.play()
        advance(beats: 4)
        restart(rate: 44_100, noticeFirst: true)
        let before = studio.playhead.loopBeat
        advance(samples: 29_400) // One beat at 90 bpm and 44.1 kHz.
        XCTAssertEqual(studio.playhead.loopBeat, before + 1, accuracy: 0.05)
    }

    func testRestartSeenBeforeTheNewSampleRateIsKnown() {
        studio.play()
        advance(beats: 4)
        output.now = 0
        advance(samples: 1_000) // The clock has restarted but still claims the old rate.
        output.sampleRate = 44_100
        studio.engineRestarted()
        advance(samples: 1_440)
        let before = studio.playhead.loopBeat
        advance(samples: 29_400)
        XCTAssertEqual(studio.playhead.loopBeat, before + 1, accuracy: 0.05)
    }

    func testRestartWhileStoppedChangesNothing() {
        restart(noticeFirst: true)
        XCTAssertEqual(state, .stopped)
        studio.play()
        advance(beats: 1)
        XCTAssertEqual(studio.playhead.loopBeat, 1, accuracy: 0.1)
    }

    func testStopWorksAndKeepsTheTakeWhileTheEngineIsGone() {
        recordFromStopped()
        play(60)
        output.now = nil
        studio.stop()
        XCTAssertEqual(state, .stopped)
        XCTAssertEqual(lane(.harmony).takes.count, 1)
    }

    func testNoStuckNotesWhereverItStops() {
        recordFromStopped()
        play(48, beats: 3)
        play(55, beats: 0.3)
        play(48, beats: 2)
        studio.record()
        for beats in stride(from: 0.25, to: 17, by: 1.37) {
            advance(beats: beats)
            studio.stop()
            assertNothingStuck()
            let count = output.events.count
            advance(beats: 1)
            XCTAssertEqual(output.events.count, count) // Silent after stop.
            studio.play()
        }
    }

    func testAStalledTimerSkipsInsteadOfBursting() {
        recordFromStopped()
        for _ in 0..<8 { play(60, beats: 0.25) }
        studio.record()
        advance(beats: 2)
        output.events = []
        output.now! += 40 * samplesPerBeat
        advance(samples: 144)
        XCTAssertLessThan(output.events.count, 6)
        studio.stop()
        assertNothingStuck()
    }

    func testPlayheadIsPublishedAtScreenRateAndTheSnapshotOnlyOnChange() {
        var playheads = 0, snapshots = 0
        studio.play()
        studio.onPlayhead = { _ in playheads += 1 }
        studio.onSnapshot = { _ in snapshots += 1 }
        advance(samples: 48_000)
        XCTAssertEqual(snapshots, 0)
        XCTAssertTrue((40...61).contains(playheads), "\(playheads)")
    }

    func testBarAndBeatDisplay() {
        studio.play()
        XCTAssertEqual(studio.playhead.bar, 1)
        XCTAssertNil(studio.playhead.countIn) // Not even for a moment.
        advance(beats: 6.5)
        XCTAssertEqual(studio.playhead.bar, 2)
        XCTAssertEqual(studio.playhead.beat, 3)
    }

    func testTimestampsFromNowhereCountAsNow() {
        recordFromStopped()
        advance(beats: 2)
        studio.receive([0x90, 60, 90], hostTime: 0, port: Self.keysPort)
        advance(beats: 1)
        studio.record()
        XCTAssertEqual(lane(.harmony).notes[0].start, 2, accuracy: 0.05)
    }

    func testOutputLatencyIsTakenOffWhatHePlays() {
        var options = Studio.Options()
        options.outputLatency = 0.1
        launch(options: options)
        studio.record()
        advance(samples: 4 * samplesPerBeat + lookahead + 4_800 + 144)
        advance(samples: 2 * samplesPerBeat)
        // He hears beat 2 now, though the engine is already a tenth of a second further on.
        play(60)
        studio.record()
        XCTAssertEqual(lane(.harmony).notes[0].start, 2, accuracy: 0.02)
    }
}
