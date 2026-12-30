#if os(iOS)
import SwiftUI

/// Every chat, newest first, with where it left off.
struct ChatsList: View {
    @Environment(ChatStore.self) private var store
    @Binding var isOpen: Bool
    @State private var query = ""

    var body: some View {
        let found = store.chats.matching(query), pinned = found.filter { $0.isPinned == true }
        let days = (pinned.isEmpty ? [] : [Days.Day(name: "Pinned", items: pinned.enumerated().map { ($0, $1) })])
            + Days.sorted(found.filter { $0.isPinned != true }, from: pinned.count) { $0.updated }
        ListPage(isOpen: $isOpen, title: "Chats", prompt: "Search chats", query: $query, isEmpty: days.isEmpty, new: "New Chat", start: { store.open(nil) }) {
            ForEach(days, id: \.name) { day in
                Section {
                    ForEach(day.items, id: \.item.id) { place, chat in
                        Button {
                            store.open(chat.id)
                            close()
                        } label: { ChatCard(chat: chat) }
                            .modifier(Card(isCurrent: chat.id == store.currentID, isShown: isOpen, place: place))
                            .swipeActions(edge: .leading) { Button(chat.isPinned == true ? "Unpin" : "Pin", systemImage: chat.isPinned == true ? "pin.slash" : "pin") { store.pin(chat.id) }.tint(Palette.deep) }
                            .swipeActions {
                                Button("Delete", systemImage: "trash", role: .destructive) { withAnimation { store.delete(chat.id) } }.tint(.red)
                                Button("Rename", systemImage: "pencil") { store.renaming = chat.id }.tint(.gray)
                            }
                            .contextMenu { ChatActions(chat: chat) }
                    }
                } header: { DayName(day.name) }
            }
        } empty: {
            Text("No Chats Yet").font(.title3.weight(.semibold))
            Text(store.isSynced ? "Ask something, and it shows up here and on your other devices." : "Ask something, and it’s kept here on this iPhone.").font(.subheadline).foregroundStyle(Color.ink2)
        }
    }

    private func close() { withAnimation(Drawer<EmptyView, EmptyView>.closing) { isOpen = false } }
}

/// Every coding session on the PC and the Macs.
struct SessionsList: View {
    @Environment(ChatStore.self) private var store
    @Binding var isOpen: Bool
    @State private var query = ""

    var body: some View {
        let found = store.code.sessions.filter { query.isEmpty || $0.title.localizedStandardContains(query) || $0.folder.localizedStandardContains(query) }
        let days = Days.sorted(found) { $0.updated.map { Date(timeIntervalSince1970: $0) } ?? .now }
        ListPage(isOpen: $isOpen, title: "Sessions", prompt: "Search sessions", query: $query, isEmpty: days.isEmpty, new: "New Session", start: { store.code.open(nil) }) {
            ForEach(days, id: \.name) { day in
                Section {
                    ForEach(day.items, id: \.item.id) { place, session in
                        Button {
                            store.code.open(session.id)
                            close()
                        } label: { SessionCard(session: session) }
                            .modifier(Card(isCurrent: session.id == store.code.currentID, isShown: isOpen, place: place))
                            .swipeActions { DeleteSessionButton(session: session).tint(.red) }
                            .contextMenu { DeleteSessionButton(session: session) }
                    }
                } header: { DayName(day.name) }
            }
        } empty: {
            Text("No Sessions Yet").font(.title3.weight(.semibold))
            Text("Work sessions on your PC and Mac show up here.").font(.subheadline).foregroundStyle(Color.ink2)
        }
        .task(id: isOpen) { if isOpen { await store.code.refresh() } }
    }

    private func close() { withAnimation(Drawer<EmptyView, EmptyView>.closing) { isOpen = false } }
}

// MARK: - Shared shape

/// The status and the main button sit at the bottom, where a thumb reaches them. The status can be long, so nothing else is there.
private struct ListPage<Rows: View, Empty: View>: View {
    @Environment(ChatStore.self) private var store
    @Binding var isOpen: Bool
    @State private var isShowingSettings = false
    @State private var isSearching = false
    let title, prompt: String
    @Binding var query: String
    let isEmpty: Bool
    let new: String
    let start: () -> Void
    @ViewBuilder let rows: Rows
    @ViewBuilder let empty: Empty

