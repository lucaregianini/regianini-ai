import SwiftUI

struct Greeting: View {
    @Environment(ChatStore.self) private var store

    var body: some View {
        VStack(spacing: 8) {
            Text(store.isCoding ? "What are we building?" : store.isTemporary ? "Temporary Chat" : Self.text(at: .now, name: store.state.person?.name))
                .font(.largeTitle.weight(.semibold)).tracking(-0.4).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                .contentTransition(.opacity)
            if store.isTemporary {
                Text("It isn’t saved, doesn’t use or add memories, and is gone when you leave it.")
                    .font(.subheadline).foregroundStyle(Color.ink2).frame(maxWidth: 440).transition(.opacity)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true) // it only shrinks for a long name, not to make room for a card
    }

    static func text(at date: Date, name: String?, calendar: Calendar = .current) -> String {
        let name = name.map { ", " + $0 } ?? ""
        return switch calendar.component(.hour, from: date) {
        case 5..<12: "Good morning" + name
        case 12..<18: "Good afternoon" + name
        case 18..<23: "Good evening" + name
        default: "Up late\(name)?"
        }
    }
}

/// Starting points on a new chat, or what to fix when the PC can't be reached.
struct Suggestions: View {
    @Environment(ChatStore.self) private var store
    var isFocused: FocusState<Bool>.Binding
    @State private var isChecking = false
    @State private var isShown = false

    #if os(iOS)
    private static let shown = 2 // one calm row on a phone
    #else
    private static let shown = 4
    #endif

    private static let ideas = [
        ("Explain something", "book", "Explain this to me in plain words: ", Color(hex: 0x7CC4FF)),
        ("Write a message", "pencil", "Help me write a message to ", Color(hex: 0xFF9CCF)),
        ("Fix some code", "chevron.left.forwardslash.chevron.right", "Find the problem in this code and fix it:\n\n", Color(hex: 0x7FE0B8)),
        ("Make a plan", "checklist", "Make a step-by-step plan for ", Color(hex: 0xC3A6FF)),
    ]

