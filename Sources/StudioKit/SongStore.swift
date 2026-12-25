import Foundation
import SongKit

/// Loads and saves songs on a queue of its own, so that writing a file never delays the music.
///
/// Calls may come from any one thread. `onSaveStatus` is called on the private queue: hop to the
/// studio's queue and pass it to `Studio.saveStatusChanged`, without waiting. Set it before use.
public final class SongStore {
    public enum SaveStatus: Hashable, Sendable {
        case saved
        /// Nothing is lost yet: the changes are kept in memory and saving is tried again.
        case failed(String)
    }

    public var onSaveStatus: ((SaveStatus) -> Void)?

    private let library: SongLibrary
    private let saveDelay: TimeInterval
    private let retryDelay: TimeInterval
    private let queue = DispatchQueue(label: "moss.songs", qos: .utility)

    // Queue only.
    private var lastError: Error?
    private var retryIsPending = false
    private lazy var autosaver = Autosaver(
        library: library,
        delay: saveDelay,
        schedule: { delay, work in
            self.queue.asyncAfter(deadline: .now() + delay) {
                work()
                self.reportStatus()
            }
        },
        onError: { _, error in self.lastError = error }
    )

    public init(library: SongLibrary, saveDelay: TimeInterval = 0.5, retryDelay: TimeInterval = 5) {
        self.library = library
        self.saveDelay = saveDelay
        self.retryDelay = retryDelay
    }

    /// Saves soon. Returns at once.
    public func songChanged(_ song: Song) {
        queue.async { self.autosaver.songChanged(song) }
    }

    /// Writes everything pending before returning.
    @discardableResult
    public func flush() -> Bool {
        queue.sync {
            let saved = autosaver.flush()
            reportStatus()
            return saved
        }
    }

    public func contents() throws -> (songs: [SongSummary], unreadable: [UnreadableSong]) {
        try queue.sync { try library.contents() }
    }

    public func load(_ id: Song.ID) throws -> Song {
        try queue.sync { try library.load(id) }
    }

    /// Also forgets unsaved changes. A song that was never written is not an error.
    public func delete(_ id: Song.ID) throws {
        try queue.sync {
            autosaver.discard(id)
            guard FileManager.default.fileExists(atPath: library.url(for: id).path) else { return }
            try library.delete(id)
        }
    }

    private func reportStatus() {
        guard autosaver.hasUnsavedChanges else {
            lastError = nil
            onSaveStatus?(.saved)
            return
        }
        guard let error = lastError else { return }
        onSaveStatus?(.failed(error.localizedDescription))
        guard !retryIsPending else { return }
        retryIsPending = true
        queue.asyncAfter(deadline: .now() + retryDelay) {
            self.retryIsPending = false
            guard self.autosaver.hasUnsavedChanges else { return }
            self.autosaver.flush()
            self.reportStatus()
        }
    }
}
