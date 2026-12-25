import Foundation
import SongKit

/// Where a lane's notes go in its strip on the screen, as fractions of the strip's size.
public enum NoteLayout {
    public struct Bar: Hashable, Sendable {
        /// 0 is the start of the loop, 1 the end.
        public var x: Double
        public var width: Double
        /// Top edge; 0 is the top of the strip.
        public var y: Double
        public var height: Double
        /// 0...1, for brightness.
        public var strength: Double
    }

    /// The usual range of the kind, stretched to fit the notes. The usual range keeps the picture
    /// still while he records the first notes.
    static func pitchRange(kind: LaneKind, notes: [Note]) -> ClosedRange<Int> {
        let usual: ClosedRange<Int>
        switch kind {
        case .beats: usual = 36...51
        case .bass: usual = 28...52
        case .harmony: usual = 48...72
        case .melody: usual = 60...84
        }
        let pitches = notes.map { Int($0.pitch) }
        return min(usual.lowerBound, pitches.min() ?? 127)...max(usual.upperBound, pitches.max() ?? 0)
    }

    /// Notes held over the loop end carry on from the left edge, as they do in sound.
    /// - Parameter others: notes drawn separately in the same strip, so both use one scale.
    public static func bars(
        kind: LaneKind, notes: [Note], others: [Note] = [], loopLength: Beats
    ) -> [Bar] {
        guard loopLength > 0 else { return [] }
        let range = pitchRange(kind: kind, notes: notes + others)
        let height = 1 / Double(range.count)
        return notes.flatMap { note -> [Bar] in
            guard note.start >= 0, note.start < loopLength else { return [] }
            let x = note.start / loopLength
            let width = min(note.length / loopLength, 1)
            var bar = Bar(
                x: x, width: min(width, 1 - x),
                y: Double(range.upperBound - Int(note.pitch)) * height, height: height,
                strength: Double(min(note.velocity, 127)) / 127)
            guard x + width > 1 else { return [bar] }
            let first = bar
            bar.x = 0
            bar.width = x + width - 1
            return [first, bar]
        }
    }
}
