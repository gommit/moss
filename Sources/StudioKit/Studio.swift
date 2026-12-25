import ControlKit
import Foundation
import LoopKit
import SongKit

/// The whole app behind the screen: the open song, the loop, recording, the keyboard and saving.
///
/// Not thread safe, on purpose. The app calls everything here, including `tick`, on one serial
/// queue; tests call it directly. Callbacks happen on that same queue, before the call returns.
///
/// Time: MIDI arrives with its original host time, button presses count as "now", and playback is
/// scheduled up to the horizon given to `tick`.
///
/// Notes go to the take only from the lane being recorded. So pads always sound on Beats, but are
/// recorded only while Beats is the recording lane.
public final class Studio {
    public struct Options {
        public var isMetronomeOn = true
        /// Seconds from a sample's time on the output clock until it reaches his ears. The engine's
        /// clock already points at the sample leaving the output, so only the delay of the device
        /// itself (large for Bluetooth, tiny for a cable) would go here. The engine does not
        /// report it yet.
        public var outputLatency: TimeInterval = 0
        public init() {}
    }

    public static let maximumLanes = 8

    public var onSnapshot: ((StudioSnapshot) -> Void)?
    public var onPlayhead: ((StudioPlayhead) -> Void)?
    public private(set) var snapshot: StudioSnapshot
    public private(set) var playhead = StudioPlayhead()

    let output: AudioOutput
    let store: SongStore
    let mappingFile: MappingFile?
    let options: Options

    // The song.
    var song: Song
    /// False until a new song is first edited. Until then it is not written, so opening the app or
    /// pressing "new song" a few times leaves no empty songs behind.
    var songIsStored: Bool
    var songs: [SongListItem]
    /// Clears and removed lanes that undo can bring back, oldest first.
    var erasures: [Erasure] = []

    // The loop.
    var transport: Transport
    /// Nil when stopped, and between an engine restart and the next tick.
    var clock: LoopClock?
    /// After an engine restart: the beat to carry on from.
    var resumeBeat: Beats?
    /// Set when `tick` saw a restart before `engineRestarted()` was called.
    var restartAlreadyHandled = false
    var scheduler = LoopScheduler()
    var metronome: Metronome
    /// Everything before this has been handed to the output.
    var scheduled: (sample: Int64, beat: Beats) = (0, 0)
    var lastTick: (now: Int64, horizon: Int64)?
    /// The latest beat seen; the fallback while the engine has no clock.
    var lastBeat: Beats = 0
    var startBeat: Beats = 0
    var lastPlayheadSample: Int64?

    // The keyboard.
    var parsers: [String: MIDIParser] = [:]
    var router: ControlRouter
    var learnSession: LearnSession?
    var keyboards: [String] = []
    /// Lane each pitch now in the take was struck on, until its release is recorded.
    var takeHeld: [UInt8: Lane.ID] = [:]
    /// Pitches released while the pedal still holds them.
    var pedalHeld: Set<UInt8> = []
    var pedalLane: Lane.ID?
    var takeHasNotes = false

    // Messages.
    var audio = AudioStatus.starting
    var saveProblem: String?
    var notice: StudioNotice?
    private var noticeCount = 0

    /// An erasing edit and when it happened, on the scale of take sequence numbers.
    struct Erasure {
        enum Kind {
            case cleared([RemovedTake])
            case removed(Lane, index: Int)
        }
        var kind: Kind
        /// Takes with this sequence or higher were recorded afterwards.
        var nextTakeSequence: Int
    }

    /// Opens the most recent song, or a new one, ready to play.
    public init(
        output: AudioOutput, store: SongStore, mappingFile: MappingFile? = nil,
        options: Options = Options()
    ) {
        self.output = output
        self.store = store
        self.mappingFile = mappingFile
        self.options = options

        var problem: String?
        songs = []
        do {
            let contents = try store.contents()
            songs = contents.songs.map {
                SongListItem(id: $0.id, name: $0.name, modifiedAt: $0.modifiedAt)
            }
            // A copy made in Finder is not worth a message at every start.
            if let first = contents.unreadable.first(where: { !Self.isStrayCopy($0) }) {
                problem = first.error.localizedDescription
            }
        } catch {
            problem = error.localizedDescription
        }
        let stored = songs.lazy.compactMap { try? store.load($0.id) }.first
        song = Self.playable(stored ?? Song.newSong(name: Self.freeName(in: songs)))
        songIsStored = stored != nil

        let lane = Self.startingLane(of: song)
        transport = Transport(
            selectedLane: lane, loopLength: song.lengthInBeats, beatsPerBar: song.beatsPerBar)
        metronome = Metronome(
            beatsPerBar: song.beatsPerBar, clicksDuringPlayback: options.isMetronomeOn)
        router = ControlRouter(mapping: mappingFile?.load() ?? .standard)
        snapshot = StudioSnapshot(
            song: song, selectedLaneID: lane, transport: .stopped, canUndo: false,
            isMetronomeOn: options.isMetronomeOn, songs: [], keyboards: [], audio: .starting,
            saveProblem: nil, notice: nil, learn: nil, mapping: router.mapping)

        updateSongList()
        updateRouter()
        output.useLanes(song.lanes)
        if let problem { say(.problem(problem)) }
        publish()
    }

