import XCTest
@testable import SongKit

class TemporaryFolderTestCase: XCTestCase {
    var folder = URL(fileURLWithPath: "/")
    var library: SongLibrary { SongLibrary(directory: folder) }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SongKitTests-\(UUID())")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func fullSong(name: String = "Full") -> Song {
        var song = Song.newSong(name: name)
        song.addTake([note(0.123456789), note(1.0 / 3, pitch: 72)], to: song.lanes[0].id)
        song.addTake([note(15.9, length: 2)], to: song.lanes[3].id)
        song.setVolume(0.35, lane: song.lanes[1].id)
        song.setMuted(true, lane: song.lanes[2].id)
        return song
    }
}

final class SongFileTests: TemporaryFolderTestCase {
    /// Encodes a song, lets the test alter the JSON, and returns the new data.
    private func altered(_ change: (inout [String: Any]) -> Void) throws -> Data {
        let data = try SongFile.encode(fullSong())
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        change(&json)
        return try JSONSerialization.data(withJSONObject: json)
    }

    private func assertDamaged(_ data: Data, line: UInt = #line) {
        XCTAssertThrowsError(try SongFile.decode(data), line: line) {
            guard case SongFileError.damaged = $0 else { return XCTFail("\($0)", line: line) }
        }
    }

    func testRoundTrip() throws {
        let song = fullSong()
        let data = try SongFile.encode(song)
        let decoded = try SongFile.decode(data)
        XCTAssertEqual(decoded, song)
        XCTAssertEqual(try SongFile.encode(decoded), data)
    }

    func testFileIsReadableAndAlwaysHasChords() throws {
        var song = Song.newSong(name: "Plain")
        song.createdAt = Date(timeIntervalSince1970: 0.05)
        let text = String(decoding: try SongFile.encode(song), as: UTF8.self)
        XCTAssertTrue(text.contains("\n"))
        XCTAssertTrue(text.contains("\"1970-01-01T00:00:00.050Z\""), text)
        let keys = ["bars", "chords", "createdAt", "formatVersion", "lanes", "modifiedAt", "name", "tempo"]
        let positions = try keys.map { try XCTUnwrap(text.range(of: "\n  \"\($0)\"")).lowerBound }
        XCTAssertEqual(positions, positions.sorted())
        let json = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        XCTAssertEqual((json?["chords"] as? [Any])?.count, 0)
    }

    func testEveryMillisecondSurvives() {
        for ms in 0..<1000 {
            let date = Date(timeIntervalSince1970: 1_790_000_000 + Double(ms) / 1000).roundedToMillisecond
            XCTAssertEqual(Date(songTimestamp: date.songTimestamp), date)
        }
        XCTAssertEqual(Date(songTimestamp: "1970-01-01T00:01:00Z"), Date(timeIntervalSince1970: 60))
        XCTAssertNil(Date(songTimestamp: "yesterday"))
    }

    func testUnknownKeysAreIgnored() throws {
        let data = try altered { $0["sparkles"] = ["a": 1] }
        XCTAssertEqual(try SongFile.decode(data).name, "Full")
    }

    func testNewerVersionFailsClearlyEvenIfTheShapeChanged() {
        let data = Data(#"{"formatVersion": 99, "everything": "different"}"#.utf8)
        XCTAssertThrowsError(try SongFile.decode(data)) {
            XCTAssertEqual($0 as? SongFileError, .newerVersion(found: 99, supported: 1))
            XCTAssertTrue($0.localizedDescription.contains("newer version of Moss"), $0.localizedDescription)
        }
    }

    func testNewerSongIsNotSaved() {
        var song = fullSong()
        song.formatVersion = 2
        XCTAssertThrowsError(try library.save(song)) {
            XCTAssertEqual($0 as? SongFileError, .newerVersion(found: 2, supported: 1))
        }
    }

    func testDamagedFiles() throws {
        assertDamaged(Data())
        assertDamaged(Data("not json".utf8))
        assertDamaged(try SongFile.encode(fullSong()).dropLast(40))
        assertDamaged(try altered { $0["formatVersion"] = nil })
        assertDamaged(try altered { $0["formatVersion"] = 0 })
        assertDamaged(try altered { $0["lanes"] = nil })
        assertDamaged(try altered { $0["createdAt"] = "yesterday" })
        assertDamaged(try altered { $0["bars"] = 0 })
    }
}

final class SongLibraryTests: TemporaryFolderTestCase {
    func testMissingFolderIsEmpty() throws {
        XCTAssertTrue(try library.songs().isEmpty)
        XCTAssertEqual(try library.nextSongName(), "Song 1")
    }

