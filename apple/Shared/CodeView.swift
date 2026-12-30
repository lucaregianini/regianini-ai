import SwiftUI

/// The open chat or coding session.
struct OpenThread: View {
    @Environment(ChatStore.self) private var store
    var bottomInset: CGFloat = 0

    var body: some View {
        if store.isCoding { SessionView(bottomInset: bottomInset) } else if let chat = store.current { ThreadView(chat: chat, bottomInset: bottomInset) }
    }
}

#if os(macOS)
/// Its own glass, because the toolbar's glass around a system picker leaves an uneven gap. The knob sits 4 points in on every side.
struct ModePicker: View {
    @Environment(ChatStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) { half("Chat", isCode: false); half("Work", isCode: true) }
            .background(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2)).frame(width: 80).offset(x: store.isCoding ? 80 : 0)
                    .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.2), value: store.isCoding)
            }
            .padding(4)
            .glassEffect(.regular.interactive(), in: .capsule)
            .sensoryFeedback(.selection, trigger: store.isCoding)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Mode")
    }

    private func half(_ name: String, isCode: Bool) -> some View {
        let isOn = store.isCoding == isCode
        return Button { if !isOn { store.go(to: isCode ? .code(nil) : .chat(nil)) } } label: { // a new one, not the last one open
            Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(isOn ? Color.ink : .ink2)
                .frame(width: 80, height: 28).contentShape(.capsule)
        }
        .buttonStyle(PressStyle())
        .animation(.smooth(duration: 0.2), value: isOn)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
#else
struct ModePicker: View {
    @Environment(ChatStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Picker("Mode", selection: $store.isCoding.animation(.smooth(duration: 0.35))) {
            Text("Chat").tag(false)
            Text("Work").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .sensoryFeedback(.selection, trigger: store.isCoding)
    }
}
#endif

/// Keeps the open session and the list current while they can be seen.
struct FollowsCode: ViewModifier {
    @Environment(ChatStore.self) private var store
    let isActive: Bool
    private struct Key: Equatable { let id: String?; let isOn: Bool }

    func body(content: Content) -> some View {
        content
            .onChange(of: store.code.isAllowed) { if !store.code.isAllowed, store.isCoding { withAnimation(.smooth(duration: 0.3)) { store.isCoding = false } } } // turned off on the PC
            .task(id: Key(id: store.code.currentID, isOn: isActive && store.isCoding)) { if isActive, store.isCoding { await store.code.watch() } }
            .task(id: isActive && store.isCoding) {
                while !Task.isCancelled, isActive, store.isCoding {
                    await store.code.refresh()
                    try? await Task.sleep(for: .seconds(5))
                }
            }
    }
}

struct DeleteSessionButton: View {
    @Environment(ChatStore.self) private var store
    let session: CodeStore.Session
    var body: some View {
        // The files it changed stay as they are, so this only removes the conversation.
        Button("Delete Session", systemImage: "trash", role: .destructive) { withAnimation { store.code.delete(session.id) } }
    }
}

/// Where a new session works: a computer and one of the folders opened on it.
struct FolderPicker: View {
    @Environment(ChatStore.self) private var store
    @State private var isPicking = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 20) {
            ForEach(store.code.computers) { computer in
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Circle().fill(computer.online ? Color.green : Color.ink3).frame(width: 6, height: 6)
                        Text(computer.mine ? "This Mac" : computer.name).font(.footnote.weight(.medium)).foregroundStyle(Color.ink2)
                        if !computer.online { Text("Offline").font(.footnote).foregroundStyle(Color.ink2) }
                    }
                    .accessibilityElement(children: .combine)
                    FlowLayout(spacing: 8) {
                        ForEach(computer.folders.prefix(6), id: \.self) { folder in chip(folder, on: computer) }
                        #if os(macOS) && !SANDBOXED
                        if computer.mine { addButton }
                        #endif
                    }
                    if computer.folders.isEmpty, !computer.mine {
                        Text("Open a folder in the app on that computer, and it shows up here.").font(.footnote).foregroundStyle(Color.ink2).multilineTextAlignment(.center)
                    }
                }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(Color.warning) }
        }
        .animation(.snappy(duration: 0.25), value: store.code.computers)
    }

    private func chip(_ folder: String, on computer: CodeStore.Computer) -> some View {
        let place = CodeStore.Place(computer: computer.id, folder: folder), isPicked = store.code.place == place
        return Button { store.code.place = place } label: {
            Label { Text(CodeStore.name(of: folder)).foregroundStyle(Color.ink) } icon: { Image(systemName: isPicked ? "folder.fill" : "folder").foregroundStyle(Palette.yellow).contentTransition(.symbolEffect(.replace)) }
                .font(.subheadline).lineLimit(1)
                .padding(.horizontal, Metrics.chip).padding(.vertical, 8).frame(minHeight: 44)
                .overlay { Capsule().strokeBorder(Palette.accent, lineWidth: 1.5).opacity(isPicked ? 1 : 0) }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.control, in: .capsule)
        .disabled(!computer.online)
        .animation(.snappy(duration: 0.25), value: isPicked)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .help(folder)
    }

    #if os(macOS) && !SANDBOXED
    private var addButton: some View {
        Button { isPicking = true } label: {
            Label { Text("Open a Folder").foregroundStyle(Color.ink) } icon: { Image(systemName: "plus").foregroundStyle(Palette.yellow) }
                .font(.subheadline).padding(.horizontal, 14).frame(minHeight: 44).contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { result in
            guard let url = try? result.get() else { return }
            problem = store.worker.add(url)
            guard problem == nil, let me = store.code.computers.first(where: \.mine), let folder = store.worker.folders.first else { return }
            Task {
                try? await Task.sleep(for: .seconds(0.4)) // the PC hears about it first
                await store.code.refresh()
                store.code.place = .init(computer: me.id, folder: folder)
            }
        }
    }
    #endif
}

