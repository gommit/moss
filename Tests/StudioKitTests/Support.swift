import Foundation
import LoopKit
import SongKit
import XCTest
@testable import StudioKit

/// A sound engine with a clock the test moves by hand. Host time is in samples, offset by 1000.
final class FakeOutput: AudioOutput {
    enum Event: Equatable {
        case on(UUID, UInt8, at: Int64?)
        case off(UUID, UInt8, at: Int64?)
        case cc(UUID, UInt8, UInt8)
        case bend(UUID, UInt16)
        case click(accent: Bool, at: Int64?)
        case allOff
    }

    var sampleRate: Double = 48_000
    var now: Int64? = 100_000
    var hostOffset: Int64 = 1_000
    var events: [Event] = []
    var lanes: [Lane] = []

    func currentSampleTime() -> Int64? { now }
    func sampleTime(forHostTime hostTime: UInt64) -> Int64? {
        now == nil ? nil : Int64(hostTime) - hostOffset
    }
    func useLanes(_ lanes: [Lane]) { self.lanes = lanes }
    func setVolume(_ volume: Double, lane: UUID) {
        if let index = lanes.firstIndex(where: { $0.id == lane }) { lanes[index].volume = volume }
    }
    func noteOn(lane: UUID, pitch: UInt8, velocity: UInt8, at sampleTime: Int64?) {
        events.append(.on(lane, pitch, at: sampleTime))
    }
    func noteOff(lane: UUID, pitch: UInt8, at sampleTime: Int64?) {
        events.append(.off(lane, pitch, at: sampleTime))
    }
    func controlChange(lane: UUID, controller: UInt8, value: UInt8, at sampleTime: Int64?) {
        events.append(.cc(lane, controller, value))
    }
    func pitchBend(lane: UUID, value: UInt16, at sampleTime: Int64?) { events.append(.bend(lane, value)) }
    func click(accent: Bool, at sampleTime: Int64?) { events.append(.click(accent: accent, at: sampleTime)) }
    func allNotesOff() { events.append(.allOff) }

    var clicks: Int { events.filter { if case .click = $0 { return true } else { return false } }.count }

    /// Notes started and never ended, by any means.
    var stuck: [String] {
        var held: [String: Int] = [:]
        for event in events {
            switch event {
            case .on(let lane, let pitch, _): held["\(lane) \(pitch)", default: 0] += 1
            case .off(let lane, let pitch, _): held["\(lane) \(pitch)"] = nil
            case .allOff: held = [:]
            default: break
            }
        }
        return Array(held.keys)
    }
}

/// A studio with a fake engine, a temporary song folder and a keyboard.
class StudioTestCase: XCTestCase {
    static let keysPort = "MPK mini IV MIDI Port"
    static let dawPort = "MPK mini IV DAW Port"

    var folder: URL!
    var output: FakeOutput!
    var store: SongStore!
    var studio: Studio!

    var library: SongLibrary { SongLibrary(directory: folder.appendingPathComponent("Songs")) }
    var mappingFile: MappingFile { MappingFile(url: folder.appendingPathComponent("controls.json")) }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("moss-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        launch()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Opens the app, again if it is already open.
    func launch(options: Studio.Options = .init()) {
        output = FakeOutput()
        // The long delay means nothing is written unless something asks for it.
        store = SongStore(library: library, saveDelay: 1_000, retryDelay: 1_000)
        studio = Studio(output: output, store: store, mappingFile: mappingFile, options: options)
        studio.portsChanged([Self.dawPort, Self.keysPort])
        advance(samples: 144) // The timer runs from the start, also while stopped.
    }

    var song: Song { studio.snapshot.song }
    var state: Transport.State { studio.snapshot.transport }

    func lane(_ kind: LaneKind) -> Lane { song.lanes.first { $0.kind == kind }! }

    /// At 90 bpm and 48 kHz.
    let samplesPerBeat: Int64 = 32_000
    let lookahead: Int64 = 1_216

    /// Moves time on, ticking every 3 ms as the app does.
    func advance(samples: Int64) {
        let end = output.now! + samples
        while output.now! < end {
            output.now = min(output.now! + 144, end)
            studio.tick(now: output.now!, horizon: output.now! + lookahead)
        }
    }

    func advance(beats: Double) { advance(samples: Int64(beats * Double(samplesPerBeat))) }

    func send(_ bytes: [UInt8], port: String = StudioTestCase.keysPort, ago: Int64 = 0) {
        studio.receive(
            bytes, hostTime: UInt64(output.now! - ago + output.hostOffset), port: port)
    }

    func press(_ pitch: UInt8, channel: UInt8 = 0) { send([0x90 | channel, pitch, 100]) }
    func release(_ pitch: UInt8, channel: UInt8 = 0) { send([0x80 | channel, pitch, 0]) }

    func play(_ pitch: UInt8, beats: Double = 0.5, channel: UInt8 = 0) {
        press(pitch, channel: channel)
        advance(beats: beats)
        release(pitch, channel: channel)
    }

    /// Presses and lets go of a button on the DAW port. A tenth of a second after whatever came
    /// before, because the router takes two buttons in the same instant for one press.
    func button(_ controller: UInt8) {
        advance(samples: 4_800)
        send([0xB0, controller, 127], port: Self.dawPort)
        send([0xB0, controller, 0], port: Self.dawPort)
    }

    /// From stopped: counts in and stands at about beat 0, recording.
    func recordFromStopped() {
        studio.record()
        // The clock starts one look-ahead after the press.
        advance(samples: 4 * samplesPerBeat + lookahead + 144)
        guard case .recording = state else { return XCTFail("not recording: \(state)") }
    }

    /// Records one note at beat 1 on the selected lane and leaves the loop playing at beat 2.
    func recordOneNote(_ pitch: UInt8) {
        if state == .stopped { recordFromStopped() } else { studio.record() }
        advance(beats: 1)
        play(pitch)
        advance(beats: 0.5)
        studio.record()
        XCTAssertEqual(state, .playing)
    }

    /// When the notes of this pitch were scheduled to start by the loop, not played live.
    func scheduledStarts(_ lane: Lane, _ pitch: UInt8) -> [Int64] {
        output.events.compactMap {
            if case .on(lane.id, pitch, let at?) = $0 { return at }
            return nil
        }
    }

    func assertNothingStuck(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(output.stuck, [], file: file, line: line)
    }

    /// The song as it is on disk now, after pending saves are written.
    func savedSong() throws -> Song {
        XCTAssertTrue(store.flush())
        return try library.load(song.id)
    }
}
