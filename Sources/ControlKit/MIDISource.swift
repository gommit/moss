import Foundation

/// Which of the keyboard's USB ports a message came in on.
///
/// The MPK Mini IV shows up as several ports. The same CC number can mean different things
/// on each, and some buttons are reported to send on two ports at once, so bindings can be
/// tied to one port.
public enum MIDISource: String, Codable, Hashable, Sendable {
    /// The normal playing port ("MPK mini IV MIDI Port"), and the only port of simpler keyboards.
    case keys
    /// The port with transport buttons and the encoder ("MPK mini IV DAW Port").
    case daw

    /// Classifies a port by its name. Returns nil for ports the app should not listen to:
    /// the preset editor's "Software Port" and the 5-pin "Din Port".
    public init?(portName: String) {
        let name = portName.lowercased()
        if name.contains("software port") || name.contains("din port") { return nil }
        self = name.contains("daw") ? .daw : .keys
    }
}