// MARK: - One session

struct SessionView: View {
    @Environment(ChatStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var bottomInset: CGFloat

    var body: some View {
        let items = store.code.items
        FollowingScroll(count: items.count, bottomInset: bottomInset) {
            VStack(alignment: .leading, spacing: 8) {
                if let session = store.code.current {
                    Label("\(CodeStore.name(of: session.folder)) on \(session.computerName)", systemImage: "folder").font(.footnote).foregroundStyle(Color.ink2).padding(.bottom, 8)
                }
                if store.code.isOpening { Text("Opening…").modifier(Shimmer()).frame(minHeight: Metrics.target).transition(.opacity) }
                ForEach(items) { item in
                    ItemView(item: item).transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: item.kind == "user" ? 60 : 10)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ItemView: View {
    let item: CodeStore.Item

    var body: some View {
        switch item.kind {
        case "user":
            VStack(alignment: .trailing, spacing: 8) {
                ForEach(Array((item.names ?? []).enumerated()), id: \.offset) { index, name in
                    let photo = item.photos.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? -1
                    if photo >= 0 { SessionPhoto(item: item, number: photo, name: name) } else { FileChip(name: name) }
                }
                Bubble(text: item.text ?? "")
            }
            .padding(.leading, 48).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .trailing)
        case "say": MarkdownView(text: item.text ?? "").textSelection(.enabled).transaction(value: item.text) { $0.animation = nil }.padding(.vertical, 8) // growing text would fade over itself
        case "think": if item.state == "live" { Text("Thinking…").modifier(Shimmer()).frame(minHeight: 36) }
        case "tool": StepView(item: item)
        case "error": ErrorCard(text: item.text ?? "")
        default: Text(item.text ?? "").font(.subheadline).foregroundStyle(Color.ink3).padding(.vertical, 4)
        }
    }
}

private struct SessionPhoto: View {
    @Environment(ChatStore.self) private var store
    let item: CodeStore.Item
    let number: Int
    let name: String
    @State private var fetched: Data?

    var body: some View {
        if let photo = PhotoButton(fetched ?? store.code.picture(number, of: item), name: name, fitting: CGSize(width: 280, height: 340), radius: 18) {
            photo
        } else {
            FileChip(name: name).task { fetched = await store.code.fetchPicture(number, of: item) }
        }
    }
}

/// One thing it did or wants to do. Changes and commands open by themselves when they need your OK.
private struct StepView: View {
    @Environment(ChatStore.self) private var store
    let item: CodeStore.Item
    @State private var isOpen = false
    @ScaledMetric(relativeTo: .subheadline) private var iconWidth = 20

    private var isAsking: Bool { item.state == "asking" }
    private var hasMore: Bool { item.diff != nil || item.command != nil }
    private var isShown: Bool { hasMore && (isOpen || isAsking) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.smooth(duration: 0.3)) { isOpen.toggle() } } label: { head }
                .buttonStyle(PressStyle(scale: 0.99))
                .disabled(!hasMore || isAsking)
                .accessibilityValue(state ?? "")
            if isShown {
                VStack(alignment: .leading, spacing: 8) {
                    if let diff = item.diff { DiffView(diff: diff) }
                    if let command = item.command {
                        mono(command)
                        if isAsking, let warning { Text(warning).font(.footnote).foregroundStyle(Color.ink2).fixedSize(horizontal: false, vertical: true) }
                        if let output = item.output, !output.isEmpty { mono(output).foregroundStyle(Color.ink2) }
                    }
                }
                .padding([.horizontal, .bottom], 12)
                .transition(.opacity)
            }
            if isAsking { choices.padding([.horizontal, .bottom], 12).transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top))) }
            if item.canUndo == true {
                Button("Undo") { store.code.undo(item) }
                    .font(.footnote.weight(.semibold)).foregroundStyle(Color.linkBlue).buttonStyle(PressStyle())
                    .padding(.leading, isShown ? 12 : iconWidth + 8).frame(minHeight: Metrics.target)
                    .accessibilityLabel("Undo this change")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card.opacity(isShown || isAsking ? 1 : 0), in: .rect(cornerRadius: 20))
        .sensoryFeedback(.impact, trigger: isAsking) { _, new in new }
    }

    private var head: some View {
        HStack(spacing: 8) {
            Image(systemName: Self.icons[item.tool ?? ""] ?? "gearshape").hops(on: item.state == "done").foregroundStyle(Color.ink2).frame(width: iconWidth)
            Text(item.command?.split(separator: "\n").first.map(String.init) ?? item.title ?? "").font(item.command == nil ? .subheadline : .footnote.monospaced()).lineLimit(1).truncationMode(.middle)
            if let plus = item.plus, let minus = item.minus, plus + minus > 0 {
                HStack(spacing: 4) { Text("+\(plus)").foregroundStyle(Color(hex: 0x7FDC97)); Text("−\(minus)").foregroundStyle(Color(hex: 0xFF9A93)) }.font(.footnote).monospacedDigit().fixedSize()
            }
            Spacer(minLength: 4)
            if let state {
                Text(state).font(.footnote).fixedSize()
                    .foregroundStyle(isAsking ? Palette.yellow : ["failed", "refused"].contains(item.state) ? Color(hex: 0xFF9A93) : Color.ink3)
            }
        }
        .foregroundStyle(isShown ? Color.ink : Color.ink2)
        .padding(.horizontal, isShown || isAsking ? 12 : 0)
        .frame(minHeight: Metrics.target)
    }

    private static let icons = ["list": "folder", "read": "book", "search": "magnifyingglass", "web": "globe", "edit": "pencil", "run": "apple.terminal"]

    private var state: String? {
        switch item.state {
        case "running": "Working…"
        case "asking": "Needs your OK"
        case "failed": "Didn’t work"
        case "refused": "Not allowed"
        case "stopped": "Stopped"
        case "undone": "Undone"
        default: nil
        }
    }

    private var warning: String? {
        let onPC = store.code.current?.computer == "pc"
        if onPC { return "Runs with your Windows account, so it can reach more than this folder. Allow it only if it looks right." }
        return item.online == true ? "This one uses the internet." : nil
    }

    private var choices: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { yes; always; no }
            VStack(alignment: .leading, spacing: 8) { yes; always; no }
        }
        .font(.subheadline.weight(.medium))
        .controlSize(.large)
    }
    private var yes: some View { Button("Allow") { store.code.answer(item, allow: true) }.buttonStyle(.glassProminent).tint(Palette.deep) }
    private var always: some View { Button(item.tool == "edit" ? "Allow All Edits" : item.tool == "web" ? "Always Search" : "Always This One") { store.code.answer(item, allow: true, always: true) }.buttonStyle(.glass) }
    private var no: some View { Button("Don’t") { store.code.answer(item, allow: false) }.buttonStyle(.glass) }

    private func mono(_ text: String) -> some View {
        ScrollView(.vertical) {
            Text(text).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
        .frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
        .background(Color.page, in: .rect(cornerRadius: 12))
    }
}

private struct DiffView: View {
    let diff: String

    var body: some View {
        let lines = diff.split(separator: "\n", omittingEmptySubsequences: false).prefix(400)
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(lines.enumerated(), id: \.offset) { _, line in
                    Text(line.hasPrefix("@@") ? "⋯" : String(line.isEmpty ? " " : line))
                        .foregroundStyle(line.hasPrefix("+") ? Color(hex: 0xA9ECB9) : line.hasPrefix("-") ? Color(hex: 0xFFB9B4) : Color.ink2)
                        .padding(.horizontal, 12).padding(.vertical, 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(line.hasPrefix("+") ? Color.green.opacity(0.14) : line.hasPrefix("-") ? Color.red.opacity(0.14) : .clear)
                }
            }
            .font(.caption.monospaced())
            .padding(.vertical, 8)
            .textSelection(.enabled)
        }
        .frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
        .background(Color.page, in: .rect(cornerRadius: 12))
        .clipShape(.rect(cornerRadius: 12))
        .accessibilityLabel("Changes")
    }
}
