import SwiftUI

/// The light follows the time of day, the same way in every app (see styles.css).
nonisolated enum Sky: CaseIterable, Sendable {
    case morning, day, evening, night

    static func at(_ date: Date, calendar: Calendar = .current) -> Sky {
        switch calendar.component(.hour, from: date) {
        case 5..<12: .morning
        case 12..<18: .day
        case 18..<22: .evening
        default: .night
        }
    }

    /// The light on the horizon: always the same blue, brighter in the morning than at night.
    var glow: [Color] {
        switch self {
        case .morning: [Color(hex: 0x4C84FF), Color(hex: 0x2F66FF), Color(hex: 0x4A90FF)]
        case .day: [Color(hex: 0x3D74FF), Color(hex: 0x2252F0), Color(hex: 0x3570FF)]
        case .evening: [Color(hex: 0x3466FF), Color(hex: 0x1A44DC), Color(hex: 0x2A58F4)]
        case .night: [Color(hex: 0x2C5CFF), Color(hex: 0x1238C8), Color(hex: 0x2348E8)]
        }
    }
}

/// Arara-azul: macaw blue with one yellow accent.
nonisolated enum Palette {
    static let accent = Color(hex: 0x4D86FF)
    static let deep = Color(hex: 0x2456F0)
    static let yellow = Color(hex: 0xFFD23D)
    static let head = [Color(hex: 0x5B93FF), Color(hex: 0x2F63FF), Color(hex: 0x1B3FD6)]
}

/// Light on the horizon. Bright on a new chat, faint while you read.
struct SkyView: View {
    let sky: Sky
    let isHome: Bool
    var isTyping = false
    var drift: CGFloat = 0 // -0.5...0.5, from the pointer
    @State private var hasRisen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            ZStack {
                glow(sky.glow[0], 0.50, x: 0.5, width: 1.5, in: g.size).offset(x: drift * 24)
                glow(sky.glow[1], 0.44, x: 0.06, width: 1.2, in: g.size).offset(x: drift * 24)
                glow(sky.glow[2], 0.42, x: 0.94, width: 1.2, in: g.size).offset(x: drift * -36)
            }
            .offset(y: hasRisen || reduceMotion ? 0 : g.size.height * 0.12)
        }
        .opacity(hasRisen ? (isHome ? 1 : isTyping ? 0.7 : 0.32) : 0)
        .animation(.smooth(duration: 1), value: hasRisen)
        .animation(.smooth(duration: 0.8), value: isHome)
        .animation(.smooth(duration: 0.4), value: isTyping)
        .animation(.smooth(duration: 0.8), value: drift)
        .animation(.smooth(duration: 2), value: sky)
        .ignoresSafeArea(.container) // not the keyboard, so the light rises with it instead of hiding behind it
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { hasRisen = true }
    }

    private func glow(_ color: Color, _ strength: Double, x: CGFloat, width: CGFloat, in size: CGSize) -> some View {
        // Eased stops, so the light has no visible edge.
        let stops = [(1, 0), (0.74, 0.22), (0.42, 0.45), (0.17, 0.68), (0.04, 0.86), (0, 1)].map {
            Gradient.Stop(color: color.opacity(strength * $0.0), location: $0.1)
        }
        let height = size.height * 1.15
        return EllipticalGradient(gradient: Gradient(stops: stops))
            .frame(width: size.width * width, height: height)
            .position(x: size.width * x, y: size.height * 1.06)
    }
}
