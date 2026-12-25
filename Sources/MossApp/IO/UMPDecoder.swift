import Foundation

/// Turns Universal MIDI Packet words (MIDI 1.0 protocol) into plain MIDI 1.0 messages.
///
/// Pure value type with no CoreMIDI dependency. Keep one per source, because a system exclusive
/// message can be spread over several packets.
struct UMPDecoder {
    private var sysEx: [UInt8]?
    /// A longer system exclusive message is dropped, so a misbehaving device cannot grow memory.
    private static let maxSysExLength = 4096

    /// Each returned array is exactly one complete message, status byte first, never running status.
    /// Timing clock (F8) and active sensing (FE) are dropped: they arrive constantly and Moss has
    /// no use for them.
    mutating func decode(_ words: UnsafeBufferPointer<UInt32>) -> [[UInt8]] {
        var messages: [[UInt8]] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            let messageType = UInt8(word >> 28)
            let length = Self.wordCount(ofMessageType: messageType)
            guard index + length <= words.count else { break }

            switch messageType {
            case 0x1, 0x2:
                if let message = Self.shortMessage(word) { messages.append(message) }
            case 0x3:
                if let message = sysExMessage(word, words[index + 1]) { messages.append(message) }
            default:
                break // Utility, MIDI 2.0 and stream messages are not used on a 1.0 port.
            }
            index += length
        }
        return messages
    }

    private static func shortMessage(_ word: UInt32) -> [UInt8]? {
        let status = UInt8((word >> 16) & 0xFF)
        let data1 = UInt8((word >> 8) & 0x7F)
        let data2 = UInt8(word & 0x7F)
        switch status {
        case 0x80...0xBF, 0xE0...0xEF, 0xF2: return [status, data1, data2]
        case 0xC0...0xDF, 0xF1, 0xF3: return [status, data1]
        case 0xF6, 0xFA, 0xFB, 0xFC, 0xFF: return [status]
        default: return nil
        }
    }

    /// 7-bit system exclusive: up to six bytes per 64-bit packet, without the F0 and F7 framing.
    private mutating func sysExMessage(_ first: UInt32, _ second: UInt32) -> [UInt8]? {
        let status = (first >> 20) & 0xF // 0 complete, 1 start, 2 continue, 3 end
        let count = min(Int((first >> 16) & 0xF), 6)
        let packed: [UInt32] = [first >> 8, first, second >> 24, second >> 16, second >> 8, second]
        let bytes = packed.prefix(count).map { UInt8($0 & 0x7F) }

        if status == 0 || status == 1 { sysEx = [0xF0] }
        guard status <= 3, var message = sysEx else { return nil }
        message.append(contentsOf: bytes)

        if status == 0 || status == 3 {
            sysEx = nil
            message.append(0xF7)
            return message
        }
        sysEx = message.count > Self.maxSysExLength ? nil : message
        return nil
    }

    private static func wordCount(ofMessageType type: UInt8) -> Int {
        switch type {
        case 0x3, 0x4, 0x8, 0x9, 0xA: return 2
        case 0xB, 0xC: return 3
        case 0x5, 0xD, 0xE, 0xF: return 4
        default: return 1
        }
    }
}
