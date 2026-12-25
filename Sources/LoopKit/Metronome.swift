import Foundation
import SongKit

public struct MetronomeClick: Hashable, Sendable {
    public var beat: Beats
    /// True on the first beat of a bar.
    public var isAccented: Bool

    public init(beat: Beats, isAccented: Bool) {
        self.beat = beat
        self.isAccented = isAccented
    }
}

/// One click per beat. The count-in (beats before 0) always clicks.
public struct Metronome: Hashable, Sendable {
    public var beatsPerBar: Int
    /// Whether to keep clicking from beat 0 on. Can be flipped at any time.
    public var clicksDuringPlayback: Bool

    public init(beatsPerBar: Int = 4, clicksDuringPlayback: Bool = false) {
        precondition(beatsPerBar > 0)
        self.beatsPerBar = beatsPerBar
        self.clicksDuringPlayback = clicksDuringPlayback
    }

    /// Clicks in `from ..< to`, in absolute beats.
    public func clicks(from: Beats, to: Beats) -> [MetronomeClick] {
        let end = clicksDuringPlayback ? to : min(to, 0)
        var clicks: [MetronomeClick] = []
        var beat = Int(from.rounded(.up))
        while Beats(beat) < end {
            clicks.append(MetronomeClick(beat: Beats(beat), isAccented: beat % beatsPerBar == 0))
            beat += 1
        }
        return clicks
    }
}
