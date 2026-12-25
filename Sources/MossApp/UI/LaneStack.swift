import SongKit
import StudioKit
import SwiftUI

/// The lanes from top to bottom, sharing the height, and a button to add one.
struct LaneStack: View {
    @ObservedObject var model: StudioModel
    @State private var showsKinds = false

    private let spacing: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: spacing) {
                        ForEach(model.snapshot.song.lanes) { lane in
                            LaneRow(model: model, lane: lane)
                                .frame(height: rowHeight(in: geometry.size.height))
                        }
                    }
                }
            }
            if model.snapshot.song.lanes.count < Studio.maximumLanes { addButton }
        }
    }

    private func rowHeight(in height: CGFloat) -> CGFloat {
        let count = CGFloat(max(model.snapshot.song.lanes.count, 1))
        return max(80, (height - spacing * (count - 1)) / count)
    }

    private var addButton: some View {
        IconButton(title: "Add a lane", symbol: "plus", size: 30, tint: .gray) { showsKinds = true }
            .popover(isPresented: $showsKinds, arrowEdge: .trailing) {
                HStack(spacing: 12) {
                    ForEach(LaneKind.allCases, id: \.self) { kind in
                        IconButton(title: kind.title, symbol: kind.symbol, size: 60, tint: kind.color) {
                            showsKinds = false
                            model.send { $0.addLane(kind) }
                        }
                    }
                }
                .padding(16)
            }
    }
}

/// One lane: who it is, its four controls, and its notes.
private struct LaneRow: View {
    @ObservedObject var model: StudioModel
    let lane: Lane
    @State private var showsSounds = false

    private var isSelected: Bool { model.snapshot.selectedLaneID == lane.id }
    private var isArmed: Bool { model.snapshot.armedLaneID == lane.id }

    var body: some View {
        HStack(spacing: 10) {
            IconButton(
                title: lane.kind.title, symbol: lane.kind.symbol, size: 60, isOn: isSelected,
                tint: lane.kind.color, action: select)

            soundButton
            IconButton(
                title: "Record here", symbol: isArmed ? "stop.fill" : "circle.fill", isOn: isArmed,
                tint: Theme.record
            ) { model.send { $0.record(on: lane.id) } }
            IconButton(
                title: lane.isMuted ? "Unmute" : "Mute",
                symbol: lane.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                isOn: lane.isMuted
            ) { model.send { $0.setMuted(!lane.isMuted, lane: lane.id) } }
            VolumeSlider(volume: lane.volume, tint: lane.kind.color) { volume in
                model.send { $0.setVolume(volume, lane: lane.id) }
            }

            LaneStrip(
                lane: lane, song: model.snapshot.song, isArmed: isArmed, playhead: model.playhead
            )
            .opacity(lane.isMuted ? 0.35 : 1)
            .contentShape(Rectangle())
            .onTapGesture(perform: select)

            eraseButton
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: Theme.corner)
                .fill(isSelected ? lane.kind.color.opacity(0.22) : Theme.panel))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.corner)
                .strokeBorder(isArmed ? Theme.record : lane.kind.color, lineWidth: 3)
                .opacity(isSelected ? 1 : 0))
    }

    private func select() { model.send { $0.selectLane(lane.id) } }

    private var soundButton: some View {
        let sound = SoundBank.sound(id: lane.soundID, for: lane.kind)
        return Button { showsSounds = true } label: {
            Text(sound.icon)
                .font(.system(size: 26))
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 11).fill(Color.white.opacity(0.09)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(sound.name)
        .accessibilityLabel("Sound: \(sound.name)")
        .popover(isPresented: $showsSounds, arrowEdge: .trailing) {
            SoundPicker(kind: lane.kind, selectedID: sound.id) { id in
                model.send { $0.setSound(id, lane: lane.id) }
                showsSounds = false
            }
        }
    }

    /// An empty extra lane has nothing to erase, so there the button takes the lane away.
    @ViewBuilder private var eraseButton: some View {
        if lane.takes.isEmpty && model.snapshot.canRemoveLane(lane.id) {
            IconButton(title: "Remove lane", symbol: "trash", tint: .gray) {
                model.send { $0.removeLane(lane.id) }
            }
        } else {
            IconButton(title: "Clear lane", symbol: "eraser.fill", tint: .gray) {
                model.send { $0.clearLane(lane.id) }
            }
            .disabled(lane.takes.isEmpty)
            .opacity(lane.takes.isEmpty ? 0.3 : 1)
        }
    }
}

private struct SoundPicker: View {
    let kind: LaneKind
    let selectedID: String
    let pick: (String) -> Void

    var body: some View {
        HStack(spacing: 12) {
            ForEach(SoundBank.sounds(for: kind)) { sound in
                Button { pick(sound.id) } label: {
                    VStack(spacing: 6) {
                        Text(sound.icon).font(.system(size: 44))
                        Text(sound.name).font(.system(size: 13, weight: .semibold, design: .rounded))
                    }
                    .frame(width: 104, height: 96)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(sound.id == selectedID ? kind.color.opacity(0.5) : Color.white.opacity(0.08)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
    }
}

/// Follows the finger while dragging, and the song otherwise.
private struct VolumeSlider: View {
    let volume: Double
    let tint: Color
    let change: (Double) -> Void
    @State private var dragged: Double?

    var body: some View {
        Slider(
            value: Binding(
                get: { dragged ?? volume },
                set: { value in
                    dragged = value
                    change(value)
                }),
            in: 0...1,
            onEditingChanged: { isEditing in
                if !isEditing { dragged = nil }
            }
        )
        .tint(tint)
        .frame(width: 90)
        .help("Volume")
        .accessibilityLabel("Volume")
    }
}