    var body: some View {
        Group {
            if case .offline(let reason) = store.connection {
                ErrorCard(text: isChecking ? "Checking…" : reason) {
                    isChecking = true
                    Task { await store.refresh(); isChecking = false }
                }
                .frame(maxWidth: 480)
                .transition(.opacity)
            } else if store.connection == .unpaired {
                PairCard().transition(.opacity)
            } else if store.isCoding {
                FolderPicker().transition(.opacity)
            } else if (store.drafts[.chat(nil)] ?? "").isEmpty { // starting points, so they leave once you start
                FlowLayout(spacing: 8) {
                    ForEach(Self.ideas.prefix(Self.shown).enumerated(), id: \.element.0) { index, idea in
                        Button {
                            store.drafts[.chat(nil)] = idea.2
                            isFocused.wrappedValue = true
                        } label: {
                            Label { Text(idea.0).foregroundStyle(Color.ink) } icon: { Image(systemName: idea.1).foregroundStyle(idea.3) }
                                .font(.subheadline)
                                .padding(.horizontal, Metrics.chip).padding(.vertical, 8).frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.control, in: .capsule)
                        .opacity(isShown ? 1 : 0)
                        .offset(y: isShown ? 0 : 8)
                        .animation(.smooth(duration: 0.4).delay(0.08 + Double(index) * 0.04), value: isShown)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.3), value: store.connection)
        .animation(.smooth(duration: 0.3), value: store.isCoding)
        .animation(.smooth(duration: 0.3), value: (store.drafts[.chat(nil)] ?? "").isEmpty)
        .onAppear { isShown = true }
    }
}

/// Centered rows that wrap, so the suggestions still fit with large text.
struct FlowLayout: Layout {
    var spacing: CGFloat

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [(range: Range<Int>, size: CGSize)] {
        var out: [(Range<Int>, CGSize)] = [], start = 0, size = CGSize.zero
        for (i, view) in subviews.enumerated() {
            let s = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if i > start, size.width + spacing + s.width > width {
                out.append((start..<i, size))
                (start, size) = (i, .zero)
            }
            size = CGSize(width: size.width + (i > start ? spacing : 0) + s.width, height: max(size.height, s.height))
        }
        if start < subviews.count { out.append((start..<subviews.count, size)) }
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(proposal.width ?? .infinity, subviews)
        return CGSize(width: rows.map(\.size.width).max() ?? 0, height: rows.map(\.size.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width + 1, subviews) { // the measured width comes back rounded
            var x = bounds.midX - row.size.width / 2
            for i in row.range {
                let s = subviews[i].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[i].place(at: CGPoint(x: x, y: y + (row.size.height - s.height) / 2), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += row.size.height + spacing
        }
    }
}

struct UndoBar: View {
    @Environment(ChatStore.self) private var store
    private var deleted: String? { store.isCoding ? store.code.deleted?.id : store.deleted?.id.uuidString }

    var body: some View {
        ZStack {
            if deleted != nil {
                HStack(spacing: 8) {
                    Text(store.isCoding ? "Session deleted" : "Chat deleted")
                    Button { withAnimation(.smooth(duration: 0.3)) { if store.isCoding { store.code.undoDelete() } else { store.undoDelete() } } } label: {
                        Text("Undo").fontWeight(.semibold).foregroundStyle(Color.linkBlue)
                            .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(PressStyle())
                }
                .font(.subheadline)
                .padding(.leading, 20).padding(.trailing, 12)
                .glassEffect(.regular, in: .capsule)
                .transition(.opacity.combined(with: .offset(y: 12)))
            }
        }
        .animation(.spring(duration: 0.35, bounce: 0.1), value: deleted)
    }
}

/// Whether the PC can be reached. Tap it to see how busy the PC is.
struct StatusLine: View {
    @Environment(ChatStore.self) private var store
    var isPill = false
    var isBright = false
    var isRow = false // in a list, the same size as its other rows
    var dotWidth: CGFloat = 8 // wider where it lines up with a column of icons
    @State private var isShowingStats = false

    var body: some View {
        Button { isShowingStats = true } label: {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 8, height: 8).frame(width: dotWidth).animation(.default, value: store.connection)
                Text(text).font(isRow ? .body : .footnote).foregroundStyle(isPill || isBright || isRow ? Color.ink : Color.ink2)
                if store.connection == .online { Image(systemName: "chevron.up").font(.caption2.weight(.semibold)).foregroundStyle(Color.ink2) }
            }
            .padding(.horizontal, isPill ? 14 : 0)
            .frame(minHeight: Metrics.target)
            .padding(.vertical, isRow ? -12 : 0) // the row has its own
            .contentShape(.capsule)
        }
        .buttonStyle(PressStyle())
        .modifier(PillGlass(isOn: isPill))
        .disabled(store.connection != .online)
        .accessibilityHint(store.connection == .online ? "Shows how busy your PC is" : "")
        #if os(macOS)
        .popover(isPresented: $isShowingStats, arrowEdge: .top) { StatsCard().padding(16).frame(width: 280) }
        #else
        .sheet(isPresented: $isShowingStats) {
            ScrollView { StatsCard().padding(24) }.scrollBounceBehavior(.basedOnSize).presentationDetents([.height(300), .large]).presentationDragIndicator(.visible).preferredColorScheme(.dark)
        }
        #endif
    }

    private struct PillGlass: ViewModifier {
        let isOn: Bool
        func body(content: Content) -> some View { if isOn { content.glassEffect(.regular.interactive(), in: .capsule) } else { content } }
    }

    private var color: Color {
        switch store.connection {
        case .checking: .orange
        case .online: .green
        case .offline, .unpaired: .warning
        }
    }
    private var text: String {
        switch store.connection {
        case .checking: "Connecting…"
        case .online: store.server.isDemo ? "Demo" : store.server.isAway ? "Online, away from home" : "Online"
        case .offline, .unpaired: "Not connected"
        }
    }
}

/// The small line under the message box.
struct Footnote: View {
    @Environment(ChatStore.self) private var store

    var body: some View {
        Text(store.saveError ?? (store.server.isDemo ? "Demo. These answers are samples." : store.temporary != nil && store.isTemporary ? "Temporary chat. It’s gone when you leave it." : "Runs on your PC. It can make mistakes."))
            .font(.caption).multilineTextAlignment(.center).foregroundStyle(Color.ink2)
    }
}

/// How busy the PC is right now. Refreshes every two seconds while it's open.
struct StatsCard: View {
    @Environment(ChatStore.self) private var store
    @State private var stats: Stats?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(stats?.gpuName ?? "Your PC").font(.headline)
                Text(problem ?? stats.map { $0.model.map { "\($0) is loaded" } ?? "No model loaded" } ?? "Checking…").font(.subheadline).foregroundStyle(Color.ink2)
            }
            row("Graphics card", share: stats?.gpu, stats?.gpu.map { "\(Int($0.rounded()))%" + (stats?.gpuTemperature.map { " · \(Int($0.rounded())) °C" } ?? "") })
            row("Video memory", used: stats?.vramUsed, of: stats?.vramTotal)
            row("Memory", used: stats?.ramUsed, of: stats?.ramTotal)
            row("Processor", share: stats?.cpu, stats?.cpu.map { "\(Int($0.rounded()))%" })
        }
        .foregroundStyle(Color.ink)
        .animation(.smooth(duration: 0.6), value: stats?.gpu)
        .animation(.smooth(duration: 0.6), value: stats?.cpu)
        .task {
            while !Task.isCancelled {
                do { stats = try await store.server.stats(); problem = nil } catch is CancellationError {} catch { problem = error.localizedDescription }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func row(_ name: String, used: Double?, of total: Double?) -> some View {
        guard let used, let total, total > 0 else { return row(name, share: nil, nil) }
        return row(name, share: used / total * 100, "\((used / 1_073_741_824).formatted(.number.precision(.fractionLength(1)))) of \(Int((total / 1_073_741_824).rounded())) GB")
    }

    private func row(_ name: String, share: Double?, _ value: String?) -> some View {
        let part = min(1, max(0, (share ?? 0) / 100)), isFull = part > 0.92 && name.hasSuffix("emory")
        return VStack(spacing: 6) {
            HStack {
                Text(name).foregroundStyle(Color.ink2)
                Spacer()
                Text(value ?? "–").fontWeight(.medium).monospacedDigit().contentTransition(.numericText())
            }
            .font(.subheadline)
            Capsule().fill(Color.white.opacity(0.12)).frame(height: 6)
                .overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(isFull ? Palette.yellow : Palette.accent).frame(width: g.size.width * part) } }
        }
        .accessibilityElement(children: .combine)
    }
}
