import AppKit

/// The computer keyboard as a backup for the MPK's buttons: space, R, command-Z, up and down.
///
/// An event monitor rather than SwiftUI shortcuts, because single letters must still reach the
/// song name while he types it.
@MainActor
final class KeyCommands {
    private enum KeyCode {
        static let space: UInt16 = 49
        static let down: UInt16 = 125
        static let up: UInt16 = 126
    }

    private let model: StudioModel
    private var monitor: Any?

    init(model: StudioModel) {
        self.model = model
        // VERIFY ON MAC: command-Z arrives here before the Edit menu takes it.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.handle(event) else { return event }
            return nil
        }
    }

    /// Returns whether the key was used.
    private func handle(_ event: NSEvent) -> Bool {
        guard let window = NSApp.keyWindow, window.attachedSheet == nil, window.sheetParent == nil,
              !(window.firstResponder is NSText) else { return false }

        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let letter = event.charactersIgnoringModifiers?.lowercased()
        if modifiers == .command, letter == "z" {
            if !event.isARepeat { model.send { $0.undo() } }
            return true
        }
        guard modifiers.isEmpty else { return false }

        switch event.keyCode {
        case KeyCode.space:
            if !event.isARepeat { model.send { $0.playStop() } }
        case KeyCode.up:
            model.send { $0.stepLane(by: -1) }
        case KeyCode.down:
            model.send { $0.stepLane(by: 1) }
        default:
            guard letter == "r" else { return false }
            if !event.isARepeat { model.send { $0.record() } }
        }
        return true
    }
}
