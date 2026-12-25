import XCTest
@testable import ControlKit

private func cc(_ controller: UInt8, _ value: UInt8, channel: UInt8 = 0) -> MIDIMessage {
    .controlChange(channel: channel, controller: controller, value: value)
}
private func on(_ note: UInt8, channel: UInt8 = 0) -> MIDIMessage {
    .noteOn(channel: channel, note: note, velocity: 100)
}
private func off(_ note: UInt8, channel: UInt8 = 0) -> MIDIMessage {
    .noteOff(channel: channel, note: note, velocity: 0)
}
private let wholeOn = PerformanceEvent.noteOn(note: 60, velocity: 100)

final class ControlRouterTests: XCTestCase {
    private func router(_ response: ControlResponse, trigger: ControlTrigger) -> ControlRouter {
        ControlRouter(mapping: ControlMapping(bindings: [
            ControlBinding(trigger: trigger, response: response),
        ]), selectedLane: 2)
    }
    private let knob = ControlTrigger.controlChange(channel: 0, controller: 20)

    // MARK: Defaults

    func testMPKButtonsOnTheDAWPort() {
        var router = ControlRouter()
        XCTAssertEqual(router.route(cc(76, 127), from: .daw), .control(.playStop))
        XCTAssertEqual(router.route(cc(76, 0), from: .daw), .ignored)
        XCTAssertEqual(router.route(cc(77, 127), from: .daw), .control(.record))
        XCTAssertEqual(router.route(cc(73, 127), from: .daw), .control(.undo))
        XCTAssertEqual(router.route(cc(14, 1), from: .daw), .control(.nextLane))
        XCTAssertEqual(router.route(cc(14, 127), from: .daw), .control(.previousLane))
    }

    func testCopyOnThePlayingPortDoesNothing() {
        var router = ControlRouter()
        XCTAssertEqual(router.route(cc(76, 127), from: .daw), .control(.playStop))
        XCTAssertEqual(router.route(cc(76, 127), from: .keys), .ignored)
    }

    func testGenericTransport() {
        var router = ControlRouter()
        let expected: [(MIDIMessage, ControlAction)] = [
            (.mmc(device: 127, command: .stop), .stop),
            (.mmc(device: 0, command: .play), .play),
            (.mmc(device: 0, command: .record), .record),
            (.realTime(.start), .play),
            (.realTime(.continue), .play),
            (.realTime(.stop), .stop),
            (cc(117, 127), .stop),
            (cc(118, 127), .play),
            (cc(119, 127), .record),
        ]
        for (message, action) in expected {
            XCTAssertEqual(router.route(message), .control(action), "\(message)")
        }
        XCTAssertEqual(router.route(.realTime(.clock)), .ignored)
        XCTAssertEqual(router.route(.realTime(.activeSensing)), .ignored)
    }

    func testDefaultsCoverEverythingWithoutClashes() {
        XCTAssertEqual(ControlMapping.standard.unassignedActions, [])
        XCTAssertEqual(ControlMapping(bindings: ControlMapping.genericTransport).unassignedActions,
                       [.undo, .nextLane, .previousLane])
        let places = ControlMapping.standard.bindings.map { "\($0.source as Any) \($0.trigger)" }
        XCTAssertEqual(Set(places).count, places.count)
        // No default may steal a key or pad.
        for binding in ControlMapping.standard.bindings {
            if case .note = binding.trigger { XCTFail("\(binding)") }
        }
    }

    // MARK: Buttons

    func testButtonThatNeverSendsAReleaseWorksEveryTime() {
        var router = ControlRouter()
        XCTAssertEqual(router.route(cc(73, 127), from: .daw), .control(.undo))
        XCTAssertEqual(router.route(cc(73, 127), from: .daw), .control(.undo))
    }

    func testMappedNoteDoesNotSound() {
        var router = router(.button(.record), trigger: .note(channel: 9, note: 36))
        XCTAssertEqual(router.route(on(36, channel: 9)), .control(.record))
        XCTAssertEqual(router.route(off(36, channel: 9)), .ignored)
        XCTAssertEqual(router.route(on(37, channel: 9)),
                       .perform(.noteOn(note: 37, velocity: 100), lane: 0))
    }

    func testMappedPedalDoesNotSustain() {
        var router = router(.button(.record), trigger: .controlChange(channel: 0, controller: 64))
        XCTAssertEqual(router.route(cc(64, 127)), .control(.record))
        XCTAssertEqual(router.route(cc(64, 0)), .ignored)
    }

