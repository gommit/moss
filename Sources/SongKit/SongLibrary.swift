import Foundation

/// One row in the song list.
public struct SongSummary: Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var modifiedAt: Date
    public var url: URL
}

/// A song file that could not be listed, and why. The file itself is left alone.
public struct UnreadableSong: Sendable {
    public var url: URL
    public var error: Error
}

/// A folder of songs, one file each, named by song id so that renaming a song never moves its file.
public struct SongLibrary: Sendable {
    public let directory: URL

    /// The folder is created on the first save.
    public init(directory: URL) {
        self.directory = directory
    }

    public func url(for id: Song.ID) -> URL {
        directory
            .appendingPathComponent(id.uuidString, isDirectory: false)
            .appendingPathExtension(SongFile.fileExtension)
    }

    /// Readable songs, newest first. Unreadable files are left out; see `contents()`.
    public func songs() throws -> [SongSummary] {
        try contents().songs
    }

    /// Readable songs, newest first, plus any song files that could not be read.
    /// Throws only if the folder itself cannot be read; a folder that does not exist yet is empty.
    public func contents() throws -> (songs: [SongSummary], unreadable: [UnreadableSong]) {
        guard FileManager.default.fileExists(atPath: directory.path) else { return ([], []) }
        let files = try FileManager.default
            .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { $0.pathExtension == SongFile.fileExtension }

        var songs: [SongSummary] = []
        var unreadable: [UnreadableSong] = []
        for file in files {
            do {
                let song = try load(from: file)
                // A stray copy would otherwise show up as a second song with the same id.
                guard file.lastPathComponent == url(for: song.id).lastPathComponent else {
                    throw SongFileError.nameMismatch(songID: song.id)
                }
                songs.append(SongSummary(id: song.id, name: song.name, modifiedAt: song.modifiedAt, url: file))
            } catch {
                unreadable.append(UnreadableSong(url: file, error: error))
            }
        }
        songs.sort {
            $0.modifiedAt != $1.modifiedAt
                ? $0.modifiedAt > $1.modifiedAt
                : $0.id.uuidString < $1.id.uuidString
        }
        return (songs, unreadable)
    }

    public func load(_ id: Song.ID) throws -> Song {
        try load(from: url(for: id))
    }

    public func load(from url: URL) throws -> Song {
        try SongFile.decode(Data(contentsOf: url))
    }

    /// Writes a temporary file and swaps it in, so the previous version survives any failure.
    public func save(_ song: Song) throws {
        let data = try SongFile.encode(song)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url(for: song.id), options: .atomic)
    }

    /// Deletes the file for good. Call `Autosaver.discard` first if the song may have a pending save.
    public func delete(_ id: Song.ID) throws {
        try FileManager.default.removeItem(at: url(for: id))
    }

    /// The first of "Song 1", "Song 2", ... that no listed song uses.
    public func nextSongName() throws -> String {
        let taken = Set(try songs().map { $0.name.lowercased() })
        var number = 1
        while taken.contains("song \(number)") { number += 1 }
        return "Song \(number)"
    }
}
