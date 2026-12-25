import SongKit
import StudioKit
import SwiftUI

/// The lane's notes as small bars, with the playhead crossing them.
struct LaneStrip: View {
    let lane: Lane
    let song: Song
    let isArmed: Bool
    let playhead: PlayheadModel

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Theme.strip)
            BarLines(bars: song.bars, beatsPerBar: song.beatsPerBar)
            if isArmed {
                LiveNotes(lane: lane, song: song, playhead: playhead)
            } else {
                NoteBars(lane: lane, song: song, liveNotes: [])
            }
            PlayheadLine(loopLength: song.lengthInBeats, playhead: playhead)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct BarLines: View {
    let bars: Int
    let beatsPerBar: Int

    var body: some View {
        Canvas { context, size in
            let beats = max(bars * beatsPerBar, 1)
            for beat in 1..<max(beats, 2) {
                let isBar = beat % beatsPerBar == 0
                let x = size.width * CGFloat(beat) / CGFloat(beats)
                let line = CGRect(x: x - 0.5, y: 0, width: isBar ? 2 : 1, height: size.height)
                context.fill(Path(line), with: .color(Color.white.opacity(isBar ? 0.22 : 0.07)))
            }
        }
    }
}

/// Redrawn with the playhead, so only used on the lane being recorded.
private struct LiveNotes: View {
    let lane: Lane
    let song: Song
    @ObservedObject var playhead: PlayheadModel

    var body: some View {
        NoteBars(lane: lane, song: song, liveNotes: playhead.value.liveNotes)
    }
}

private struct NoteBars: View {
    let lane: Lane
    let song: Song
    let liveNotes: [Note]

    var body: some View {
        Canvas { context, size in
            let stored = song.loopNotes(on: lane)
            let length = song.lengthInBeats
            draw(
                NoteLayout.bars(kind: lane.kind, notes: stored, others: liveNotes, loopLength: length),
                color: lane.kind.color, in: context, size: size)
            draw(
                NoteLayout.bars(kind: lane.kind, notes: liveNotes, others: stored, loopLength: length),
                color: Color.white, in: context, size: size)
        }
    }

    private func draw(
        _ bars: [NoteLayout.Bar], color: Color, in context: GraphicsContext, size: CGSize
    ) {
        let margin: CGFloat = 5
        let height = size.height - 2 * margin
        for bar in bars {
            let thickness = max(CGFloat(bar.height) * height, 4)
            let middle = margin + CGFloat(bar.y + bar.height / 2) * height
            let rect = CGRect(
                x: CGFloat(bar.x) * size.width, y: middle - thickness / 2,
                width: max(CGFloat(bar.width) * size.width, 5), height: thickness)
            context.fill(
                Path(roundedRect: rect, cornerRadius: min(thickness / 2, 3)),
                with: .color(color.opacity(0.55 + 0.45 * bar.strength)))
        }
    }
}

private struct PlayheadLine: View {
    let loopLength: Beats
    @ObservedObject var playhead: PlayheadModel

    var body: some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(Color.white)
                .frame(width: 3)
                .shadow(color: Color.white, radius: 4)
                .offset(x: geometry.size.width * CGFloat(playhead.value.loopBeat / loopLength) - 1.5)
        }
        .allowsHitTesting(false)
    }
}
