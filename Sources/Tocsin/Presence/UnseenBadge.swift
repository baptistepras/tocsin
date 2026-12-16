import SwiftUI
import TocsinCore

/// The number of unseen alerts, on the color of the highest unseen level (SPEC 8); nothing when all are seen.
struct UnseenBadge: View {
    let events: EventStore
    let colors: LevelColors

    var body: some View {
        if let level = events.highestUnseen, !events.unseen.isEmpty {
            Text(verbatim: "\(events.unseen.count)")
                .font(.system(size: 12, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(level == .yellow ? Color.black.opacity(0.8) : .white)
                .padding(.horizontal, 6)
                .frame(minWidth: 22, minHeight: 22)
                .background(Capsule().fill(Color(level: level, colors: colors)))
                .overlay(Capsule().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
        }
    }
}
