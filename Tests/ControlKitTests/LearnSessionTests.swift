import XCTest
@testable import ControlKit

final class LearnSessionTests: XCTestCase {
    private let empty = ControlMapping(bindings: [])

    private func cc(_ controller: UInt8, _ value: UInt8) -> MIDIMessage {
        .controlChange(channel: 0, controller: controller, value: value)
    }
    private func proposal(_ session: LearnSession, line: UInt = #line) throws -> LearnSession.Proposal {
        guard case let .proposed(proposal) = session.state else {
            XCTFail("\(session.state)", line: line)
            throw XCTSkip()
        }
        return proposal
    }
    private func turned(_ values: [UInt8], mapping: ControlMapping? = nil) -> LearnSession {
        var session = LearnSession(target: .laneSelector(laneCount: 4), mapping: mapping ?? empty)
        for value in values { session.consume(cc(50, value)) }
        return session
    }

    // MARK: Buttons

    func testIgnoresNoiseThenLearnsAButton() throws {
        var session = LearnSession(target: .button(.record), mapping: empty)
        for noise: MIDIMessage in [
            .realTime(.clock), .realTime(.activeSensing), .noteOff(channel: 0, note: 60, velocity: 0),
            cc(20, 0), cc(1, 127), .pitchBend(channel: 0, value: 3), .channelPressure(channel: 0, pressure: 1),
            .sysEx([0xF0, 0x47, 0xF7]),
        ] {
            XCTAssertEqual(session.consume(noise), .listening, "\(noise)")
        }
        XCTAssertNil(session.accept())
        session.consume(cc(50, 127), from: .daw)
        XCTAssertEqual(try proposal(session).binding, ControlBinding(
            source: .daw, trigger: .controlChange(channel: 0, controller: 50), response: .button(.record)))
        XCTAssertNil(try proposal(session).warning)

        var router = ControlRouter(mapping: try XCTUnwrap(session.accept()))
        XCTAssertEqual(router.route(cc(50, 0), from: .daw), .ignored)
        XCTAssertEqual(router.route(cc(50, 127), from: .daw), .control(.record))
    }

    func testLearnsTransportMessages() throws {
        for (message, trigger): (MIDIMessage, ControlTrigger) in [
            (.mmc(device: 5, command: .record), .mmc(.record)),
            (.realTime(.start), .realTime(.start)),
            (.programChange(channel: 9, program: 3), .programChange(channel: 9, program: 3)),
        ] {
            var session = LearnSession(target: .button(.play), mapping: empty)
            session.consume(message)
            XCTAssertEqual(try proposal(session).binding.trigger, trigger)
        }
    }

    func testFirstPressWins() throws {
        var session = LearnSession(target: .button(.record), mapping: empty)
        session.consume(cc(50, 127))
        session.consume(cc(51, 127))
        XCTAssertEqual(try proposal(session).binding.trigger, .controlChange(channel: 0, controller: 50))
    }

    func testSoftPadIsLearnedOnReleaseButAKnobIsNot() throws {
        var session = LearnSession(target: .button(.record), mapping: empty)
        XCTAssertEqual(session.consume(cc(24, 40)), .listening)
        XCTAssertEqual(session.consume(cc(24, 41)), .listening)
        XCTAssertEqual(session.consume(cc(24, 42)), .listening)
        session.consume(cc(32, 40))
        session.consume(cc(32, 0))
        XCTAssertEqual(try proposal(session).binding.trigger, .controlChange(channel: 0, controller: 32))
    }

    func testWarnings() throws {
        let cases: [(MIDIMessage, LearnSession.Warning)] = [
            (.noteOn(channel: 0, note: 60, velocity: 1), .takesPianoKey),
            (.noteOn(channel: 9, note: 36, velocity: 1), .takesPad),
            (cc(64, 127), .takesSustainPedal),
        ]
        for (message, warning) in cases {
            var session = LearnSession(target: .button(.undo), mapping: empty)
            session.consume(message)
            XCTAssertEqual(try proposal(session).warning, warning)
        }
    }

    func testConflictIsReportedAndReplaced() throws {
        var session = LearnSession(target: .button(.record), mapping: .standard)
        // The Undo button, seen on the other port than its default binding.
        session.consume(cc(73, 127), from: .keys)
        XCTAssertEqual(try proposal(session).conflicts.map(\.response), [.button(.undo)])

        let mapping = try XCTUnwrap(session.accept())
        XCTAssertEqual(mapping.unassignedActions, [.undo])
        XCTAssertEqual(mapping.bindings.filter { $0.response == .button(.record) }.count, 1)
        var router = ControlRouter(mapping: mapping)
        XCTAssertEqual(router.route(cc(73, 127), from: .daw), .ignored)
        XCTAssertEqual(router.route(cc(73, 127), from: .keys), .control(.record))
    }

