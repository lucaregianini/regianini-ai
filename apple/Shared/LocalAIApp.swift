import SwiftUI

@main
struct LocalAIApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @State private var store: ChatStore

    init() {
        #if !SANDBOXED
        OldHome.move()
        #endif
        let store = ChatStore()
        _store = State(initialValue: store)
        #if !SANDBOXED
        Task { await store.worker.run() } // also with the window closed, so your phone can reach this Mac
        #endif
    }

    /// The app stays open without a window, for sessions you control from your phone.
    private final class Delegate: NSObject, NSApplicationDelegate {
        func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    }
    #else
    @UIApplicationDelegateAdaptor(Tell.Listener.self) private var listener
    @State private var store = ChatStore()
    #endif

    var body: some Scene {
        #if os(macOS)
        Window(Brand.name, id: "main") {
            MacRoot()
                .environment(store)
                .frame(minWidth: 640, minHeight: 480)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1120, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat") { store.go(to: .chat(nil)) }.keyboardShortcut("n")
                Button("New Temporary Chat") { store.go(to: .chat(nil)); withAnimation(.smooth(duration: 0.3)) { store.startTemporary(true) } }.keyboardShortcut("n", modifiers: [.command, .option])
                if store.code.isAllowed { Button("New Work Session") { store.go(to: .code(nil)) }.keyboardShortcut("n", modifiers: [.command, .shift]) }
            }
            CommandGroup(after: .textEditing) { Button("Search Chats") { store.searches += 1 }.keyboardShortcut("f") }
            CommandMenu("Chat") {
                Button("Previous Chat") { store.step(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Next Chat") { store.step(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
                Divider()
                Button("Stop") { store.stop() }
                    .keyboardShortcut(".")
                    .disabled(!store.isBusy)
                Button(store.current?.isPinned == true ? "Unpin Chat" : "Pin Chat") { if let id = store.currentID { store.pin(id) } }
                    .disabled(store.currentID == nil || store.isCoding || store.isTemporary)
                Button("Rename Chat…") { store.renaming = store.currentID }
                    .disabled(store.currentID == nil || store.isCoding || store.isTemporary)
                Button("Delete Chat") { if let id = store.currentID { store.delete(id) } }
                    .keyboardShortcut(.delete, modifiers: [.command, .shift]) // without Shift it clears the line you are typing
                    .disabled(store.currentID == nil || store.isCoding)
            }
        }
        Settings {
            NavigationStack { SettingsRoot() }
                .environment(store)
                .frame(width: 460)
                .preferredColorScheme(.dark)
        }
        #else
        WindowGroup {
            PhoneRoot()
                #if DEBUG
                .frame(maxWidth: UserDefaults.standard.object(forKey: "width") == nil ? .infinity : UserDefaults.standard.double(forKey: "width")) // a narrower iPhone
                #endif
                .environment(store)
                .preferredColorScheme(.dark)
        }
        #endif
    }
}

#if os(macOS) && !SANDBOXED
/// Earlier versions ran in Apple's app sandbox, which can't run commands in your folders. Their chats and settings move out of it once.
enum OldHome {
    static func move() {
        let old = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Containers/com.lucar.localai.mac/Data/Library"), files = FileManager.default
        guard !files.fileExists(atPath: ChatStore.home.path), files.fileExists(atPath: old.path) else { return }
        try? files.createDirectory(at: ChatStore.home.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? files.copyItem(at: old.appending(path: "Application Support/Chats"), to: ChatStore.home)
        guard let settings = NSDictionary(contentsOf: old.appending(path: "Preferences/com.lucar.localai.mac.plist")) as? [String: Any] else { return }
        for key in ["model", "think", "server", "remote", "fingerprint", "home"] where UserDefaults.standard.object(forKey: key) == nil {
            if let value = settings[key] { UserDefaults.standard.set(value, forKey: key) }
        }
    }
}
#endif
