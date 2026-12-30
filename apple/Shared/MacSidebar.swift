#if os(macOS)
import SwiftUI

extension ChatStore {
    /// Opens a chat or coding session. Without an id it's a new one.
    func go(to spot: Spot) {
        withAnimation(.smooth(duration: 0.3)) {
            switch spot {
            case .chat(let id): isCoding = false; open(id)
            case .code(let id): isCoding = true; code.open(id)
            }
        }
    }

    /// The one above or below in the sidebar.
    func step(_ by: Int) {
        let all = chats.filter { $0.isPinned == true }.map { Spot.chat($0.id) } + code.sessions.map { .code($0.id) } + chats.filter { $0.isPinned != true }.map { .chat($0.id) }
        guard !all.isEmpty else { return }
        guard let now = all.firstIndex(of: spot) else { return go(to: by > 0 ? all[0] : all[all.count - 1]) }
        if all.indices.contains(now + by) { go(to: all[now + by]) }
    }
}

/// Everything in it shares one width, one corner and two left edges: icons, and text beside them.
struct MacSidebar: View {
    @Environment(ChatStore.self) private var store
    @State private var query = ""
    @State private var showsAllSessions = false
    @FocusState private var isSearching: Bool
    @Namespace private var highlight

    static let inset: CGFloat = 10, corner: CGFloat = 10, height: CGFloat = 32
    private static let few = 5

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 2) {
                search.padding(.bottom, 6)
                newRow
            }
            .padding(.horizontal, Self.inset)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) { lists }
                    .padding(.horizontal, Self.inset).padding(.bottom, 24)
                    .animation(.smooth(duration: 0.3), value: store.chats.map(\.id))
                    .animation(.smooth(duration: 0.3), value: store.code.sessions.map(\.id))
            }
            .mask { // rows fade out before they reach the bottom
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24)
                }
            }
            HStack(spacing: 0) {
                StatusLine(dotWidth: 20).padding(.horizontal, 10)
                Spacer(minLength: 0)
                SettingsLink { Image(systemName: "gearshape").frame(width: Self.height, height: Self.height) }
                    .buttonStyle(RowStyle()).foregroundStyle(Color.ink2).help("Settings").accessibilityLabel("Settings")
            }
            .padding(.horizontal, Self.inset).padding(.top, 4).padding(.bottom, Self.inset)
        }
        .font(.body)
        .foregroundStyle(Color.ink)
        .onChange(of: store.searches) { isSearching = true }
        .onAppear { if store.searches > 0 { isSearching = true } }
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.ink2).frame(width: 20)
            TextField("Search", text: $query, prompt: Text("Search").foregroundStyle(Color.ink2))
                .textFieldStyle(.plain).focused($isSearching)
                .onExitCommand { query = ""; isSearching = false }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.ink2).frame(width: 24, height: 24) }
                    .buttonStyle(PressStyle(scale: 0.9)).accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 10).padding(.trailing, 4)
        .frame(height: Self.height)
        .background(Color.white.opacity(isSearching ? 0.12 : 0.07), in: .rect(cornerRadius: Self.corner))
        .contentShape(.rect)
        .onTapGesture { isSearching = true }
        .animation(.smooth(duration: 0.2), value: isSearching)
    }

    private var newRow: some View {
        SidebarRow(isSelected: store.spot == .chat(nil), highlight: highlight) { store.go(to: .chat(nil)) } label: { isHovering in
            HStack(spacing: 8) {
                Image(systemName: "square.and.pencil").font(.system(size: 13, weight: .medium)).frame(width: 20)
                Text("New Chat").lineLimit(1)
                Spacer(minLength: 4)
                Text("⌘N").font(.caption).foregroundStyle(Color.ink2).opacity(isHovering ? 1 : 0).accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private var lists: some View {
        let chats = store.chats.matching(query), pinned = chats.filter { $0.isPinned == true }, recent = chats.filter { $0.isPinned != true }
        let sessions = store.code.sessions.filter { query.isEmpty || $0.title.localizedStandardContains(query) || $0.folder.localizedStandardContains(query) }
        let shown = query.isEmpty && !showsAllSessions ? Array(sessions.prefix(Self.few)) : sessions
        if !pinned.isEmpty { header("Pinned"); rows(pinned) }
        if !sessions.isEmpty {
            header("Work")
            ForEach(shown) { session in
                SidebarRow(isSelected: store.spot == .code(session.id), highlight: highlight) { store.go(to: .code(session.id)) } label: { _ in SessionLine(session: session) }
                    .contextMenu { DeleteSessionButton(session: session) }
                    .help("\(session.title)\n\(CodeStore.name(of: session.folder)) on \(session.computerName)")
            }
            if query.isEmpty, sessions.count > Self.few {
                Button(showsAllSessions ? "Show Fewer" : "Show All \(sessions.count)") { withAnimation(.smooth(duration: 0.3)) { showsAllSessions.toggle() } }
                    .font(.subheadline).foregroundStyle(Color.ink2).buttonStyle(PressStyle())
                    .padding(.horizontal, 10).frame(height: 28)
            }
        }
        if !recent.isEmpty { header("Recents"); rows(recent) }
        if chats.isEmpty, sessions.isEmpty {
            Text(query.isEmpty ? "Your chats will show up here." : "Nothing matches that.")
                .font(.subheadline).foregroundStyle(Color.ink2).padding(.horizontal, 10).padding(.top, 20)
        }
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink2)
            .padding(.horizontal, 10).padding(.top, 20).padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func rows(_ chats: [Chat]) -> some View {
        ForEach(chats) { chat in
            SidebarRow(isSelected: store.spot == .chat(chat.id), highlight: highlight) { store.go(to: .chat(chat.id)) } label: { _ in ChatRow(chat: chat) }
                .contextMenu { ChatActions(chat: chat) }
                .help(chat.title)
        }
    }
}

/// A session on one line, like the chats around it. What it needs from you replaces the folder's name.
private struct SessionLine: View {
    let session: CodeStore.Session

    var body: some View {
        HStack(spacing: 8) {
            Text(session.title).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 0)
            Text(session.needsYou ? "Needs OK" : session.isWorking ? "Working…" : CodeStore.name(of: session.folder))
                .font(.caption).lineLimit(1).contentTransition(.opacity)
                .foregroundStyle(session.needsYou ? Palette.yellow : session.isWorking ? Color.linkBlue : Color.ink2)
        }
        .animation(.smooth(duration: 0.25), value: session.state)
    }
}

/// One row. The highlight slides from the last one you picked.
private struct SidebarRow<Label: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isSelected: Bool
    let highlight: Namespace.ID
    let action: () -> Void
    @ViewBuilder let label: (Bool) -> Label
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            label(isHovering)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: MacSidebar.height, alignment: .leading)
                .background {
                    if isSelected {
                        let shape = RoundedRectangle(cornerRadius: MacSidebar.corner).fill(Color.white.opacity(0.14))
                        if reduceMotion { shape } else { shape.matchedGeometryEffect(id: "selected", in: highlight) }
                    }
                }
        }
        .buttonStyle(RowStyle(showsHover: !isSelected))
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Lights up under the pointer and dips when pressed.
struct RowStyle: ButtonStyle {
    var showsHover = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.white.opacity(configuration.isPressed ? 0.12 : isHovering && showsHover ? 0.07 : 0), in: .rect(cornerRadius: MacSidebar.corner))
            .contentShape(.rect(cornerRadius: MacSidebar.corner))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .onHover { isHovering = $0 }
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
            .animation(.smooth(duration: 0.12), value: isHovering)
    }
}
#endif
