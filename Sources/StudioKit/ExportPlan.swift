import ExportKit
import Foundation
import LoopKit
import SongKit

/// The notes of a finished song in seconds, ready for the audio renderer. Muted lanes are left
/// out: an export holds what he hears.
public struct ExportPlan: Hashable, Sendable {
    public struct Event: Hashable, Sendable {
        /// Index into `song.lanes`.
        public var laneIndex: Int
        public var time: TimeInterval
        public var isNoteOn: Bool
        public var pitch: UInt8
        public var velocity: UInt8
    }

    public var song: Song
    public var events: [Event]
    public var duration: TimeInterval
    public var repeatCount: Int

    /// A loop once through is over before it has begun: 16 bars either way.
    public static func defaultRepeatCount(for song: Song) -> Int {
        max(1, 16 / song.bars)
    }

    /// Returns nil if there is nothing to hear.
    public init?(song: Song, repeatCount: Int? = nil) {
        let passes = max(1, repeatCount ?? Self.defaultRepeatCount(for: song))
        let end = Beats(passes) * song.lengthInBeats
        let secondsPerBeat = 60 / song.tempo
        let laneIndexes = Dictionary(
            song.lanes.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })

        var scheduler = LoopScheduler()
        let scheduled = scheduler.events(from: 0, to: end, song: song) + scheduler.allNotesOff(at: end)
        guard !scheduled.isEmpty else { return nil }

        self.song = song
        self.repeatCount = passes
        duration = end * secondsPerBeat
        events = scheduled.compactMap { event in
            guard let laneIndex = laneIndexes[event.lane] else { return nil }
            var velocity: UInt8 = 0
            if case .noteOn(let struck) = event.kind { velocity = struck }
            return Event(
                laneIndex: laneIndex, time: event.beat * secondsPerBeat,
                isNoteOn: event.kind != .noteOff, pitch: event.pitch, velocity: velocity)
        }
    }

    /// The same passes and lanes as a MIDI file.
    public var midiFile: Data {
        MIDIFileExporter.data(
            for: song, options: .init(includesMutedLanes: false, repeatCount: repeatCount))
    }

    /// A free file name in `folder`, such as "Song 1.m4a" or "Song 1 2.m4a", so that an export never
    /// replaces an earlier one.
    public static func freeURL(in folder: URL, name: String, fileExtension: String) -> URL {
        var safe = String(name.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }.prefix(80))
        while safe.hasPrefix(".") { safe.removeFirst() }
        if safe.isEmpty { safe = "Moss" }
        var number = 1
        while true {
            let file = number == 1 ? safe : "\(safe) \(number)"
            let url = folder.appendingPathComponent("\(file).\(fileExtension)", isDirectory: false)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            number += 1
        }
    }
}
