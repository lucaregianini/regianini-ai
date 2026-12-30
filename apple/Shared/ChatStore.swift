import SwiftUI
import UniformTypeIdentifiers
import os
#if os(iOS)
import UIKit
#endif

/// Everything the screens show: chats, models, connection, and answers in progress.
@Observable
final class ChatStore {
    struct Finished: Equatable { var id = UUID(); let spot: Spot; let isComplete: Bool }
    enum Connection: Equatable { case checking, online, unpaired, offline(String) }

    var chats: [Chat] = [] // this person's, newest first
    private var others: [Chat] = [] // someone else's, from when this device was theirs
    private(set) var currentID: Chat.ID? {
        didSet {
            if currentID != oldValue { endTemporary() }
            if let id = currentID, setups[id.uuidString] == nil, !standard.model.isEmpty { setups[id.uuidString] = standard } // it stays with this one, whatever others use later
        }
    }
    /// The open temporary chat. It's kept apart from the others and only in memory, so nothing that saves, lists or syncs chats ever sees it.
    private(set) var temporary: Chat?
    private(set) var startsTemporary = false // what a new chat will be
    @ObservationIgnored private var loose: [UUID: FileContents] = [:] // its photos and files
    private(set) var models: [AIModel] = []
    private(set) var connection = Connection.checking
    private(set) var deleted: Chat?
    private(set) var saveError: String?
    private(set) var finished: Finished? // the latest answer that ended, for haptics and the buddy
    private(set) var sky = Sky.at(.now)
    var drafts: [Spot: String] = [:]
    private(set) var pending: [Spot: [PendingFile]] = [:] // photos and files waiting to be sent
    /// What went wrong with a file or a spoken message, shown in the chat it belongs to.
    var fileProblem: String? { troubles[spot] }
    private var troubles: [Spot: String] = [:]
    var isCoding = false
    #if os(macOS)
    var searches = 0 // goes up when the menu asks for the search field
    #endif
    let code = CodeStore()
    #if os(macOS) && !SANDBOXED
    let worker = Worker()
    #endif

    /// The model and Think First of what's open. A new chat or session starts with the last ones picked.
    var modelName: String { get { setup(of: spot).model } set { pick { $0.model = newValue } } }
    var think: Bool { get { setup(of: spot).think } set { pick { $0.think = newValue } } }
    private var standard: Setup { didSet { defaults.set(standard.model, forKey: "model"); defaults.set(standard.think, forKey: "think") } }
    private var setups: [String: Setup] = [:] { didSet { defaults.set(try? JSONEncoder().encode(setups), forKey: "setups") } } // by chat, or by session until the PC has it
    var language: String { didSet { defaults.set(language, forKey: "language") } }
    private(set) var server: Server { didSet { share() } }

    // Syncing, see Family.swift
    var about: About?
    var elsewhere: Set<Chat.ID> = [] // being answered, but not shown here yet
    var state = SyncState() { didSet { if state != oldValue { saveState() } } }
    var renaming: Chat.ID?
    @ObservationIgnored var isAway = false // nobody can see the app, so it doesn't follow answers
    @ObservationIgnored var isSyncing = false
    @ObservationIgnored var syncAgain = false
    @ObservationIgnored var sentToken: String? // which notification address the PC has
    @ObservationIgnored var syncTimer: Task<Void, Never>?
    @ObservationIgnored private var left: Set<Chat.ID> = [] // the PC goes on with these while the app is away

    var running: [Chat.ID: Task<Void, Never>] = [:]
    private var undoTimer: Task<Void, Never>?
    private let defaults: UserDefaults
    private let folder: URL
    let log = Logger(subsystem: "com.lucar.localai", category: "store")

    #if os(macOS)
    static let home = URL.applicationSupportDirectory.appending(path: "Regianini AI/Chats")
    #else
    static let home = URL.applicationSupportDirectory.appending(path: "Chats")
    #endif

    private static var start: URL {
        #if DEBUG
        // -chats PATH keeps a test away from the real chats.
        if let test = UserDefaults.standard.string(forKey: "chats") { return URL(filePath: test) }
        #endif
        return home
    }

