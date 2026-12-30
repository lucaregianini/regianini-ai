import SwiftUI

struct SettingsView: View {
    @Environment(ChatStore.self) private var store
    @State private var address = ""
    @State private var isConfirming = false
    @State private var spot = ScrollPosition(edge: .top)

    #if os(iOS)
    private let device = "iPhone"
    #else
    private let device = "Mac"
    #endif

    var body: some View {
        Form {
            PersonSection()
            if store.server.isDemo {
                Section {
                    Text("You’re looking at the demo. Its answers are samples, with no AI behind them.")
                    Button("Leave the Demo") { Task { await store.unpair() } }
                } header: {
                    Text("Demo")
                }
            } else {
                Section {
                    #if os(macOS)
                    HStack {
                        StatusLine()
                        Spacer()
                        if store.connection != .unpaired { Button("Check Again") { Task { await store.refresh() } } }
                    }
                    #else
                    StatusLine(isRow: true)
                    #endif
                    if case .offline(let reason) = store.connection { Text(reason).font(.footnote).foregroundStyle(Color.ink2) }
                    if store.connection == .unpaired {
                        Text("To connect, start a new chat and type the code from your PC.").font(.footnote).foregroundStyle(Color.ink2)
                    }
                    #if os(iOS)
                    if store.connection != .unpaired { Button("Check Connection") { Task { await store.refresh() } } }
                    #endif
                } header: {
                    Text("Your PC")
                } footer: {
                    Text(store.server.remote.isEmpty ? "Works on your home Wi‑Fi." : "Works on your home Wi‑Fi, and away from home through your Home Assistant link.")
                }
            }
            #if SANDBOXED
            if !store.server.isDemo { Section { OpenAtLogin() } header: { Text("This Mac") } footer: { Text("Notifications arrive while the app is open.") } }
            #elseif os(macOS)
            if !store.server.isDemo, store.code.isAllowed { WorkerSettings() }
            #endif
            Section {
                Text("Your questions, files and voice go only to your own PC, encrypted all the way to your home. It looks things up on the web before it answers, and only the search words go out. \(store.isSynced ? "Your chats and memory are kept on your Home Assistant at home, and only your own devices show them." : "Chats are saved on this \(device).")\(store.code.isAllowed ? " Work sessions are saved on your PC." : "")")
                    .foregroundStyle(Color.ink2)
            } header: {
                Text("Privacy")
            }
            if !store.server.isDemo {
                Section {
                    TextField("Address", text: $address, prompt: Text("regianini.local"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    Button("Save Address") { Task { await store.move(to: address); address = store.server.address } }
                        .disabled(address == store.server.address || address.isEmpty)
                    if !store.server.key.isEmpty {
                        Button("Disconnect This \(device)", role: .destructive) { isConfirming = true }
                            .confirmationDialog("Disconnect this \(device)?", isPresented: $isConfirming, titleVisibility: .visible) {
                                Button("Disconnect", role: .destructive) { Task { await store.unpair() } }
                            } message: {
                                Text("Your chats stay. To connect again, you need a new code from your PC.")
                            }
                    }
                } header: {
                    Text("Connection")
                } footer: {
                    Text("If the name doesn’t work on your network, use the PC’s number address instead.")
                }
            }
        }
        .formStyle(.grouped)
        .scrollPosition($spot)
        #if os(macOS)
        .toggleStyle(SwitchToggleStyle(tint: Palette.accent)) // so on and off are easy to tell apart
        .task { // the Mac puts the cursor in the address and scrolls down to it
            try? await Task.sleep(for: .milliseconds(50))
            NSApp.keyWindow?.makeFirstResponder(nil)
            spot.scrollTo(edge: .top)
        }
        #endif
        .navigationTitle("Settings")
        #if os(iOS)
        .toolbarTitleDisplayMode(.inlineLarge) // on one line with the button
        #endif
        .onAppear { address = store.server.address }
    }
}

#if os(macOS)
import ServiceManagement

private struct OpenAtLogin: View {
    @State private var isOn = SMAppService.mainApp.status == .enabled

    var body: some View {
        Toggle("Open at Login", isOn: $isOn)
            .onChange(of: isOn) { _, on in
                do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { isOn = SMAppService.mainApp.status == .enabled }
            }
    }
}
#endif

#if os(macOS) && !SANDBOXED
/// Which folders coding sessions may use on this Mac.
private struct WorkerSettings: View {
    @Environment(ChatStore.self) private var store

    var body: some View {
        @Bindable var worker = store.worker
        Section {
            Toggle(isOn: $worker.isRemote) {
                Text("Control Sessions From My Phone")
                Text("Your iPhone and PC can start and steer sessions here while this Mac is awake and the app is open.")
            }
            OpenAtLogin()
            ForEach(worker.folders, id: \.self) { folder in
                HStack {
                    Label { Text(CodeStore.name(of: folder)); Text(folder).lineLimit(1).truncationMode(.head) } icon: { Image(systemName: "folder") }
                    Spacer()
                    Button("Close") { worker.remove(folder); Task { await store.code.refresh() } }.accessibilityLabel("Close \(CodeStore.name(of: folder))")
                }
            }
        } header: {
            Text("Work on This Mac")
        } footer: {
            Text("Sessions can only use the folders listed here. Commands run in a sandbox that can’t read your other files.")
        }
    }
}
#endif
