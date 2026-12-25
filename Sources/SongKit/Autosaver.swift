import Foundation

/// Saves songs shortly after they change.
///
/// The first change starts the delay and later ones join the same write, so a steady stream of
/// changes (dragging a volume slider) is still saved once per delay rather than put off for ever.
///
/// Use it from one thread. The default scheduler fires on the main queue, so that is the main thread.
public final class Autosaver {
    /// Runs the closure once after the delay.
    public typealias Schedule = (_ delay: TimeInterval, _ work: @escaping () -> Void) -> Void

    public static let mainQueue: Schedule = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private let library: SongLibrary
    private let delay: TimeInterval
    private let schedule: Schedule
    private let onError: (Song, Error) -> Void
    /// Latest unsaved version of each song, so switching songs never drops the previous one's changes.
    private var pending: [Song.ID: Song] = [:]
    private var isScheduled = false

    /// `onError` receives the song that could not be saved. It stays pending, and is tried again at
    /// the next change or `flush()`.
    public init(
        library: SongLibrary,
        delay: TimeInterval = 0.5,
        schedule: @escaping Schedule = Autosaver.mainQueue,
        onError: @escaping (Song, Error) -> Void
    ) {
        self.library = library
        self.delay = delay
        self.schedule = schedule
        self.onError = onError
    }

    public var hasUnsavedChanges: Bool { !pending.isEmpty }

    public func songChanged(_ song: Song) {
        pending[song.id] = song
        guard !isScheduled else { return }
        isScheduled = true
        // Holds self on purpose: a pending write must happen even if the owner lets go.
        schedule(delay) {
            self.isScheduled = false
            self.flush()
        }
    }

    /// Writes everything pending now. Call it on app quit. Returns false if any save failed.
    @discardableResult
    public func flush() -> Bool {
        let batch = pending
        pending = [:]
        var allSaved = true
        for (id, song) in batch {
            do {
                try library.save(song)
            } catch {
                allSaved = false
                // onError for an earlier song may already have queued a newer version of this one.
                if pending[id] == nil { pending[id] = song }
                onError(song, error)
            }
        }
        return allSaved
    }

    /// Forgets unsaved changes to a song that is about to be deleted, so it is not written back.
    public func discard(_ id: Song.ID) {
        pending[id] = nil
    }
}
