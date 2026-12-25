import Foundation

/// "Press the button you want to use for Record."
///
/// Feed it every message while the prompt is up (instead of the router), show `state`, and when
/// it reaches `.proposed` either `accept()` for the new mapping or `retry()`.
public struct LearnSession: Sendable {
    public enum Target: Hashable, Sendable {
        /// A button, pad or key for one action.
        case button(ControlAction)
        /// The encoder (or a plain knob) that moves between lanes. Asks for a few clicks to
        /// the right, then a few to the left: one direction alone does not tell styles apart.
        case laneSelector(laneCount: Int)
    }

    public enum State: Hashable, Sendable {
        /// "Press it now", or "turn it to the right".
        case listening
        /// "Now turn it to the left."
        case turnBack
        case proposed(Proposal)
        /// The turns made no sense together. Keeps listening from the start.
        case unclear
    }

    /// Things worth telling the grown-up before accepting.
    public enum Warning: Hashable, Sendable {
        /// This piano key would stop playing notes.
        case takesPianoKey
        /// This pad would stop playing beats.
        case takesPad
        /// The sustain pedal would stop sustaining.
        case takesSustainPedal
    }

    public struct Proposal: Hashable, Sendable {
        public var binding: ControlBinding
        /// Existing bindings on the same control that do something else. Accepting removes them.
        public var conflicts: [ControlBinding]
        public var warning: Warning?
    }

    private struct Address: Hashable, Sendable {
        var source: MIDISource
        var trigger: ControlTrigger
    }

    /// Messages needed in each direction.
    static let turnsNeeded = 3

    public let target: Target
    public let mapping: ControlMapping
    public private(set) var state: State = .listening

    /// Controls that sent a half-way value and might be soft pads or knobs.
    private var undecided: Set<Address> = []
    /// Controls that turned out to be knobs, not buttons.
    private var knobs: Set<Address> = []
    private var rightTurns: [Address: [UInt8]] = [:]
    private var turning: Address?
    private var leftTurns: [UInt8] = []

    public init(target: Target, mapping: ControlMapping) {
        self.target = target
        self.mapping = mapping
    }

    @discardableResult
    public mutating func consume(_ message: MIDIMessage, from source: MIDISource = .keys) -> State {
        if case .proposed = state { return state }
        // Clock, active sensing, pressure, pitch bend and other sysex have no trigger.
        guard let trigger = ControlTrigger(message) else { return state }
        let address = Address(source: source, trigger: trigger)
        switch target {
        case let .button(action):
            if isPress(message, at: address) { propose(.button(action), at: address) }
        case let .laneSelector(laneCount):
            if case let .controlChange(_, _, value) = message {
                turn(value, at: address, laneCount: laneCount)
            }
        }
        return state
    }

    /// Start over with the same question.
    public mutating func retry() { self = LearnSession(target: target, mapping: mapping) }

    /// The mapping with the proposal written in, or nil if there is none yet. Replaces whatever
    /// this control did before, and the control that did this job before.
    public func accept() -> ControlMapping? {
        guard case let .proposed(proposal) = state else { return nil }
        var result = mapping
        result.bindings.removeAll { old in
            if old.trigger == proposal.binding.trigger { return true }
            // A new Record button replaces the old one, a new lane encoder the old encoder. A
            // button for "next lane" lives happily beside the encoder.
            switch (proposal.binding.response, old.response) {
            case let (.button(new), .button(existing)): return new == existing
            case (.button, _), (_, .button): return false
            default: return true
            }
        }
        result.bindings.append(proposal.binding)
        return result
    }

    // MARK: - Buttons

    private mutating func isPress(_ message: MIDIMessage, at address: Address) -> Bool {
        switch message {
        case .noteOff, .controlChange(_, 1, _): // releases, and a brushed mod wheel
            return false
        case let .controlChange(_, _, value):
            if knobs.contains(address) { return false }
            switch value {
            case 0:
                // Release of a soft press on a pad that sends its velocity.
                return undecided.contains(address)
            case 127 where !undecided.contains(address):
                return true
            default:
                // A second value without a release in between means it is a knob.
                if !undecided.insert(address).inserted { knobs.insert(address) }
                return false
            }
        default:
            return true
        }
    }

    // MARK: - Encoders

