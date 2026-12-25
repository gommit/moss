import AVFoundation
import Foundation

/// One sampler and the bookkeeping that keeps it from leaving notes hanging.
///
/// `send` and `allNotesOff` are safe from any thread. Everything else belongs to
/// `AudioEngine`'s control queue.
final class SamplerVoice {
    let sampler = AVAudioUnitSampler()
    /// The sound last asked for, even if its fallback was loaded. `nil` means it needs loading.
    /// Control queue only.
    private(set) var requestedSound: Sound?

    private let lock = NSLock()
    // All below: under `lock`.
    private var isReady = false
    private var scheduleBlock: AUScheduleMIDIEventBlock?
    private var heldNotes = [Bool](repeating: false, count: 128)
    private var latestScheduled = Int64.min

    /// Plays late-due events when the sampler cannot schedule ahead by itself.
    private static let fallbackQueue = DispatchQueue(label: "moss.audio.fallback", qos: .userInteractive)

    // MARK: - Control queue

    /// Notes are ignored while loading, because an empty sampler plays a bare test tone.
    /// Returns the sound that was actually loaded.
    func load(_ sound: Sound, fallback: Sound) throws -> Sound {
        setReady(false)
        // Ready even after a failure: a plain tone is better than a dead lane.
        defer { setReady(true) }
        let loaded = try InstrumentLoader.load(sound, fallback: fallback, into: sampler)
        requestedSound = sound
        return loaded
    }

    /// Call after every engine start: the clock has restarted, the block may be a new one, and
    /// the instrument may be gone. Notes are ignored until the next `load`.
    func engineDidStart(sampleAccurate: Bool) {
        requestedSound = nil
        let block = sampleAccurate ? sampler.auAudioUnit.scheduleMIDIEventBlock : nil
        lock.lock()
        isReady = false
        scheduleBlock = block
        latestScheduled = Int64.min
        lock.unlock()
    }

    private func setReady(_ ready: Bool) {
        lock.lock()
        isReady = ready
        lock.unlock()
    }

    // MARK: - Any thread

    /// Sends a three-byte message on channel 1.
    /// - Parameters:
    ///   - sampleTime: when it should sound; `nil`, or a time already rendered, means right away.
    ///   - bufferFrames: the output buffer size, used to tell what is already rendered.
    func send(
        _ status: UInt8, _ data1: UInt8, _ data2: UInt8,
        at sampleTime: Int64? = nil, clock: AudioClock? = nil, bufferFrames: Int64 = 0
    ) {
        let note = Int(data1 & 0x7F)
        let isNoteOn = status == 0x90 && data2 > 0
        let isNoteOff = status == 0x80 || (status == 0x90 && data2 == 0)

        var due: Int64?
        if let time = sampleTime, let clock = clock, time >= clock.sampleTime + bufferFrames {
            due = time
        }

        lock.lock()
        if isNoteOn && !isReady {
            lock.unlock()
            return
        }
        if isNoteOn { heldNotes[note] = true }
        if isNoteOff { heldNotes[note] = false }
        if let time = due { latestScheduled = max(latestScheduled, time) }
        let block = scheduleBlock
        lock.unlock()

        guard let time = due, let clock = clock else {
            sampler.sendMIDIEvent(status, data1: data1 & 0x7F, data2: data2 & 0x7F)
            return
        }
        if let block = block {
            // VERIFY ON MAC: the sampler's own clock equals the output clock (see
            // AudioEngine.samplerClockOffset). If loop playback is silent or bunched up, set
            // AudioEngine.usesSampleAccurateScheduling to false.
            let bytes: [UInt8] = [status, data1 & 0x7F, data2 & 0x7F]
            bytes.withUnsafeBufferPointer { buffer in
                if let base = buffer.baseAddress {
                    block(AUEventSampleTime(time), 0, buffer.count, base)
                }
            }
        } else {
            let delay = max(0, Double(time - clock.now) / clock.sampleRate)
            Self.fallbackQueue.asyncAfter(deadline: .now() + delay) { [sampler] in
                sampler.sendMIDIEvent(status, data1: data1 & 0x7F, data2: data2 & 0x7F)
            }
        }
    }

    /// Silences the lane now, and once more just after the last event already scheduled ahead,
    /// so a note on that is still on its way cannot hang.
    func allNotesOff(clock: AudioClock? = nil, bufferFrames: Int64 = 0) {
        lock.lock()
        let held = heldNotes.indices.filter { heldNotes[$0] }
        let last = latestScheduled
        lock.unlock()

        silence(held, at: nil, clock: clock, bufferFrames: bufferFrames)
        if let clock = clock, last >= clock.sampleTime {
            silence(held, at: last + 1, clock: clock, bufferFrames: bufferFrames)
        }
    }

    private func silence(_ notes: [Int], at time: Int64?, clock: AudioClock?, bufferFrames: Int64) {
        func send(_ status: UInt8, _ data1: UInt8, _ data2: UInt8) {
            self.send(status, data1, data2, at: time, clock: clock, bufferFrames: bufferFrames)
        }
        send(0xB0, 64, 0) // Sustain pedal up.
        for note in notes { send(0x80, UInt8(note), 0) }
        send(0xB0, 123, 0) // All notes off.
        send(0xE0, 0, 64) // Pitch bend to centre.
    }
}
