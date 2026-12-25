import ControlKit
import StudioKit
import SwiftUI

/// For the grown-up: which button on the keyboard does what.
struct SettingsSheet: View {
    @ObservedObject var model: StudioModel
    @Environment(\.dismiss) private var dismiss

    private struct Item: Identifiable {
        let id: Int
        let title: String
        let symbol: String
        let target: LearnSession.Target
        let actions: [ControlAction]
    }

    private var items: [Item] {
        [
            Item(id: 0, title: "Record", symbol: "circle.fill",
                 target: .button(.record), actions: [.record]),
            Item(id: 1, title: "Play / Stop", symbol: "playpause.fill",
                 target: .button(.playStop), actions: [.playStop]),
            Item(id: 2, title: "Undo", symbol: "arrow.uturn.backward",
                 target: .button(.undo), actions: [.undo]),
            Item(id: 3, title: "Change lane (knob)", symbol: "arrow.up.arrow.down",
                 target: .laneSelector(laneCount: model.snapshot.song.lanes.count),
                 actions: [.nextLane, .previousLane]),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Keyboard").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text(model.snapshot.keyboards.isEmpty
                ? "No keyboard found. Plug it in and it appears here."
                : model.snapshot.keyboards.joined(separator: "\n"))
                .foregroundStyle(.secondary)

            ForEach(items) { item in row(item) }

            Button("Use the standard MPK Mini buttons") { model.send { $0.resetControls() } }
        }
        .padding(24)
        .frame(width: 520)
        .onDisappear { model.send { $0.cancelLearning() } }
    }

    private func row(_ item: Item) -> some View {
        let learning = model.snapshot.learn.flatMap { $0.target == item.target ? $0 : nil }
        let isAssigned = !Set(model.snapshot.mapping.bindings.flatMap(\.response.actions))
            .isDisjoint(with: item.actions)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: item.symbol).frame(width: 26)
                Text(item.title)
                Spacer()
                if learning == nil {
                    Image(systemName: isAssigned ? "checkmark.circle.fill" : "questionmark.circle")
                        .foregroundStyle(isAssigned ? Color.green : Color.orange)
                    Button("Teach") { model.send { $0.startLearning(item.target) } }
                } else {
                    Button("Cancel") { model.send { $0.cancelLearning() } }
                }
            }
            if let learning = learning { prompt(learning) }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
    }

    @ViewBuilder private func prompt(_ learning: LearnStatus) -> some View {
        switch learning.state {
        case .listening:
            Text(isKnob(learning) ? "Turn the knob slowly to the right…" : "Press the button now…")
                .bold()
        case .turnBack:
            Text("Now turn it to the left…").bold()
        case .unclear:
            Text("That was not clear. Turn it slowly to the right again…").bold()
        case .proposed(let proposal):
            VStack(alignment: .leading, spacing: 8) {
                if let warning = proposal.warning {
                    Label(text(for: warning), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.orange)
                }
                if !proposal.conflicts.isEmpty {
                    Label(
                        "It already does something else. That will be replaced.",
                        systemImage: "arrow.triangle.swap"
                    )
                    .foregroundStyle(Color.orange)
                }
                HStack {
                    Text("Got it!").bold()
                    Spacer()
                    Button("Try again") { model.send { $0.retryLearning() } }
                    Button("Use this") { model.send { $0.acceptLearning() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func isKnob(_ learning: LearnStatus) -> Bool {
        if case .laneSelector = learning.target { return true }
        return false
    }

    private func text(for warning: LearnSession.Warning) -> String {
        switch warning {
        case .takesPianoKey: return "This is a piano key. It would stop playing notes."
        case .takesPad: return "This is a pad. It would stop playing beats."
        case .takesSustainPedal: return "This is the pedal. It would stop holding notes."
        }
    }
}
