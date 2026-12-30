#if os(iOS)
import SwiftUI

/// The page slides aside and shows the list behind it. It follows the finger, and can be caught and turned around at any point.
struct Drawer<List: View, Page: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isOpen: Bool
    @ViewBuilder let list: List
    @ViewBuilder let page: Page
    @State private var pull: CGFloat? // how far open while a finger is on it, 0...1

    static var opening: Animation { .spring(duration: 0.42, bounce: 0.14) }
    static var closing: Animation { .spring(duration: 0.34, bounce: 0) }

    var body: some View {
        GeometryReader { g in
            let full = g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing
            let width = min(full - 56, 420), open = pull ?? (isOpen ? 1 : 0), slide = reduceMotion ? 0 : open
            ZStack(alignment: .leading) {
                list
                    .frame(width: width)
                    .offset(x: reduceMotion ? 0 : (open - 1) * width * 0.25) // trails behind the page
                    .opacity(reduceMotion ? open : 0.3 + 0.7 * open)
                    .background { if reduceMotion { Color.drawer.opacity(open).ignoresSafeArea() } }
                    .zIndex(reduceMotion ? 1 : 0)
                    .allowsHitTesting(open > 0.5)
                    .accessibilityHidden(!isOpen)
                page
                    .accessibilityHidden(isOpen)
                    .overlay {
                        Color.black.opacity(0.45 * open).ignoresSafeArea()
                            .contentShape(.rect)
                            .onTapGesture { set(false) }
                            .allowsHitTesting(isOpen)
                            .accessibilityElement().accessibilityLabel("Close the list").accessibilityAddTraits(.isButton).accessibilityHidden(!isOpen)
                    }
                    .mask { RoundedRectangle(cornerRadius: 48 * min(1, slide * 4), style: .continuous).ignoresSafeArea() }
                    .overlay { RoundedRectangle(cornerRadius: 48, style: .continuous).strokeBorder(.white.opacity(0.1 * slide), lineWidth: 1).ignoresSafeArea().allowsHitTesting(false) }
                    .shadow(color: .black.opacity(0.4 * slide), radius: 24, x: -4)
                    .offset(x: slide * width)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(.rect)
            .gesture(SidePull(isOpen: isOpen) { x in
                pull = min(1, max(0, (isOpen ? 1 : 0) + x / width))
            } ended: { x, speed in
                let end = (isOpen ? 1 : 0) + (x + speed * 0.18) / width // where the finger was heading
                set(end > 0.5)
            })
        }
        .background(Color.drawer.ignoresSafeArea())
        .sensoryFeedback(.impact(weight: .light), trigger: isOpen)
        .accessibilityAction(.escape) { if isOpen { set(false) } }
    }

    private func set(_ open: Bool) {
        withAnimation(open ? Self.opening : Self.closing) {
            isOpen = open
            pull = nil
        }
    }
}

extension Color {
    static let drawer = Color(hex: 0x0E0E10) // a step behind the page
}

/// A sideways drag, anywhere on the page or beside it. It leaves up and down to the lists, and sideways to anything that scrolls sideways itself, such as code.
private struct SidePull: UIGestureRecognizerRepresentable {
    let isOpen: Bool
    let moved: (CGFloat) -> Void
    let ended: (CGFloat, CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isOpen = false

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let speed = pan.velocity(in: view)
            guard abs(speed.x) > abs(speed.y) * 1.2, isOpen ? speed.x < 0 : speed.x > 0 else { return false }
            var hit = view.hitTest(pan.location(in: view), with: nil)
            while let here = hit {
                if isOpen, let cell = here as? UICollectionViewCell, let list = cell.superview as? UICollectionView, list.indexPath(for: cell) != nil { return false } // a swipe on a chat shows its own buttons
                if !isOpen, let scroll = here as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 { return false }
                hit = here.superview
            }
            return true
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        context.coordinator.isOpen = isOpen
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { context.coordinator.isOpen = isOpen }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let x = pan.translation(in: pan.view?.window).x
        switch pan.state {
        case .began, .changed: moved(x)
        case .ended: ended(x, pan.velocity(in: pan.view?.window).x)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }
}
#endif
