import Foundation

/// Musical time, measured in quarter-note beats from the start of the loop.
public typealias Beats = Double

/// One played note. Everything is stored in beats so layers stay aligned at any tempo.
public struct Note: Codable, Hashable, Sendable {
    /// MIDI note number, 0...127.
    public var pitch: UInt8
    /// Start within the loop, 0 ..< song.lengthInBeats.
    public var start: Beats
    /// Sounding length in beats. A note may run past the loop end; playback wraps it.
    public var length: Beats
    /// MIDI velocity, 1...127.
    public var velocity: UInt8

    public init(pitch: UInt8, start: Beats, length: Beats, velocity: UInt8) {
        self.pitch = pitch
        self.start = start
        self.length = length
        self.velocity = velocity
    }
}

/// One pass of recording on one lane. Overdubbing adds a take; undo removes the newest one.
public struct Take: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// Song-wide recording order. The take with the highest sequence is "the last take".
    public var sequence: Int
    public var notes: [Note]

    public init(id: UUID = UUID(), sequence: Int, notes: [Note]) {
        self.id = id
        self.sequence = sequence
        self.notes = notes
    }
}

public enum LaneKind: String, Codable, CaseIterable, Sendable {
    case beats, bass, harmony, melody
}

/// One part of the song: a sound, and the takes recorded with it.
public struct Lane: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var kind: LaneKind
    /// Identifier of the chosen sound, resolved by the app's sound list.
    public var soundID: String
    public var takes: [Take]
    public var isMuted: Bool
    /// 0...1.
    public var volume: Double

    public init(
        id: UUID = UUID(),
        kind: LaneKind,
        soundID: String,
        takes: [Take] = [],
        isMuted: Bool = false,
        volume: Double = 0.8
    ) {
        self.id = id
        self.kind = kind
        self.soundID = soundID
        self.takes = takes
        self.isMuted = isMuted
        self.volume = volume
    }

    /// Every note on the lane, all takes together.
    public var notes: [Note] { takes.flatMap(\.notes) }
}

/// Reserved for chord ID. Version 1 always writes an empty chord lane.
public struct ChordEvent: Codable, Hashable, Sendable {
    public var start: Beats
    public var length: Beats
    public var symbol: String

    public init(start: Beats, length: Beats, symbol: String) {
        self.start = start
        self.length = length
        self.symbol = symbol
    }
}

/// The one model every other part reads or writes. A song is a single loop.
public struct Song: Codable, Hashable, Identifiable, Sendable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public var id: UUID
    public var name: String
    /// Beats per minute.
    public var tempo: Double
    /// Loop length in bars: 4 or 8.
    public var bars: Int
    public var beatsPerBar: Int
    public var lanes: [Lane]
    /// Reserved chord lane, empty in version 1.
    public var chords: [ChordEvent]
    /// Sequence number the next recorded take will get.
    public var nextTakeSequence: Int
    public var createdAt: Date
    public var modifiedAt: Date

    public init(
        formatVersion: Int = Song.currentFormatVersion,
        id: UUID = UUID(),
        name: String,
        tempo: Double = 90,
        bars: Int = 4,
        beatsPerBar: Int = 4,
        lanes: [Lane],
        chords: [ChordEvent] = [],
        nextTakeSequence: Int = 0,
        createdAt: Date = Date(),
        modifiedAt: Date = Date()
    ) {
        self.formatVersion = formatVersion
        self.id = id
        self.name = name
        self.tempo = tempo
        self.bars = bars
        self.beatsPerBar = beatsPerBar
        self.lanes = lanes
        self.chords = chords
        self.nextTakeSequence = nextTakeSequence
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
    }

    public var lengthInBeats: Beats { Beats(bars * beatsPerBar) }
}
