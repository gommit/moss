import Foundation

public enum SongFileError: Error, Equatable, LocalizedError {
    /// The file was written by a newer Moss. It is left untouched.
    case newerVersion(found: Int, supported: Int)
    /// The file is not a song, or is damaged.
    case damaged(String)
    /// The file's name does not match the song inside, for example a copy made in Finder.
    case nameMismatch(songID: UUID)

    public var errorDescription: String? {
        switch self {
        case .newerVersion(let found, let supported):
            return "This song was made with a newer version of Moss "
                + "(file version \(found), this app reads up to \(supported))."
        case .damaged(let detail):
            return "This song file can't be read. \(detail)"
        case .nameMismatch(let songID):
            return "This file is a renamed or copied song. Its file name should be \(songID.uuidString)."
        }
    }
}

/// The contents of a ".moss" file: readable JSON with sorted keys and ISO-8601 dates.
public enum SongFile {
    public static let fileExtension = "moss"

    public static func encode(_ song: Song) throws -> Data {
        guard song.formatVersion <= Song.currentFormatVersion else {
            throw SongFileError.newerVersion(found: song.formatVersion, supported: Song.currentFormatVersion)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.songTimestamp)
        }
        return try encoder.encode(song)
    }

    /// Unknown keys are ignored.
    public static func decode(_ data: Data) throws -> Song {
        do {
            // Read the version alone first: a newer file may not fit today's model at all.
            let found = try JSONDecoder().decode(VersionHeader.self, from: data).formatVersion
            guard found <= Song.currentFormatVersion else {
                throw SongFileError.newerVersion(found: found, supported: Song.currentFormatVersion)
            }
            let song = try decoder.decode(Song.self, from: migrate(data, from: found))
            guard song.bars > 0, song.beatsPerBar > 0 else {
                throw SongFileError.damaged("The loop has no length.")
            }
            return song
        } catch let error as DecodingError {
            throw SongFileError.damaged(String(describing: error))
        }
    }

    /// Where older files are brought up to date. When `Song.currentFormatVersion` becomes 2, rewrite
    /// version 1 JSON here (including its `formatVersion`), then let each later version follow on.
    private static func migrate(_ data: Data, from version: Int) throws -> Data {
        switch version {
        case Song.currentFormatVersion:
            return data
        default:
            throw SongFileError.damaged("Unknown file version \(version).")
        }
    }

    private struct VersionHeader: Decodable {
        var formatVersion: Int
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = Date(songTimestamp: text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Bad date: \(text)")
            }
            return date
        }
        return decoder
    }
}

// Dates keep milliseconds. Foundation's own .iso8601 strategy drops them, which would leave songs
// saved in the same second in no particular order.
extension Date {
    /// Rounded the same way when made and when read back, so a saved date compares equal.
    var roundedToMillisecond: Date {
        Date(timeIntervalSince1970: (timeIntervalSince1970 * 1000).rounded() / 1000)
    }

    /// For example "2026-01-31T09:30:00.250Z".
    var songTimestamp: String {
        let milliseconds = (timeIntervalSince1970 * 1000).rounded()
        let seconds = (milliseconds / 1000).rounded(.down)
        let fraction = String(Int(milliseconds - seconds * 1000))
        // The fraction is added by hand because the formatter may truncate .250 to .249.
        let whole = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: seconds))
        return whole.dropLast() + "." + String(repeating: "0", count: 3 - fraction.count) + fraction + "Z"
    }

    init?(songTimestamp text: String) {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) {
            self = date
            return
        }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = formatter.date(from: text) else { return nil }
        self = date.roundedToMillisecond
    }
}
