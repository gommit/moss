import Foundation

/// Something to play on a lane's instrument.
public enum PerformanceEvent: Hashable, Sendable {
    case noteOn(note: UInt8, velocity: UInt8)
    case noteOff(note: UInt8)
    /// Raw CC 64 value; 64 and up is pedal down.
    case sustain(UInt8)
    case modulation(UInt8)
    /// -8192...8191.
    case pitchBend(Int)
    case channelPressure(UInt8)
    case polyPressure(note: UInt8, pressure: UInt8)
}

public enum RoutedEvent: Hashable, Sendable {
    case control(ControlAction)
    case perform(PerformanceEvent, lane: Int)
    /// Nothing to do: releases of mapped buttons, clock, unknown messages, duplicates.
    case ignored
}

/// Decides whether each message is a command for the app or music for a lane.
///
/// The app owns the lane selection and keeps `selectedLane` up to date; the router never
/// changes it. Not thread safe: use it from one queue, for all ports together.
public struct ControlRouter: Sendable {
    public var mapping: ControlMapping {
        didSet { if mapping != oldValue { encoderClicks = [:]; knobLanes = [:] } }
    }
    /// Where the keys play. Notes already held keep the lane they started on.
    public var selectedLane: Int
    /// Where the pads play.
    public var beatsLane: Int

    /// Two transport messages closer together than this, from different bindings, are one press.
    static let echoWindow: TimeInterval = 0.08

    private struct Key: Hashable, Sendable {
        var channel: UInt8
        var note: UInt8
    }
    private struct Held: Sendable {
        var source: MIDISource
        var lane: Int
    }
    private var heldNotes: [Key: Held] = [:]
    /// Lane whose pedal or bend is currently engaged, per channel, so it gets the release.
    private var pedalLanes: [UInt8: Int] = [:]
    private var bendLanes: [UInt8: Int] = [:]
    private var encoderClicks: [ControlBinding: Int] = [:]
    private var knobLanes: [ControlBinding: Int] = [:]
    private var lastTransport: (binding: ControlBinding, time: TimeInterval)?

    public init(mapping: ControlMapping = .standard, selectedLane: Int = 0, beatsLane: Int = 0) {
        self.mapping = mapping
        self.selectedLane = selectedLane
        self.beatsLane = beatsLane
    }

    /// - Parameter time: when the message arrived, in seconds on any steady clock. With it, a
    ///   button that sends two kinds of transport message at once acts only once.
    public mutating func route(
        _ message: MIDIMessage, from source: MIDISource = .keys, at time: TimeInterval? = nil
    ) -> RoutedEvent {
        // A held note must always be released, even if its key was mapped in the meantime.
        if case let .noteOff(channel, note, _) = message,
           let held = heldNotes[Key(channel: channel, note: note)] {
            guard held.source == source else { return .ignored }
            heldNotes[Key(channel: channel, note: note)] = nil
            return .perform(.noteOff(note: note), lane: held.lane)
        }
        if let trigger = ControlTrigger(message),
           let binding = mapping.binding(for: trigger, from: source) {
            guard let action = action(for: binding, message: message),
                  !isEcho(action, of: binding, at: time) else { return .ignored }
            return .control(action)
        }
        return performance(message, from: source)
    }

    /// Lets go of everything that is sounding. Send the returned events to the instruments.
    /// Call when the keyboard is unplugged and before starting a `LearnSession`.
    public mutating func releaseAll() -> [RoutedEvent] {
        var events: [RoutedEvent] = heldNotes
            .sorted { ($0.key.channel, $0.key.note) < ($1.key.channel, $1.key.note) }
            .map { .perform(.noteOff(note: $0.key.note), lane: $0.value.lane) }
        events += Set(pedalLanes.values).sorted().map { .perform(.sustain(0), lane: $0) }
        events += Set(bendLanes.values).sorted().map { .perform(.pitchBend(0), lane: $0) }
        heldNotes = [:]
        pedalLanes = [:]
        bendLanes = [:]
        encoderClicks = [:]
        return events
    }

    // MARK: - Controls

    private mutating func action(
        for binding: ControlBinding, message: MIDIMessage
    ) -> ControlAction? {
        switch binding.response {
        case let .button(action):
            // Stateless on purpose: some MPK buttons send only the press, never a release.
            switch message {
            case .noteOff, .controlChange(_, _, 0): return nil
            default: return action
            }

        case let .encoder(style, clockwise, counterclockwise, clicksPerStep):
            guard case let .controlChange(_, _, value) = message else { return nil }
            let direction = style.delta(value).signum()
            guard direction != 0 else { return nil }
            var clicks = encoderClicks[binding] ?? 0
            if clicks.signum() == -direction { clicks = 0 }
            clicks += direction
            guard abs(clicks) >= max(1, clicksPerStep) else {
                encoderClicks[binding] = clicks
                return nil
            }
            encoderClicks[binding] = 0
            return direction > 0 ? clockwise : counterclockwise

        case let .laneKnob(laneCount):
            guard case let .controlChange(_, _, value) = message else { return nil }
            let count = max(1, min(laneCount, 128))
            let lane = Int(value) * count / 128
            if let current = knobLanes[binding] {
                if lane == current { return nil }
                // Stay put until clearly past the edge, so a knob resting there cannot flicker.
                let margin = count <= 16 ? 2 : 0
                let edge = lane > current ? Int(value) - margin : Int(value) + margin
                if max(0, min(127, edge)) * count / 128 == current { return nil }
            }
            knobLanes[binding] = lane
            return .selectLane(lane)
        }
    }

    private mutating func isEcho(
        _ action: ControlAction, of binding: ControlBinding, at time: TimeInterval?
    ) -> Bool {
        guard action.isTransport, let time else { return false }
        if let last = lastTransport, last.binding != binding,
           abs(time - last.time) < Self.echoWindow {
            return true
        }
        lastTransport = (binding, time)
        return false
    }

    // MARK: - Music

    private mutating func performance(
        _ message: MIDIMessage, from source: MIDISource
    ) -> RoutedEvent {
        switch message {
        case let .noteOn(channel, note, velocity):
            let key = Key(channel: channel, note: note)
            // The same pad reported on both ports sounds once.
            if let held = heldNotes[key], held.source != source { return .ignored }
            let lane = heldNotes[key]?.lane ?? lane(for: channel)
            heldNotes[key] = Held(source: source, lane: lane)
            return .perform(.noteOn(note: note, velocity: velocity), lane: lane)

        case let .polyPressure(channel, note, pressure):
            guard let held = heldNotes[Key(channel: channel, note: note)],
                  held.source == source else { return .ignored }
            return .perform(.polyPressure(note: note, pressure: pressure), lane: held.lane)

        case let .controlChange(channel, 64, value):
            let lane = pedalLanes[channel] ?? lane(for: channel)
            pedalLanes[channel] = value >= 64 ? lane : nil
            return .perform(.sustain(value), lane: lane)

        case let .controlChange(channel, 1, value):
            return .perform(.modulation(value), lane: lane(for: channel))

        case let .pitchBend(channel, value):
            let lane = bendLanes[channel] ?? lane(for: channel)
            bendLanes[channel] = value != 0 ? lane : nil
            return .perform(.pitchBend(value), lane: lane)

        case let .channelPressure(channel, pressure):
            return .perform(.channelPressure(pressure), lane: lane(for: channel))

        case .noteOff, .controlChange, .programChange, .mmc, .realTime, .sysEx:
            return .ignored
        }
    }

    private func lane(for channel: UInt8) -> Int {
        channel == mapping.drumChannel ? beatsLane : selectedLane
    }
}
