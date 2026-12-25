import AppKit
import Foundation
import SongKit
import StudioKit

/// Connects the studio to the Mac: sound, MIDI, the timer and the disk.
///
/// The studio lives on one serial queue. Everything that reaches it goes through `queue` here, and
/// everything it says is passed on to the main thread. The queue never waits for the main thread,
/// so the main thread may wait for the queue.
final class StudioRunner: @unchecked Sendable {
    /// Set both before `start()`.
    var onSnapshot: (@MainActor (StudioSnapshot) -> Void)?
    var onPlayhead: (@MainActor (StudioPlayhead) -> Void)?
    let firstSnapshot: StudioSnapshot

    private let queue = DispatchQueue(label: "moss.studio", qos: .userInteractive)
    private let audio = AudioEngine()
    private let studio: Studio
    private let store: SongStore
    private let midi: MIDIInput
    private let timer: LoopTimer
    private var wakeObserver: NSObjectProtocol?

    /// Opens the most recent song. Main thread.
    init(folder: URL, options: Studio.Options) {
        let store = SongStore(
            library: SongLibrary(directory: folder.appendingPathComponent("Songs", isDirectory: true)))
        let studio = Studio(
            output: audio, store: store,
            mappingFile: MappingFile(url: folder.appendingPathComponent("controls.json")),
            options: options)
        let queue = self.queue
        self.store = store
        self.studio = studio
        firstSnapshot = studio.snapshot
        midi = MIDIInput { message in
            queue.async {
                studio.receive(message.bytes, hostTime: message.hostTime, port: message.sourceName)
            }
        }
        timer = LoopTimer(engine: audio) { tick in
            // Waiting keeps ticks from piling up if the studio is briefly busy.
            queue.sync { studio.tick(now: tick.now, horizon: tick.horizon) }
        }
    }

    /// Main thread, once.
    func start() {
        // Nothing runs on the queue yet, so the studio may be touched directly here.
        if let onSnapshot {
            studio.onSnapshot = { snapshot in
                DispatchQueue.main.async { MainActor.assumeIsolated { onSnapshot(snapshot) } }
            }
        }
        if let onPlayhead {
            studio.onPlayhead = { playhead in
                DispatchQueue.main.async { MainActor.assumeIsolated { onPlayhead(playhead) } }
            }
        }
        store.onSaveStatus = { [weak self] status in
            self?.perform { $0.saveStatusChanged(status) }
        }

        audio.onStateChange = { [weak self] state in
            let status: AudioStatus
            switch state {
            case .stopped: status = .starting
            case .running: status = .ready
            case .failed(let message): status = .failed(message)
            }
            self?.perform { $0.audioStatusChanged(status) }
        }
        audio.onRestart = { [weak self] in self?.perform { $0.engineRestarted() } }
        audio.onProblem = { [weak self] problem in self?.perform { $0.report(.problem(problem)) } }
        audio.start()

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.audio.start() }

        midi.onSourcesChanged = { [weak self] names in self?.perform { $0.portsChanged(names) } }
        lookForKeyboards()
        timer.start()
    }

    /// Runs on the studio's queue, in the order of the calls.
    func perform(_ work: @escaping (Studio) -> Void) {
        queue.async { [studio] in work(studio) }
    }

    func exportPlan() async -> ExportPlan? {
        await withCheckedContinuation { continuation in
            queue.async { [studio] in continuation.resume(returning: studio.exportPlan()) }
        }
    }

    /// Also when the app becomes active: a harmless second chance if sound or MIDI did not start.
    func lookForKeyboards() {
        do {
            try midi.start()
        } catch {
            let message = error.localizedDescription
            perform { $0.report(.problem(message)) }
        }
    }

    func startAudio() { audio.start() }

    /// Ends and writes everything. Returns false if the song could not be saved.
    func save() -> Bool {
        queue.sync { studio.prepareToQuit() }
    }

    func shutDown() {
        timer.stop()
        midi.stop()
        audio.stop()
    }
}
