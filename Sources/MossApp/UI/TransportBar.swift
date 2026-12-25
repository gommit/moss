import LoopKit
import StudioKit
import SwiftUI

/// Record in the middle, the biggest thing on the screen, with everything else around it.
struct TransportBar: View {
    @ObservedObject var model: StudioModel

    private var snapshot: StudioSnapshot { model.snapshot }

    var body: some View {
        HStack(spacing: 24) {
            HStack(spacing: 16) {
                IconButton(
                    title: "Metronome", symbol: "metronome.fill", size: 56,
                    isOn: snapshot.isMetronomeOn
                ) { model.toggleMetronome() }
                tempo
                loopLength
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)

            IconButton(
                title: "Undo", symbol: "arrow.uturn.backward", size: 76
            ) { model.send { $0.undo() } }
                .disabled(!snapshot.canUndo)
                .opacity(snapshot.canUndo ? 1 : 0.3)
            RecordButton(isActive: snapshot.armedLaneID != nil, isRecording: snapshot.isRecording) {
                model.send { $0.record() }
            }
            IconButton(
                title: snapshot.isStopped ? "Play" : "Stop",
                symbol: snapshot.isStopped ? "play.fill" : "stop.fill", size: 76
            ) { model.send { $0.playStop() } }

            HStack {
                Spacer(minLength: 0)
                PositionDisplay(beatsPerBar: snapshot.song.beatsPerBar, playhead: model.playhead)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: 132)
    }

    private var tempo: some View {
        HStack(spacing: 6) {
            tempoButton("Slower", symbol: "tortoise.fill", step: -5)
            Text("\(Int(snapshot.song.tempo.rounded()))")
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .monospacedDigit()
                .frame(width: 56)
                .accessibilityLabel("Tempo \(Int(snapshot.song.tempo.rounded()))")
            tempoButton("Faster", symbol: "hare.fill", step: 5)
        }
    }

    private func tempoButton(_ title: String, symbol: String, step: Double) -> some View {
        IconButton(title: title, symbol: symbol) {
            // Reads the song's own tempo, so quick presses all count.
            model.send { $0.setTempo($0.snapshot.song.tempo + step) }
        }
        .buttonRepeatBehavior(.enabled)
    }

    private var loopLength: some View {
        HStack(spacing: 4) {
            ForEach([4, 8], id: \.self) { bars in
                let isOn = snapshot.song.bars == bars
                Button { model.send { $0.setBars(bars) } } label: {
                    Text("\(bars)")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(isOn ? Color.black : Color.white)
                        .frame(width: 44, height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 11)
                                .fill(isOn ? Color.white : Color.white.opacity(0.09)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(bars) bars")
                .accessibilityLabel("\(bars) bars")
            }
        }
    }
}

private struct RecordButton: View {
    /// Counting in or recording.
    let isActive: Bool
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isActive)) { timeline in
                let seconds = timeline.date.timeIntervalSinceReferenceDate
                let glow = isActive ? 0.5 + 0.5 * sin(seconds * 2 * .pi) : 0
                ZStack {
                    Circle().fill(Theme.record.opacity(0.35)).scaleEffect(0.86 + 0.14 * glow)
                    Circle().fill(Theme.record).padding(11)
                    if isRecording {
                        RoundedRectangle(cornerRadius: 8).fill(Color.white).frame(width: 36, height: 36)
                    } else {
                        Circle().fill(Color.white).frame(width: 36, height: 36)
                    }
                }
            }
            .frame(width: 130, height: 130)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Record")
        .accessibilityLabel(isRecording ? "Finish recording" : "Record")
    }
}

/// The bar number, and a light for each beat.
private struct PositionDisplay: View {
    let beatsPerBar: Int
    @ObservedObject var playhead: PlayheadModel

    var body: some View {
        let isCountIn = playhead.value.countIn != nil
        HStack(spacing: 14) {
            Text(isCountIn ? "–" : "\(playhead.value.bar)")
                .font(.system(size: 54, weight: .black, design: .rounded))
                .monospacedDigit()
                .frame(width: 60)
            ForEach(1...max(beatsPerBar, 1), id: \.self) { beat in
                Circle()
                    .fill(beat == playhead.value.beat
                        ? (isCountIn ? Theme.record : Color.white) : Color.white.opacity(0.18))
                    .frame(width: 22, height: 22)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bar \(playhead.value.bar), beat \(playhead.value.beat)")
    }
}