    func testSaveLoadDelete() throws {
        let song = fullSong()
        try library.save(song)
        XCTAssertEqual(try library.load(song.id), song)
        try library.delete(song.id)
        XCTAssertTrue(try library.songs().isEmpty)
        XCTAssertThrowsError(try library.load(song.id))
    }

    func testListsNewestFirst() throws {
        for (name, time) in [("old", 1.0), ("newest", 3.002), ("middle", 3.001)] {
            var song = Song.newSong(name: name)
            song.modifiedAt = Date(timeIntervalSince1970: time)
            try library.save(song)
        }
        let songs = try library.songs()
        XCTAssertEqual(songs.map(\.name), ["newest", "middle", "old"])
        XCTAssertEqual(try library.load(from: songs[0].url).id, songs[0].id)
    }

    func testListingSurvivesUnreadableFiles() throws {
        let song = fullSong()
        try library.save(song)
        let good = library.url(for: song.id)
        let write = { (name: String, text: String) in
            try Data(text.utf8).write(to: self.folder.appendingPathComponent(name))
        }
        try write("corrupt.moss", "{ oops")
        try write("newer.moss", #"{"formatVersion": 99}"#)
        try write("notes.txt", "not a song")
        try FileManager.default.copyItem(at: good, to: folder.appendingPathComponent("copy.moss"))
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent("folder.moss"), withIntermediateDirectories: true)

        let contents = try library.contents()
        XCTAssertEqual(contents.songs.map(\.id), [song.id])
        XCTAssertEqual(
            Set(contents.unreadable.map(\.url.lastPathComponent)),
            ["corrupt.moss", "newer.moss", "copy.moss", "folder.moss"])
        XCTAssertEqual(try library.songs(), contents.songs)
    }

    func testRenamingKeepsTheSameFile() throws {
        var song = fullSong(name: "Before")
        try library.save(song)
        song.rename(to: "After / with: odd ../ characters")
        try library.save(song)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path), ["\(song.id.uuidString).moss"])
        XCTAssertEqual(try library.songs().map(\.name), [song.name])
    }

    func testSaveReplacesTheFileInsteadOfWritingOverIt() throws {
        var song = fullSong(name: "Before")
        try library.save(song)
        // A second link to the old file: it keeps the old contents only if the save swapped files.
        let link = folder.appendingPathComponent("link")
        try FileManager.default.linkItem(at: library.url(for: song.id), to: link)
        song.rename(to: "After")
        try library.save(song)
        XCTAssertEqual(try library.load(song.id).name, "After")
        XCTAssertEqual(try library.load(from: link).name, "Before")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2, "temp file left")
    }

    func testFailedSaveKeepsThePreviousVersion() throws {
        let song = fullSong()
        try library.save(song)
        var broken = song
        broken.tempo = .nan // JSON cannot hold this.
        XCTAssertThrowsError(try library.save(broken))
        XCTAssertEqual(try library.load(song.id), song)
    }

    func testNextSongNameSkipsNamesInUse() throws {
        for name in ["song 1", "Song 2", "Song 4"] { try library.save(Song.newSong(name: name)) }
        XCTAssertEqual(try library.nextSongName(), "Song 3")
    }
}