    init(folder: URL = ChatStore.start, defaults: UserDefaults = .standard) {
        self.folder = folder
        self.defaults = defaults
        try? FileManager.default.removeItem(at: Photo.opened) // left if the app closed while a photo was open
        standard = Setup(model: defaults.string(forKey: "model") ?? "", think: defaults.object(forKey: "think") as? Bool ?? true)
        language = defaults.string(forKey: "language") ?? "auto"
        server = Server(
            address: Server.normalized(defaults.string(forKey: "server") ?? Server.defaultAddress),
            key: Keychain.read(),
            remote: defaults.string(forKey: "remote") ?? "",
            fingerprint: defaults.string(forKey: "fingerprint") ?? "",
            home: defaults.string(forKey: "home") ?? "")
        if let saved = defaults.data(forKey: "setups") { setups = (try? JSONDecoder().decode([String: Setup].self, from: saved)) ?? [:] }
        load()
        share()
        code.onFinish = { [weak self] id in self?.finished = Finished(spot: .code(id), isComplete: true) }
        #if os(macOS)
        code.onNews = { session in Tell.say(session.title, session.last ?? (session.needsYou ? "Needs your OK." : "Finished."), link: "regianini://code/\(session.id)") }
        Tell.onOpen = { [weak self] in self?.open($0) }
        #endif
    }

    private func share() {
        code.server = server
        #if os(macOS) && !SANDBOXED
        worker.server = server
        #endif
    }

    var spot: Spot { isCoding ? .code(code.currentID) : .chat(currentID) }
    var isHome: Bool { isCoding ? code.currentID == nil : currentID == nil }
    /// Whether the open chat or session is being worked on right now.
    var isBusy: Bool { isCoding ? code.current?.isWorking == true : isAnswering(currentID) }

    private func setup(of spot: Spot) -> Setup {
        var found = switch spot {
        case .chat(let id): id.flatMap { setups[$0.uuidString] } ?? standard
        case .code(let id): id.flatMap { id in setups[id] ?? code.sessions.first { $0.id == id }?.setup } ?? standard
        }
        if !models.isEmpty, !models.contains(where: { $0.name == found.model }) { found.model = standard.model } // it's not on the PC anymore
        return found
    }

    private func pick(_ change: (inout Setup) -> Void) {
        var new = setup(of: spot)
        change(&new)
        standard = new
        switch spot {
        case .chat(let id): if let id { setups[id.uuidString] = new }
        case .code(let id): if let id { setups[id] = new }
        }
    }

    var current: Chat? { chat(currentID) }
    func chat(_ id: Chat.ID?) -> Chat? { id == nil ? nil : temporary?.id == id ? temporary : chats.first { $0.id == id } }
    var isTemporary: Bool { isHome ? !isCoding && startsTemporary : !isCoding && temporary != nil }
    var isOffline: Bool { if case .offline = connection { true } else { connection == .unpaired } }
    var modelTitle: String { models.first { $0.name == modelName }?.title ?? AIModel.label(modelName) }
    func isAnswering(_ id: Chat.ID?) -> Bool { id.map { running[$0] != nil || elsewhere.contains($0) } ?? false }

    // MARK: Chats

    func open(_ id: Chat.ID?) {
        startTemporary(false)
        currentID = id
        followCurrent()
    }

    /// Whether the next chat is a temporary one. What you already typed stays.
    func startTemporary(_ isOn: Bool) {
        guard startsTemporary != isOn else { return }
        startsTemporary = isOn
        spoken.removeAll { $0.parcel?.isTemporary == true } // on its way to a temporary chat that you left
    }

    /// Runs when something else opens. Nothing of the temporary chat stays behind.
    private func endTemporary() {
        guard let id = temporary?.id, id != currentID else { return }
        running[id]?.cancel()
        temporary = nil
        loose = [:]
        spoken.removeAll { $0.spot == .chat(id) }
        (drafts[.chat(id)], pending[.chat(id)], setups[id.uuidString], troubles[.chat(id)]) = (nil, nil, nil, nil)
    }

    /// Shows only this person's chats. The rest stays on the device, out of sight.
    func arrange() {
        let all = chats + others
        chats = all.filter { $0.isOf(state.person) }
        others = all.filter { !$0.isOf(state.person) }
        if !chats.contains(where: { $0.id == currentID }) { currentID = nil }
        sort()
    }

    func delete(_ id: Chat.ID) {
        if id == temporary?.id { return open(nil) }
        guard let index = chats.firstIndex(where: { $0.id == id }) else { return }
        running[id]?.cancel()
        var chat = chats.remove(at: index)
        for i in chat.messages.indices where chat.messages[i].isLive {
            chat.messages[i].isLive = false
            chat.messages[i].wasStopped = true
        }
        deleted = chat
        if currentID == id { currentID = nil }
        elsewhere.remove(id)
        if let owner = chat.owner {
            state.gone.append(.init(id: id, owner: owner))
            syncSoon()
        }
        do { try FileManager.default.removeItem(at: file(id)) } catch { log.error("delete failed: \(error)") } // its files go at the next start, so undo still works
        undoTimer?.cancel()
        undoTimer = Task {
            try? await Task.sleep(for: .seconds(7))
            if !Task.isCancelled { deleted = nil }
        }
    }

