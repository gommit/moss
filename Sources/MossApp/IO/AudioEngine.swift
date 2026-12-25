import AVFoundation
import Foundation

/// The live sound of the app: one sampler per lane plus a metronome, mixed to the speakers.
///
/// Threading, in two groups:
/// - Control calls (`start`, `stop`, `setLanes`, `setVolume`, `setMuted`, `setMasterVolume`)
///   return at once and run in order on a private serial queue. Loading a sound therefore never
///   blocks the UI or the notes of other lanes.
/// - Performance calls (`noteOn`, `noteOff`, `controlChange`, `pitchBend`, `allNotesOff`,
///   `click`) and the clock run immediately on the calling thread, from any thread.
///
/// Callbacks run on the main thread. Set them before `start()`.
final class AudioEngine {
    enum State: Equatable {
        case stopped
        /// Playing, with every sound loaded.
        case running
        /// Not running; a retry happens every second until it works or `stop()` is called.
        case failed(String)
    }

    var onStateChange: ((State) -> Void)?
    /// The engine restarted, for example because headphones were plugged in. Sample time started
    /// over and the sample rate may differ: re-anchor the loop to `currentSampleTime()`.
    var onRestart: (() -> Void)?
    /// Something went wrong but sound continues, for example an instrument that did not load.
    var onProblem: ((String) -> Void)?

    /// When false, notes scheduled ahead are sent by a system timer instead of by the sampler:
    /// a millisecond or so less tight. A switch for debugging on a real Mac. Set before `start()`.
    var usesSampleAccurateScheduling = true

    private let engine = AVAudioEngine()
    private let output: AVAudioOutputNode
    private let mixer: AVAudioMixerNode
    private let controlQueue = DispatchQueue(label: "moss.audio.control", qos: .userInitiated)
    private var configurationObserver: NSObjectProtocol?

    // Control queue only.
    private var wantsRunning = false
    private var hasStartedBefore = false
    private var retryIsPending = false
    private var format: AVAudioFormat?
    private var setups: [LaneSetup] = []
    /// Samplers of removed lanes, kept so opening another song needs no graph changes.
    private var spareVoices: [SamplerVoice] = []
    private var state = State.stopped

    private let clickVoice = SamplerVoice()
    private let clickSound = SoundBank.sounds(for: .beats)[0]

    // Under `lock`, shared with the performance threads.
    private let lock = NSLock()
    private var voices: [UUID: SamplerVoice] = [:]
    private var bufferFrames: Int64 = 512
    private var lastSampleRate: Double = 48_000

    private static let wantedBufferFrames: UInt32 = 256