    func testPortSpecificBindingWins() {
        let mapping = ControlMapping(bindings: [
            ControlBinding(trigger: knob, response: .button(.undo)),
            ControlBinding(source: .daw, trigger: knob, response: .button(.record)),
        ])
        XCTAssertEqual(mapping.binding(for: knob, from: .daw)?.response, .button(.record))
        XCTAssertEqual(mapping.binding(for: knob, from: .keys)?.response, .button(.undo))
    }

    func testOnePressSentTwoWaysActsOnce() {
        var router = ControlRouter()
        XCTAssertEqual(router.route(.realTime(.start), from: .keys, at: 10), .control(.play))
        XCTAssertEqual(router.route(cc(76, 127), from: .daw, at: 10.002), .ignored)
        XCTAssertEqual(router.route(cc(76, 127), from: .daw, at: 10.5), .control(.playStop))
        // The same button pressed quickly is two presses.
        XCTAssertEqual(router.route(cc(76, 127), from: .daw, at: 10.55), .control(.playStop))
        // Undo is not transport.
        XCTAssertEqual(router.route(cc(73, 127), from: .daw, at: 10.56), .control(.undo))
    }

    // MARK: Encoders and knobs

    func testEncoderDeltas() {
        XCTAssertEqual([1, 3, 127, 125, 0].map(EncoderStyle.twosComplement.delta), [1, 3, -1, -3, 0])
        XCTAssertEqual([1, 3, 65, 67, 0, 64].map(EncoderStyle.signedBit.delta), [1, 3, -1, -3, 0, 0])
        XCTAssertEqual([65, 67, 63, 61, 64].map(EncoderStyle.binaryOffset.delta), [1, 3, -1, -3, 0])
    }

    func testEachEncoderStyleSteps() {
        let cases: [(EncoderStyle, UInt8, UInt8)] = [
            (.twosComplement, 1, 127), (.signedBit, 1, 65), (.binaryOffset, 65, 63),
        ]
        for (style, right, left) in cases {
            var router = router(.encoder(style: style, clockwise: .nextLane,
                                         counterclockwise: .previousLane, clicksPerStep: 1), trigger: knob)
            XCTAssertEqual(router.route(cc(20, right)), .control(.nextLane), "\(style)")
            XCTAssertEqual(router.route(cc(20, right)), .control(.nextLane), "\(style)")
            XCTAssertEqual(router.route(cc(20, left)), .control(.previousLane), "\(style)")
        }
    }

    func testFastTurnMovesOneLanePerMessage() {
        var router = ControlRouter()
        XCTAssertEqual(router.route(cc(14, 6), from: .daw), .control(.nextLane))
    }

    func testClicksPerStep() {
        var router = router(.encoder(style: .twosComplement, clockwise: .nextLane,
                                     counterclockwise: .previousLane, clicksPerStep: 2), trigger: knob)
        XCTAssertEqual([1, 1, 1, 127, 127].map { router.route(cc(20, $0)) },
                       [.ignored, .control(.nextLane), .ignored, .ignored, .control(.previousLane)])
    }

    func testLaneKnob() {
        var router = router(.laneKnob(laneCount: 4), trigger: knob)
        XCTAssertEqual(router.route(cc(20, 0)), .control(.selectLane(0)))
        XCTAssertEqual(router.route(cc(20, 20)), .ignored)
        XCTAssertEqual(router.route(cc(20, 32)), .ignored, "right on the edge")
        XCTAssertEqual(router.route(cc(20, 34)), .control(.selectLane(1)))
        XCTAssertEqual(router.route(cc(20, 31)), .ignored, "flicker")
        XCTAssertEqual(router.route(cc(20, 29)), .control(.selectLane(0)))
        XCTAssertEqual(router.route(cc(20, 127)), .control(.selectLane(3)))
        XCTAssertEqual(router.route(cc(20, 0)), .control(.selectLane(0)))
    }

    // MARK: Music

    func testKeysPlaySelectedLaneAndPadsPlayBeats() {
        var router = ControlRouter(selectedLane: 3)
        XCTAssertEqual(router.route(on(60)), .perform(wholeOn, lane: 3))
        XCTAssertEqual(router.route(on(60, channel: 9)), .perform(wholeOn, lane: 0))
        router.mapping.drumChannel = 4
        XCTAssertEqual(router.route(on(61, channel: 4)),
                       .perform(.noteOn(note: 61, velocity: 100), lane: 0))
    }

