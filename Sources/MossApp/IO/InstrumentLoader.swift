import AVFoundation

enum InstrumentLoader {
    /// Loads `sound`, or `fallback` if that fails. Blocks while reading from disk, so call it off
    /// the main thread. Throws only when neither loads; the sampler then still plays its built-in
    /// plain tone. Returns the sound that was loaded.
    static func load(_ sound: Sound, fallback: Sound, into sampler: AVAudioUnitSampler) throws -> Sound {
        do {
            try load(sound, into: sampler)
            return sound
        } catch {
            try load(fallback, into: sampler)
            return fallback
        }
    }

    private static func load(_ sound: Sound, into sampler: AVAudioUnitSampler) throws {
        try sampler.loadSoundBankInstrument(
            at: SoundBank.bankURL,
            program: sound.program,
            bankMSB: sound.bankMSB,
            bankLSB: 0
        )
    }
}