    init() {
        output = engine.outputNode
        mixer = engine.mainMixerNode
        engine.attach(clickVoice.sampler)
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            // Never restart from inside the notification: that can deadlock the engine.
            guard let self = self else { return }
            self.controlQueue.async { self.configurationDidChange() }
        }
    }

    deinit {
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        engine.stop()
    }

    // MARK: - Control

    /// Starts sound. Safe to call again at any time: it does nothing while running, so also call
    /// it when the Mac wakes and when the app becomes active.
    func start() {
        controlQueue.async {
            self.wantsRunning = true
            if !self.engine.isRunning { self.startEngine() }
        }
    }

    func stop() {
        controlQueue.async {
            self.wantsRunning = false
            self.engine.stop()
            self.setState(.stopped)
        }
    }

    /// Makes the lanes match `newSetups`: adds, removes, and loads only sounds that changed.
    /// - Parameter completion: main thread, when every lane is playable. If the engine is not
    ///   running yet, sounds load when it starts and `completion` runs first.
    func setLanes(_ newSetups: [LaneSetup], completion: (() -> Void)? = nil) {
        controlQueue.async {
            self.applyLanes(newSetups)
            if let completion = completion { DispatchQueue.main.async { completion() } }
        }
    }

    /// 0...1.
    func setVolume(_ volume: Double, lane: UUID) {
        updateSetup(lane) { $0.volume = volume }
    }

    /// A muted lane keeps playing silently, so unmuting comes in mid-phrase.
    func setMuted(_ isMuted: Bool, lane: UUID) {
        updateSetup(lane) { $0.isMuted = isMuted }
    }

    /// 0...1.
    func setMasterVolume(_ volume: Double) {
        controlQueue.async { self.mixer.outputVolume = Float(min(max(volume, 0), 1)) }
    }

    // MARK: - Performance
    //
    // `at` is a sample time on this engine's clock. `nil` means now: use that for live playing.

    func noteOn(lane: UUID, pitch: UInt8, velocity: UInt8, at sampleTime: Int64? = nil) {
        send(lane, 0x90, pitch, velocity, at: sampleTime)
    }

    func noteOff(lane: UUID, pitch: UInt8, at sampleTime: Int64? = nil) {
        send(lane, 0x80, pitch, 0, at: sampleTime)
    }

    /// Controller 64 is the sustain pedal.
    func controlChange(lane: UUID, controller: UInt8, value: UInt8, at sampleTime: Int64? = nil) {
        send(lane, 0xB0, controller, value, at: sampleTime)
    }

    /// 0...16383, centre 8192.
    func pitchBend(lane: UUID, value: UInt16, at sampleTime: Int64? = nil) {
        send(lane, 0xE0, UInt8(value & 0x7F), UInt8((value >> 7) & 0x7F), at: sampleTime)
    }

    /// Releases every note and the pedal, including notes scheduled ahead but not yet sounding.
    func allNotesOff(lane: UUID) {
        let (voice, frames) = lookUp(lane)
        voice?.allNotesOff(clock: readClock(), bufferFrames: frames)
    }

    /// Every lane. Call it on stop.
    func allNotesOff() {
        lock.lock()
        let all = Array(voices.values)
        let frames = bufferFrames
        lock.unlock()
        let clock = readClock()
        for voice in all { voice.allNotesOff(clock: clock, bufferFrames: frames) }
    }

    /// Metronome click: high wood block on the accent, low wood block otherwise.
    func click(accent: Bool, at sampleTime: Int64? = nil) {
        lock.lock()
        let frames = bufferFrames
        lock.unlock()
        clickVoice.send(
            0x90, accent ? 76 : 77, accent ? 120 : 85,
            at: sampleTime, clock: sampleTime == nil ? nil : readClock(), bufferFrames: frames
        )
    }

    // MARK: - Clock

    /// Rate of the sample clock. Before the first start this is a guess; it can change on restart.
    var sampleRate: Double {
        lock.lock()
        defer { lock.unlock() }
        return lastSampleRate
    }

    /// The sample being heard now. `nil` when the engine is not running. Can be slightly negative
    /// just after starting.
    func currentSampleTime() -> Int64? { readClock()?.now }

    /// Where a CoreMIDI timestamp falls on the sample clock. `nil` when not running.
    func sampleTime(forHostTime hostTime: UInt64) -> Int64? {
        readClock()?.sampleTime(atHostTime: hostTime)
    }

    /// What to play next: now, and how far ahead events must already be scheduled.
    func tick(lookahead: TimeInterval) -> LoopTick? {
        guard let clock = readClock() else { return nil }
        lock.lock()
        let frames = bufferFrames
        lock.unlock()
        // Rendering runs ahead of hearing, so count the lookahead from whichever is later.
        let now = clock.now
        let rendered = clock.sampleTime + frames
        return LoopTick(now: now, horizon: max(now, rendered) + Int64(lookahead * clock.sampleRate))
    }

    /// For checking on a real Mac: the lane sampler's clock minus the output clock, in samples.
    /// Must be close to 0 (a few samples) for notes scheduled ahead to land on time.
    func samplerClockOffset(lane: UUID) -> Int64? {
        guard let outputClock = readClock(),
              let voice = lookUp(lane).voice,
              let samplerClock = AudioClock(voice.sampler.lastRenderTime)
        else { return nil }
        return samplerClock.sampleTime - outputClock.sampleTime(atHostTime: samplerClock.hostTime)
    }

    // VERIFY ON MAC: lastRenderTime has a valid host time, close to mach_absolute_time().
    private func readClock() -> AudioClock? {
        engine.isRunning ? AudioClock(output.lastRenderTime) : nil
    }

    // MARK: - Private, any thread

    private func lookUp(_ lane: UUID) -> (voice: SamplerVoice?, bufferFrames: Int64) {
        lock.lock()
        defer { lock.unlock() }
        return (voices[lane], bufferFrames)
    }

    private func send(_ lane: UUID, _ status: UInt8, _ data1: UInt8, _ data2: UInt8, at time: Int64?) {
        let (voice, frames) = lookUp(lane)
        voice?.send(
            status, data1, data2,
            at: time, clock: time == nil ? nil : readClock(), bufferFrames: frames
        )
    }

    // MARK: - Private, control queue

    private func configurationDidChange() {
        // VERIFY ON MAC: plugging in headphones and changing the output device both restart here.
        // The engine stops itself when the output format changes. If it is still running, nothing
        // that matters to us changed.
        guard wantsRunning, !engine.isRunning else { return }
        startEngine()
    }

    private func startEngine() {
        do {
            engine.stop()
            let format = try outputFormat()
            self.format = format
            // One sample rate from sampler to output, so there is one clock and no resampling.
            engine.connect(mixer, to: output, format: format)
            for voice in allVoices() { connect(voice, format: format) }

            let frames = OutputBufferSize.request(Self.wantedBufferFrames, for: output)
            engine.prepare()
            try engine.start()

            lock.lock()
            bufferFrames = Int64(frames ?? 512)
            lastSampleRate = format.sampleRate
            lock.unlock()

            for voice in allVoices() {
                voice.engineDidStart(sampleAccurate: usesSampleAccurateScheduling)
            }
            if hasStartedBefore, let onRestart = onRestart {
                DispatchQueue.main.async { onRestart() }
            }
            hasStartedBefore = true

            // Always reload: a sampler can lose its instrument when the output format changes.
            for setup in setups {
                applyMix(setup)
                loadSound(setup)
            }
            loadClick()
            setState(.running)
        } catch {
            setState(.failed(error.localizedDescription))
            retryLater()
        }
    }

    private func retryLater() {
        guard !retryIsPending else { return }
        retryIsPending = true
        controlQueue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self = self else { return }
            self.retryIsPending = false
            if self.wantsRunning, !self.engine.isRunning { self.startEngine() }
        }
    }

    private func outputFormat() throws -> AVAudioFormat {
        // VERIFY ON MAC: this is the new device's rate right after a device change.
        let hardware = output.outputFormat(forBus: 0)
        // Connecting with an invalid format raises an Objective-C exception, so check first.
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: hardware.sampleRate, channels: 2)
        else { throw AudioEngineError.noOutput }
        return format
    }

    private func applyLanes(_ newSetups: [LaneSetup]) {
        let newIDs = Set(newSetups.map(\.id))
        for old in setups where !newIDs.contains(old.id) {
            guard let voice = lookUp(old.id).voice else { continue }
            allNotesOff(lane: old.id)
            lock.lock()
            voices[old.id] = nil
            lock.unlock()
            spareVoices.append(voice)
        }
        setups = newSetups

        for setup in newSetups {
            if lookUp(setup.id).voice == nil {
                let voice = takeSpareVoice(preferring: setup.sound) ?? makeVoice()
                lock.lock()
                voices[setup.id] = voice
                lock.unlock()
            }
            applyMix(setup)
            // Before the first start there is no format to connect with; startEngine loads instead.
            if engine.isRunning, lookUp(setup.id).voice?.requestedSound != setup.sound {
                loadSound(setup)
            }
        }
    }

    private func takeSpareVoice(preferring sound: Sound) -> SamplerVoice? {
        if let index = spareVoices.firstIndex(where: { $0.requestedSound == sound }) {
            return spareVoices.remove(at: index)
        }
        return spareVoices.popLast()
    }

    private func makeVoice() -> SamplerVoice {
        let voice = SamplerVoice()
        engine.attach(voice.sampler)
        if engine.isRunning, let format = format {
            connect(voice, format: format)
            voice.engineDidStart(sampleAccurate: usesSampleAccurateScheduling)
        }
        return voice
    }

    private func allVoices() -> [SamplerVoice] {
        lock.lock()
        defer { lock.unlock() }
        return Array(voices.values) + spareVoices + [clickVoice]
    }

    private func connect(_ voice: SamplerVoice, format: AVAudioFormat) {
        engine.disconnectNodeOutput(voice.sampler)
        engine.connect(voice.sampler, to: mixer, format: format)
    }

    private func loadSound(_ setup: LaneSetup) {
        guard let voice = lookUp(setup.id).voice else { return }
        voice.allNotesOff()
        do {
            let loaded = try voice.load(setup.sound, fallback: setup.fallback)
            if loaded != setup.sound {
                report("Could not load \(setup.sound.name), using \(loaded.name) instead.")
            }
        } catch {
            report("Could not load \(setup.sound.name): \(error.localizedDescription)")
        }
    }

    private func loadClick() {
        do {
            _ = try clickVoice.load(clickSound, fallback: clickSound)
        } catch {
            report("Could not load the metronome: \(error.localizedDescription)")
        }
    }

    private func updateSetup(_ lane: UUID, _ change: @escaping (inout LaneSetup) -> Void) {
        controlQueue.async {
            guard let index = self.setups.firstIndex(where: { $0.id == lane }) else { return }
            change(&self.setups[index])
            self.applyMix(self.setups[index])
        }
    }

    private func applyMix(_ setup: LaneSetup) {
        lookUp(setup.id).voice?.sampler.volume = setup.gain
    }

    private func setState(_ newState: State) {
        guard newState != state else { return }
        state = newState
        if let onStateChange = onStateChange {
            DispatchQueue.main.async { onStateChange(newState) }
        }
    }

    private func report(_ problem: String) {
        if let onProblem = onProblem { DispatchQueue.main.async { onProblem(problem) } }
    }
}

enum AudioEngineError: Error, LocalizedError {
    case noOutput
    var errorDescription: String? { "No speakers or headphones found." }
}
