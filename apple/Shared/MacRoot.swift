#if os(macOS)
import SwiftUI

struct MacRoot: View {
    @Environment(ChatStore.self) private var store
    #if DEBUG
    @Environment(\.openSettings) private var openSettings
    #endif
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var dockHeight: CGFloat = 100
    @State private var pointer: CGPoint?
    @State private var drift: CGFloat = 0
    @State private var width: CGFloat = 1
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            MacSidebar().navigationSplitViewColumnWidth(min: 220, ideal: 256, max: 340)
        } detail: {
            detail
        }
        .task {
            isFocused = true
            #if DEBUG
            // -pair CODE connects at launch, for testing.
            if let code = UserDefaults.standard.string(forKey: "pair"), let problem = await store.pair(code: code) { print("pairing:", problem) }
            // -settings YES opens Settings, -chat N the Nth chat.
            if UserDefaults.standard.bool(forKey: "settings") { openSettings() }
            // -temporary "a question" asks it in a temporary chat. Empty only opens one.
            if let ask = UserDefaults.standard.string(forKey: "temporary") { await store.refresh(); store.startTemporary(true); if !ask.isEmpty { store.send(ask) } }
            if UserDefaults.standard.object(forKey: "chat") != nil { await store.refresh(); store.open(store.chats[UserDefaults.standard.integer(forKey: "chat")].id) }
            // -code YES opens coding, -folder PATH opens a folder on this Mac, -session N opens the Nth session.
            #if !SANDBOXED
            if let folder = UserDefaults.standard.string(forKey: "folder") { _ = store.worker.add(URL(filePath: folder)); try? await Task.sleep(for: .seconds(1)) }
            #endif
            if UserDefaults.standard.bool(forKey: "code") {
                await store.refresh()
                for _ in 0..<20 where !store.code.computers.contains(where: \.mine) { try? await Task.sleep(for: .seconds(0.3)); await store.refresh() }
                store.isCoding = true
                if UserDefaults.standard.object(forKey: "session") != nil, !store.code.sessions.isEmpty { store.code.open(store.code.sessions[UserDefaults.standard.integer(forKey: "session")].id) }
            }
            // ./RegianiniAI -ask "Hello" sends a message at launch, for checking the look.
            if let ask = UserDefaults.standard.string(forKey: "ask") {
                await store.refresh()
                store.drafts[store.spot] = ask
                withAnimation(.spring(duration: 0.5, bounce: 0.1)) { store.send() }
            }
            // -tour YES walks through the sidebar, for checking how it moves.
            if UserDefaults.standard.bool(forKey: "tour") {
                await store.refresh()
                try? await Task.sleep(for: .seconds(3))
                store.go(to: .chat(store.chats.last?.id)); try? await Task.sleep(for: .seconds(2))
                store.go(to: .chat(nil)); try? await Task.sleep(for: .seconds(2))
                withAnimation(.smooth(duration: 0.35)) { store.isCoding = true }; try? await Task.sleep(for: .seconds(2))
                withAnimation { columns = .detailOnly }; try? await Task.sleep(for: .seconds(1.5))
                withAnimation { columns = .all }
            }
            #endif
            while !Task.isCancelled {
                await store.refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .onChange(of: store.spot) { isFocused = true }
        .onChange(of: store.searches) { withAnimation { columns = .all } }
        .modifier(FollowsCode(isActive: true))
        .modifier(RenamesChats())
        .onOpenURL { store.open($0) }
    }

    /// The message box is one view throughout. On a new chat it sits in the middle under
    /// the greeting; sending the first message lets it slide down to the bottom.
    private var detail: some View {
        let isHome = store.isHome
        // The overlay keeps wrapped text from dictating the window's minimum height.
        return Color.page.ignoresSafeArea().overlay { ZStack {
            SkyView(sky: store.sky, isHome: isHome, drift: drift)
            if !isHome {
                OpenThread(bottomInset: dockHeight)
                    .mask {
                        VStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 32)
                            Color.clear.frame(height: max(0, dockHeight - 32))
                        }
                        .ignoresSafeArea()
                    }
                    .id(store.spot)
                    .transition(.opacity)
            }
            VStack(spacing: 0) {
                VStack { if isHome { Greeting().padding(.bottom, 112).transition(.opacity) } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .allowsHitTesting(false)
                VStack(spacing: 8) {
                    if !isHome { UndoBar() }
                    Composer(isFocused: $isFocused, pointer: pointer)
                    if !isHome { Footnote() }
                }
                .padding(.bottom, isHome ? 0 : 10)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { dockHeight = $0 }
                if isHome {
                    VStack(spacing: 16) {
                        Suggestions(isFocused: $isFocused).padding(.top, 20)
                        Spacer(minLength: 0)
                        UndoBar()
                        Footnote().padding(.bottom, 10)
                    }
                    .frame(maxHeight: .infinity)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 16)
        } }
        .foregroundStyle(Color.ink)
        .font(.system(size: 15))
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .onContinuousHover(coordinateSpace: .global) { phase in
            guard case .active(let point) = phase else { return }
            pointer = point
            drift = max(-0.5, min(0.5, point.x / max(1, width) - 0.5))
        }
        .navigationTitle((store.isCoding ? store.code.current?.title : store.current?.title) ?? Brand.name)
        .toolbar(removing: .title)
        .toolbar {
            if columns == .detailOnly { // the sidebar has its own
                ToolbarItem(placement: .navigation) { Button("New Chat", systemImage: "square.and.pencil") { store.go(to: .chat(nil)) }.help("New Chat") }
            }
            if store.isHome, store.code.isAllowed { // what to start; once something is open, it is what it is
                ToolbarItem(placement: .principal) { ModePicker() }.sharedBackgroundVisibility(.hidden)
            }
            ToolbarSpacer(.flexible)
            if !store.isCoding { ToolbarItem { if store.current != nil { ChatMenu().menuIndicator(.hidden) } else { TemporaryToggle() } } }
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    }
}
#endif
