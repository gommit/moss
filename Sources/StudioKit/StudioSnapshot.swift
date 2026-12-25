import ControlKit
import Foundation
import LoopKit
import SongKit

/// Everything on the screen except what moves with the playhead. Published when it changes.
public struct StudioSnapshot: Hashable, Sendable {
    public var song: Song
    public var selectedLaneID: Lane.ID
    public var transport: Transport.State
    public var canUndo: Bool
    public var isMetronomeOn: Bool
    /// Every song, newest first, always including the open one.
    public var songs: [SongListItem]
    /// Names of the connected MIDI ports the app listens to. Empty means no keyboard.
    public var keyboards: [String]
    public var audio: AudioStatus
    /// Set for as long as the song cannot be written to disk.
    public var saveProblem: String?
    /// Something to tell him briefly. Show it when `id` changes.
    public var notice: StudioNotice?
    public var learn: LearnStatus?
    public var mapping: ControlMapping

    public var isStopped: Bool { transport == .stopped }

    /// The lane being recorded, or about to be during the count-in.
    public var armedLaneID: Lane.ID? {
        switch transport {
        case .countIn(let lane), .recording(let lane): return lane
        case .stopped, .playing: return nil
        }
    }

    /// Not true during the count-in.
    public var isRecording: Bool {
        if case .recording = transport { return true }
        return false
    }

    public var isCountingIn: Bool {
        if case .countIn = transport { return true }
        return false
    }

    /// The four parts a song always has stay; a second lane of a kind can go.
    public func canRemoveLane(_ id: Lane.ID) -> Bool {
        song.canRemoveLane(id)
    }
}

extension Song {
    func canRemoveLane(_ id: Lane.ID) -> Bool {
        guard let lane = lanes.first(where: { $0.id == id }) else { return false }
        return lanes.filter { $0.kind == lane.kind }.count > 1
    }
}

/// What moves while the loop runs. Published about 60 times a second, separately from the
/// snapshot, so the rest of the screen is not redrawn.
public struct StudioPlayhead: Hashable, Sendable {
    /// Position in the loop; 0 when stopped and during the count-in.
    public var loopBeat: Beats = 0
    /// Counted from 1.
    public var bar = 1
    /// Counted from 1.
    public var beat = 1
    /// Beats left before recording starts (4, 3, 2, 1), or nil when not counting in.
    public var countIn: Int?
    /// The take being recorded, held notes included and growing.
    public var liveNotes: [Note] = []

    public init() {}
}

public struct SongListItem: Hashable, Identifiable, Sendable {
    public var id: Song.ID
    public var name: String
    public var modifiedAt: Date
}

public enum AudioStatus: Hashable, Sendable {
    case starting
    case ready
    /// The engine keeps trying by itself.
    case failed(String)
}

public struct StudioNotice: Hashable, Identifiable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// A recording ended without a note in it.
        case noNotesHeard
        /// Record or Play was pressed while there is no sound.
        case soundNotReady
        case nothingToExport
        case problem(String)
    }
    public var id: Int
    public var kind: Kind
}

public struct LearnStatus: Hashable, Sendable {
    public var target: LearnSession.Target
    public var state: LearnSession.State
}
