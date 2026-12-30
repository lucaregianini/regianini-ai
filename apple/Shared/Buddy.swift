import SwiftUI

/// The head that lives behind the message box. The same drawing is in web/index.html,
/// on the same canvas: 78 wide, 66 high.
struct Buddy: View {
    enum Mood { case awake, working, happy, asleep }

    var size: CGFloat = 28
    var mood = Mood.awake
    var gaze = CGSize.zero // -1...1 each way
    var hops = 0
    @State private var isBlinking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 0.846 // of the width
    static let edge: CGFloat = 0.75 // how much shows above the box

    private struct Pose { var y: CGFloat = 0; var width: CGFloat = 1; var height: CGFloat = 1 }
    private var unit: CGFloat { size / 78 }
    private var glow: Color { Color(hex: 0xE4F6FF) }

    var body: some View {
        RoundedRectangle(cornerRadius: 30 * unit, style: .continuous)
            .fill(LinearGradient(colors: Palette.head, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(alignment: .top) {
                RoundedRectangle(cornerRadius: 17 * unit, style: .continuous)
                    .fill(Color(hex: 0x14151F))
                    .overlay {
                        if mood == .working && !reduceMotion {
                            PhaseAnimator([CGSize(width: -0.7, height: -0.8), CGSize(width: 0.4, height: -1.2), CGSize(width: 1, height: -0.5)]) { eyes(looking: $0) } animation: { _ in .smooth(duration: 0.5).delay(0.6) }
                        } else {
                            eyes(looking: gaze)
                        }
                    }
                    .frame(width: 58 * unit, height: 40 * unit)
                    .padding(.top, 13 * unit)
            }
            .frame(width: size, height: size * Self.height)
            .background { Quiff().fill(Palette.yellow) }
            .saturation(mood == .asleep ? 0.45 : 1)
            .brightness(mood == .asleep ? -0.15 : 0)
            .rotationEffect(.degrees(reduceMotion || mood == .asleep ? 0 : gaze.width * 5), anchor: .bottom)
            .animation(.smooth(duration: 0.35), value: gaze)
            .keyframeAnimator(initialValue: Pose(), trigger: reduceMotion ? 0 : hops) { view, pose in
                view.scaleEffect(x: pose.width, y: pose.height, anchor: .bottom).offset(y: pose.y * size)
            } keyframes: { _ in
                KeyframeTrack(\.y) { CubicKeyframe(0.04, duration: 0.14); CubicKeyframe(-0.26, duration: 0.2); CubicKeyframe(0, duration: 0.18) }
                KeyframeTrack(\.width) { CubicKeyframe(1.12, duration: 0.14); CubicKeyframe(0.94, duration: 0.2); CubicKeyframe(1.05, duration: 0.18); CubicKeyframe(1, duration: 0.14) }
                KeyframeTrack(\.height) { CubicKeyframe(0.84, duration: 0.14); CubicKeyframe(1.08, duration: 0.2); CubicKeyframe(0.95, duration: 0.18); CubicKeyframe(1, duration: 0.14) }
            }
            .animation(.smooth(duration: 0.4), value: mood)
            .accessibilityHidden(true)
            .task(id: reduceMotion) {
                while !reduceMotion {
                    try? await Task.sleep(for: .seconds(.random(in: 2.5...7)))
                    if Task.isCancelled { return }
                    isBlinking = true
                    try? await Task.sleep(for: .milliseconds(120))
                    isBlinking = false
                }
            }
    }

    private func eyes(looking gaze: CGSize) -> some View {
        ZStack {
            HStack(spacing: 10 * unit) {
                ForEach(0..<2, id: \.self) { _ in Capsule().fill(glow).frame(width: 8 * unit, height: 17 * unit).scaleEffect(y: isBlinking ? 0.1 : 1) }
            }
            .opacity(mood == .happy || mood == .asleep ? 0 : 1)
            HStack(spacing: 6 * unit) {
                ForEach(0..<2, id: \.self) { _ in
                    Smile().stroke(glow, style: StrokeStyle(lineWidth: 5 * unit, lineCap: .round)).frame(width: 12 * unit, height: 5 * unit)
                }
            }
            .opacity(mood == .happy ? 1 : 0)
            HStack(spacing: 3 * unit) {
                ForEach(0..<2, id: \.self) { _ in Capsule().fill(glow).frame(width: 15 * unit, height: 5 * unit) }
            }
            .opacity(mood == .asleep ? 0.8 : 0)
        }
        .offset(x: gaze.width * 7 * unit, y: gaze.height * 4 * unit)
        .animation(.smooth(duration: 0.18), value: gaze)
        .animation(.smooth(duration: 0.12), value: isBlinking)
    }
}

/// The tuft of hair, drawn on the same canvas as the head and reaching above it.
private nonisolated struct Quiff: Shape {
    func path(in rect: CGRect) -> Path {
        let u = rect.width / 78
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + (x - 11) * u, y: rect.minY + (y - 5) * u) }
        return Path {
            $0.move(to: p(38, 10))
            $0.addCurve(to: p(66, -11), control1: p(36, -4), control2: p(48, -14))
            $0.addCurve(to: p(60, -2), control1: p(60, -8), control2: p(59, -5))
            $0.addCurve(to: p(74, 2), control1: p(66, -4), control2: p(71, -2))
            $0.addCurve(to: p(60, 11), control1: p(66, 2), control2: p(62, 6))
            $0.closeSubpath()
        }
    }
}

