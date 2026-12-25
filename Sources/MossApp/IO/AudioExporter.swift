import AVFoundation
import Foundation

/// One note edge in a render. Times are in seconds from the start of the file.
struct RenderEvent {
    enum Kind { case noteOn, noteOff }
    /// Index into the `lanes` passed to the exporter.
    var laneIndex: Int
    var time: TimeInterval
    var kind: Kind
    var pitch: UInt8
    var velocity: UInt8
}

enum AudioExportFormat: CaseIterable {
    case m4a, wav

    var fileExtension: String { self == .m4a ? "m4a" : "wav" }

    fileprivate func settings(sampleRate: Double) -> [String: Any] {
        switch self {
        case .m4a:
            return [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000,
            ]
        case .wav:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
        }
    }
}

enum AudioExportError: Error, LocalizedError {
    case nothingToExport
    case renderFailed

    var errorDescription: String? {
        switch self {
        case .nothingToExport: return "There is nothing to export yet."
        case .renderFailed: return "The song could not be turned into an audio file."
        }
    }
}

/// Renders a song to an audio file, faster than real time, with its own engine and samplers, so
/// live playback carries on undisturbed.
enum AudioExporter {
    private static let sampleRate: Double = 44_100
    private static let maxBlock: AVAudioFrameCount = 256
    /// Events snap to this many frames (0.7 ms). Blocks are cut at events, not the other way round.
    private static let grid: Int64 = 32

    /// - Parameters:
    ///   - duration: length of the music in seconds. Notes still on at that point are released.
    ///   - tail: extra seconds for the last notes to ring out.
    ///   - url: replaced if it exists, and only after the whole render has succeeded.
    ///   - progress: 0...1, on the main thread.
    /// Cancelling the surrounding task stops the render and throws `CancellationError`.
    static func export(
        events: [RenderEvent],
        lanes: [LaneSetup],
        duration: TimeInterval,
        tail: TimeInterval = 2,
        masterVolume: Double = 1,
        format: AudioExportFormat = .m4a,
        to url: URL,
        progress: ((Double) -> Void)? = nil
    ) async throws {
        let work = Task.detached(priority: .userInitiated) {
            let temporary = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(format.fileExtension)
            defer { try? FileManager.default.removeItem(at: temporary) }

            // The file is finished when its AVAudioFile is released, which must come before the move.
            try autoreleasepool {
                try render(
                    events: events, lanes: lanes, duration: duration, tail: tail,
                    masterVolume: masterVolume, format: format, to: temporary, progress: progress
                )
            }
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            try FileManager.default.moveItem(at: temporary, to: url)
        }
        try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private static func render(
        events: [RenderEvent], lanes: [LaneSetup], duration: TimeInterval, tail: TimeInterval,
        masterVolume: Double, format: AudioExportFormat, to url: URL, progress: ((Double) -> Void)?
    ) throws {
        let endOfMusic = Int64(duration * sampleRate)
        let totalFrames = endOfMusic + Int64(max(0, tail) * sampleRate)
        let queue = frameEvents(events, lanes: lanes, endOfMusic: endOfMusic)
        guard endOfMusic > 0, !queue.isEmpty else { throw AudioExportError.nothingToExport }
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw AudioExportError.renderFailed
        }

        let engine = AVAudioEngine()
        defer { engine.stop() }
        // Must come before anything is connected.
        try engine.enableManualRenderingMode(.offline, format: pcm, maximumFrameCount: maxBlock)
        engine.mainMixerNode.outputVolume = Float(min(max(masterVolume, 0), 1))

        let samplers = lanes.map { _ in AVAudioUnitSampler() }
        for (lane, sampler) in zip(lanes, samplers) {
            engine.attach(sampler)
            engine.connect(sampler, to: engine.mainMixerNode, format: pcm)
            sampler.volume = lane.gain
        }
        try engine.start()
        // VERIFY ON MAC: instruments load in offline mode, and the first note is not clipped.
        for (lane, sampler) in zip(lanes, samplers) where !lane.isMuted {
            _ = try InstrumentLoader.load(lane.sound, fallback: lane.fallback, into: sampler)
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: maxBlock)
        else { throw AudioExportError.renderFailed }
        let file = try AVAudioFile(
            forWriting: url,
            settings: format.settings(sampleRate: sampleRate),
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        var position: Int64 = 0
        var next = 0
        var reportedPercent: Int64 = -1
        while position < totalFrames {
            try Task.checkCancellation()

            while next < queue.count, queue[next].frame <= position {
                let event = queue[next].event
                let sampler = samplers[event.laneIndex]
                switch event.kind {
                case .noteOn:
                    sampler.startNote(event.pitch, withVelocity: event.velocity, onChannel: 0)
                case .noteOff:
                    sampler.stopNote(event.pitch, onChannel: 0)
                }
                next += 1
            }

            // Render up to the next event, the end, or one full block, whichever is first.
            var blockEnd = min(position + Int64(maxBlock), totalFrames)
            if next < queue.count { blockEnd = min(blockEnd, queue[next].frame) }
            try renderBlock(AVAudioFrameCount(blockEnd - position), engine: engine, into: buffer)
            try file.write(from: buffer)
            position = blockEnd

            let percent = position * 100 / totalFrames
            if percent != reportedPercent, let progress = progress {
                reportedPercent = percent
                DispatchQueue.main.async { progress(Double(percent) / 100) }
            }
        }
    }

    private static func renderBlock(
        _ frames: AVAudioFrameCount, engine: AVAudioEngine, into buffer: AVAudioPCMBuffer
    ) throws {
        for _ in 0..<100 {
            switch try engine.renderOffline(frames, to: buffer) {
            case .success:
                return
            case .cannotDoInCurrentContext:
                Thread.sleep(forTimeInterval: 0.005) // Temporary by definition: try again.
            default:
                throw AudioExportError.renderFailed
            }
        }
        throw AudioExportError.renderFailed
    }

    /// Audible events in play order, on the frame grid, with every open note closed at the end.
    private static func frameEvents(
        _ events: [RenderEvent], lanes: [LaneSetup], endOfMusic: Int64
    ) -> [(frame: Int64, event: RenderEvent)] {
        var result: [(frame: Int64, event: RenderEvent)] = []
        for event in events
        where lanes.indices.contains(event.laneIndex) && !lanes[event.laneIndex].isMuted {
            var event = event
            event.pitch = min(event.pitch, 127)
            event.velocity = min(event.velocity, 127)
            let frame = Int64((max(0, event.time) * sampleRate / Double(grid)).rounded()) * grid
            if event.kind == .noteOn && frame >= endOfMusic { continue }
            result.append((min(frame, endOfMusic), event))
        }

        for index in lanes.indices {
            let pitches = Set(result.filter { $0.event.laneIndex == index }.map { $0.event.pitch })
            for pitch in pitches {
                let off = RenderEvent(
                    laneIndex: index, time: 0, kind: .noteOff, pitch: pitch, velocity: 0
                )
                result.append((endOfMusic, off))
            }
        }

        // At the same frame, offs go first so a repeated note is struck again.
        return result.sorted { a, b in
            if a.frame != b.frame { return a.frame < b.frame }
            return a.event.kind == .noteOff && b.event.kind == .noteOn
        }
    }
}
