import Foundation
import LoopKit
import SongKit

// Changes to the open song, and moving between songs.
extension Studio {
    // MARK: - Undo

    /// Takes back the latest thing: the take in progress if it has notes (the loop plays on), else
    /// the last take, or a clear or lane removal that came after it. Nothing else changes.
    public func undo() {
        defer { publish() }
        if takeHasNotes, transport.recordingLane != nil,
           transport.recorder?.notes(endingAt: currentBeat()).isEmpty == false {
            command(.record) // Ends the take, which is now the newest one.
            song.undoLastTake()
            songChanged()
            return
        }
        if let erasure = erasures.last,
           song.newestTake.map({ $0.take.sequence < erasure.nextTakeSequence }) ?? true {
            erasures.removeLast()
            restore(erasure)
            songChanged()
        } else if song.undoLastTake() != nil {
            songChanged()
        }
    }

    private func restore(_ erasure: Erasure) {
        switch erasure.kind {
        case .cleared(let takes):
            for take in takes { song.restoreTake(take) }
        case .removed(let lane, let index):
            letGoOfKeys()
            song.lanes.insert(lane, at: min(index, song.lanes.count))
            song.modifiedAt = Date()
            lanesChanged()
        }
    }

    // MARK: - Lanes

    /// While recording, this ends the take and keeps it; the loop plays on.
    public func selectLane(_ lane: Lane.ID) {
        select(lane)
        publish()
    }

    /// Down, or up for a negative step, going round at the ends.
    public func stepLane(by step: Int) {
        let count = song.lanes.count
        guard let index = song.lanes.firstIndex(where: { $0.id == transport.selectedLane }) else { return }
        selectLane(song.lanes[((index + step) % count + count) % count].id)
    }

    func select(_ lane: Lane.ID) {
        guard song.lanes.contains(where: { $0.id == lane }) else { return }
        command(.selectLane(lane))
        updateRouter()
    }

    /// Also selects the lane, so the next key he presses is the sound he picked. Not while
    /// recording: that would end his take.
    public func setSound(_ soundID: String, lane: Lane.ID) {
        song.setSound(soundID, lane: lane)
        songChanged()
        output.useLanes(song.lanes)
        if armedLane == nil { select(lane) }
        publish()
    }

    public func setVolume(_ volume: Double, lane: Lane.ID) {
        song.setVolume(volume, lane: lane)
        guard let changed = song.lanes.first(where: { $0.id == lane }) else { return }
        output.setVolume(changed.volume, lane: lane)
        songChanged()
        publish()
    }

    /// Silences the lane's loop. Keys played on it are still heard.
    public func setMuted(_ isMuted: Bool, lane: Lane.ID) {
        setMuted(isMuted, onLane: lane)
        publish()
    }

    func setMuted(_ isMuted: Bool, onLane lane: Lane.ID) {
        song.setMuted(isMuted, lane: lane)
        songChanged()
    }

    /// Removes every take on the lane. The next undo brings them back.
    public func clearLane(_ lane: Lane.ID) {
        let marker = song.nextTakeSequence
        let removed = song.clearLane(lane)
        guard !removed.isEmpty else { return }
        erasures.append(Erasure(kind: .cleared(removed), nextTakeSequence: marker))
        songChanged()
        publish()
    }

    /// Adds an empty lane and selects it.
    public func addLane(_ kind: LaneKind) {
        guard song.lanes.count < Self.maximumLanes else { return }
        let lane = song.addLane(kind: kind)
        lanesChanged()
        songChanged()
        select(lane)
        publish()
    }

    /// Only a lane that is not the last of its kind. Undo brings it back.
    public func removeLane(_ lane: Lane.ID) {
        guard song.canRemoveLane(lane),
              let index = song.lanes.firstIndex(where: { $0.id == lane }) else { return }
        letGoOfKeys()
        if transport.selectedLane == lane {
            select(song.lanes[index == 0 ? 1 : index - 1].id) // Also keeps a take in progress.
        }
        let marker = song.nextTakeSequence
        guard let removed = song.removeLane(lane) else { return }
        erasures.append(Erasure(kind: .removed(removed, index: index), nextTakeSequence: marker))
        lanesChanged()
        songChanged()
        publish()
    }

    private func lanesChanged() {
        updateRouter()
        output.useLanes(song.lanes)
    }

