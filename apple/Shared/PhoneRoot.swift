#if os(iOS)
import SwiftUI

struct PhoneRoot: View {
    @Environment(ChatStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var isShowingChats = false
    @FocusState private var isFocused: Bool
    @State private var hasRoom = true // for the Chat and Work switch
    @State private var isTypingCode = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func show(_ link: URL) {
        if link == Inbox.link { return takeShared() }
        store.open(link)
        withAnimation(Drawer<EmptyView, EmptyView>.closing) { isShowingChats = false }
    }

    private func takeShared() {
        var isNew = false
        withAnimation(.smooth(duration: 0.35)) { isNew = store.takeShared() }
        guard isNew else { return }
        withAnimation(Drawer<EmptyView, EmptyView>.closing) { isShowingChats = false }
        Task {
            try? await Task.sleep(for: .seconds(0.4)) // the screen is still coming in
            isFocused = true
        }
    }

    var body: some View {
        Drawer(isOpen: $isShowingChats) {
            ZStack {
                if store.isCoding { SessionsList(isOpen: $isShowingChats).transition(.opacity) } else { ChatsList(isOpen: $isShowingChats).transition(.opacity) }
            }
        } page: { page }
        .onChange(of: isShowingChats) { if isShowingChats { isFocused = false } }
        .modifier(FollowsCode(isActive: scenePhase != .background))
        .modifier(RenamesChats())
        .onOpenURL { show($0) }
        .onAppear { Tell.onOpen = show }
        .onChange(of: store.server.key) { takeShared() } // it was waiting for the connection
        .onChange(of: scenePhase) {
            if scenePhase == .background { store.leave() }
            if scenePhase == .active { store.comeBack(); Tell.clear(); takeShared() }
        }
        .sensoryFeedback(.success, trigger: store.finished)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            #if DEBUG
            // -pair CODE connects at launch, for testing.
            if store.server.key.isEmpty, let code = UserDefaults.standard.string(forKey: "pair") { _ = await store.pair(code: code) }
            // -code YES opens coding, -session N the Nth session.
            if UserDefaults.standard.bool(forKey: "code") {
                await store.refresh()
                store.isCoding = true
                let wanted = UserDefaults.standard.integer(forKey: "session")
                if UserDefaults.standard.object(forKey: "session") != nil, store.code.sessions.indices.contains(wanted) { store.code.open(store.code.sessions[wanted].id) }
            }
            #endif
            while !Task.isCancelled {
                await store.refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    /// Chat comes in from the left and Code from the right, the way the switch moves.
    private var sideways: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let x: CGFloat = store.isCoding ? 48 : -48
        // The old words are gone before the new ones arrive, so they never blur together.
        return .asymmetric(insertion: .offset(x: x).combined(with: .opacity).animation(.spring(duration: 0.4, bounce: 0.14).delay(0.1)),
                           removal: .offset(x: -x).combined(with: .opacity).animation(.easeIn(duration: 0.12)))
    }

    private var page: some View {
        NavigationStack {
            ZStack {
                Color.page.ignoresSafeArea()
                SkyView(sky: store.sky, isHome: store.isHome, isTyping: isFocused)
                if !store.isHome {
                    OpenThread()
                        .mask { // text fades out before it reaches the top buttons and the message box
                            GeometryReader { g in
                                VStack(spacing: 0) {
                                    LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
                                        .frame(height: g.safeAreaInsets.top + 8)
                                    Color.black
                                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 24)
                                }
                                .ignoresSafeArea(edges: .top)
                            }
                        }
                        .id(store.spot).transition(reduceMotion ? .opacity : .asymmetric(insertion: .offset(y: 24).combined(with: .opacity), removal: .opacity))
                } else {
                    GeometryReader { g in // centered when it fits, and scrolls when it doesn't
                        ScrollView {
                            ZStack {
                                VStack(spacing: 24) {
                                    Greeting()
                                    Suggestions(isFocused: $isFocused)
                                }
                                .id(store.isCoding).transition(sideways)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, Metrics.margin)
                            .padding(.bottom, isTypingCode ? 16 : 100) // room for the head
                            .frame(minHeight: g.size.height)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .scrollDismissesKeyboard(.interactively)
                    }
                    .transition(.opacity)
                }
            }
            .foregroundStyle(Color.ink)
            .overlay(alignment: .top) { UndoBar().padding(.top, 8) } // for what was deleted from its own menu
            .safeAreaInset(edge: .bottom) {
                if !isTypingCode { // nothing to ask before it's connected, and it would cover the Connect button
                    VStack(spacing: 8) {
                        Composer(isFocused: $isFocused)
                        if !isFocused {
                            Footnote()
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, isFocused ? 8 : 0)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 24)))
                }
            }
            .onPreferenceChange(TypesCode.self) { isTyping in withAnimation(.smooth(duration: 0.3)) { isTypingCode = isTyping } }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(store.isCoding ? "Sessions" : "Chats", systemImage: "sidebar.left") { withAnimation(Drawer<EmptyView, EmptyView>.opening) { isShowingChats = true } }
                }
                if store.isHome, hasRoom, store.code.isAllowed { ToolbarItem(placement: .principal) { ModePicker().frame(width: 152) } } // what to start; once something is open, it is what it is
                if !store.isCoding { ToolbarItem(placement: .topBarTrailing) { if store.current != nil { ChatMenu() } else { TemporaryToggle() } } }
                if !store.isHome { // a new one is already one, so the bar stays light there
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(store.isCoding ? "New Session" : "New Chat", systemImage: "square.and.pencil") {
                            withAnimation(.smooth(duration: 0.35)) { if store.isCoding { store.code.open(nil) } else { store.open(nil) } }
                            isFocused = true
                        }
                    }
                }
            }
            .task(id: store.isHome) { // the two buttons of an open chat leave first, or the switch would lie on top of them
                guard store.isHome else { hasRoom = false; return }
                guard !hasRoom, (try? await Task.sleep(for: .seconds(0.4))) != nil else { return }
                withAnimation(.smooth(duration: 0.25)) { hasRoom = true }
            }
            .toolbarTitleDisplayMode(.inline)
            .background { KeyboardSwipe() }
        }
    }
}
#endif
