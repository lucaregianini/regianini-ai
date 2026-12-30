import SwiftUI

/// Your name, how you like answers, what it remembers, and notifications. Yours only.
struct PersonView: View {
    @Environment(ChatStore.self) private var store
    @State private var name = ""
    @State private var rules = ""
    @State private var problem: String?
    #if os(iOS)
    @State private var areBlocked = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    private func askForNotifications() async {
        await Tell.ask()
        withAnimation(.smooth(duration: 0.25)) { areBlocked = Tell.areBlocked }
    }
    #endif
    @State private var isConfirming = false
    @FocusState private var field: Field?
    private enum Field { case name, rules }

    var body: some View {
        Form {
            if let about = store.about {
                Section {
                    TextField("Name", text: $name, prompt: Text(store.state.person?.name ?? ""))
                        .focused($field, equals: .name)
                        .submitLabel(.done)
                } header: { Text("What It Calls You") } footer: { if let problem { Text(problem).foregroundStyle(Color.warning) } }
                Section {
                    TextField("How it should answer you", text: $rules, prompt: Text("For example: keep it short, and use metric units.").foregroundStyle(Color.ink2), axis: .vertical)
                        .lineLimit(3...8).labelsHidden()
                        .focused($field, equals: .rules)
                } header: { Text("How It Should Answer You") }
                Section {
                    Toggle("Memory", isOn: Binding { about.memoryOn } set: { on in run { await store.remember(on) } })
                    if about.memoryOn {
                        ForEach(about.memories.reversed()) { memory in
                            HStack(alignment: .firstTextBaseline) {
                                Text(memory.text).frame(maxWidth: .infinity, alignment: .leading)
                                Button("Forget", systemImage: "xmark") { run { await store.forget(memory) } }
                                    .labelStyle(.iconOnly).font(.footnote.weight(.semibold)).foregroundStyle(Color.ink2)
                                    .frame(width: 44, height: 44).contentShape(.rect).padding(.vertical, -8).buttonStyle(PressStyle())
                                    .accessibilityLabel("Forget: \(memory.text)")
                            }
                            .swipeActions { Button("Forget", role: .destructive) { run { await store.forget(memory) } } }
                            .transition(.opacity)
                        }
                        if about.memories.count > 1 {
                            Button("Forget Everything", role: .destructive) { isConfirming = true }
                                .confirmationDialog("Forget everything it knows about you?", isPresented: $isConfirming, titleVisibility: .visible) {
                                    Button("Forget Everything", role: .destructive) { run { await store.forgetEverything() } }
                                }
                        }
                    }
                } footer: {
                    Text(!about.memoryOn ? "It doesn’t learn about you, and doesn’t use what it learned before."
                        : about.memories.isEmpty ? "Nothing yet. It picks up lasting things you mention in chats, like your work or your dog’s name." : "It learns these from your chats and uses them when they help.")
                }
                Section {
                    #if os(iOS)
                    Toggle("Notifications", isOn: Binding { about.notify } set: { on in
                        if on { Task { await askForNotifications() } }
                        run { await store.notifyPhone(on) }
                    })
                    if about.notify, areBlocked {
                        Button("Allow in iPhone Settings") { if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) } }
                    }
                    #else
                    Toggle("Notify My iPhone", isOn: Binding { about.notify } set: { on in run { await store.notifyPhone(on) } })
                    #endif
                } footer: {
                    Text("When an answer is ready\(store.code.isAllowed ? " or a work session needs you" : ""), and you’ve left the app. They’re locked on their way through Apple, so only your iPhone can read them.")
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(SwitchToggleStyle(tint: Palette.accent)) // the app's own tint is white, like the knob
        .animation(.smooth(duration: 0.25), value: problem)
        .navigationTitle(store.state.person?.name ?? "")
        #if os(iOS)
        .toolbarTitleDisplayMode(.inlineLarge)
        .task(id: scenePhase) { await Tell.look(); areBlocked = Tell.areBlocked } // they may come back from iPhone Settings
        #endif
        .onAppear { fill() }
        .onChange(of: field) { old, _ in keep(old) }
        .onSubmit { keep(.name) }
        .onDisappear { keep(field) }
    }

    private func fill() {
        name = store.about.flatMap { $0.callMe.isEmpty ? nil : $0.callMe } ?? store.state.person?.name ?? ""
        rules = store.about?.instructions ?? ""
    }

    private func keep(_ left: Field?) {
        guard let about = store.about else { return }
        if left == .name, name != about.callMe, name != store.state.person?.name { run { await store.call(me: name) } }
        if left == .rules, rules != about.instructions { run { await store.instruct(rules) } }
    }

    private func run(_ change: @escaping () async -> String?) {
        Task { problem = await change() }
    }
}

/// The way in to PersonView, first in Settings.
struct PersonSection: View {
    @Environment(ChatStore.self) private var store

