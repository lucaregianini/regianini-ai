import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

nonisolated extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
    static let page = Color(hex: 0x151515)
    static let card = Color(hex: 0x212124)
    static let bubble = Color(hex: 0x2A2A2E)
    static let ink = Color(hex: 0xECECEC)
    static let ink2 = Color(hex: 0xB4B4B4)
    static let ink3 = Color(hex: 0x989898)
    static let linkBlue = Color(hex: 0x9CC4FF)
    static let warning = Color(hex: 0xFF6961)
}

/// Visible press feedback for every custom control.
struct PressStyle: ButtonStyle {
    var scale = 0.96
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

/// Copy button whose icon turns into a checkmark for a moment.
struct CopyButton: View {
    let text: String
    var title: String?
    @State private var copied = false

    var body: some View {
        Button {
            Clipboard.copy(text)
            copied = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: copied ? "checkmark" : "square.on.square")
                    .contentTransition(.symbolEffect(.replace))
                if let title { Text(copied ? "Copied" : title).contentTransition(.opacity) }
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(copied ? Color.ink : Color.ink3)
            .frame(minWidth: Metrics.target, minHeight: Metrics.target)
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .animation(.snappy(duration: 0.25), value: copied)
        .accessibilityLabel(copied ? "Copied" : title ?? "Copy answer")
        .help(title ?? "Copy answer")
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.6))
            copied = false
        }
    }
}

extension View {
    /// On the phone, an icon hops when something happened. The Mac app stays calmer.
    @ViewBuilder func hops(on value: some Equatable) -> some View {
        #if os(iOS)
        symbolEffect(.bounce, options: .speed(1.3), value: value)
        #else
        self
        #endif
    }
    /// ...and turns once when it starts something over.
    @ViewBuilder func turns(on value: some Equatable) -> some View {
        #if os(iOS)
        symbolEffect(.rotate.byLayer, options: .speed(1.6), value: value)
        #else
        self
        #endif
    }
}

extension Glass {
    /// For buttons on a plain background. Over text, use regular.
    static var control: Glass {
        #if os(iOS)
        .clear.interactive()
        #else
        .regular.interactive()
        #endif
    }
}

enum Metrics {
    #if os(iOS)
    static let target: CGFloat = 44
    static let margin: CGFloat = 16
    static let chip: CGFloat = 16
    static let bubble = CGSize(width: 16, height: 12)
    static let header: CGFloat = 0 // the Copy button is tall enough
    #else
    static let target: CGFloat = 32
    static let margin: CGFloat = 24
    static let chip: CGFloat = 14
    static let bubble = CGSize(width: 18, height: 10)
    static let header: CGFloat = 6
    #endif
    static let readingWidth: CGFloat = 736
}