    // MARK: - Transport buttons

    /// The big button. Stopped: count in, then record. Playing: record at once. Recording: keep the
    /// take and go on playing.
    public func record() {
        guard hasSound() else { return }
        command(.record)
        publish()
    }

    /// A lane's own record button: moves there first, keeping any take on the lane he leaves.
    public func record(on lane: Lane.ID) {
        guard hasSound(), song.lanes.contains(where: { $0.id == lane }) else { return }
        select(lane)
        command(.record)
        publish()
    }

    /// Stops whatever is going on, otherwise plays from the top. A take in progress is kept.
    public func playStop() {
        if transport.state == .stopped { play() } else { stop() }
    }

    public func play() {
        guard hasSound() else { return }
        command(.play)
        publish()
    }

    public func stop() {
        command(.stop)
        publish()
    }

    public func setMetronome(_ isOn: Bool) {
        metronome.clicksDuringPlayback = isOn
        publish()
    }

    /// Recording must not fail silently, so say why nothing happens.
    private func hasSound() -> Bool {
        if transport.state != .stopped || output.currentSampleTime() != nil { return true }
        say(.soundNotReady)
        publish()
        return false
    }

    func command(_ command: Transport.Command) {
        let hadTake = transport.recorder != nil
        let beat = currentBeat()
        carryOut(transport.handle(command, at: beat))
        if !hadTake || transport.recorder == nil {
            takeHeld = [:]
            pedalHeld = []
            takeHasNotes = false
        }
        // A muted lane would swallow the take he is about to make.
        if let lane = armedLane { setMuted(false, onLane: lane) }
        if transport.state != .stopped { updatePlayhead(at: beat) }
    }

    private func carryOut(_ effects: [Transport.Effect]) {
        for effect in effects {
            switch effect {
            case .startClock(let beat):
                startClock(at: beat)
            case .stopClock:
                clock = nil
                resumeBeat = nil
                scheduler = LoopScheduler()
                output.allNotesOff()
                playhead = StudioPlayhead()
                onPlayhead?(playhead)
            case .recordingStarted:
                break
            case .takeFinished(let lane, let notes):
                if song.addTake(notes, to: lane) != nil { songChanged() }
            case .takeWasEmpty:
                say(.noNotesHeard)
            }
        }
    }

    var armedLane: Lane.ID? {
        switch transport.state {
        case .countIn(let lane), .recording(let lane): return lane
        case .stopped, .playing: return nil
        }
    }

    // MARK: - Time

    /// Call every few milliseconds while there is sound. Events up to `horizon` are handed to the
    /// output during the call.
    public func tick(now: Int64, horizon: Int64) {
        if let last = lastTick, last.now - now > Int64(output.sampleRate / 2), clock != nil {
            // The sample clock started over and `engineRestarted()` is still on its way.
            suspendClock()
            restartAlreadyHandled = true
        }
        lastTick = (now, horizon)
        if let beat = resumeBeat {
            resumeBeat = nil
            anchorClock(at: beat, sample: horizon)
        }
        guard let clock else { return }

        let beat = max(lastBeat, clock.absoluteBeat(atSample: now - latencySamples))
        lastBeat = beat
        carryOut(transport.advance(to: beat))
        schedule(upTo: horizon, now: now)

        if lastPlayheadSample.map({ now - $0 >= Int64(output.sampleRate / 60) }) ?? true {
            lastPlayheadSample = now
            updatePlayhead(at: beat)
        }
        publish()
    }

    /// Call when the engine has started again, for example after headphones were plugged in.
    /// The loop, and any recording, carries on from where it was at the next tick.
    public func engineRestarted() {
        if restartAlreadyHandled {
            restartAlreadyHandled = false
            // The tick may have come before the new sample rate was known.
            if clock?.sampleRate == output.sampleRate { return }
        }
        lastTick = nil
        if clock != nil { suspendClock() }
    }

    private func suspendClock() {
        resumeBeat = lastBeat
        clock = nil
        // Whatever was sounding died with the old engine.
        output.allNotesOff()
        scheduler = LoopScheduler()
    }

    private func startClock(at beat: Beats) {
        lastBeat = beat
        startBeat = beat
        guard let now = output.currentSampleTime() else {
            resumeBeat = beat
            return
        }
        // Start where the next tick begins to schedule, so the first note is not late.
        let rate = output.sampleRate
        var start = now + Int64(rate * 0.03)
        if let horizon = lastTick?.horizon, horizon >= now, Double(horizon - now) < rate / 4 {
            start = horizon
        }
        anchorClock(at: beat, sample: start)
    }

