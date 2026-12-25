import Foundation
import SongKit
@testable import LoopKit

/// SplitMix64, so the randomised tests are the same on every run.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

let laneA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
let laneB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

func note(_ pitch: UInt8, _ start: Beats, _ length: Beats, _ velocity: UInt8 = 100) -> Note {
    Note(pitch: pitch, start: start, length: length, velocity: velocity)
}

func on(_ pitch: UInt8, _ beat: Beats, _ velocity: UInt8 = 100, lane: UUID = laneA) -> ScheduledEvent {
    ScheduledEvent(beat: beat, lane: lane, pitch: pitch, kind: .noteOn(velocity: velocity))
}

func off(_ pitch: UInt8, _ beat: Beats, lane: UUID = laneA) -> ScheduledEvent {
    ScheduledEvent(beat: beat, lane: lane, pitch: pitch, kind: .noteOff)
}
