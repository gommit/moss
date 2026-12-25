import SongKit
import StudioKit
import SwiftUI

/// Songs, the song's name, export, and how things are connected.
struct TopBar: View {
    @ObservedObject var model: StudioModel
    @State private var showsSongs = false
    @State private var showsExport = false
    @State private var showsSettings = false

    var body: some View {
        HStack(spacing: 12) {
            IconButton(title: "Songs", symbol: "music.note.list") { showsSongs = true }
                .popover(isPresented: $showsSongs, arrowEdge: .bottom) {
                    SongList(model: model) { showsSongs = false }
                }
            IconButton(title: "New song", symbol: "plus") { model.send { $0.newSong() } }
            SongName(name: model.snapshot.song.name) { name in model.send { $0.rename(name) } }
                .id(model.snapshot.song.id)
            Spacer()

            if let problem = model.snapshot.saveProblem {
                Label("Not saved", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.record)
                    .help(problem)
            }
            if case .failed(let problem) = model.snapshot.audio {
                Label("No sound", systemImage: "speaker.slash.fill")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.record)
                    .help(problem)
            }
            KeyboardLight(names: model.snapshot.keyboards)

            if model.isExporting {
                ProgressView().frame(width: 44, height: 44)
            } else {
                IconButton(title: "Export", symbol: "square.and.arrow.up") { showsExport = true }
                    .popover(isPresented: $showsExport, arrowEdge: .bottom) { exportChoices }
            }
            IconButton(title: "Settings", symbol: "gearshape.fill") { showsSettings = true }
                .sheet(isPresented: $showsSettings) { SettingsSheet(model: model) }
        }
    }

    private var exportChoices: some View {
        HStack(spacing: 16) {
            exportChoice("Audio", symbol: "waveform") { model.exportAudio() }
            exportChoice("MIDI", symbol: "pianokeys") { model.exportMIDI() }
        }
        .padding(18)
    }

    private func exportChoice(
        _ title: String, symbol: String, action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 6) {
            IconButton(title: title, symbol: symbol, size: 72) {
                showsExport = false
                action()
            }
            Text(title).font(.system(size: 14, weight: .semibold, design: .rounded))
        }
    }
}

/// Lit when a keyboard is plugged in.
private struct KeyboardLight: View {
    let names: [String]

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "pianokeys").font(.system(size: 20))
            Circle()
                .fill(names.isEmpty ? Theme.record : Color.green)
                .frame(width: 12, height: 12)
        }
        .foregroundStyle(names.isEmpty ? Color.gray : Color.white)
        .padding(.horizontal, 8)
        .help(names.isEmpty ? "No keyboard" : names.joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(names.isEmpty ? "No keyboard" : "Keyboard connected")
    }
}

/// Plain text until it is clicked, so no text field takes the space bar when the app opens.
private struct SongName: View {
    let name: String
    let rename: (String) -> Void
    @State private var draft = ""
    @State private var isEditing = false
    @FocusState private var isFocused: Bool

    var body: some View {
        if isEditing {
            TextField("Song name", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .frame(maxWidth: 360)
                .focused($isFocused)
                .onSubmit(finish)
                .onExitCommand { isEditing = false }
                // VERIFY ON MAC: one click on the name puts the cursor in the field.
                .onAppear { isFocused = true }
                .onChange(of: isFocused) { _, focused in
                    if !focused { finish() }
                }
        } else {
            Button {
                draft = name
                isEditing = true
            } label: {
                HStack(spacing: 8) {
                    Text(name).font(.system(size: 26, weight: .bold, design: .rounded)).lineLimit(1)
                    Image(systemName: "pencil").foregroundStyle(Color.gray)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Change the name")
        }
    }

    private func finish() {
        guard isEditing else { return }
        isEditing = false
        rename(draft)
    }
}

private struct SongList: View {
    @ObservedObject var model: StudioModel
    let close: () -> Void
    /// The song whose bin was pressed once. The second press deletes it.
    @State private var deleting: Song.ID?

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(model.snapshot.songs) { song in row(song) }
            }
            .padding(14)
        }
        .frame(width: 380, height: 420)
    }

    private func row(_ song: SongListItem) -> some View {
        let isOpen = song.id == model.snapshot.song.id
        return HStack(spacing: 8) {
            Button {
                model.send { $0.openSong(song.id) }
                close()
            } label: {
                HStack {
                    Image(systemName: isOpen ? "music.note" : "play.circle").frame(width: 26)
                    Text(song.name).lineLimit(1)
                    Spacer()
                }
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if deleting == song.id {
                IconButton(title: "Keep", symbol: "arrow.uturn.backward", size: 38) { deleting = nil }
                IconButton(
                    title: "Delete for good", symbol: "trash.fill", size: 38, isOn: true,
                    tint: Theme.record
                ) {
                    deleting = nil
                    model.send { $0.deleteSong(song.id) }
                }
            } else {
                IconButton(title: "Delete", symbol: "trash", size: 38, tint: .gray) {
                    deleting = song.id
                }
            }
        }
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(isOpen ? 0.16 : 0.05)))
    }
}
