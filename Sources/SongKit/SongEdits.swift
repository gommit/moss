import Foundation

// Every edit a song supports. Each one bumps `modifiedAt` if, and only if, it changed something.
// Edits aimed at a lane id that is not in the song do nothing.

extension LaneKind {
    /// The sound a new lane of this kind starts with.
    public var defaultSoundID: String {
        switch self {
        case .beats: return "drums"
        case .bass: return "bass"
        case .harmony: return "piano"
        case .melody: return "lead"
        }
    }
}

/// A take that undo removed, and the lane it came from. Hand it to `Song.restoreTake` to redo.
public struct RemovedTake: Hashable, Sendable {
    public var laneID: Lane.ID
    public var take: Take

    public init(laneID: Lane.ID, take: Take) {
        self.laneID = laneID
        self.take = take
    }
}

extension Song {
    public static let tempoRange: ClosedRange<Double> = 40...200
    public static let allowedBars = [4, 8]

    /// A fresh song: four empty lanes in order beats, bass, harmony, melody; 90 bpm; 4 bars.
    public static func newSong(name: String) -> Song {
        let now = Date().roundedToMillisecond
        return Song(
            name: name,
            tempo: 90,
            bars: 4,
            lanes: [LaneKind.beats, .bass, .harmony, .melody].map {
                Lane(kind: $0, soundID: $0.defaultSoundID)
            },
            createdAt: now,
            modifiedAt: now
        )
    }

    // MARK: Takes

    /// Adds one recording pass to a lane as the newest take. Note starts are wrapped into the loop.
    /// Returns nil, changing nothing, if `notes` is empty or the lane does not exist.
    @discardableResult
    public mutating func addTake(_ notes: [Note], to laneID: Lane.ID) -> Take.ID? {
        guard !notes.isEmpty, let index = laneIndex(laneID) else { return nil }
        // Normally just nextTakeSequence; the max keeps undo order right if a file was edited by hand.
        let sequence = max(nextTakeSequence, (newestTake?.take.sequence ?? -1) + 1)
        let take = Take(sequence: sequence, notes: notes.map(normalised))
        lanes[index].takes.append(take)
        nextTakeSequence = sequence + 1
        touch()
        return take.id
    }

    /// Removes the most recently recorded take in the whole song, and nothing else.
    /// Returns nil if there are no takes.
    @discardableResult
    public mutating func undoLastTake() -> RemovedTake? {
        guard let newest = newestTake, let index = laneIndex(newest.laneID) else { return nil }
        lanes[index].takes.removeAll { $0.id == newest.take.id }
        touch()
        return newest
    }

    /// Puts a removed take back where it was, keeping its id and place in the recording order.
    /// Returns false if the lane is gone or already holds the take.
    @discardableResult
    public mutating func restoreTake(_ removed: RemovedTake) -> Bool {
        guard let index = laneIndex(removed.laneID),
              !lanes[index].takes.contains(where: { $0.id == removed.take.id })
        else { return false }
        let takes = lanes[index].takes
        let position = takes.firstIndex { $0.sequence > removed.take.sequence } ?? takes.endIndex
        lanes[index].takes.insert(removed.take, at: position)
        nextTakeSequence = max(nextTakeSequence, removed.take.sequence + 1)
        touch()
        return true
    }

    /// Removes every take on one lane. Returns what was removed so the caller can offer it back
    /// through `restoreTake`; `undoLastTake` does not bring a cleared lane back.
    @discardableResult
    public mutating func clearLane(_ laneID: Lane.ID) -> [RemovedTake] {
        guard let index = laneIndex(laneID), !lanes[index].takes.isEmpty else { return [] }
        let removed = lanes[index].takes.map { RemovedTake(laneID: laneID, take: $0) }
        lanes[index].takes = []
        touch()
        return removed
    }

    /// The take `undoLastTake` would remove.
    public var newestTake: RemovedTake? {
        lanes
            .flatMap { lane in lane.takes.map { RemovedTake(laneID: lane.id, take: $0) } }
            .max { $0.take.sequence < $1.take.sequence }
    }

    // MARK: Lanes