    func testRelearningTheSameButtonIsNoConflict() throws {
        var session = LearnSession(target: .button(.record), mapping: .standard)
        session.consume(cc(77, 127), from: .daw)
        XCTAssertEqual(try proposal(session).conflicts, [])
    }

    func testLaneButtonKeepsTheEncoder() throws {
        var session = LearnSession(target: .button(.nextLane), mapping: .standard)
        session.consume(cc(78, 127), from: .daw)
        var router = ControlRouter(mapping: try XCTUnwrap(session.accept()))
        XCTAssertEqual(router.route(cc(78, 127), from: .daw), .control(.nextLane))
        XCTAssertEqual(router.route(cc(14, 127), from: .daw), .control(.previousLane))
    }

    // MARK: Encoders

    func testAsksToTurnBack() {
        XCTAssertEqual(turned([1, 1]).state, .listening)
        XCTAssertEqual(turned([1, 1, 1]).state, .turnBack)
        XCTAssertEqual(turned([1, 1, 1, 1, 2, 1]).state, .turnBack, "still turning right")
        XCTAssertEqual(turned([1, 1, 1, 127, 127]).state, .turnBack)
    }

    func testDetectsEveryEncoderStyle() throws {
        let cases: [([UInt8], EncoderStyle, Bool)] = [
            ([1, 1, 1, 127, 127, 127], .twosComplement, false),
            ([1, 2, 3, 127, 126, 125], .twosComplement, false),
            ([127, 127, 126, 1, 1, 2], .twosComplement, true),
            ([1, 1, 2, 65, 65, 66], .signedBit, false),
            ([65, 65, 65, 1, 1, 1], .signedBit, true),
            ([65, 65, 65, 65, 63, 63, 62], .binaryOffset, false),
            ([63, 63, 63, 65, 65, 65], .binaryOffset, true),
        ]
        for (values, style, reversed) in cases {
            let session = turned(values)
            XCTAssertEqual(try proposal(session).binding.response, .encoder(
                style: style,
                clockwise: reversed ? .previousLane : .nextLane,
                counterclockwise: reversed ? .nextLane : .previousLane,
                clicksPerStep: 1), "\(values)")
            // Whatever the encoding, the direction he turned first is "next lane".
            var router = ControlRouter(mapping: try XCTUnwrap(session.accept()))
            XCTAssertEqual(router.route(cc(50, values[0])), .control(.nextLane), "\(values)")
            XCTAssertEqual(router.route(cc(50, values.last!)), .control(.previousLane), "\(values)")
        }
    }

    func testDetectsAPlainKnob() throws {
        for values: [UInt8] in [
            [40, 41, 43, 44, 45, 44, 42, 41], [1, 2, 3, 2, 1, 0], [62, 64, 66, 65, 63, 60],
            [100, 110, 120, 127, 120, 110, 100],
        ] {
            XCTAssertEqual(try proposal(turned(values)).binding.response, .laneKnob(laneCount: 4), "\(values)")
        }
    }

    func testNonsenseTurnsAskAgain() throws {
        var session = turned([1, 1, 1, 0, 0, 0])
        XCTAssertEqual(session.state, .unclear)
        XCTAssertNil(session.accept())
        for value: UInt8 in [1, 1, 1, 127, 127, 127] { session.consume(cc(50, value)) }
        XCTAssertNoThrow(try proposal(session))
    }

    func testOtherControlsDoNotDisturbTheTurn() throws {
        var session = turned([1, 1, 1])
        session.consume(cc(51, 90))
        session.consume(.noteOn(channel: 0, note: 60, velocity: 9))
        for _ in 0..<3 { session.consume(cc(50, 127)) }
        XCTAssertEqual(try proposal(session).binding.trigger, .controlChange(channel: 0, controller: 50))
    }

    func testNewEncoderReplacesTheOldOne() throws {
        let mapping = try XCTUnwrap(turned([65, 65, 65, 63, 63, 63], mapping: .standard).accept())
        var router = ControlRouter(mapping: mapping)
        XCTAssertEqual(router.route(cc(14, 1), from: .daw), .ignored)
        XCTAssertEqual(router.route(cc(50, 65)), .control(.nextLane))
        XCTAssertEqual(router.route(cc(77, 127), from: .daw), .control(.record))
    }
}