    /// Keeps the router's lane numbers in step with the lanes and the selection.
    func updateRouter() {
        let lanes = song.lanes
        let selected = lanes.firstIndex { $0.id == transport.selectedLane } ?? 0
        router.selectedLane = selected
        // With two Beats lanes, the pads play the one he selected.
        router.beatsLane = lanes[selected].kind == .beats
            ? selected : lanes.firstIndex { $0.kind == .beats } ?? selected
    }

    // MARK: - Song settings

    /// The loop keeps its place.
    public func setTempo(_ tempo: Double) {
        song.setTempo(tempo)
        // Everything up to `scheduled` has been placed at the old tempo.
        if clock?.tempo != song.tempo { clock?.setTempo(song.tempo, atSample: scheduled.sample) }
        songChanged()
        publish()
    }

    /// 4 or 8. Notes in bars 5 to 8 are kept, hidden, while the loop is shorter.
    public func setBars(_ bars: Int) {
        song.setBars(bars)
        clock?.loopLength = song.lengthInBeats
        transport.loopLength = song.lengthInBeats
        songChanged()
        publish()
    }

    public func rename(_ name: String) {
        song.rename(to: name)
        songChanged()
        publish()
    }

    /// Call after every edit. Saves only if something changed.
    func songChanged() {
        guard song != snapshot.song else { return }
        songIsStored = true
        updateSongList()
        store.songChanged(song)
    }

    // MARK: - Songs

    /// Does nothing if the open song is still untouched.
    public func newSong() {
        leaveSong()
        if songIsStored { show(Song.newSong(name: Self.freeName(in: songs)), isStored: false) }
        publish()
    }

    public func openSong(_ id: Song.ID) {
        guard id != song.id else { return }
        leaveSong()
        do {
            show(try store.load(id), isStored: true)
        } catch {
            say(.problem(error.localizedDescription))
        }
        publish()
    }

    /// For good. Deleting the open song opens the next most recent one, or a new one.
    public func deleteSong(_ id: Song.ID) {
        defer { publish() }
        if id == song.id { leaveSong() }
        do {
            try store.delete(id)
        } catch {
            say(.problem(error.localizedDescription))
            return
        }
        songs.removeAll { $0.id == id }
        guard id == song.id else { return }
        songIsStored = false
        if let next = songs.lazy.compactMap({ [store] in try? store.load($0.id) }).first {
            show(next, isStored: true)
        } else {
            show(Song.newSong(name: Self.freeName(in: songs)), isStored: false)
        }
    }

    /// Ends and saves everything. Returns false if the song could not be written.
    @discardableResult
    public func prepareToQuit() -> Bool {
        leaveSong()
        publish()
        return store.flush()
    }

    /// Exactly what is in the song now, without a take in progress. Nil if there is nothing to hear.
    public func exportPlan() -> ExportPlan? {
        let plan = ExportPlan(song: song)
        if plan == nil { report(.nothingToExport) }
        return plan
    }

    /// Stops, keeping any take, lets go of held keys and writes the song.
    private func leaveSong() {
        command(.stop)
        letGoOfKeys()
        store.flush()
    }

    private func show(_ newSong: Song, isStored: Bool) {
        if !songIsStored { songs.removeAll { $0.id == song.id } }
        song = Self.playable(newSong)
        songIsStored = isStored
        erasures = []
        transport = Transport(
            selectedLane: Self.startingLane(of: song), loopLength: song.lengthInBeats,
            beatsPerBar: song.beatsPerBar)
        metronome.beatsPerBar = song.beatsPerBar
        updateSongList()
        lanesChanged()
    }

    func updateSongList() {
        let item = SongListItem(id: song.id, name: song.name, modifiedAt: song.modifiedAt)
        songs = ([item] + songs.filter { $0.id != song.id })
            .sorted { $0.modifiedAt > $1.modifiedAt }
    }

    // MARK: - Starting points

    static func freeName(in songs: [SongListItem]) -> String {
        let taken = Set(songs.map { $0.name.lowercased() })
        var number = 1
        while taken.contains("song \(number)") { number += 1 }
        return "Song \(number)"
    }

    /// The piano, ready under his hands.
    static func startingLane(of song: Song) -> Lane.ID {
        (song.lanes.first { $0.kind == .harmony } ?? song.lanes[0]).id
    }

    /// A file edited by hand may have no lanes; the app needs at least one.
    static func playable(_ song: Song) -> Song {
        guard song.lanes.isEmpty else { return song }
        var song = song
        song.lanes = Song.newSong(name: song.name).lanes
        return song
    }

    static func isStrayCopy(_ file: UnreadableSong) -> Bool {
        if case .nameMismatch? = file.error as? SongFileError { return true }
        return false
    }
}
