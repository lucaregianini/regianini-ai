import SwiftUI

/// A ring of the brand colors that runs around the message box while an answer is being written.
struct WorkingRing: View {
    let isActive: Bool
    @State private var began: Date?
    @State private var rest = 20.0 // where it stopped, so it goes on from there
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: began == nil || reduceMotion)) { context in
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .strokeBorder(AngularGradient(colors: [Palette.accent, Palette.deep, Palette.yellow, Palette.accent.opacity(0.35), Palette.accent.opacity(0.35), Palette.accent], center: .center, angle: .degrees(angle(at: context.date))), lineWidth: 1.5)
        }
        .opacity(isActive ? 1 : 0)
        .animation(.smooth(duration: 0.5), value: isActive)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: isActive, initial: true) {
            if isActive { began = began ?? .now } else if began != nil { rest = angle(at: .now); began = nil }
        }
    }

    private func angle(at date: Date) -> Double {
        guard let began, !reduceMotion else { return rest }
        return (rest + max(0, date.timeIntervalSince(began)) / 3 * 360).truncatingRemainder(dividingBy: 360)
    }
}

/// Light that runs across a line of text while something is going on.
struct Shimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content.foregroundStyle(Color.ink2)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.2) / 2.2 * 2 - 0.5
                content.foregroundStyle(LinearGradient(colors: [.ink2, Palette.accent, .white, .ink2], startPoint: UnitPoint(x: t - 0.3, y: 0.5), endPoint: UnitPoint(x: t + 0.3, y: 0.5)))
            }
        }
    }
}
