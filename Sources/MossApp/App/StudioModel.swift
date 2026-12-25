import AppKit
import Combine
import Foundation
import SongKit
import StudioKit

/// The playhead has a publisher of its own: it moves 60 times a second and only the views that
/// follow it should be redrawn.
@MainActor
final class PlayheadModel: ObservableObject {
    @Published fileprivate(set) var value = StudioPlayhead()
}

/// What the views see. Holds the latest snapshot and passes what he does on to the studio.
@MainActor
final class StudioModel: ObservableObject {
    @Published private(set) var snapshot: StudioSnapshot
    @Published private(set) var isExporting = false
    let playhead = PlayheadModel()

    private let runner: StudioRunner
    private static let metronomeKey = "metronomeIsOn"

    init() {
        var options = Studio.Options()
        options.isMetronomeOn =
            UserDefaults.standard.object(forKey: Self.metronomeKey) as? Bool ?? true
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        runner = StudioRunner(
            folder: support.appendingPathComponent("Moss", isDirectory: true), options: options)
        snapshot = runner.firstSnapshot
        runner.onSnapshot = { [weak self] in self?.snapshot = $0 }
        runner.onPlayhead = { [weak self] in self?.playhead.value = $0 }
        runner.start()
    }

    /// For example `model.send { $0.record() }`.
    func send(_ intent: @escaping (Studio) -> Void) {
        runner.perform(intent)
    }

    func toggleMetronome() {
        let isOn = !snapshot.isMetronomeOn
        UserDefaults.standard.set(isOn, forKey: Self.metronomeKey)
        send { $0.setMetronome(isOn) }
    }

    func appBecameActive() {
        runner.startAudio()
        runner.lookForKeyboards()
    }

    func save() -> Bool { runner.save() }
    func shutDown() { runner.shutDown() }

    // MARK: - Export

    func exportAudio() {
        export { plan, folder in
            let lanes = plan.song.lanes.map(LaneSetup.init)
            let events = plan.events.map {
                RenderEvent(
                    laneIndex: $0.laneIndex, time: $0.time, kind: $0.isNoteOn ? .noteOn : .noteOff,
                    pitch: $0.pitch, velocity: $0.velocity)
            }
            func render(_ format: AudioExportFormat) async throws -> URL {
                let url = ExportPlan.freeURL(
                    in: folder, name: plan.song.name, fileExtension: format.fileExtension)
                try await AudioExporter.export(
                    events: events, lanes: lanes, duration: plan.duration, format: format, to: url)
                return url
            }
            do {
                return try await render(.m4a)
            } catch {
                return try await render(.wav) // Bigger, but needs no encoder.
            }
        }
    }

    func exportMIDI() {
        export { plan, folder in
            let url = ExportPlan.freeURL(in: folder, name: plan.song.name, fileExtension: "mid")
            try plan.midiFile.write(to: url, options: .atomic)
            return url
        }
    }

    /// Writes into Music/Moss and shows the file in Finder.
    private func export(_ write: @escaping (ExportPlan, URL) async throws -> URL) {
        // VERIFY ON MAC: Music needs no permission, and Finder comes forward with the file selected.
        guard !isExporting else { return }
        isExporting = true
        Task {
            defer { isExporting = false }
            guard let plan = await runner.exportPlan() else { return }
            do {
                let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
                let folder = music.appendingPathComponent("Moss", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = try await write(plan, folder)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                let message = error.localizedDescription
                send { $0.report(.problem(message)) }
            }
        }
    }
}