    func undoDelete() {
        guard var chat = deleted else { return }
        undoTimer?.cancel()
        deleted = nil
        state.gone.removeAll { $0.id == chat.id }
        chat.isBack = true
        for m in chat.messages.indices { for f in (chat.messages[m].files ?? []).indices { chat.messages[m].files?[f].isKept = nil } }
        chats.append(chat)
        sort()
        save(chat.id)
    }

    // MARK: Connection

    func refresh() async {
        sky = Sky.at(.now)
        let asked = server
        do {
            let found = try await server.models()
            guard server == asked else { return } // the address changed meanwhile
            models = found.models
            server.route = found.route
            if server.home != found.home {
                server.home = found.home
                defaults.set(found.home, forKey: "home")
            }
            if !models.contains(where: { $0.name == standard.model }), let first = models.first { standard.model = first.name }
            connection = models.isEmpty ? .offline("No models yet. Download one in Ollama on your PC.") : .online
            await sync()
            await code.refresh()
        } catch is CancellationError {
        } catch {
            guard server == asked else { return }
            let isUnknown = server.key.isEmpty || error as? Server.Failure == .needsKey
            connection = isUnknown ? .unpaired : .offline(error.localizedDescription)
        }
    }

    /// Connects this device with the code shown on the PC. Returns what went wrong, or nil.
    func pair(code: String) async -> String? {
        #if os(iOS)
        let name = UIDevice.current.model // iOS keeps the personal name private
        #else
        let name = Host.current().localizedName ?? "Mac"
        #endif
        do {
            let paired = try await server.paired(code: code, name: name)
            guard Keychain.save(paired.key) else { return "The key couldn’t be saved on this device. Restart it, then try again." }
            use(paired)
            await refresh()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func unpair() async {
        _ = Keychain.save("")
        #if os(iOS)
        Tell.stop()
        #endif
        use(Server(address: server.isDemo ? Server.defaultAddress : server.address))
        await refresh()
    }

    func startDemo() async {
        use(Server(address: Demo.address, key: server.key))
        await refresh()
    }

    func move(to address: String) async {
        var moved = server
        moved.address = Server.normalized(address)
        moved.home = "" // belongs to the old address
        use(moved)
        await refresh()
    }

    private func use(_ new: Server) {
        server = new
        sentToken = nil
        if new.key.isEmpty || new.isDemo { about = nil }
        models = []
        connection = .checking
        defaults.set(new.address, forKey: "server")
        defaults.set(new.remote, forKey: "remote")
        defaults.set(new.fingerprint, forKey: "fingerprint")
        defaults.set(new.home, forKey: "home")
    }

    // MARK: Asking

    var canSend: Bool {
        let text = drafts[spot] ?? "", files = pending[spot] ?? []
        guard !models.isEmpty, files.allSatisfy({ $0.contents != nil }) else { return false }
        return !text.allSatisfy(\.isWhitespace) || (!files.isEmpty && !isCoding)
    }

    /// Sends what's in the message box.
    func send() {
        guard canSend, !isBusy else { return }
        let spot = spot, parcel = pack(spot)
        troubles[spot] = nil
        deliver(parcel.draft.trimmingCharacters(in: .whitespacesAndNewlines), parcel, to: spot)
    }

    /// What was in a message box when Send was pressed, with the choices made for it.
    fileprivate struct Parcel { let draft: String, files: [PendingFile], setup: Setup, start: CodeStore.Start, isTemporary: Bool }

    private func pack(_ spot: Spot) -> Parcel {
        defer { (drafts[spot], pending[spot]) = (nil, nil) }
        return Parcel(draft: drafts[spot] ?? "", files: pending[spot] ?? [], setup: setup(of: spot), start: code.start, isTemporary: spot == .chat(nil) && startsTemporary)
    }

    private func putBack(_ parcel: Parcel, in spot: Spot) {
        drafts[spot] = [parcel.draft, drafts[spot] ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        pending[spot] = parcel.files + (pending[spot] ?? [])
    }

    private func deliver(_ text: String, _ parcel: Parcel, to spot: Spot) {
        // A new chat or session opens when it's sent, unless you went on with something else.
        let isHere = { self.spot == spot && (self.drafts[spot] ?? "").isEmpty && (self.pending[spot] ?? []).isEmpty }
        switch spot {
        case .chat(let id): send(text, parcel.files, to: id, setup: parcel.setup, opens: isHere(), isTemporary: parcel.isTemporary)
        case .code(let id):
            Task {
                if await code.send(text, files: parcel.files, setup: parcel.setup, to: id, start: parcel.start, opens: isHere) {
                    if let id, setups[id] == parcel.setup { setups[id] = nil } // the PC has it now
                } else { // put it back, so nothing is lost
                    putBack(Parcel(draft: text, files: parcel.files, setup: parcel.setup, start: parcel.start, isTemporary: false), in: spot)
                }
            }
        }
    }

    // MARK: Spoken messages

    /// Something you said that the PC is writing down. It goes on when you open another chat.
    struct Spoken: Identifiable {
        let id = UUID()
        let spot: Spot
        fileprivate var parcel: Parcel? // what to send it with. nil puts the words in the message box
        var isSent: Bool { parcel != nil }
    }
    private(set) var spoken: [Spoken] = []
    /// On its way to the open message box.
    var isWriting: Bool { spoken.contains { $0.spot == spot && !$0.isSent } }
    var onTheWay: [Spoken] { spoken.filter { $0.spot == spot && $0.isSent } }
    /// Whether spoken words could be sent right away.
    var canSendSpoken: Bool { !models.isEmpty && (pending[spot] ?? []).allSatisfy { $0.contents != nil } }

    /// `sends` is for when Send was pressed instead of Stop.
    func writeDown(_ wav: Data, in spot: Spot, sends: Bool) {
        let job = Spoken(spot: spot, parcel: sends ? pack(spot) : nil)
        troubles[spot] = nil
        spoken.append(job)
        Task {
            let hold = BackgroundHold("Writing down what you said")
            defer { hold.end() }
            var heard = "", problem: String?
            for attempt in 1...3 { // you may be somewhere else by now, so a short interruption shouldn't lose it
                do { (heard, problem) = (try await write(wav), nil); break } catch { problem = error.localizedDescription }
                if attempt < 3 { try? await Task.sleep(for: .seconds(2)) }
            }
            if heard.isEmpty, problem == nil { problem = "Nothing was heard. Try again a little closer." }
            while problem == nil, let now = spoken.first(where: { $0.id == job.id }), now.isSent, isWorking(on: spot) { try? await Task.sleep(for: .milliseconds(400)) } // one answer at a time
            guard let i = spoken.firstIndex(where: { $0.id == job.id }) else { return } // taken back
            let parcel = withAnimation(isAway ? nil : .snappy(duration: 0.25)) { spoken.remove(at: i).parcel }
            if let problem {
                if let parcel { putBack(parcel, in: spot) }
                troubles[spot] = problem
            } else if let parcel {
                let text = [parcel.draft.trimmingCharacters(in: .whitespacesAndNewlines), heard].filter { !$0.isEmpty }.joined(separator: " ")
                withAnimation(isAway ? nil : .spring(duration: 0.5, bounce: 0.1)) { deliver(text, parcel, to: spot) }
                #if os(iOS)
                if isAway { // the app was closed meanwhile: once the PC has the question, it goes on by itself
                    try? await Task.sleep(for: .seconds(4))
                    if isAway { leave() }
                }
                #endif
            } else {
                drafts[spot] = [(drafts[spot] ?? "").trimmingCharacters(in: .whitespacesAndNewlines), heard].filter { !$0.isEmpty }.joined(separator: " ")
            }
        }
    }

    /// Send was pressed while the words were still on their way to the message box.
    func sendWhenWritten() {
        guard canSendSpoken, let i = spoken.firstIndex(where: { $0.spot == spot && !$0.isSent }) else { return }
        spoken[i].parcel = pack(spot)
    }

    /// Takes a spoken message back before it's sent.
    func takeBack(_ id: Spoken.ID) {
        guard let i = spoken.firstIndex(where: { $0.id == id }) else { return }
        let job = spoken.remove(at: i)
        if let parcel = job.parcel { putBack(parcel, in: job.spot) }
    }

    private func isWorking(on spot: Spot) -> Bool {
        switch spot {
        case .chat(let id): isAnswering(id)
        case .code(let id): code.sessions.first { $0.id == id }?.isWorking == true
        }
    }

    func stop() { if isCoding { code.stop() } else { stopCurrent() } }

    func send(_ text: String, _ files: [PendingFile] = []) { send(text, files, to: currentID, setup: setup(of: .chat(currentID)), opens: true, isTemporary: startsTemporary) }

    private func send(_ text: String, _ files: [PendingFile], to known: Chat.ID?, setup: Setup, opens: Bool, isTemporary: Bool) {
        guard !text.isEmpty || !files.isEmpty, !setup.model.isEmpty, !isAnswering(known), known == nil || chat(known) != nil else { return }
        let id: Chat.ID
        if let known {
            id = known
        } else if isTemporary { // it always opens, because there is no other way back to it
            let chat = Chat(title: "Temporary Chat")
            id = chat.id
            setups[id.uuidString] = setup
            (drafts[.chat(id)], pending[.chat(id)]) = (drafts[.chat(nil)], pending[.chat(nil)])
            (drafts[.chat(nil)], pending[.chat(nil)]) = (nil, nil)
            currentID = id
            temporary = chat
            startsTemporary = false
        } else {
            let title = (text.isEmpty ? files[0].info.name : text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let chat = Chat(title: String(title.prefix(60)))
            chats.insert(chat, at: 0)
            id = chat.id
            setups[id.uuidString] = setup
        }
        update(id) { $0.messages.append(Message(role: .user, content: text, files: files.isEmpty ? nil : files.map(\.info))) }
        for file in files { if let contents = file.contents { keep(contents, for: file.info) } }
        if opens { currentID = id }
        answer(id)
    }

    /// Throws away the last answer and asks again.
    func retry(_ id: Chat.ID) {
        guard !isAnswering(id), chat(id)?.messages.last?.role == .assistant else { return }
        update(id) { $0.messages.removeLast() }
        answer(id)
    }

    func stopCurrent() {
        guard let id = currentID else { return }
        running[id]?.cancel()
        elsewhere.remove(id)
        if isSynced, id != temporary?.id { Task { _ = try? await server.call("/api/chat/stop", Server.Nothing.self, json: Server.Named(chat: id)) } } // the PC would go on otherwise
    }

    private func answer(_ id: Chat.ID) {
        guard let chat = chat(id) else { return }
        let reply = Message(role: .assistant, isLive: true), asked = chat.messages.last
        update(id) {
            $0.messages.append(reply)
            $0.updated = .now
        }
        sort()
        save(id)
        let place = isSynced && id != temporary?.id ? Server.Place(chat: id, reply: reply.id, after: asked?.id, typed: asked?.content ?? "", isNamed: chat.isNamed == true) : nil
        let (server, setup) = (server, setup(of: .chat(id)))
        if place != nil { Task { await sync() } } // so the question is there when the answer is
        #if os(macOS)
        Tell.askOnce()
        #else
        if place != nil, about?.notify == true { Task { await Tell.ask() } }
        #endif
        receive(id) {
            var lines: [Server.Line] = []
            for message in chat.messages { if let line = await self.line(message) { lines.append(line) } }
            return server.ask(model: setup.model, messages: lines, think: setup.think, place: place)
        }
    }

    /// Shows an answer that the PC is already writing, from its beginning. What was here before stays until that arrives.
    func follow(_ id: Chat.ID) {
        elsewhere.remove(id)
        if chats.first(where: { $0.id == id })?.messages.last?.role != .assistant { update(id) { $0.messages.append(Message(role: .assistant, isLive: true)) } }
        receive(id, isFollowing: true) { self.server.follow(id) }
    }

    /// The app is on the screen again. The answer goes on at once, without waiting for the sync.
    func comeBack() {
        isAway = false
        followCurrent()
    }

    /// The app goes to the background. The PC keeps writing, and tells the phone when it's done.
    func leave() {
        isAway = true
        code.finishDelete()
        guard isSynced else { return }
        let ids = running.keys.filter { $0 != temporary?.id }, server = server
        guard !ids.isEmpty || chats.contains(where: { $0.edits != nil }) else { return }
        left.formUnion(ids)
        ids.forEach { running[$0]?.cancel() } // first, so drawing text that nobody sees doesn't hold up the rest
        let hold = BackgroundHold("Handing over to the PC")
        Task {
            for id in ids where isAway { _ = try? await server.call("/api/chat/leave", Server.Nothing.self, json: Server.Named(chat: id), patience: 10) }
            await sync()
            hold.end()
        }
    }

    private func receive(_ id: Chat.ID, isFollowing: Bool = false, _ open: @escaping () async -> AsyncThrowingStream<Server.Part, any Error>) {
        running[id] = Task {
            let hold = BackgroundHold("Receiving an answer")
            let isLost = await !receive(await open(), for: id, isFollowing: isFollowing)
            running[id] = nil
            if left.remove(id) != nil {
                elsewhere.insert(id)
                save(id, isChange: false)
                if !isAway { followCurrent() } // back already
                return hold.end()
            }
            if isLost { // it never got to the answer, so what's here stays, and the next round knows more
                if !Task.isCancelled { syncSoon() }
                return hold.end()
            }
            save(id)
            let last = chat(id)?.messages.last
            let isComplete = last?.error == nil && last?.wasStopped == false
            finished = Finished(spot: .chat(id), isComplete: isComplete)
            if isComplete { await name(id) }
            #if os(macOS)
            if last?.wasStopped == false, let chat = chat(id) { Tell.say(chat.title, isComplete ? (id == temporary?.id ? "Your answer is ready." : chat.lastWords) : "Your question didn’t get an answer.", link: "regianini://chat/\(id.uuidString)") }
            #endif
            hold.end()
        }
    }

    /// A message the way the model gets it.
    private func line(_ message: Message) async -> Server.Line? {
        var files: [(String, FileContents)] = []
        for file in message.files ?? [] { files.append((file.name, await fetched(file) ?? FileContents(text: "(This file is no longer on this device.)"))) }
        guard !message.content.isEmpty || !files.isEmpty else { return nil }
        let text = files.map { $1.forModel(named: $0) }.filter { !$0.isEmpty } + [message.content]
        let images = files.flatMap { $1.images ?? [] }
        return Server.Line(role: message.role.rawValue, content: text.joined(separator: "\n\n"), images: images.isEmpty ? nil : images)
    }

    /// Swaps the first words of the question for a proper title, once the first answer is there.
    private func name(_ id: Chat.ID) async {
        guard !server.isDemo, id != temporary?.id, let chat = chats.first(where: { $0.id == id }), chat.isNamed != true, let first = chat.messages.first else { return }
        let files = (first.files ?? []).map(\.name).joined(separator: ", ")
        guard let title = try? await server.title(for: first.content + "\n" + files, model: setup(of: .chat(id)).model), !title.isEmpty else { return }
        withAnimation(.smooth(duration: 0.3)) { update(id) { if $0.isNamed != true { $0.title = title; $0.isNamed = true; $0.titled = .now } } }
        save(id)
    }

    // MARK: Speaking and files

    @ObservationIgnored private var warmed = (model: "", at: Date.distantPast)

    /// Loads the model while you're still typing or speaking, so the answer starts sooner.
    func warm(speech: Bool = false) {
        if speech { troubles[spot] = nil }
        let (server, model) = (server, modelName)
        guard speech || warmed.model != model || Date.now.timeIntervalSince(warmed.at) > 300, !model.isEmpty else { return }
        // The graphics card holds one model. Loading another now would hold up what's being written.
        let others = code.sessions.filter(\.isWorking).compactMap(\.model) + running.keys.map { setup(of: .chat($0)).model }
        guard speech || others.allSatisfy({ $0 == model }) else { return }
        warmed = (model, .now)
        Task { await server.warm(model, speech: speech) }
    }

    func write(_ wav: Data) async throws -> String { try await server.written(wav, language: language) }

    func attach(_ url: URL) {
        let isPhoto = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
        attach(isPhoto ? .photo : .file, named: url.lastPathComponent) {
            try await Task.detached {
                let isOpen = url.startAccessingSecurityScopedResource()
                defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
                if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 20 << 20 { throw Server.Failure.message("\(url.lastPathComponent) is too big. The limit is 20 MB.") }
                return try Data(contentsOf: url)
            }.value
        }
    }

    #if os(iOS)
    /// Puts what was shared from another app in the message box of a new chat, or of a new session when Code is open.
    /// Returns whether there was anything.
    func takeShared() -> Bool {
        guard !server.key.isEmpty || server.isDemo else { return false } // it waits until this iPhone is connected
        let shares = Inbox.take()
        guard !shares.isEmpty else { return false }
        if isCoding, !code.isAllowed { isCoding = false }
        if isCoding { code.open(nil) } else { open(nil) }
        for (folder, note) in shares {
            if !note.text.isEmpty { drafts[spot] = [drafts[spot] ?? "", note.text].filter { !$0.isEmpty }.joined(separator: "\n") + "\n" }
            for item in note.items { attach(item.isPhoto ? .photo : .file, named: item.name) { try await Task.detached { try Inbox.read(item, in: folder) }.value } }
        }
        return true
    }
    #endif

    /// Shows the file at once and reads it in the background. Photos are made smaller here, the PC reads the rest.
    func attach(_ kind: Attachment.Kind, named name: String, _ load: @escaping () async throws -> Data?) {
        let spot = spot, file = PendingFile(info: Attachment(name: name, kind: kind))
        guard pending[spot, default: []].count < 10 else { return troubles[spot] = "Up to 10 files fit in one message." }
        troubles[spot] = nil
        withAnimation(.snappy(duration: 0.25)) { pending[spot, default: []].append(file) }
        Task {
            do {
                guard let data = try await load() else { throw Server.Failure.message("\(name) couldn’t be opened.") }
                let contents: FileContents
                if kind == .photo {
                    guard let small = await Task.detached(operation: { Photo.smaller(data) }).value else { throw Server.Failure.message("\(name) isn’t a picture this app can open.") }
                    contents = FileContents(images: [small])
                } else { contents = try await server.read(data) }
                if let i = pending[spot]?.firstIndex(where: { $0.id == file.id }) { withAnimation(.snappy(duration: 0.25)) { pending[spot]?[i].contents = contents } }
            } catch {
                withAnimation(.snappy(duration: 0.25)) { pending[spot]?.removeAll { $0.id == file.id } }
                troubles[spot] = error.localizedDescription
            }
        }
    }

    func detach(_ id: UUID) { pending[spot]?.removeAll { $0.id == id } }

    private func box(_ id: UUID) -> URL { folder.appending(path: "Files/\(id.uuidString).json") }
    @ObservationIgnored private let opened = NSCache<NSUUID, Box>()
    private final class Box { let contents: FileContents; init(_ contents: FileContents) { self.contents = contents } }

    func keep(_ contents: FileContents, for file: Attachment) {
        if temporary?.messages.contains(where: { $0.files?.contains(file) == true }) == true { return loose[file.id] = contents }
        opened.setObject(Box(contents), forKey: file.id as NSUUID)
        do {
            try FileManager.default.createDirectory(at: folder.appending(path: "Files"), withIntermediateDirectories: true)
            try JSONEncoder().encode(contents).write(to: box(file.id), options: Self.safely)
        } catch {
            log.error("file not kept: \(error)")
            saveError = "This file couldn’t be kept. Free up some space on this device."
        }
    }

    func contents(of file: Attachment) -> FileContents? {
        if let known = loose[file.id] { return known }
        if let known = opened.object(forKey: file.id as NSUUID) { return known.contents }
        guard let data = try? Data(contentsOf: box(file.id)), let contents = try? JSONDecoder().decode(FileContents.self, from: data) else { return nil }
        opened.setObject(Box(contents), forKey: file.id as NSUUID)
        return contents
    }

    private static var safely: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        .atomic
        #endif
    }

    /// Returns false when it should follow an answer but nothing of it came.
    private func receive(_ stream: AsyncThrowingStream<Server.Part, any Error>, for id: Chat.ID, isFollowing: Bool) async -> Bool {
        // Text arrives faster than the screen needs it, so it is shown in small batches.
        var content = "", thinking = "", lastShown = ContinuousClock.now, lastSaved = ContinuousClock.now
        func flush() {
            guard !content.isEmpty || !thinking.isEmpty else { return }
            updateAnswer(id) { answer in
                if !thinking.isEmpty {
                    if answer.thinkingStarted == nil { answer.thinkingStarted = .now }
                    answer.thinking += thinking
                }
                if !content.isEmpty {
                    if let start = answer.thinkingStarted, answer.thinkingSeconds == nil { answer.thinkingSeconds = Date.now.timeIntervalSince(start) }
                    answer.content += content
                }
            }
            content = ""
            thinking = ""
            lastShown = .now
        }
        var failure: String?, stopped = false, stream = stream, tries = 0
        var isNew = isFollowing
        func startOver() { // it comes from the beginning, but the time it took counts from the real start
            (content, thinking) = ("", "")
            update(id) { chat in
                let old = chat.messages.last?.role == .assistant ? chat.messages.removeLast() : nil
                chat.messages.append(Message(id: old?.id ?? UUID(), role: .assistant, started: old?.started ?? .now, thinkingStarted: old?.thinkingStarted, isLive: true))
            }
        }
        func take() async throws {
            for try await part in stream {
                if isNew { isNew = false; startOver() }
                if let reply = part.reply { updateAnswer(id) { $0.id = reply } }
                if let ms = part.thinkMs { updateAnswer(id) { $0.thinkingSeconds = ms / 1000 } }
                if let words = part.search { updateAnswer(id) { $0.searches = ($0.searches ?? []) + [words] } }
                thinking += part.message?.thinking ?? ""
                content += part.message?.content ?? ""
                if lastShown.duration(to: .now) > .milliseconds(50) { flush() }
                if lastSaved.duration(to: .now) > .seconds(3) { save(id, isChange: false); lastSaved = .now }
            }
        }
        do {
            while true {
                do { try await take(); break } catch let error as Server.Failure where [.dropped, .unreachable].contains(error) && isSynced && id != temporary?.id && tries < 3 {
                    tries += 1 // the line dropped, but the PC goes on
                    try await Task.sleep(for: .seconds(1.5))
                    isNew = true
                    stream = server.follow(id)
                }
            }
            stopped = Task.isCancelled // a cancelled stream ends without an error
        } catch is CancellationError {
            stopped = true
        } catch {
            failure = error.localizedDescription
        }
        flush()
        if left.contains(id) { updateAnswer(id) { $0.isLive = false }; return true }
        if isFollowing, isNew { updateAnswer(id) { $0.isLive = false }; return false }
        updateAnswer(id) { answer in
            if let start = answer.thinkingStarted, answer.thinkingSeconds == nil { answer.thinkingSeconds = Date.now.timeIntervalSince(start) }
            answer.isLive = false
            answer.wasStopped = stopped
            answer.error = failure ?? (answer.content.isEmpty && !stopped ? Server.Failure.empty.errorDescription : nil)
        }
        if failure != nil { Task { await refresh() } } // not awaited, so Try Again works at once
        return true
    }

    func update(_ id: Chat.ID, _ change: (inout Chat) -> Void) {
        if var chat = temporary, chat.id == id { change(&chat); temporary = chat; return }
        guard let index = chats.firstIndex(where: { $0.id == id }) else { return }
        change(&chats[index])
    }

    private func updateAnswer(_ id: Chat.ID, _ change: (inout Message) -> Void) {
        update(id) { chat in
            guard let last = chat.messages.indices.last, chat.messages[last].isLive else { return }
            change(&chat.messages[last])
        }
    }

    func sort() { chats.sort { $0.updated > $1.updated } }

    // MARK: Files (one per chat)

    func file(_ id: Chat.ID) -> URL { folder.appending(path: id.uuidString + ".json") }

    private var stateFile: URL { folder.appending(path: "sync") }

    private func saveState() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: stateFile, options: Self.safely)
        } catch { log.error("sync state not saved: \(error)") }
    }

