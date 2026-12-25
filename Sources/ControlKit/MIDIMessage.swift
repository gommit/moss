import Foundation

/// MIDI Machine Control commands, as sent in `F0 7F <device> 06 <command> F7`.
public struct MMCCommand: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let stop = MMCCommand(rawValue: 0x01)
    public static let play = MMCCommand(rawValue: 0x02)
    public static let deferredPlay = MMCCommand(rawValue: 0x03)
    public static let fastForward = MMCCommand(rawValue: 0x04)
    public static let rewind = MMCCommand(rawValue: 0x05)
    public static let record = MMCCommand(rawValue: 0x06)
    public static let recordExit = MMCCommand(rawValue: 0x07)
    public static let pause = MMCCommand(rawValue: 0x09)
}

/// Single-byte system real-time messages. Raw values are the status bytes.
public enum RealTimeMessage: UInt8, Codable, Hashable, Sendable {
    case clock = 0xF8
    case start = 0xFA
    case `continue` = 0xFB
    case stop = 0xFC
    case activeSensing = 0xFE
    case reset = 0xFF
}

/// One complete MIDI 1.0 message. Channels are zero-based: "channel 10" is 9.
public enum MIDIMessage: Hashable, Sendable {
    case noteOn(channel: UInt8, note: UInt8, velocity: UInt8)
    /// Also produced for a note-on with velocity 0.
    case noteOff(channel: UInt8, note: UInt8, velocity: UInt8)
    case polyPressure(channel: UInt8, note: UInt8, pressure: UInt8)
    case controlChange(channel: UInt8, controller: UInt8, value: UInt8)
    case programChange(channel: UInt8, program: UInt8)
    case channelPressure(channel: UInt8, pressure: UInt8)
    /// -8192...8191, 0 is centred.
    case pitchBend(channel: UInt8, value: Int)
    case mmc(device: UInt8, command: MMCCommand)
    case realTime(RealTimeMessage)
    /// Any other complete sysex, including the F0 and F7 bytes.
    case sysEx([UInt8])
}

/// Turns raw MIDI 1.0 bytes into messages.
///
/// Keeps running status and half-received messages between calls, so use one parser per
/// MIDI port and feed it every packet in order. Bytes that make no sense are skipped.
public struct MIDIParser: Sendable {
    /// Longer sysex is discarded, so a broken stream cannot grow without limit.
    public static let maximumSysExLength = 65_536

    /// Status waiting for data bytes. Kept after a channel message (running status).
    private var status: UInt8?
    private var firstData: UInt8?
    private var sysEx: [UInt8]?
    private var sysExOverflowed = false

    public init() {}

    /// Forget any partial message, for example after the keyboard was unplugged.
    public mutating func reset() { self = MIDIParser() }

    public mutating func parse<Bytes: Sequence>(_ bytes: Bytes) -> [MIDIMessage]
    where Bytes.Element == UInt8 {
        var messages: [MIDIMessage] = []
        for byte in bytes {
            if let message = consume(byte) { messages.append(message) }
        }
        return messages
    }

    private mutating func consume(_ byte: UInt8) -> MIDIMessage? {
        // Real-time bytes may appear anywhere, even inside another message.
        if byte >= 0xF8 { return RealTimeMessage(rawValue: byte).map(MIDIMessage.realTime) }
        if byte < 0x80 { return consumeData(byte) }

        let finishedSysEx = byte == 0xF7 ? sysEx : nil
        let overflowed = sysExOverflowed
        // Any status byte ends a sysex; without F7 the sysex was cut short and is dropped.
        sysEx = nil
        sysExOverflowed = false
        status = nil
        firstData = nil

        switch byte {
        case 0xF0:
            sysEx = [0xF0]
        case 0xF7:
            guard let body = finishedSysEx, !overflowed else { return nil }
            return Self.message(fromSysEx: body + [0xF7])
        case 0x80...0xEF:
            status = byte
        default:
            // F1...F6, system common: nothing here uses them. Clearing the status above
            // means their data bytes are skipped too.
            break
        }
        return nil
    }

    private mutating func consumeData(_ byte: UInt8) -> MIDIMessage? {
        if sysEx != nil {
            if sysEx!.count < Self.maximumSysExLength - 1 {
                sysEx!.append(byte)
            } else {
                sysExOverflowed = true
            }
            return nil
        }
        guard let status else { return nil }
        let channel = status & 0x0F
        switch status & 0xF0 {
        case 0xC0: return .programChange(channel: channel, program: byte)
        case 0xD0: return .channelPressure(channel: channel, pressure: byte)
        default: break
        }
        guard let first = firstData else {
            firstData = byte
            return nil
        }
        firstData = nil
        switch status & 0xF0 {
        case 0x80:
            return .noteOff(channel: channel, note: first, velocity: byte)
        case 0x90:
            return byte == 0
                ? .noteOff(channel: channel, note: first, velocity: 0)
                : .noteOn(channel: channel, note: first, velocity: byte)
        case 0xA0:
            return .polyPressure(channel: channel, note: first, pressure: byte)
        case 0xB0:
            return .controlChange(channel: channel, controller: first, value: byte)
        default:
            return .pitchBend(channel: channel, value: (Int(byte) << 7 | Int(first)) - 8192)
        }
    }

    private static func message(fromSysEx bytes: [UInt8]) -> MIDIMessage {
        if bytes.count == 6, bytes[1] == 0x7F, bytes[3] == 0x06 {
            return .mmc(device: bytes[2], command: MMCCommand(rawValue: bytes[4]))
        }
        return .sysEx(bytes)
    }
}
