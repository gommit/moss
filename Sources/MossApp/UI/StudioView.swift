import StudioKit
import SwiftUI

/// The one screen.
struct StudioView: View {
    @ObservedObject var model: StudioModel

    var body: some View {
        VStack(spacing: 14) {
            TopBar(model: model)
            LaneStack(model: model)
                .overlay { CountInOverlay(playhead: model.playhead) }
            TransportBar(model: model)
        }
        .padding(18)
        .background(Theme.background.ignoresSafeArea())
        .overlay(alignment: .top) {
            if let notice = model.snapshot.notice {
                NoticeView(notice: notice) { model.send { $0.dismissNotice(notice.id) } }
                    .padding(.top, 12)
            }
        }
    }
}

/// 4, 3, 2, 1 over the whole screen.
private struct CountInOverlay: View {
    @ObservedObject var playhead: PlayheadModel

    var body: some View {
        if let count = playhead.value.countIn {
            Text("\(count)")
                .font(.system(size: 260, weight: .black, design: .rounded))
                .foregroundStyle(Color.white)
                .shadow(color: Theme.record, radius: 30)
                .allowsHitTesting(false)
        }
    }
}

private struct NoticeView: View {
    let notice: StudioNotice
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 24))
            Text(text).font(.system(size: 18, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(Color.black)
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .background(Capsule().fill(Color.white))
        .shadow(radius: 12)
        .onTapGesture(perform: dismiss)
        .task(id: notice.id) {
            do {
                try await Task.sleep(nanoseconds: 4_000_000_000)
                dismiss()
            } catch {} // A newer notice took over.
        }
    }

    private var symbol: String {
        switch notice.kind {
        case .noNotesHeard: return "ear"
        case .soundNotReady: return "speaker.slash.fill"
        case .nothingToExport: return "music.note"
        case .problem: return "exclamationmark.triangle.fill"
        }
    }

    private var text: String {
        switch notice.kind {
        case .noNotesHeard: return "I didn't hear any notes. Try again!"
        case .soundNotReady: return "The sound isn't ready yet."
        case .nothingToExport: return "Play something first!"
        case .problem(let message): return message
        }
    }
}
