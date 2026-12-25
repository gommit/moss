import XCTest
@testable import ControlKit

final class MIDIParserTests: XCTestCase {
    private func parse(_ bytes: [UInt8]) -> [MIDIMessage] {
        var parser = MIDIParser()
        return parser.parse(bytes)
    }

    func testEveryChannelMessage() {
        XCTAssertEqual(parse([0x90, 60, 100]), [.noteOn(channel: 0, note: 60, velocity: 100)])
        XCTAssertEqual(parse([0x89, 36, 64]), [.noteOff(channel: 9, note: 36, velocity: 64)])
        XCTAssertEqual(parse([0xA1, 60, 5]), [.polyPressure(channel: 1, note: 60, pressure: 5)])
        XCTAssertEqual(parse([0xBF, 64, 127]), [.controlChange(channel: 15, controller: 64, value: 127)])
        XCTAssertEqual(parse([0xC2, 7]), [.programChange(channel: 2, program: 7)])
        XCTAssertEqual(parse([0xD0, 9]), [.channelPressure(channel: 0, pressure: 9)])
    }

    func testZeroVelocityNoteOnIsNoteOff() {
        XCTAssertEqual(parse([0x90, 60, 0]), [.noteOff(channel: 0, note: 60, velocity: 0)])
    }

    func testPitchBendRange() {
        XCTAssertEqual(parse([0xE0, 0, 0]), [.pitchBend(channel: 0, value: -8192)])
        XCTAssertEqual(parse([0xE0, 0, 0x40]), [.pitchBend(channel: 0, value: 0)])
        XCTAssertEqual(parse([0xE0, 0x7F, 0x7F]), [.pitchBend(channel: 0, value: 8191)])
    }

    func testSeveralMessagesAndRunningStatus() {
        XCTAssertEqual(parse([0x90, 60, 100, 64, 90, 60, 0, 0xC0, 1, 2]), [
            .noteOn(channel: 0, note: 60, velocity: 100),
            .noteOn(channel: 0, note: 64, velocity: 90),
            .noteOff(channel: 0, note: 60, velocity: 0),
            .programChange(channel: 0, program: 1),
            .programChange(channel: 0, program: 2),
        ])
    }

    func testRealTimeInsideMessagesAndRunningStatus() {
        XCTAssertEqual(parse([0x90, 0xF8, 60, 0xFE, 100, 0xFA, 61, 101]), [
            .realTime(.clock), .realTime(.activeSensing),
            .noteOn(channel: 0, note: 60, velocity: 100),
            .realTime(.start),
            .noteOn(channel: 0, note: 61, velocity: 101),
        ])
        XCTAssertEqual(parse([0xF0, 0x7F, 0xF8, 0x7F, 0x06, 0x02, 0xF7]), [
            .realTime(.clock), .mmc(device: 0x7F, command: .play),
        ])
        XCTAssertEqual(parse([0xFA, 0xFB, 0xFC, 0xFF, 0xF9, 0xFD]), [
            .realTime(.start), .realTime(.continue), .realTime(.stop), .realTime(.reset),
        ])
    }

    func testMessageSplitAcrossPackets() {
        var parser = MIDIParser()
        XCTAssertEqual(parser.parse([0x90, 60]), [])
        XCTAssertEqual(parser.parse([100]), [.noteOn(channel: 0, note: 60, velocity: 100)])
        XCTAssertEqual(parser.parse([0xF0, 0x7F, 0x00]), [])
        XCTAssertEqual(parser.parse([0x06, 0x06, 0xF7]), [.mmc(device: 0, command: .record)])
        XCTAssertEqual(parser.parse([0x90, 60]), [])
        parser.reset()
        XCTAssertEqual(parser.parse([100, 60, 100]), [])
    }

    func testMMCAndUnknownSysEx() {
        XCTAssertEqual(parse([0xF0, 0x7F, 0x10, 0x06, 0x01, 0xF7]), [.mmc(device: 0x10, command: .stop)])
        let akai: [UInt8] = [0xF0, 0x47, 0x7F, 0x5D, 0x2D, 0x00, 0x01, 0x00, 0xF7]
        XCTAssertEqual(parse(akai), [.sysEx(akai)])
        // MMC locate carries more data, so it is passed through.
        let locate: [UInt8] = [0xF0, 0x7F, 0x7F, 0x06, 0x44, 0x06, 0x01, 0, 0, 0, 0, 0, 0xF7]
        XCTAssertEqual(parse(locate), [.sysEx(locate)])
        XCTAssertEqual(parse([0xF0, 0xF7]), [.sysEx([0xF0, 0xF7])])
    }

    func testBrokenStreamsRecover() {
        XCTAssertEqual(parse([1, 2, 3, 0xF7, 0x90, 60, 100]), [.noteOn(channel: 0, note: 60, velocity: 100)])
        // Unfinished note, then unfinished sysex.
        XCTAssertEqual(parse([0x90, 60, 0xB0, 1, 2]), [.controlChange(channel: 0, controller: 1, value: 2)])
        XCTAssertEqual(parse([0xF0, 1, 2, 0x90, 60, 100]), [.noteOn(channel: 0, note: 60, velocity: 100)])
        // System common ends running status; its data is not mistaken for notes.
        XCTAssertEqual(parse([0x90, 60, 100, 0xF2, 1, 2, 60, 100]), [.noteOn(channel: 0, note: 60, velocity: 100)])
    }

    func testOversizedSysExIsDropped() {
        let bytes = [0xF0] + [UInt8](repeating: 1, count: 70_000) + [0xF7, 0x90, 60, 100]
        XCTAssertEqual(parse(bytes), [.noteOn(channel: 0, note: 60, velocity: 100)])
    }

    func testRandomBytesNeverCrash() {
        var random = SystemRandomNumberGenerator()
        var parser = MIDIParser()
        var router = ControlRouter()
        var learn = LearnSession(target: .laneSelector(laneCount: 4), mapping: .standard)
        for _ in 0..<2_000 {
            let packet = (0..<Int.random(in: 0...64, using: &random)).map { _ in
                // Mostly status bytes would starve the parser, so favour data.
                Bool.random() ? UInt8.random(in: 0...127) : UInt8.random(in: 0...255)
            }
            for message in parser.parse(packet) {
                _ = router.route(message)
                learn.consume(message)
                if case .proposed = learn.state { learn.retry() }
            }
        }
    }
}
