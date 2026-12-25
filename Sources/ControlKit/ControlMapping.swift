import Foundation

/// Something the keyboard can ask the app to do.
public enum ControlAction: Codable, Hashable, Sendable {
    case record
    case play
    case stop
    /// One button for both: stop if playing or recording, otherwise play.
    /// The MPK Mini IV has a single Play/Stop button.
    case playStop
    case undo
    case nextLane
    case previousLane
    /// Zero-based lane index.
    case selectLane(Int)

    /// Actions about starting and stopping, which one button press might send twice.
    var isTransport: Bool {
        switch self {
        case .record, .play, .stop, .playStop: return true
        default: return false
        }
    }
}

/// The physical thing that was touched, regardless of its value.
public enum ControlTrigger: Codable, Hashable, Sendable {
    case controlChange(channel: UInt8, controller: UInt8)
    case note(channel: UInt8, note: UInt8)
    case programChange(channel: UInt8, program: UInt8)
    /// Any device ID.
    case mmc(MMCCommand)
    case realTime(RealTimeMessage)

    /// The trigger a message belongs to, for presses and releases alike.
    public init?(_ message: MIDIMessage) {
        switch message {
        case let .controlChange(channel, controller, _):
            self = .controlChange(channel: channel, controller: controller)
        case let .noteOn(channel, note, _), let .noteOff(channel, note, _):
            self = .note(channel: channel, note: note)
        case let .programChange(channel, program):
            self = .programChange(channel: channel, program: program)
        case let .mmc(_, command):
            self = .mmc(command)
        case let .realTime(message) where [.start, .continue, .stop].contains(message):
            self = .realTime(message)
        default:
            return nil
        }
    }
}

/// How an endless encoder writes "one click right" and "one click left" in a CC value.
public enum EncoderStyle: String, Codable, CaseIterable, Hashable, Sendable {
    /// Right 1, 2, 3...; left 127, 126, 125...
    case twosComplement
    /// Right 1, 2, 3...; left 65, 66, 67... (bit 6 is the sign)
    case signedBit
    /// Right 65, 66, 67...; left 63, 62, 61... (64 is standing still)
    case binaryOffset

    /// Signed movement; positive is right.
    public func delta(_ value: UInt8) -> Int {
        let value = Int(value & 0x7F)
        switch self {
        case .twosComplement: return value < 64 ? value : value - 128
        case .signedBit: return value < 64 ? value : 64 - value
        case .binaryOffset: return value - 64
        }
    }
}

/// What a trigger does.
public enum ControlResponse: Codable, Hashable, Sendable {
    /// Acts once per press. Releases (value 0, note-off) do nothing.
    case button(ControlAction)
    /// Every message from the encoder counts as one click however fast it is turned, so a
    /// quick twist cannot skip lanes. `clicksPerStep` slows down encoders that send several
    /// messages per detent.
    case encoder(
        style: EncoderStyle,
        clockwise: ControlAction,
        counterclockwise: ControlAction,
        clicksPerStep: Int
    )
    /// An ordinary 0...127 knob whose range is divided between the lanes.
    case laneKnob(laneCount: Int)

    /// The actions this can produce. A lane knob reaches every lane, so it counts as both steps.
    public var actions: [ControlAction] {
        switch self {
        case let .button(action): return [action]
        case let .encoder(_, clockwise, counterclockwise, _): return [clockwise, counterclockwise]
        case .laneKnob: return [.nextLane, .previousLane]
        }
    }
}

public struct ControlBinding: Codable, Hashable, Sendable {
    /// The port this applies to; nil means any port.
    public var source: MIDISource?
    public var trigger: ControlTrigger
    public var response: ControlResponse

    public init(source: MIDISource? = nil, trigger: ControlTrigger, response: ControlResponse) {
        self.source = source
        self.trigger = trigger
        self.response = response
    }
}

