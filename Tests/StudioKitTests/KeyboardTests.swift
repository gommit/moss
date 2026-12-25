import ControlKit
import SongKit
import XCTest
@testable import StudioKit

final class KeyboardTests: StudioTestCase {
    func testTheMPKButtonsMakeASongWithoutTheMouse() {
        button(77)
        XCTAssertTrue(studio.snapshot.isCountingIn)
        advance(samples: 4 * samplesPerBeat + lookahead + 144)
        play(60)
        button(77)
        XCTAssertEqual(state, .playing)
        XCTAssertEqual(lane(.harmony).takes.count, 1)

        send([0xB0, 14, 1], port: Self.dawPort)
        XCTAssertEqual(studio.snapshot.selectedLaneID, lane(.melody).id)
        send([0xB0, 14, 1], port: Self.dawPort)
        XCTAssertEqual(studio.snapshot.selectedLaneID, lane(.beats).id) // Goes round.
        send([0xB0, 14, 127], port: Self.dawPort)
        XCTAssertEqual(studio.snapshot.selectedLaneID, lane(.melody).id)

        button(73)
        XCTAssertEqual(lane(.harmony).takes, [])
        button(76)
        XCTAssertEqual(state, .stopped)
        button(76)
        XCTAssertEqual(state, .playing)
    }

    func testPadsPlayBeatsWhateverIsSelected() {
        play(36, beats: 0.1, channel: 9)
        XCTAssertEqual(output.events.first, .on(lane(.beats).id, 36, at: nil))
        XCTAssertEqual(output.events.last, .off(lane(.beats).id, 36, at: nil))
    }

    func testPadsAreRecordedOnlyOnBeats() {
        recordFromStopped() // On the piano.
        play(36, channel: 9)
        play(60)
        studio.record()
        XCTAssertEqual(lane(.harmony).notes.map(\.pitch), [60])
        XCTAssertEqual(lane(.beats).takes, [])

        studio.record(on: lane(.beats).id)
        play(36, channel: 9)
        studio.record()
        XCTAssertEqual(lane(.beats).notes.map(\.pitch), [36])
    }

    func testPadsFollowASecondBeatsLane() {
        studio.addLane(.beats)
        press(36, channel: 9)
        XCTAssertEqual(output.events.last, .on(song.lanes[4].id, 36, at: nil))
    }

    func testAnyKeyboardWorksButOtherMPKPortsAreIgnored() {
        studio.portsChanged(["Yamaha P-125", "MPK mini IV Software Port"])
        XCTAssertEqual(studio.snapshot.keyboards, ["Yamaha P-125"])
        send([0x90, 60, 80], port: "MPK mini IV Software Port")
        XCTAssertEqual(output.events, [])
        send([0x90, 60, 80], port: "Yamaha P-125")
        XCTAssertEqual(output.events, [.on(lane(.harmony).id, 60, at: nil)])
    }

    func testUnpluggingLetsGoOfHeldKeysAndClosesThemInTheTake() {
        recordFromStopped()
        press(60)
        send([0xE0, 0, 100])
        advance(beats: 1)
        studio.portsChanged([])
        XCTAssertEqual(studio.snapshot.keyboards, [])
        assertNothingStuck()
        XCTAssertTrue(output.events.contains(.bend(lane(.harmony).id, 8192)))
        advance(beats: 2)
        studio.record()
        XCTAssertEqual(lane(.harmony).notes[0].length, 1, accuracy: 0.02)
    }

    func testLearningANewRecordButton() {
        studio.play()
        press(60)
        studio.startLearning(.button(.record))
        XCTAssertEqual(state, .stopped)
        assertNothingStuck()
        output.events = []

        send([0xB0, 20, 127])
        guard case .proposed? = studio.snapshot.learn?.state else { return XCTFail("nothing found") }
        XCTAssertEqual(state, .stopped)
        studio.acceptLearning()
        send([0xB0, 20, 0])
        XCTAssertNil(studio.snapshot.learn)

        launch() // Remembered next time.
        send([0xB0, 20, 127])
        XCTAssertTrue(studio.snapshot.isCountingIn)
        studio.stop()
        button(77) // The old one is free again.
        XCTAssertEqual(state, .stopped)
        studio.resetControls()
        button(77)
        XCTAssertTrue(studio.snapshot.isCountingIn)
    }

    func testKeysAreSilentWhileLearningAndCancelChangesNothing() {
        studio.startLearning(.button(.undo))
        press(60)
        XCTAssertFalse(output.events.contains(.on(lane(.harmony).id, 60, at: nil)))
        guard case .proposed(let proposal)? = studio.snapshot.learn?.state else { return XCTFail() }
        XCTAssertEqual(proposal.warning, .takesPianoKey)
        studio.retryLearning()
        XCTAssertEqual(studio.snapshot.learn?.state, .listening)
        studio.cancelLearning()
        XCTAssertEqual(studio.snapshot.mapping, .standard)
        release(60)
        press(60)
        XCTAssertEqual(output.events.last, .on(lane(.harmony).id, 60, at: nil))
    }

    func testDamagedMappingFileFallsBackToTheStandardOne() throws {
        try Data("nonsense".utf8).write(to: mappingFile.url)
        launch()
        XCTAssertEqual(studio.snapshot.mapping, .standard)
    }
}