    private func anchorClock(at beat: Beats, sample: Int64) {
        clock = LoopClock(
            song: song, sampleRate: output.sampleRate, startSample: sample, startBeat: beat)
        scheduler = LoopScheduler()
        scheduled = (sample, beat)
        lastPlayheadSample = nil
    }

    private func schedule(upTo horizon: Int64, now: Int64) {
        guard let clock else { return }
        if now - scheduled.sample > Int64(output.sampleRate / 4) {
            // Fell far behind. Skip what was missed instead of playing it all at once.
            for event in scheduler.allNotesOff(at: scheduled.beat) {
                output.noteOff(lane: event.lane, pitch: event.pitch, at: nil)
            }
            scheduled = (now, clock.absoluteBeat(atSample: now))
        }
        guard horizon > scheduled.sample else { return }
        let end = clock.absoluteBeat(atSample: horizon)

        for click in metronome.clicks(from: scheduled.beat, to: end) {
            output.click(accent: click.isAccented, at: clock.sample(atBeat: click.beat))
        }
        let events = scheduler.events(
            from: scheduled.beat, to: end, song: song, transport: transport)
        for event in events {
            let sample = clock.sample(atBeat: event.beat)
            switch event.kind {
            case .noteOn(let velocity):
                output.noteOn(lane: event.lane, pitch: event.pitch, velocity: velocity, at: sample)
            case .noteOff:
                output.noteOff(lane: event.lane, pitch: event.pitch, at: sample)
            }
        }
        scheduled = (horizon, end)
    }

    private var latencySamples: Int64 { Int64(options.outputLatency * output.sampleRate) }

    func currentBeat() -> Beats {
        guard let clock, let now = output.currentSampleTime() else { return resumeBeat ?? lastBeat }
        return max(lastBeat, clock.absoluteBeat(atSample: now - latencySamples))
    }

    /// When a key was struck, in beats.
    func beat(atHostTime hostTime: UInt64) -> Beats {
        let now = currentBeat()
        guard let clock, let sample = output.sampleTime(forHostTime: hostTime) else { return now }
        let beat = clock.absoluteBeat(atSample: sample - latencySamples)
        // A stamp far from now is no real time: a virtual keyboard's zero, or an engine restart.
        return abs(beat - now) > 1 ? now : beat
    }

    private func updatePlayhead(at beat: Beats) {
        var next = StudioPlayhead()
        // Just after a start the first beat is still a few milliseconds away: show it already.
        let shown = max(beat, startBeat)
        if let position = clock?.position(atBeat: shown) {
            next.beat = position.beat + 1
            if position.isCountIn {
                next.countIn = Int((-shown).rounded(.up))
            } else {
                next.loopBeat = position.loopBeat
                next.bar = position.bar + 1
            }
        } else {
            next = playhead // Between an engine restart and the next tick.
        }
        next.liveNotes = transport.recorder?.notes(endingAt: beat) ?? []
        guard next != playhead else { return }
        playhead = next
        onPlayhead?(next)
    }

    // MARK: - Messages from the app

    public func audioStatusChanged(_ status: AudioStatus) {
        audio = status
        publish()
    }

    /// Something went wrong but the music goes on.
    public func report(_ kind: StudioNotice.Kind) {
        say(kind)
        publish()
    }

    /// Does nothing if a newer notice has taken its place.
    public func dismissNotice(_ id: StudioNotice.ID) {
        if notice?.id == id { notice = nil }
        publish()
    }

    public func saveStatusChanged(_ status: SongStore.SaveStatus) {
        switch status {
        case .saved: saveProblem = nil
        case .failed(let problem): saveProblem = problem
        }
        publish()
    }

    func say(_ kind: StudioNotice.Kind) {
        noticeCount += 1
        notice = StudioNotice(id: noticeCount, kind: kind)
    }

    /// Every public call ends here. Cheap when nothing changed.
    func publish() {
        var next = snapshot
        next.song = song
        next.selectedLaneID = transport.selectedLane
        next.transport = transport.state
        next.canUndo = takeHasNotes || !erasures.isEmpty || song.lanes.contains { !$0.takes.isEmpty }
        next.isMetronomeOn = metronome.clicksDuringPlayback
        next.songs = songs
        next.keyboards = keyboards
        next.audio = audio
        next.saveProblem = saveProblem
        next.notice = notice
        next.learn = learnSession.map { LearnStatus(target: $0.target, state: $0.state) }
        next.mapping = router.mapping
        guard next != snapshot else { return }
        snapshot = next
        onSnapshot?(next)
    }
}