    private mutating func turn(_ value: UInt8, at address: Address, laneCount: Int) {
        guard let turning else {
            // One detent may bounce; the first control to send enough values is the one meant.
            rightTurns[address, default: []].append(value)
            if rightTurns[address]!.count >= Self.turnsNeeded {
                self.turning = address
                state = .turnBack
            } else {
                state = .listening
            }
            return
        }
        guard turning == address, let right = rightTurns[address], let last = right.last else { return }

        if leftTurns.isEmpty, isStillTurningRight(value, after: right) {
            // Hold on to the latest value: a knob's way back starts from there.
            if value != last { rightTurns[address]!.append(value) }
            return
        }
        leftTurns.append(value)
        guard leftTurns.count >= Self.turnsNeeded else { return }

        if Self.isSweep(right), Self.isSweep([right.last!] + leftTurns) {
            propose(.laneKnob(laneCount: laneCount), at: address)
        } else if let (style, reversed) = Self.encoderStyle(right: right, left: leftTurns) {
            propose(
                .encoder(
                    style: style,
                    clockwise: reversed ? .previousLane : .nextLane,
                    counterclockwise: reversed ? .nextLane : .previousLane,
                    clicksPerStep: 1
                ),
                at: address
            )
        } else {
            retry()
            state = .unclear
        }
    }

    private func isStillTurningRight(_ value: UInt8, after right: [UInt8]) -> Bool {
        if Self.isSweep(right) {
            let previous = right[right.count - 2], last = right[right.count - 1]
            if value == last || Self.isSweep([previous, last, value]) { return true }
            // A small step back is a knob turning round; anything else may be a fast encoder.
            if abs(Int(value) - Int(last)) <= Self.largestKnobStep { return false }
        }
        return Self.zone(value) == Self.zone(right[0])
    }

    static let largestKnobStep = 16

    /// Values that only go up or only go down, in small steps: an absolute knob.
    private static func isSweep(_ values: [UInt8]) -> Bool {
        let steps = zip(values.dropFirst(), values).map { Int($0) - Int($1) }
        guard let first = steps.first else { return false }
        return steps.allSatisfy {
            $0 != 0 && $0.signum() == first.signum() && abs($0) <= largestKnobStep
        }
    }

    /// The four places encoder values fall: just above 0, just below 64, just above 64, just below 128.
    private enum Zone { case aboveZero, belowMiddle, aboveMiddle, belowTop }

    private static func zone(_ value: UInt8) -> Zone? {
        switch value {
        case 1...31: return .aboveZero
        case 32...63: return .belowMiddle
        case 65...95: return .aboveMiddle
        case 96...127: return .belowTop
        default: return nil
        }
    }

    /// `reversed` means the encoder counts down when turned right.
    static func encoderStyle(
        right: [UInt8], left: [UInt8]
    ) -> (style: EncoderStyle, reversed: Bool)? {
        let rights = Set(right.map(zone)), lefts = Set(left.map(zone))
        guard rights.count == 1, lefts.count == 1,
              let right = rights.first!, let left = lefts.first! else { return nil }
        switch (right, left) {
        case (.aboveZero, .belowTop): return (.twosComplement, false)
        case (.belowTop, .aboveZero): return (.twosComplement, true)
        case (.aboveZero, .aboveMiddle): return (.signedBit, false)
        case (.aboveMiddle, .aboveZero): return (.signedBit, true)
        case (.aboveMiddle, .belowMiddle): return (.binaryOffset, false)
        case (.belowMiddle, .aboveMiddle): return (.binaryOffset, true)
        default: return nil
        }
    }

    // MARK: - Proposing

    private mutating func propose(_ response: ControlResponse, at address: Address) {
        let binding = ControlBinding(
            source: address.source, trigger: address.trigger, response: response)
        // Port is ignored: the same number on another port is most likely the same button.
        let conflicts = mapping.bindings.filter {
            $0.trigger == address.trigger && $0.response != response
        }
        var warning: Warning?
        switch address.trigger {
        case let .note(channel, _):
            warning = channel == mapping.drumChannel ? .takesPad : .takesPianoKey
        case .controlChange(_, 64):
            warning = .takesSustainPedal
        default:
            break
        }
        state = .proposed(Proposal(binding: binding, conflicts: conflicts, warning: warning))
    }
}
