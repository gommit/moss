import Foundation
import SongKit

/// One choice in a lane's sound picker: a General MIDI program with a child-friendly face.
struct Sound: Hashable, Identifiable {
    /// Stored in the song file as `Lane.soundID`. Never rename an id that has shipped.
    let id: String
    let name: String
    /// An emoji, shown as text.
    let icon: String
    /// General MIDI program, counted from 0.
    let program: UInt8
    let isPercussion: Bool

    var bankMSB: UInt8 { isPercussion ? 0x78 : 0x79 }
}

/// The curated sounds, all from the General MIDI bank that ships with macOS.
enum SoundBank {
    static let bankURL = URL(fileURLWithPath:
        "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")

    /// The first sound of each kind is its default and its fallback.
    static func sounds(for kind: LaneKind) -> [Sound] {
        switch kind {
        case .beats: return beats
        case .bass: return bass
        case .harmony: return harmony
        case .melody: return melody
        }
    }

    /// An unknown id gives the kind's first sound, so a lane is never silent.
    static func sound(id: String, for kind: LaneKind) -> Sound {
        let choices = sounds(for: kind)
        return choices.first { $0.id == id } ?? choices[0]
    }

    // VERIFY ON MAC: every kit and sound below loads and sounds like its name.
    private static let beats = [
        Sound(id: "drums", name: "Drum Kit", icon: "🥁", program: 0, isPercussion: true),
        Sound(id: "drums-808", name: "Robot Drums", icon: "🤖", program: 25, isPercussion: true),
        Sound(id: "drums-power", name: "Rock Drums", icon: "🤘", program: 16, isPercussion: true),
        Sound(id: "drums-brush", name: "Soft Drums", icon: "🧹", program: 40, isPercussion: true),
    ]

    private static let bass = [
        Sound(id: "bass", name: "Bass Guitar", icon: "🎸", program: 33, isPercussion: false),
        Sound(id: "bass-acoustic", name: "Big Wood Bass", icon: "🎻", program: 32, isPercussion: false),
        Sound(id: "bass-synth", name: "Synth Bass", icon: "👾", program: 38, isPercussion: false),
    ]

    private static let harmony = [
        Sound(id: "piano", name: "Piano", icon: "🎹", program: 0, isPercussion: false),
        Sound(id: "electric-piano", name: "Electric Piano", icon: "⚡️", program: 4, isPercussion: false),
        Sound(id: "pad", name: "Warm Cloud", icon: "☁️", program: 89, isPercussion: false),
        Sound(id: "strings", name: "Strings", icon: "🎻", program: 48, isPercussion: false),
    ]

    private static let melody = [
        Sound(id: "lead", name: "Synth", icon: "🚀", program: 80, isPercussion: false),
        Sound(id: "flute", name: "Flute", icon: "🐦", program: 73, isPercussion: false),
        Sound(id: "vibraphone", name: "Vibraphone", icon: "🔔", program: 11, isPercussion: false),
        Sound(id: "trumpet", name: "Trumpet", icon: "🎺", program: 56, isPercussion: false),
    ]
}

/// What the I/O layer needs to know about a lane. Used for live playback and for export.
struct LaneSetup: Hashable {
    var id: UUID
    var sound: Sound
    /// Used when `sound` cannot be loaded.
    var fallback: Sound
    /// 0...1.
    var volume: Double
    var isMuted: Bool

    init(_ lane: Lane) {
        id = lane.id
        sound = SoundBank.sound(id: lane.soundID, for: lane.kind)
        fallback = SoundBank.sounds(for: lane.kind)[0]
        volume = lane.volume
        isMuted = lane.isMuted
    }

    /// Mixer gain with mute applied.
    var gain: Float { isMuted ? 0 : Float(min(max(volume, 0), 1)) }
}
