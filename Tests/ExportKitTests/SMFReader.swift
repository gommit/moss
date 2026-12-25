import Foundation

/// Just enough of a Standard MIDI File reader to check the exporter, kept independent of it.
struct SMFReader {
    struct Failure: Error { var message: String }

    enum Event: Equatable {
        case noteOn(channel: UInt8, pitch: UInt8, velocity: UInt8)
        case noteOff(channel: UInt8, pitch: UInt8)
        case meta(type: UInt8, payload: [UInt8])
    }
    struct TimedEvent: Equatable {
        var tick: Int
        var event: Event
    }
    struct Note: Equatable {
        var pitch: UInt8
        var velocity: UInt8
        var start: Int
        var end: Int
    }
    struct Track {
        var events: [TimedEvent]

        var name: String? {
            for case let .meta(0x03, payload) in events.map(\.event) {
                return String(decoding: payload, as: UTF8.self)
            }
            return nil
        }
        var endTick: Int { events.last?.tick ?? 0 }

        /// Pairs note-ons with note-offs; fails on an overlap, a stray off or a stuck note.
        func notes() throws -> [Note] {
            var open: [UInt8: Note] = [:]
            var done: [Note] = []
            for timed in events {
                switch timed.event {
                case let .noteOn(_, pitch, velocity):
                    guard open[pitch] == nil else { throw Failure(message: "overlap on \(pitch)") }
                    open[pitch] = Note(pitch: pitch, velocity: velocity, start: timed.tick, end: 0)
                case let .noteOff(_, pitch):
                    guard var note = open.removeValue(forKey: pitch) else {
                        throw Failure(message: "stray note-off \(pitch)")
                    }
                    note.end = timed.tick
                    done.append(note)
                case .meta: break
                }
            }
            guard open.isEmpty else { throw Failure(message: "stuck notes") }
            return done.sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
        }
    }

    var format = 0
    var division = 0
    var tracks: [Track] = []

    private var bytes: [UInt8]
    private var position = 0

    init(_ data: Data) throws {
        bytes = Array(data)
        guard try string(4) == "MThd", try number(4) == 6 else { throw Failure(message: "header") }
        format = try number(2)
        let trackCount = try number(2)
        division = try number(2)
        for _ in 0..<trackCount { tracks.append(try track()) }
        guard position == bytes.count else { throw Failure(message: "trailing bytes") }
    }

    private mutating func track() throws -> Track {
        guard try string(4) == "MTrk" else { throw Failure(message: "track header") }
        let length = try number(4)
        let end = position + length
        var tick = 0
        var events: [TimedEvent] = []
        while position < end {
            tick += try variableLength()
            let status = try byte()
            let event: Event
            switch status {
            case 0x80...0x8F:
                event = .noteOff(channel: status & 0x0F, pitch: try dataByte())
                _ = try dataByte()
            case 0x90...0x9F:
                event = .noteOn(channel: status & 0x0F, pitch: try dataByte(), velocity: try dataByte())
            case 0xFF:
                let type = try byte()
                let count = try variableLength()
                event = .meta(type: type, payload: try (0..<count).map { _ in try byte() })
            default:
                throw Failure(message: "status \(status)")
            }
            events.append(TimedEvent(tick: tick, event: event))
        }
        guard position == end, events.last?.event == .meta(type: 0x2F, payload: []) else {
            throw Failure(message: "track does not end cleanly")
        }
        return Track(events: events)
    }

    private mutating func byte() throws -> UInt8 {
        guard position < bytes.count else { throw Failure(message: "truncated") }
        defer { position += 1 }
        return bytes[position]
    }
    private mutating func dataByte() throws -> UInt8 {
        let value = try byte()
        guard value < 0x80 else { throw Failure(message: "data byte \(value)") }
        return value
    }
    private mutating func number(_ count: Int) throws -> Int {
        try (0..<count).reduce(0) { total, _ in total << 8 | Int(try byte()) }
    }
    private mutating func string(_ count: Int) throws -> String {
        String(decoding: try (0..<count).map { _ in try byte() }, as: UTF8.self)
    }
    private mutating func variableLength() throws -> Int {
        var value = 0
        for _ in 0..<4 {
            let next = try byte()
            value = value << 7 | Int(next & 0x7F)
            if next < 0x80 { return value }
        }
        throw Failure(message: "long quantity")
    }
}