    func testReleaseGoesToTheLaneTheNoteStartedOn() {
        var router = ControlRouter(selectedLane: 1)
        _ = router.route(on(60))
        _ = router.route(cc(64, 127))
        _ = router.route(.pitchBend(channel: 0, value: 500))
        router.selectedLane = 2
        XCTAssertEqual(router.route(off(60)), .perform(.noteOff(note: 60), lane: 1))
        XCTAssertEqual(router.route(cc(64, 0)), .perform(.sustain(0), lane: 1))
        XCTAssertEqual(router.route(.pitchBend(channel: 0, value: 0)), .perform(.pitchBend(0), lane: 1))
        XCTAssertEqual(router.route(on(60)), .perform(wholeOn, lane: 2))
        XCTAssertEqual(router.route(cc(64, 127)), .perform(.sustain(127), lane: 2))
        XCTAssertEqual(router.route(cc(1, 50)), .perform(.modulation(50), lane: 2))
    }

    func testHeldNoteIsReleasedEvenIfItsKeyGetsMapped() {
        var router = ControlRouter(selectedLane: 1)
        _ = router.route(on(60))
        router.mapping.bindings.append(
            ControlBinding(trigger: .note(channel: 0, note: 60), response: .button(.record)))
        XCTAssertEqual(router.route(off(60)), .perform(.noteOff(note: 60), lane: 1))
        XCTAssertEqual(router.route(on(60)), .control(.record))
    }

    func testPadReportedOnBothPortsSoundsOnce() {
        var router = ControlRouter()
        let pad = PerformanceEvent.noteOn(note: 36, velocity: 100)
        XCTAssertEqual(router.route(on(36, channel: 9), from: .daw), .perform(pad, lane: 0))
        XCTAssertEqual(router.route(on(36, channel: 9), from: .keys), .ignored)
        XCTAssertEqual(router.route(off(36, channel: 9), from: .keys), .ignored)
        XCTAssertEqual(router.route(off(36, channel: 9), from: .daw), .perform(.noteOff(note: 36), lane: 0))
    }

    func testUnknownMessagesAreIgnored() {
        var router = ControlRouter()
        for message: MIDIMessage in [cc(74, 5), .programChange(channel: 9, program: 1), off(60),
                                     .sysEx([0xF0, 0xF7]), .polyPressure(channel: 0, note: 60, pressure: 1)] {
            XCTAssertEqual(router.route(message), .ignored, "\(message)")
        }
    }

    func testReleaseAll() {
        var router = ControlRouter(selectedLane: 2)
        _ = router.route(on(60))
        _ = router.route(on(36, channel: 9))
        _ = router.route(cc(64, 127))
        XCTAssertEqual(router.releaseAll(), [
            .perform(.noteOff(note: 60), lane: 2),
            .perform(.noteOff(note: 36), lane: 0),
            .perform(.sustain(0), lane: 2),
        ])
        XCTAssertEqual(router.releaseAll(), [])
        XCTAssertEqual(router.route(off(60)), .ignored)
    }

    // MARK: Saving and ports

    func testMappingSurvivesJSON() throws {
        var mapping = ControlMapping.standard
        mapping.drumChannel = 3
        mapping.bindings += [
            ControlBinding(trigger: .note(channel: 0, note: 1), response: .button(.selectLane(2))),
            ControlBinding(trigger: .programChange(channel: 9, program: 4), response: .laneKnob(laneCount: 4)),
        ]
        let data = try JSONEncoder().encode(mapping)
        XCTAssertEqual(try JSONDecoder().decode(ControlMapping.self, from: data), mapping)
    }

    func testPortNames() {
        XCTAssertEqual(MIDISource(portName: "MPK mini IV MIDI Port"), .keys)
        XCTAssertEqual(MIDISource(portName: "MPK mini IV DAW Port"), .daw)
        XCTAssertNil(MIDISource(portName: "MPK mini IV Software Port"))
        XCTAssertNil(MIDISource(portName: "MPK mini IV Din Port"))
        XCTAssertEqual(MIDISource(portName: "Some Piano"), .keys)
    }

    func testFromRawBytesToActions() {
        var parser = MIDIParser()
        var router = ControlRouter(selectedLane: 1)
        let events = parser.parse([0xB0, 77, 127, 0xF8, 0x90, 60, 100, 60, 0]).map {
            router.route($0, from: .daw)
        }
        XCTAssertEqual(events, [.control(.record), .ignored, .perform(wholeOn, lane: 1),
                                .perform(.noteOff(note: 60), lane: 1)])
    }
}
