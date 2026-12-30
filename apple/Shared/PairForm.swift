import SwiftUI

/// Connects this device to the PC with a one-time code. Shown on a new chat until it's connected.
struct PairCard: View {
    @Environment(ChatStore.self) private var store
    @State private var code = ""
    @State private var problem: String?
    @State private var isConnecting = false
    @FocusState private var isTyping: Bool

    private var isReady: Bool { code.count { $0.isLetter || $0.isNumber } == 8 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Connect to Your PC").font(.headline)
                Text("On your PC, open \(Brand.name), choose Phones and Macs, then Add a Device. Be on the same Wi‑Fi.")
                    .font(.subheadline).foregroundStyle(Color.ink2)
            }
            TextField("Code from your PC", text: $code, prompt: Text("Code").foregroundStyle(Color.ink2))
                .textFieldStyle(.plain)
                .font(.title3.monospaced())
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.characters)
                .keyboardType(.asciiCapable)
                .submitLabel(.go)
                #endif
                .padding(.horizontal, 16).frame(minHeight: 48)
                .background(Color.page, in: .rect(cornerRadius: 14))
                .focused($isTyping)
                .onSubmit(connect)
                .onChange(of: code) { problem = nil }
            if let problem { Text(problem).font(.subheadline).foregroundStyle(Color.warning) }
            HStack(spacing: 8) {
                Button { Task { await store.startDemo() } } label: { Text("Try the Demo").frame(maxWidth: .infinity, minHeight: 28) }
                    .buttonStyle(.glass)
                Button(action: connect) { Text(isConnecting ? "Connecting…" : "Connect").frame(maxWidth: .infinity, minHeight: 28) }
                    .buttonStyle(.glassProminent).tint(Palette.deep)
            }
            .font(.subheadline.weight(.medium))
            .controlSize(.large)
        }
        .padding(16)
        .background(Color.card, in: .rect(cornerRadius: 24))
        .frame(maxWidth: 440)
        .fixedSize(horizontal: false, vertical: true)
        .animation(.smooth(duration: 0.25), value: problem)
        .preference(key: TypesCode.self, value: isTyping)
    }

    private func connect() {
        guard !isConnecting else { return }
        guard isReady else {
            problem = "Type the 8 letters and numbers your PC shows."
            isTyping = true
            return
        }
        isConnecting = true
        Task {
            problem = await store.pair(code: code)
            isConnecting = false
        }
    }
}

/// True while the code is being typed, so the phone can make room for the card above the keyboard.
struct TypesCode: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