    var body: some View {
        if let person = store.state.person, store.about != nil {
            Section {
                NavigationLink { PersonView() } label: {
                    HStack(spacing: 12) {
                        Text(person.name.prefix(1)).font(.title3.weight(.semibold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(Palette.deep, in: .circle).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(person.name).font(.headline)
                            Text("Memory, answers and notifications").font(.subheadline).foregroundStyle(Color.ink2)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } else if store.connection == .online, !store.server.isDemo {
            Section {
                Text("To see your chats on all your devices, open \(Brand.name) on your PC, choose Phones and Macs, and pick whose this one is.").font(.subheadline).foregroundStyle(Color.ink2)
            }
        }
    }
}

// MARK: - What you can do with a chat

struct ChatActions: View {
    @Environment(ChatStore.self) private var store
    let chat: Chat

    var body: some View {
        if chat.id == store.temporary?.id {
            Section(TemporaryToggle.note) { share }
        } else {
            Button(chat.isPinned == true ? "Unpin" : "Pin", systemImage: chat.isPinned == true ? "pin.slash" : "pin") { store.pin(chat.id) }
            Button("Rename", systemImage: "pencil") { store.renaming = chat.id }
            share
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { withAnimation { store.delete(chat.id) } }
    }

    private var share: some View {
        ShareLink(item: chat.shared(by: store.state.person?.name), subject: Text(chat.title), preview: SharePreview(chat.title)) { Label("Share", systemImage: "square.and.arrow.up") }
    }
}

/// The same actions, on the open chat.
struct ChatMenu: View {
    @Environment(ChatStore.self) private var store

    var body: some View {
        if let chat = store.current { Menu(store.isTemporary ? "Temporary Chat" : "More", systemImage: store.isTemporary ? TemporaryToggle.on : "ellipsis") { ChatActions(chat: chat) } }
    }
}

/// On a new chat: whether it will be a temporary one.
struct TemporaryToggle: View {
    @Environment(ChatStore.self) private var store
    static let on = "circle.dashed.inset.filled"
    static let note = "It isn’t saved or synced, and it’s gone when you open something else."

    var body: some View {
        Button { withAnimation(.smooth(duration: 0.3)) { store.startTemporary(!store.startsTemporary) } } label: {
            Label("Temporary Chat", systemImage: store.startsTemporary ? Self.on : "circle.dashed")
                .contentTransition(.symbolEffect(.replace))
        }
        .tint(store.startsTemporary ? Palette.accent : Color.ink)
        .accessibilityValue(store.startsTemporary ? "On" : "Off")
        .sensoryFeedback(.selection, trigger: store.startsTemporary)
        .help("Temporary Chat")
    }
}

struct RenamesChats: ViewModifier {
    @Environment(ChatStore.self) private var store
    @State private var title = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: store.renaming) { title = store.chats.first { $0.id == store.renaming }?.title ?? title }
            .alert("Rename Chat", isPresented: Binding { store.renaming != nil } set: { if !$0 { store.renaming = nil } }) {
                TextField("Name", text: $title)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { if let id = store.renaming { store.rename(id, to: title) } }
            }
    }
}

#if os(macOS)
struct SettingsRoot: View {
    var body: some View {
        #if DEBUG
        // -person YES shows the personal page in Settings, for checking the look.
        if UserDefaults.standard.bool(forKey: "person") { PersonView() } else { SettingsView() }
        #else
        SettingsView()
        #endif
    }
}
#endif
