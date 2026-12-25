import AppKit
import SwiftUI

@main
struct MossMain: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Moss", id: "studio") {
            StudioView(model: delegate.model)
                .frame(minWidth: 1000, minHeight: 640)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1280, height: 800)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = StudioModel()
    private var keyCommands: KeyCommands?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Started with `swift run` there is no app bundle, and without these two lines the window
        // would stay behind the Terminal and never get the keyboard.
        // VERIFY ON MAC: the window is in front, and the space bar works before any click.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        NSWindow.allowsAutomaticWindowTabbing = false
        keyCommands = KeyCommands(model: model)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.appBecameActive()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.save() { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The song is not saved."
        alert.informativeText = "Is the disk full? If you quit now, the last changes are lost."
        alert.addButton(withTitle: "Keep Moss Open")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutDown()
    }
}
