import ControlKit
import Foundation
import SongKit

// What comes in from MIDI keyboards, and teaching the app which button does what.
extension Studio {
    /// Raw MIDI bytes, with the time they were played and the name of the port they came in on.
    public func receive(_ bytes: [UInt8], hostTime: UInt64, port: String) {
        guard let source = MIDISource(portName: port) else { return }
        for message in parsers[port, default: MIDIParser()].parse(bytes) {
            if learnSession != nil {
                learnSession?.consume(message, from: source)
            } else {
                let seconds = output.sampleTime(forHostTime: hostTime)
                    .map { Double($0) / output.sampleRate }
                handle(router.route(message, from: source, at: seconds), hostTime: hostTime)
            }
        }
        publish()
    }

    /// Call with the names of all connected ports whenever they change.
    public func portsChanged(_ names: [String]) {
        let listened = names.filter { MIDISource(portName: $0) != nil }
        if keyboards.contains(where: { !listened.contains($0) }) {
            letGoOfKeys() // A key held while the cable came out would sound for ever.
            parsers = parsers.filter { listened.contains($0.key) }
        }
        keyboards = listened
        publish()
    }

    private func handle(_ event: RoutedEvent, hostTime: UInt64?) {
        switch event {
        case .ignored:
            break
        case .control(let action):
            perform(action)
        case .perform(let event, let index):
            guard song.lanes.indices.contains(index) else { return }
            perform(event, lane: song.lanes[index].id, hostTime: hostTime)
        }
    }

    private func perform(_ action: ControlAction) {
        switch action {
        case .record: record()
        case .play: play()
        case .stop: stop()
        case .playStop: playStop()
        case .undo: undo()
        case .nextLane: stepLane(by: 1)
        case .previousLane: stepLane(by: -1)
        case .selectLane(let index):
            if song.lanes.indices.contains(index) { selectLane(song.lanes[index].id) }
        }
    }

    // MARK: - Playing

    /// Sounds at once, whatever the transport is doing, and goes into the take if its lane is the
    /// one being recorded.
    private func perform(_ event: PerformanceEvent, lane: Lane.ID, hostTime: UInt64?) {
        func played() -> Beats { hostTime.map(beat(atHostTime:)) ?? currentBeat() }

        switch event {
        case .noteOn(let pitch, let velocity):
            output.noteOn(lane: lane, pitch: pitch, velocity: velocity, at: nil)
            guard lane == armedLane else { return }
            transport.noteOn(pitch: pitch, velocity: velocity, at: played())
            takeHeld[pitch] = lane
            pedalHeld.remove(pitch)
            takeHasNotes = true

        case .noteOff(let pitch):
            output.noteOff(lane: lane, pitch: pitch, at: nil)
            guard takeHeld[pitch] == lane else { return }
            if pedalLane == lane {
                pedalHeld.insert(pitch)
            } else {
                takeHeld[pitch] = nil
                transport.noteOff(pitch: pitch, at: played())
            }

        case .sustain(let value):
            output.controlChange(lane: lane, controller: 64, value: value, at: nil)
            if value >= 64 {
                pedalLane = lane
            } else if pedalLane == lane {
                pedalLane = nil
                // The song stores only notes, so the pedal is recorded as longer notes. Without
                // this a part played with the pedal would come back choppy.
                for pitch in pedalHeld {
                    takeHeld[pitch] = nil
                    transport.noteOff(pitch: pitch, at: played())
                }
                pedalHeld = []
            }

        case .modulation(let value):
            output.controlChange(lane: lane, controller: 1, value: value, at: nil)
        case .pitchBend(let value):
            output.pitchBend(lane: lane, value: UInt16(min(max(value + 8192, 0), 16383)), at: nil)
        case .channelPressure, .polyPressure:
            break // The General MIDI sounds do not use it.
        }
    }

    /// Before anything that changes which lane a held key belongs to.
    func letGoOfKeys() {
        for event in router.releaseAll() { handle(event, hostTime: nil) }
    }

    // MARK: - Learning buttons

    /// "Press the button you want." Until it is accepted or cancelled, the keyboard only answers
    /// this question. Stops the loop first, keeping any take.
    public func startLearning(_ target: LearnSession.Target) {
        letGoOfKeys()
        command(.stop)
        learnSession = LearnSession(target: target, mapping: router.mapping)
        publish()
    }

    /// Starts using the button found. Does nothing until one has been.
    public func acceptLearning() {
        guard let mapping = learnSession?.accept() else { return }
        learnSession = nil
        use(mapping)
    }

    public func retryLearning() {
        learnSession?.retry()
        publish()
    }

    public func cancelLearning() {
        learnSession = nil
        publish()
    }

    public func resetControls() {
        learnSession = nil
        letGoOfKeys()
        use(.standard)
    }

    private func use(_ mapping: ControlMapping) {
        router.mapping = mapping
        do {
            try mappingFile?.save(mapping)
        } catch {
            say(.problem(error.localizedDescription))
        }
        publish()
    }
}
