import SongKit
import SwiftUI

enum Theme {
    static let background = Color(red: 0.09, green: 0.10, blue: 0.13)
    static let panel = Color(red: 0.15, green: 0.16, blue: 0.20)
    static let strip = Color(red: 0.05, green: 0.06, blue: 0.08)
    static let record = Color(red: 0.93, green: 0.20, blue: 0.22)
    static let corner: CGFloat = 14
}

extension LaneKind {
    /// From the Okabe-Ito palette, which stays distinct with colour blindness.
    var color: Color {
        switch self {
        case .beats: return Color(red: 0.94, green: 0.66, blue: 0.10)
        case .bass: return Color(red: 0.34, green: 0.71, blue: 0.91)
        case .harmony: return Color(red: 0.10, green: 0.72, blue: 0.54)
        case .melody: return Color(red: 0.88, green: 0.53, blue: 0.72)
        }
    }

    // VERIFY ON MAC: every symbol in the app shows. A wrong name leaves an empty button.
    var symbol: String {
        switch self {
        case .beats: return "circle.grid.2x2.fill"
        case .bass: return "guitars.fill"
        case .harmony: return "pianokeys"
        case .melody: return "music.note"
        }
    }

    var title: String {
        switch self {
        case .beats: return "Beats"
        case .bass: return "Bass"
        case .harmony: return "Harmony"
        case .melody: return "Melody"
        }
    }
}

/// A square button with one picture on it. `title` is for the tooltip and VoiceOver.
struct IconButton: View {
    let title: String
    let symbol: String
    var size: CGFloat = 44
    var isOn = false
    var tint = Color.white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(isOn ? Color.black : tint)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: size * 0.26)
                        .fill(isOn ? tint : Color.white.opacity(0.09))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}
