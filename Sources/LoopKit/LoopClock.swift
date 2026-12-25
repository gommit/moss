import Foundation
import SongKit

/// Where the loop is at one instant, ready for display. All counts are zero-based.
public struct LoopPosition: Hashable, Sendable {
    /// Beats since beat 0 of the first pass. Negative during the count-in; never wraps.
    public var absoluteBeat: Beats
    /// Position inside the loop, always in `0 ..< loopLength` (the count-in maps to the end of the loop).
    public var loopBeat: Beats
    /// Which pass of the loop this is: 0 for the first, negative during the count-in.
    public var iteration: Int
    /// Bar within the loop; negative during the count-in (-1 is the bar before the downbeat).
    public var bar: Int
    /// Whole beat within the bar, `0 ..< beatsPerBar`.
    public var beat: Int

    public var isCountIn: Bool { absoluteBeat < 0 }
}

/// Splits an absolute beat into (iteration, position in `0 ..< length`), safe against rounding at the seam.
func splitBeat(_ absolute: Beats, length: Beats) -> (iteration: Int, position: Beats) {
    var iteration = (absolute / length).rounded(.down)
    var position = absolute - iteration * length
    if position >= length {
        iteration += 1
        position = 0
    } else if position < 0 {
        position = 0
    }
    return (Int(iteration), position)
}

/// Converts between the audio engine's sample position and musical position.
///
/// The one clock everything else follows: *absolute beats* count up from 0 at the first downbeat and
/// never wrap or jump, whatever happens to tempo or loop length. The count-in is the region below 0.
///
/// Tempo changes are remembered, so a sample position from before a change (a MIDI event that was
/// struck just before the slider moved) still converts with the tempo that was in force then.
public struct LoopClock: Hashable, Sendable {
    private struct Segment: Hashable, Sendable {
        var sample: Int64
        var beat: Beats
        var tempo: Double
    }

    private static let maximumSegments = 64
    private static let tempoRange = 1.0...1_000.0

    public let sampleRate: Double
    /// Loop length in beats. May change while playing: absolute beats carry on, so bars stay aligned.
    public var loopLength: Beats {
        didSet { precondition(loopLength > 0) }
    }
    public var beatsPerBar: Int {
        didSet { precondition(beatsPerBar > 0) }
    }
    /// Never empty, ascending by sample. The first one also covers everything before it.
    private var segments: [Segment]

    /// - Parameters:
    ///   - startSample: the sample position at which `startBeat` happens.
    ///   - startBeat: 0 to start on the downbeat, `-beatsPerBar` to start with a one-bar count-in.
    ///     Any other value resumes from there, e.g. after an output device change.
    public init(
        tempo: Double,
        loopLength: Beats,
        beatsPerBar: Int = 4,
        sampleRate: Double,
        startSample: Int64,
        startBeat: Beats = 0
    ) {
        precondition(sampleRate > 0 && loopLength > 0 && beatsPerBar > 0)
        self.sampleRate = sampleRate
        self.loopLength = loopLength
        self.beatsPerBar = beatsPerBar
        self.segments = [Segment(sample: startSample, beat: startBeat, tempo: Self.clamped(tempo))]
    }

    /// Clock for a song, at its tempo and length.
    public init(song: Song, sampleRate: Double, startSample: Int64, startBeat: Beats = 0) {
        self.init(
            tempo: song.tempo, loopLength: song.lengthInBeats, beatsPerBar: song.beatsPerBar,
            sampleRate: sampleRate, startSample: startSample, startBeat: startBeat)
    }

    /// The latest tempo, in beats per minute.
    public var tempo: Double { segments[segments.count - 1].tempo }

    /// Changes tempo from `sample` onwards without moving the loop position at that sample.
    ///
    /// Pass the end of the last window you already scheduled, not "now": events up to there have
    /// been placed at the old tempo.
    public mutating func setTempo(_ tempo: Double, atSample sample: Int64) {
        let beat = absoluteBeat(atSample: sample)
        while let last = segments.last, last.sample >= sample { segments.removeLast() }
        segments.append(Segment(sample: sample, beat: beat, tempo: Self.clamped(tempo)))
        if segments.count > Self.maximumSegments { segments.removeFirst() }
    }

    // MARK: Samples to beats

    /// Beats since beat 0 of the first pass. Negative during the count-in.
    public func absoluteBeat(atSample sample: Int64) -> Beats {
        let segment = segments.last { $0.sample <= sample } ?? segments[0]
        return segment.beat + Double(sample - segment.sample) * segment.tempo / (60 * sampleRate)
    }

    public func position(atSample sample: Int64) -> LoopPosition {
        position(atBeat: absoluteBeat(atSample: sample))
    }

    public func position(atBeat absoluteBeat: Beats) -> LoopPosition {
        let (iteration, loopBeat) = splitBeat(absoluteBeat, length: loopLength)
        let perBar = Beats(beatsPerBar)
        let bar: Int
        let beatInBar: Beats
        if absoluteBeat < 0 {
            (bar, beatInBar) = splitBeat(absoluteBeat, length: perBar)
        } else {
            (bar, beatInBar) = splitBeat(loopBeat, length: perBar)
        }
        return LoopPosition(
            absoluteBeat: absoluteBeat, loopBeat: loopBeat, iteration: iteration,
            bar: bar, beat: Int(beatInBar))
    }

    // MARK: Beats to samples

    /// Nearest sample to an absolute beat. Rounding can land it exactly on the end of the window it
    /// came from; clamp if you place events inside a fixed-size buffer.
    public func sample(atBeat absoluteBeat: Beats) -> Int64 {
        let segment = segments.last { $0.beat <= absoluteBeat } ?? segments[0]
        let frames = (absoluteBeat - segment.beat) * 60 * sampleRate / segment.tempo
        return segment.sample + Int64(frames.rounded())
    }

    /// Sample at which `loopBeat` of the given pass happens.
    public func sample(ofLoopBeat loopBeat: Beats, iteration: Int) -> Int64 {
        sample(atBeat: Beats(iteration) * loopLength + loopBeat)
    }

    private static func clamped(_ tempo: Double) -> Double {
        min(max(tempo, tempoRange.lowerBound), tempoRange.upperBound)
    }
}