    var body: some View {
        NavigationStack {
            List { rows }
                .listStyle(.plain)
                .listSectionSpacing(8)
                .scrollContentBackground(.hidden)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .background(Color.drawer)
                .overlay {
                    if isEmpty {
                        if query.isEmpty {
                            VStack(spacing: 8) {
                                Buddy(size: 88).padding(.bottom, 8).accessibilityHidden(true)
                                empty
                            }
                            .multilineTextAlignment(.center).padding(.horizontal, 32)
                        } else { ContentUnavailableView.search(text: query) }
                    }
                }
                .safeAreaInset(edge: .bottom) { UndoBar().padding(.bottom, 8) }
                .searchable(text: $query, isPresented: $isSearching, prompt: prompt)
                .searchToolbarBehavior(.minimize)
                .navigationTitle(title)
                .toolbarTitleDisplayMode(.inlineLarge) // on one line with the buttons
                .toolbar {
                    DefaultToolbarItem(kind: .search, placement: .topBarTrailing)
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    ToolbarItem(placement: .topBarTrailing) { Button("Settings", systemImage: "gearshape") { isShowingSettings = true } }
                    ToolbarItem(placement: .bottomBar) { StatusLine(isBright: true).padding(.horizontal, 8) }
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) {
                        Button(new, systemImage: "square.and.pencil") {
                            withAnimation(Drawer<EmptyView, EmptyView>.closing) { start(); isOpen = false }
                        }.buttonStyle(.glassProminent).tint(Palette.deep)
                    }
                }
        }
        .tint(.ink)
        .onChange(of: isOpen) { if !isOpen { (isShowingSettings, isSearching) = (false, false) } } // a notification or a share opens a chat, and the keyboard goes with the list
        .sheet(isPresented: $isShowingSettings) {
            NavigationStack {
                SettingsView().toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { isShowingSettings = false } } }
            }
            .tint(.ink).preferredColorScheme(.dark)
        }
    }
}

private struct DayName: View {
    let name: String
    init(_ name: String) { self.name = name }

    var body: some View {
        Text(name).font(.footnote.weight(.semibold)).foregroundStyle(Color.ink2).textCase(nil)
            .listRowInsets(EdgeInsets(top: 8, leading: Metrics.margin, bottom: 4, trailing: Metrics.margin))
    }
}

/// A solid card. Each time the list opens, the first ones arrive one after another.
private struct Card: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isCurrent, isShown: Bool
    let place: Int

    func body(content: Content) -> some View {
        content
            .buttonStyle(PressStyle(scale: 0.97))
            .padding(16)
            .background(isCurrent ? Color.bubble : Color.card, in: .rect(cornerRadius: 20))
            .opacity(isShown ? 1 : 0)
            .offset(x: isShown || reduceMotion ? 0 : -32)
            .animation(isShown ? .spring(duration: 0.45, bounce: 0.16).delay(place < 9 ? 0.06 + Double(place) * 0.035 : 0) : .smooth(duration: 0.2), value: isShown)
            .listRowInsets(EdgeInsets(top: 4, leading: Metrics.margin, bottom: 4, trailing: Metrics.margin))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

private struct ChatCard: View {
    @Environment(ChatStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    let chat: Chat

    var body: some View {
        let isAnswering = store.isAnswering(chat.id)
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Headline(title: chat.title, time: Days.time(chat.updated))
                Text(isAnswering ? "Answering…" : chat.lastWords)
                    .font(.subheadline).foregroundStyle(isAnswering ? Color.linkBlue : Color.ink2).lineLimit(2).contentTransition(.opacity)
            }
            if !typeSize.isAccessibilitySize, let photo = chat.messages.lazy.compactMap({ $0.files?.first { $0.kind == .photo } }).first { Thumbnail(photo: photo) }
        }
        .multilineTextAlignment(.leading)
        .animation(.smooth(duration: 0.25), value: isAnswering)
    }

    private struct Thumbnail: View {
        @Environment(ChatStore.self) private var store
        let photo: Attachment
        @State private var picture: Image?

        var body: some View {
            Color.bubble
                .overlay { if let picture { picture.resizable().scaledToFill().transition(.opacity) } }
                .frame(width: 48, height: 48).clipShape(.rect(cornerRadius: 12)).accessibilityLabel("Photo")
                .task { let found = await store.fetched(photo)?.images?.first.flatMap(Photo.image); withAnimation { picture = found } }
        }
    }
}

private struct SessionCard: View {
    let session: CodeStore.Session

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Headline(title: session.title, time: session.updated.map { Days.time(Date(timeIntervalSince1970: $0)) } ?? "")
            Label("\(CodeStore.name(of: session.folder)) on \(session.computerName)", systemImage: "folder")
                .labelIconToTitleSpacing(6).font(.subheadline).foregroundStyle(Color.ink2).lineLimit(2)
            if session.isWorking {
                Text(session.needsYou ? "Needs your OK" : "Working…").font(.subheadline.weight(.medium))
                    .foregroundStyle(session.needsYou ? Palette.yellow : Color.linkBlue).contentTransition(.opacity).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
        .animation(.smooth(duration: 0.25), value: session.state)
    }
}

private struct Headline: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title, time: String

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            Text(title).font(.headline).foregroundStyle(Color.ink).lineLimit(typeSize.isAccessibilitySize ? 3 : 1).frame(maxWidth: .infinity, alignment: .leading)
            Text(time).font(.footnote.monospacedDigit()).foregroundStyle(Color.ink2).fixedSize()
        }
    }
}
#endif
