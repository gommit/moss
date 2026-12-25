import AVFoundation
import Foundation

/// A snapshot of the output clock, and the arithmetic that extends it to other moments.
///
/// "Sample time" everywhere in this layer means the output device's sample counter. The sample
/// time at host time `h` is the sample leaving the output at `h`, so a key pressed in time with
/// what the child hears converts to the right place in the loop.
struct AudioClock {
    /// First sample of the most recently rendered buffer, and the host time it plays at.
    var sampleTime: Int64
    var hostTime: UInt64
    var sampleRate: Double

    /// `nil` until the first buffer has been rendered.
    init?(_ time: AVAudioTime?) {
        guard let time = time, time.isSampleTimeValid, time.isHostTimeValid, time.sampleRate > 0
        else { return nil }
        sampleTime = time.sampleTime
        hostTime = time.hostTime
        sampleRate = time.sampleRate
    }

    func sampleTime(atHostTime other: UInt64) -> Int64 {
        // Host times are unsigned, so convert before subtracting: `other` may be the earlier one.
        let seconds = AVAudioTime.seconds(forHostTime: other) - AVAudioTime.seconds(forHostTime: hostTime)
        return sampleTime + Int64((seconds * sampleRate).rounded())
    }

    var now: Int64 { sampleTime(atHostTime: mach_absolute_time()) }
}