    public mutating func setMuted(_ isMuted: Bool, lane laneID: Lane.ID) {
        set(\.isMuted, to: isMuted, lane: laneID)
    }

    /// Clamped to 0...1.
    public mutating func setVolume(_ volume: Double, lane laneID: Lane.ID) {
        guard !volume.isNaN else { return }
        set(\.volume, to: min(max(volume, 0), 1), lane: laneID)
    }

    public mutating func setSound(_ soundID: String, lane laneID: Lane.ID) {
        set(\.soundID, to: soundID, lane: laneID)
    }

    /// Adds an empty lane at the bottom, with the kind's default sound unless one is given.
    @discardableResult
    public mutating func addLane(kind: LaneKind, soundID: String? = nil) -> Lane.ID {
        let lane = Lane(kind: kind, soundID: soundID ?? kind.defaultSoundID)
        lanes.append(lane)
        touch()
        return lane.id
    }

    /// Removes a lane and its takes. Returns the lane so the caller can offer it back.
    @discardableResult
    public mutating func removeLane(_ laneID: Lane.ID) -> Lane? {
        guard let index = laneIndex(laneID) else { return nil }
        let lane = lanes.remove(at: index)
        touch()
        return lane
    }

    // MARK: Song settings

    /// Surrounding whitespace is trimmed; a blank name is ignored.
    public mutating func rename(to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        set(\.name, to: trimmed)
    }

    /// Clamped to `tempoRange`.
    public mutating func setTempo(_ bpm: Double) {
        guard !bpm.isNaN else { return }
        set(\.tempo, to: min(max(bpm, Song.tempoRange.lowerBound), Song.tempoRange.upperBound))
    }

    /// Sets the loop length to 4 or 8 bars; any other value is ignored.
    ///
    /// Shrinking from 8 to 4 deletes nothing. Notes in bars 5 to 8 stay stored and saved, out of
    /// reach of the shorter loop, and return when the song goes back to 8 bars. Playback, drawing
    /// and export must therefore read `loopNotes(on:)` rather than `lane.notes`.
    public mutating func setBars(_ newBars: Int) {
        guard Song.allowedBars.contains(newBars) else { return }
        set(\.bars, to: newBars)
    }

    // MARK: Notes and the loop

    /// The lane's notes that start inside the current loop.
    public func loopNotes(on lane: Lane) -> [Note] {
        lane.notes.filter { $0.start < lengthInBeats }
    }

    /// Wraps a position into 0 ..< lengthInBeats, so 16.5 in a 16-beat loop is 0.5 and -0.5 is 15.5.
    /// For fresh input only: wrapping stored notes would fold hidden bars 5 to 8 onto bars 1 to 4.
    public func wrapped(_ position: Beats) -> Beats {
        let length = lengthInBeats
        guard position.isFinite, length > 0 else { return 0 }
        let remainder = position.truncatingRemainder(dividingBy: length)
        let result = remainder < 0 ? remainder + length : remainder
        // A tiny negative remainder can round up to exactly `length`.
        return result < length ? result : 0
    }

    /// The note with its start wrapped into the loop. A length that is negative or not a real
    /// number becomes 0, because JSON cannot store it and one bad note would block every save.
    public func normalised(_ note: Note) -> Note {
        var note = note
        note.start = wrapped(note.start)
        note.length = note.length.isFinite ? max(note.length, 0) : 0
        return note
    }

    // MARK: Private

    private func laneIndex(_ id: Lane.ID) -> Int? {
        lanes.firstIndex { $0.id == id }
    }

    private mutating func touch() {
        modifiedAt = Date().roundedToMillisecond
    }

    private mutating func set<Value: Equatable>(_ path: WritableKeyPath<Song, Value>, to value: Value) {
        guard self[keyPath: path] != value else { return }
        self[keyPath: path] = value
        touch()
    }

    private mutating func set<Value: Equatable>(
        _ path: WritableKeyPath<Lane, Value>, to value: Value, lane laneID: Lane.ID
    ) {
        guard let index = laneIndex(laneID), lanes[index][keyPath: path] != value else { return }
        lanes[index][keyPath: path] = value
        touch()
    }
}