/// The saved table of which button does what. Plain Codable data: store it as JSON.
public struct ControlMapping: Codable, Hashable, Sendable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public var bindings: [ControlBinding]
    /// Zero-based channel whose notes always play the Beats lane.
    public var drumChannel: UInt8

    public init(bindings: [ControlBinding], drumChannel: UInt8 = 9) {
        formatVersion = Self.currentFormatVersion
        self.bindings = bindings
        self.drumChannel = drumChannel
    }

    /// The binding for a trigger. One tied to this port wins over one for any port.
    public func binding(for trigger: ControlTrigger, from source: MIDISource) -> ControlBinding? {
        bindings.first { $0.trigger == trigger && $0.source == source }
            ?? bindings.first { $0.trigger == trigger && $0.source == nil }
    }

    /// Everything he needs to make a song without the mouse that has no control yet.
    /// The app can offer learn mode for these.
    public var unassignedActions: [ControlAction] {
        let assigned = Set(bindings.flatMap(\.response.actions))
        return [.record, .play, .stop, .undo, .nextLane, .previousLane].filter { action in
            if assigned.contains(action) { return false }
            return !((action == .play || action == .stop) && assigned.contains(.playStop))
        }
    }
}

// MARK: - Defaults

extension ControlMapping {
    /// Starting point before anyone has used learn mode. NOT yet confirmed on our own MPK.
    ///
    /// Two groups, with different confidence:
    ///
    /// 1. `mpkMiniIV`: numbers published by others who have the keyboard. Likely right.
    /// 2. `genericTransport`: guesses that cover other keyboards or other modes. The MPK Mini IV
    ///    has not been reported to send any of them.
    public static let standard = ControlMapping(bindings: mpkMiniIV + genericTransport)

    /// The MPK Mini IV's DAW port, all on channel 1 (zero-based 0).
    ///
    /// Sources: Bitwig's MPK Mini IV extension (github.com/bitwig/bitwig-extensions,
    /// controllers/akai/mpkmk4) for every number here; the buttons also agree with
    /// github.com/philoSurfer/reason_akai_mpk_mini_mk4 and
    /// github.com/vieriemiliani/akai-mpk-mini-iv-reaper.
    ///
    /// Still to confirm: that the encoder sends CC 14 when no DAW has done Bitwig's sysex
    /// handshake, and that the buttons send with the PLUGIN/DAW button in either position.
    ///
    /// Reported on the same port but deliberately unused: encoder press 13, Shift 17, Loop 74,
    /// the "+" button 78, Tap 82 (Bitwig, Reaper) or 11 (Reason).
    public static let mpkMiniIV: [ControlBinding] = [
        cc(.daw, 76, .button(.playStop)),
        cc(.daw, 77, .button(.record)),
        cc(.daw, 73, .button(.undo)),
        cc(.daw, 14, .encoder(
            style: .twosComplement,
            clockwise: .nextLane,
            counterclockwise: .previousLane,
            clicksPerStep: 1
        )),
    ]

    /// Guesses, on the normal port only so they never double up with the DAW port.
    ///
    /// The standards (MMC, MIDI start/stop) have fixed meanings; whether a given keyboard sends
    /// them is the guess. CC 117/118/119 for stop/play/record is the layout of older Akai MPKs.
    /// No standard has an undo message, so there is no generic guess for it.
    public static let genericTransport: [ControlBinding] = [
        ControlBinding(source: .keys, trigger: .mmc(.stop), response: .button(.stop)),
        ControlBinding(source: .keys, trigger: .mmc(.pause), response: .button(.stop)),
        ControlBinding(source: .keys, trigger: .mmc(.play), response: .button(.play)),
        ControlBinding(source: .keys, trigger: .mmc(.deferredPlay), response: .button(.play)),
        ControlBinding(source: .keys, trigger: .mmc(.record), response: .button(.record)),
        ControlBinding(source: .keys, trigger: .realTime(.start), response: .button(.play)),
        ControlBinding(source: .keys, trigger: .realTime(.continue), response: .button(.play)),
        ControlBinding(source: .keys, trigger: .realTime(.stop), response: .button(.stop)),
        cc(.keys, 117, .button(.stop)),
        cc(.keys, 118, .button(.play)),
        cc(.keys, 119, .button(.record)),
    ]

    private static func cc(
        _ source: MIDISource, _ controller: UInt8, _ response: ControlResponse
    ) -> ControlBinding {
        ControlBinding(
            source: source,
            trigger: .controlChange(channel: 0, controller: controller),
            response: response
        )
    }
}
