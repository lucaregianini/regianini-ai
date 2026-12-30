import SwiftUI

struct Composer: View {
    @Environment(ChatStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var dictation = Dictation()
    var isFocused: FocusState<Bool>.Binding
    var pointer: CGPoint?

    private var draft: Binding<String> {
        Binding { store.drafts[store.spot] ?? "" } set: { store.drafts[store.spot] = $0 }
    }
    private var isBusy: Bool { store.isBusy }
    private var canSend: Bool { dictation.isListening || store.isWriting ? store.canSendSpoken : store.canSend }

    var body: some View {
        content
            .padding(8)
            .glassEffect(.regular, in: .rect(cornerRadius: 30))
            .overlay { WorkingRing(isActive: isBusy) }
            .contentShape(.rect(cornerRadius: 30))
            .onTapGesture { isFocused.wrappedValue = true }
            .modifier(BuddyPerch(draft: draft.wrappedValue, pointer: pointer))
            .frame(maxWidth: Metrics.readingWidth + 16)
            .onChange(of: draft.wrappedValue) { _, new in
                dictation.clearProblem()
                if !new.isEmpty { store.warm() }
            }
            .onChange(of: store.spot) { dictation.cancel() }
            .dropDestination(for: URL.self) { urls, _ in
                for url in urls where url.isFileURL { store.attach(url) }
                return urls.contains { $0.isFileURL }
            }
            #if DEBUG
            .task { for path in UserDefaults.standard.stringArray(forKey: "attach") ?? [] { store.attach(URL(filePath: path)) } }
            .task { if UserDefaults.standard.string(forKey: "speech-file") != nil { try? await Task.sleep(for: .seconds(2)); speak() } }
            #endif
            .onChange(of: scenePhase) { _, phase in if phase == .background { dictation.stop() } }
    }

    @ViewBuilder private var content: some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: 0) {
            PendingFiles()
            SpokenLines().padding(.horizontal, 12)
            input.padding(.horizontal, 12).padding(.vertical, 12)
            problems.padding(.horizontal, 12)
            HStack(spacing: 0) { AttachButton(); modeButton; modelMenu; Spacer(minLength: 4); speakButton; sendButton.padding(.leading, 4) }
        }
        #else
        VStack(alignment: .leading, spacing: 0) {
            PendingFiles()
            SpokenLines().padding(.horizontal, 14)
            HStack(alignment: .bottom, spacing: 4) {
                AttachButton()
                input.padding(.vertical, 12)
                modeButton
                modelMenu
                speakButton
                sendButton
            }
            problems.padding(.horizontal, 14)
        }
        #endif
    }

    /// The text, or your voice while you speak. Both stay in place, so typed words and the keyboard survive.
    private var input: some View {
        let isTaken = dictation.isListening || store.isWriting
        return field
            .opacity(isTaken ? 0 : 1)
            .allowsHitTesting(!isTaken)
            .overlay { if isTaken { VoiceLine(dictation: dictation).transition(.opacity) } }
            .animation(.smooth(duration: 0.25), value: isTaken)
            .animation(.smooth(duration: 0.25), value: dictation.isListening)
    }

    private var prompt: String {
        store.isCoding ? (store.code.currentID == nil ? "What should I build or fix?" : "Say what to do next") : "Ask \(Brand.name)"
    }

    private var field: some View {
        TextField(prompt, text: draft, prompt: Text(prompt).foregroundStyle(Color.ink2), axis: .vertical)
            .textFieldStyle(.plain)
            #if os(macOS)
            .font(.system(size: 15)) // the same size as the answers
            #else
            .font(.body)
            #endif
            .lineLimit(1...8)
            .focused(isFocused)
            #if os(macOS)
            .onKeyPress(keys: [.return], phases: .down) { press in
                if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                    NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                } else {
                    submit()
                }
                return .handled
            }
            #endif
    }

    /// In a coding session: what it may do without asking.
    @ViewBuilder private var modeButton: some View {
        if store.isCoding {
            let now = store.code.permission
            Menu {
                ForEach(CodeStore.Permission.choices, id: \.self) { choice in
                    Toggle(isOn: Binding { now == choice } set: { _ in store.code.allow(choice) }) {
                        Label(choice.name, systemImage: choice.symbol)
                        Text(choice.about)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: now.symbol).contentTransition(.symbolEffect(.replace))
                    #if os(macOS)
                    Text(now.name).contentTransition(.opacity)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Color.ink2)
                    #endif
                }
                .font(.subheadline)
                .foregroundStyle(now.color)
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .menuOrder(.fixed)
            #if os(macOS)
            .fixedSize()
            #endif
            .animation(.snappy(duration: 0.25), value: now)
            .accessibilityLabel("Permissions")
            .accessibilityValue("\(now.name). \(now.about)")
            .help(now.about)
            .sensoryFeedback(.selection, trigger: now)
        }
    }

    private var modelMenu: some View {
        @Bindable var store = store
        return Menu {
            if store.models.isEmpty {
                Text("Models appear here once your PC is reachable.")
            } else {
                ForEach(store.models) { model in
                    Toggle(isOn: Binding { store.modelName == model.name } set: { _ in store.modelName = model.name }) {
                        Text(model.title)
                        if let about = model.about { Text(about) }
                    }
                }
            }
            Divider()
            Toggle(isOn: $store.think) {
                Label("Think First", systemImage: "lightbulb")
                Text("Slower, better for hard questions")
            }
            Picker(selection: $store.language) {
                ForEach(Dictation.languages, id: \.0) { Text($0.1).tag($0.0) }
            } label: { Label("Speech Language", systemImage: "mic") }
            .pickerStyle(.menu)
        } label: {
            HStack(spacing: 6) {
                Text(store.models.isEmpty ? (store.isOffline ? "Offline" : "Loading…") : store.modelTitle)
                    .foregroundStyle(Color.ink).lineLimit(1).truncationMode(.middle)
                if store.think, !typeSize.isAccessibilitySize, !store.isCoding { Text("Thinking").foregroundStyle(Color.ink2).fixedSize() }
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Color.ink2)
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .menuOrder(.fixed)
        #if os(macOS)
        .fixedSize()
        #endif
        .accessibilityLabel("Model")
        .accessibilityValue("\(store.modelTitle)\(store.think ? ", thinks first" : "")")
        .animation(.snappy(duration: 0.25), value: store.think)
    }

    /// Yellow while listening, with a halo that follows your voice, then a ring while the PC writes it down.
    private var speakButton: some View {
        let isListening = dictation.isListening
        return Button(action: speak) {
            Image(systemName: isListening ? "stop.fill" : "mic")
                .font(.system(size: isListening ? 15 : 18, weight: isListening ? .semibold : .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isListening ? Color(hex: 0x241C00) : Color.ink)
                .symbolEffect(.pulse, isActive: store.isWriting)
                .frame(width: 44, height: 44)
                .background {
                    Circle().fill(Palette.yellow.opacity(isListening ? 0.28 : 0)).scaleEffect(1 + dictation.level * 0.32)
                    Circle().fill(Palette.yellow).opacity(isListening ? 1 : 0)
                }
        }
        .buttonStyle(PressStyle(scale: 0.92))
        .disabled(store.isWriting && !isListening)
        .animation(.snappy(duration: 0.25), value: isListening)
        .animation(.smooth(duration: 0.12), value: dictation.level)
        .accessibilityLabel(isListening ? "Stop listening" : "Speak your message")
        .help(isListening ? "Stop listening" : "Speak your message")
        .sensoryFeedback(.impact(weight: .light), trigger: isListening)
    }

    @ViewBuilder private var problems: some View {
        if let problem = dictation.problem ?? store.fileProblem ?? (store.isCoding ? store.code.problem : nil) {
            HStack(spacing: 8) {
                Text(problem).font(.footnote).foregroundStyle(Color.ink2).fixedSize(horizontal: false, vertical: true)
                if dictation.needsPermission {
                    Button("Open Settings", action: openPermission).font(.footnote.weight(.semibold)).foregroundStyle(Color.linkBlue)
                        .buttonStyle(PressStyle()).frame(minHeight: Metrics.target)
                }
            }
            .padding(.bottom, 4)
            .transition(.opacity)
        }
    }

    private func speak() {
        if dictation.isListening { return dictation.stop() }
        store.warm(speech: true)
        let spot = store.spot
        dictation.start { recording, sends in
            withAnimation(.snappy(duration: 0.25)) { store.writeDown(recording, in: spot, sends: sends) }
        }
    }

    private func openPermission() {
        #if os(iOS)
        let link = UIApplication.openSettingsURLString
        #else
        let link = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        #endif
        if let url = URL(string: link) { openURL(url) }
    }

    private var sendButton: some View {
        Button { if isBusy { store.stop() } else { submit() } } label: {
            Image(systemName: isBusy ? "stop.fill" : "arrow.up")
                .font(.system(size: isBusy ? 15 : 18, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isBusy || canSend ? Color.white : Color.ink3)
                .frame(width: 44, height: 44)
                .background {
                    Circle().fill(Color.white.opacity(0.14))
                    Circle().fill(LinearGradient(colors: [Palette.accent, Palette.deep], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .opacity(isBusy || canSend ? 1 : 0)
                }
        }
        .buttonStyle(PressStyle(scale: 0.92))
        .disabled(!isBusy && !canSend)
        .animation(.snappy(duration: 0.25), value: isBusy)
        .animation(.snappy(duration: 0.25), value: canSend)
        .accessibilityLabel(isBusy ? "Stop answering" : "Send message")
        .sensoryFeedback(.impact(weight: .light), trigger: isBusy) { _, new in new }
    }

    private func submit() {
        guard canSend, !isBusy else { return }
        if dictation.isListening { return dictation.stop(sending: true) }
        if store.isWriting { return withAnimation(.snappy(duration: 0.25)) { store.sendWhenWritten() } }
        withAnimation(.spring(duration: 0.5, bounce: 0.1)) { store.send() }
        #if os(iOS)
        isFocused.wrappedValue = false // make room for the answer
        #endif
    }
}

/// Spoken messages that are sent as soon as they're written down. You can type, or leave, in the meantime.
private struct SpokenLines: View {
    @Environment(ChatStore.self) private var store

    var body: some View {
        ForEach(store.onTheWay) { job in
            HStack(spacing: 8) {
                Image(systemName: "waveform").foregroundStyle(Palette.yellow).accessibilityHidden(true)
                Text("Writing it down, then sending").lineLimit(2).modifier(Shimmer())
                Spacer(minLength: 0)
                Button { withAnimation(.snappy(duration: 0.25)) { store.takeBack(job.id) } } label: {
                    Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(Color.ink2).frame(width: 44, height: 44).contentShape(.rect)
                }
                .buttonStyle(PressStyle(scale: 0.9))
                .accessibilityLabel("Don’t send it")
            }
            .font(.subheadline)
            .padding(.trailing, -12)
            .transition(.opacity)
        }
    }
}

/// Your voice as bars that move in from the right, with the time and a way to throw it away.
private struct VoiceLine: View {
    let dictation: Dictation
    @Environment(ChatStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            if dictation.isListening || !store.isWriting { // also while it fades out
                Button { dictation.cancel() } label: { Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(Color.ink2).frame(width: 28, height: 28).contentShape(.rect.inset(by: -8)) }
                    .buttonStyle(PressStyle(scale: 0.9)).accessibilityLabel("Throw away the recording")
                HStack(spacing: 2) {
                    ForEach(dictation.levels.indices, id: \.self) { i in
                        Capsule().fill(Palette.yellow).frame(maxWidth: 4).frame(height: 3 + 23 * dictation.levels[i]).opacity(0.3 + 0.7 * Double(i) / Double(dictation.levels.count))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .animation(reduceMotion ? nil : .smooth(duration: 0.12), value: dictation.levels)
                .accessibilityHidden(true)
                Text(dictation.started, style: .timer).font(.footnote).monospacedDigit().foregroundStyle(Color.ink2).fixedSize()
            } else {
                Text("Writing it down…").font(.body).modifier(Shimmer())
                Spacer(minLength: 0)
            }
        }
    }
}
