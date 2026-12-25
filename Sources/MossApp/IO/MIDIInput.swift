import CoreMIDI
import Foundation

/// One complete MIDI 1.0 message as it came from a keyboard.
struct MIDIInputMessage {
    /// Status byte first, never running status.
    var bytes: [UInt8]
    /// Mach host time. Pass it to `AudioEngine.sampleTime(forHostTime:)`.
    var hostTime: UInt64
    var sourceName: String
}

struct MIDIInputError: Error, LocalizedError {
    var step: String
    var status: OSStatus
    var errorDescription: String? { "\(step) (CoreMIDI error \(status))" }
}

/// Listens to every MIDI source on the Mac, including ones plugged in later.
///
/// Threading: create, `start()` and `stop()` on the main thread. `onMessage` runs on a
/// high-priority CoreMIDI thread, so it must be quick and must not touch the UI.
/// `onSourcesChanged` runs on the main thread.
///
/// Uses the MIDIEventList path (macOS 11+) and asks for the MIDI 1.0 protocol: each word is a
/// complete message, so there is no running status or several-messages-per-packet parsing.
final class MIDIInput {
    /// Called on the main thread with the names of all connected sources; empty means no keyboard.
    /// Set it before `start()`.
    var onSourcesChanged: (([String]) -> Void)?

    private let onMessage: (MIDIInputMessage) -> Void
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()

    private struct Source {
        var name: String
        var decoder = UMPDecoder()
    }
    /// Shared by the main thread and the CoreMIDI thread, always under `lock`.
    private var sources: [MIDIEndpointRef: Source] = [:]
    private let lock = NSLock()

    init(onMessage: @escaping (MIDIInputMessage) -> Void) {
        self.onMessage = onMessage
    }

    deinit {
        if client != 0 { MIDIClientDispose(client) }
    }

    /// Names of the connected sources, sorted. Safe from any thread.
    var connectedSourceNames: [String] {
        lock.lock()
        defer { lock.unlock() }
        return sources.values.map(\.name).sorted()
    }

    /// Connects to everything present and starts watching for changes. Having no keyboard is not
    /// an error. Calling it again only looks for new sources.
    func start() throws {
        if client == 0 {
            // VERIFY ON MAC: plugging and unplugging reaches this block while the app runs.
            let status = MIDIClientCreateWithBlock("Moss" as CFString, &client) { [weak self] _ in
                // The thread is CoreMIDI's choice, and a rescan is cheap, so rescan on any change.
                DispatchQueue.main.async { self?.rescan() }
            }
            guard status == noErr else {
                client = 0
                throw MIDIInputError(step: "Could not start MIDI", status: status)
            }
        }
        if port == 0 {
            let status = MIDIInputPortCreateWithProtocol(
                client, "Moss input" as CFString, ._1_0, &port
            ) { [weak self] eventList, connection in
                self?.receive(eventList, connection)
            }
            guard status == noErr else {
                port = 0
                throw MIDIInputError(step: "Could not open the MIDI input", status: status)
            }
        }
        rescan()
    }

    func stop() {
        if client != 0 { MIDIClientDispose(client) } // Also disposes the port and connections.
        client = 0
        port = 0
        lock.lock()
        let hadSources = !sources.isEmpty
        sources.removeAll()
        lock.unlock()
        if hadSources { onSourcesChanged?([]) }
    }

    /// Makes the connections match what is plugged in now. Main thread. Called automatically;
    /// also useful as a "look again" button.
    func rescan() {
        guard port != 0 else { return }
        let before = connectedSourceNames

        var present: Set<MIDIEndpointRef> = []
        for index in 0..<MIDIGetNumberOfSources() {
            let endpoint = MIDIGetSource(index)
            if endpoint != 0, !Self.isOffline(endpoint) { present.insert(endpoint) }
        }

        lock.lock()
        let known = Set(sources.keys)
        lock.unlock()

        for endpoint in known.subtracting(present) {
            // Fails harmlessly when the endpoint is already gone.
            MIDIPortDisconnectSource(port, endpoint)
            lock.lock()
            sources[endpoint] = nil
            lock.unlock()
        }

        for endpoint in present.subtracting(known) {
            lock.lock()
            sources[endpoint] = Source(name: Self.name(of: endpoint))
            lock.unlock()
            // The endpoint number itself travels as the connection's context pointer.
            let context = UnsafeMutableRawPointer(bitPattern: UInt(endpoint))
            if MIDIPortConnectSource(port, endpoint, context) != noErr {
                lock.lock()
                sources[endpoint] = nil // Not listed as connected; the next rescan tries again.
                lock.unlock()
            }
        }

        let after = connectedSourceNames
        if after != before { onSourcesChanged?(after) }
    }

    // MARK: - CoreMIDI thread

    private func receive(_ list: UnsafePointer<MIDIEventList>, _ context: UnsafeMutableRawPointer?) {
        guard let context = context else { return }
        let endpoint = MIDIEndpointRef(truncatingIfNeeded: UInt(bitPattern: context))

        // Packets have variable length, so walk the raw memory instead of copying the structs.
        guard let firstPacket = MemoryLayout<MIDIEventList>.offset(of: \MIDIEventList.packet),
              let timeOffset = MemoryLayout<MIDIEventPacket>.offset(of: \MIDIEventPacket.timeStamp),
              let countOffset = MemoryLayout<MIDIEventPacket>.offset(of: \MIDIEventPacket.wordCount),
              let wordsOffset = MemoryLayout<MIDIEventPacket>.offset(of: \MIDIEventPacket.words)
        else { return }

        var packet = UnsafeRawPointer(list).advanced(by: firstPacket)
        for _ in 0..<list.pointee.numPackets {
            let timeStamp = packet.loadUnaligned(fromByteOffset: timeOffset, as: UInt64.self)
            let count = Int(packet.loadUnaligned(fromByteOffset: countOffset, as: UInt32.self))
            let words = packet.advanced(by: wordsOffset).assumingMemoryBound(to: UInt32.self)
            deliver(
                UnsafeBufferPointer(start: words, count: count),
                hostTime: timeStamp == 0 ? mach_absolute_time() : timeStamp, // 0 means "now".
                from: endpoint
            )
            // The next packet starts right after the last word (what MIDIEventPacketNext does).
            packet = UnsafeRawPointer(words + count)
        }
    }

    private func deliver(
        _ words: UnsafeBufferPointer<UInt32>, hostTime: UInt64, from endpoint: MIDIEndpointRef
    ) {
        lock.lock()
        let name = sources[endpoint]?.name
        let messages = sources[endpoint]?.decoder.decode(words) ?? []
        lock.unlock()

        guard let sourceName = name else { return }
        for bytes in messages {
            onMessage(MIDIInputMessage(bytes: bytes, hostTime: hostTime, sourceName: sourceName))
        }
    }

    // MARK: - Endpoint properties

    private static func name(of endpoint: MIDIEndpointRef) -> String {
        var value: Unmanaged<CFString>?
        let status = MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &value)
        guard status == noErr, let name = value?.takeRetainedValue() else { return "Keyboard" }
        return name as String
    }

    private static func isOffline(_ endpoint: MIDIEndpointRef) -> Bool {
        var value: Int32 = 0
        let status = MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyOffline, &value)
        return status == noErr && value != 0
    }
}
