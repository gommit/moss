import AVFoundation
import AudioToolbox
import CoreAudio

enum OutputBufferSize {
    /// Asks the current output device for a small buffer, for low latency. Best effort: on any
    /// failure the device keeps its own size. Affects only this app's stream.
    /// - Returns: the size in use, or `nil` if it cannot be read.
    static func request(_ frames: UInt32, for output: AVAudioOutputNode) -> UInt32? {
        guard let unit = output.audioUnit else { return nil }

        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, &size
        )
        guard status == noErr, device != AudioDeviceID(kAudioObjectUnknown) else { return nil }

        var wanted = frames
        if let range = allowedRange(of: device) {
            wanted = UInt32(min(max(Double(frames), range.mMinimum), range.mMaximum))
        }
        var address = globalAddress(kAudioDevicePropertyBufferFrameSize)
        // VERIFY ON MAC: the returned size is 256 on the built-in speakers.
        // The result is ignored on purpose; the size is read back below.
        _ = AudioObjectSetPropertyData(
            device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &wanted
        )

        var actual: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &actual) == noErr,
              actual > 0
        else { return nil }
        return actual
    }

    private static func allowedRange(of device: AudioDeviceID) -> AudioValueRange? {
        var range = AudioValueRange()
        var size = UInt32(MemoryLayout<AudioValueRange>.size)
        var address = globalAddress(kAudioDevicePropertyBufferFrameSizeRange)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &range) == noErr,
              range.mMinimum > 0, range.mMaximum >= range.mMinimum
        else { return nil }
        return range
    }

    private static func globalAddress(
        _ selector: AudioObjectPropertySelector
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}