    /// `isChange` is false for what came from the family's store, or for an answer that's still being written.
    func save(_ id: Chat.ID, isChange: Bool = true) {
        guard id != temporary?.id else { return }
        if isChange {
            update(id) { $0.owner = $0.owner ?? state.person?.id; $0.edits = ($0.edits ?? 0) + 1 }
            syncSoon()
        }
        guard let chat = chats.first(where: { $0.id == id }) else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(chat).write(to: file(id), options: Self.safely)
            saveError = nil
        } catch {
            log.error("save failed: \(error)")
            saveError = "This chat couldn’t be saved. Free up some space on this device."
        }
    }

    private func load() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            do {
                var chat = try JSONDecoder().decode(Chat.self, from: Data(contentsOf: file))
                // The app was closed while this answer was being written.
                for i in chat.messages.indices where chat.messages[i].isLive {
                    chat.messages[i].isLive = false
                    chat.messages[i].wasStopped = chat.owner == nil // a person's answers go on at the PC, and syncing brings the rest
                }
                chats.append(chat)
            } catch {
                log.error("could not read \(file.lastPathComponent): \(error)")
            }
        }
        if let saved = try? JSONDecoder().decode(SyncState.self, from: Data(contentsOf: stateFile)) { state = saved }
        arrange()
        let known = Set((chats + others).map(\.id.uuidString)) // the choices of chats that are gone
        if setups.contains(where: { UUID(uuidString: $0.key) != nil && !known.contains($0.key) }) { setups = setups.filter { UUID(uuidString: $0.key) == nil || known.contains($0.key) } }
        // Files of chats that were deleted.
        let used = Set((chats + others).flatMap(\.messages).flatMap { $0.files ?? [] }.map(\.id.uuidString))
        for file in (try? FileManager.default.contentsOfDirectory(at: folder.appending(path: "Files"), includingPropertiesForKeys: nil)) ?? []
        where !used.contains(file.deletingPathExtension().lastPathComponent) { try? FileManager.default.removeItem(at: file) }
    }
}

/// Lets an answer keep arriving for a short while after leaving the iPhone app.
final class BackgroundHold {
    #if os(iOS)
    private var id = UIBackgroundTaskIdentifier.invalid
    init(_ reason: String) { id = UIApplication.shared.beginBackgroundTask { [weak self] in self?.end() } }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
    #else
    private var activity: (any NSObjectProtocol)?
    init(_ reason: String) { activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: reason) }
    func end() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
    #endif
}