private nonisolated struct Smile: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.move(to: CGPoint(x: rect.minX, y: rect.maxY)); $0.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY), control: CGPoint(x: rect.midX, y: rect.minY - rect.height)) }
    }
}

/// Puts the head behind the message box: out on a new chat, watching while an answer is being
/// written, one happy hop when it's done, and ducked down the rest of the time.
struct BuddyPerch: ViewModifier {
    @Environment(ChatStore.self) private var store
    let draft: String
    let pointer: CGPoint?
    @State private var gaze = CGSize(width: 0, height: 0.3)
    @State private var hops = 0
    @State private var isHappy = false
    @State private var center = CGPoint.zero
    #if os(iOS)
    @State private weak var field: UITextView?
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isHome: Bool { store.isHome }
    private var isBusy: Bool { store.isBusy }
    private var mood: Buddy.Mood { store.isOffline ? .asleep : isHappy ? .happy : isBusy ? .working : .awake }
    private var size: CGFloat { isHome ? 92 : 58 }

    func body(content: Content) -> some View {
        content
            .background {
                perched(hidden: 0.5) {
                    Button { hop() } label: { Buddy(size: size, mood: mood, gaze: gaze, hops: hops) }
                        .buttonStyle(.plain)
                        .onGeometryChange(for: CGPoint.self) { let f = $0.frame(in: .global); return CGPoint(x: f.midX, y: f.midY) } action: { center = $0 }
                }
                .accessibilityHidden(true)
            }
            .onChange(of: pointer) { if let pointer { look(at: pointer) } }
            #if os(macOS)
            .onChange(of: draft) { if draft.isEmpty { gaze = CGSize(width: 0, height: 0.3) } }
            .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in // typing, arrow keys and clicks
                guard let field = note.object as? NSTextView else { return }
                Task { lookAtCaret(in: field) } // once the new text has its place
            }
            #if DEBUG
            // -type "words" types them into the message box, for checking where the head looks.
            .task {
                guard let words = UserDefaults.standard.string(forKey: "type") else { return }
                try? await Task.sleep(for: .seconds(3))
                for window in NSApp.windows { (window.firstResponder as? NSTextView)?.insertText(words.replacing("|", with: "\n"), replacementRange: NSRange(location: NSNotFound, length: 0)) }
            }
            #endif
            #else
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { field = $0.object as? UITextView }
            .onChange(of: draft) { Task { lookAtCaret() } } // once the new text has its place
            .onChange(of: center) { lookAtCaret() } // the box grew a line, or the keyboard moved it
            #if DEBUG
            .task { // -type "words" types them, one letter at a time
                guard let words = UserDefaults.standard.string(forKey: "type") else { return }
                try? await Task.sleep(for: .seconds(4))
                for letter in words { field?.insertText(letter == "|" ? "\n" : String(letter)); try? await Task.sleep(for: .milliseconds(60)) }
            }
            #endif
            #endif
            .onChange(of: store.finished) { _, done in
                if done?.spot == store.spot, done?.isComplete == true { hop() }
            }
            .task(id: hops) {
                guard isHappy else { return }
                try? await Task.sleep(for: .seconds(1.2))
                if !Task.isCancelled { isHappy = false }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: hops)
    }

    private func perched(hidden: CGFloat, @ViewBuilder _ content: @escaping () -> some View) -> some View {
        let isOut = isHome || isBusy || isHappy
        return GeometryReader { g in
            content()
                .position(x: isHome ? g.size.width / 2 : 58, y: size * (isOut ? Buddy.height / 2 - Buddy.edge : hidden))
                .opacity(isOut ? 1 : 0)
                .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.55, bounce: 0.25), value: isOut)
                .animation(reduceMotion ? nil : .spring(duration: 0.55, bounce: 0.2), value: isHome)
        }
    }

    private func hop() { isHappy = true; hops += 1 }

    #if os(macOS)
    private func lookAtCaret(in field: NSTextView) {
        let text = store.drafts[store.spot] ?? "" // the live one; `draft` is from before this key
        guard !text.isEmpty, field.string == text, let window = field.window, let page = window.contentView else { return } // not the search field
        let end = NSRange(location: NSMaxRange(field.selectedRange()), length: 0)
        let caret = window.convertFromScreen(field.firstRect(forCharacterRange: end, actualRange: nil))
        look(at: CGPoint(x: caret.minX, y: page.bounds.height - caret.midY)) // the window counts from the bottom, SwiftUI from the top
    }
    #endif

    #if os(iOS)
    /// The real place of the cursor, which also holds when the text wraps onto a new line.
    private func lookAtCaret() {
        let text = store.drafts[store.spot] ?? ""
        guard !text.isEmpty else { return gaze = CGSize(width: 0, height: 0.3) }
        guard let field, field.text == text, field.window != nil, let end = field.selectedTextRange?.end else { return } // not another text field
        let caret = field.convert(field.caretRect(for: end), to: nil)
        guard caret.midX.isFinite, caret.midY.isFinite else { return }
        look(at: CGPoint(x: caret.midX, y: caret.midY))
    }
    #endif

    private func look(at point: CGPoint) {
        let dx = point.x - center.x, dy = point.y - center.y, far = max(1, hypot(dx, dy)), reach = min(1, far / 160)
        gaze = CGSize(width: dx / far * reach, height: dy / far * reach)
    }
}
