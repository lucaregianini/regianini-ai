import SwiftUI

// Whose device this is, what the AI knows about them, and the same chats on all their devices.
// It's all kept on the family's Home Assistant machine. See "People" in docs/ARCHITECTURE.md.

nonisolated struct Person: Codable, Equatable, Sendable { let id, name: String }

nonisolated struct About: Decodable, Equatable, Sendable {
    struct Memory: Decodable, Equatable, Identifiable, Sendable { let id, text: String }

    var callMe, instructions: String
    var memoryOn, notify: Bool
    var memories: [Memory]
}

nonisolated struct Me: Decodable, Sendable {
    let person: Person?
    let about: About?

    private enum Keys: String, CodingKey { case person, limited }

    init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        person = try box.decodeIfPresent(Person.self, forKey: .person)
        about = try person == nil || box.decodeIfPresent(Bool.self, forKey: .limited) == true ? nil : About(from: decoder)
    }
}

/// A chat the way every app understands it. Times are in milliseconds since 1970.
nonisolated struct SharedChat: Codable, Equatable, Sendable {
    struct Line: Codable, Equatable, Sendable {
        let id: UUID
        let role: Message.Role
        let content: String
        var started: Double?
        var thinking: String?
        var thinkMs: Double?
        var stopped: Bool?
        var error: String?
        var searches: [String]?
        var files: [Attachment]?
    }

    let id: UUID
    let title: String
    let titleAt: Double
    let named, pinned: Bool
    let pinnedAt, updated: Double
    let messages: [Line]

    /// An answer that is still being written stays out.
    init(_ chat: Chat) {
        func ms(_ date: Date?) -> Double { date.map { ($0.timeIntervalSince1970 * 1000).rounded() } ?? 0 }
        id = chat.id
        title = chat.title
        titleAt = ms(chat.titled)
        named = chat.isNamed == true
        pinned = chat.isPinned == true
        pinnedAt = ms(chat.pinned)
        updated = ms(chat.updated)
        messages = chat.messages.filter { !$0.isLive }.map {
            Line(id: $0.id, role: $0.role, content: $0.content, started: ms($0.started), thinking: $0.thinking.isEmpty ? nil : $0.thinking, thinkMs: $0.thinkingSeconds.map { ($0 * 1000).rounded() },
                 stopped: $0.wasStopped ? true : nil, error: $0.error, searches: $0.searches, files: $0.files?.map { Attachment(id: $0.id, name: $0.name, kind: $0.kind) })
        }
    }

    func chat(owner: String, rev: Int) -> Chat {
        func date(_ ms: Double?) -> Date { Date(timeIntervalSince1970: (ms ?? 0) / 1000) }
        var chat = Chat(id: id, title: title, updated: date(updated))
        chat.messages = messages.map {
            Message(id: $0.id, role: $0.role, content: $0.content, thinking: $0.thinking ?? "", started: date($0.started), thinkingSeconds: $0.thinkMs.map { $0 / 1000 }, wasStopped: $0.stopped == true, error: $0.error,
                    files: $0.files.flatMap { $0.isEmpty ? nil : $0.map { Attachment(id: $0.id, name: $0.name, kind: $0.kind, isKept: true) } }, searches: $0.searches.flatMap { $0.isEmpty ? nil : $0 })
        }
        (chat.isNamed, chat.titled, chat.isPinned, chat.pinned, chat.owner, chat.rev) = (named, date(titleAt), pinned, date(pinnedAt), owner, rev)
        return chat
    }
}

/// What this device remembers about syncing, in its own file next to the chats.
nonisolated struct SyncState: Codable, Equatable, Sendable {
    struct Gone: Codable, Equatable, Sendable { let id: UUID; let owner: String }

    var person: Person?
    var revs: [String: Int] = [:]
    var gone: [Gone] = [] // deleted here, and the store doesn't know yet
}

extension Chat {
    func isOf(_ person: Person?) -> Bool { owner == nil || owner == person?.id }

    /// The chat as text anyone can read. Only what was said, not the thinking.
    func shared(by name: String?) -> String {
        let lines = messages.filter { !$0.content.isEmpty || $0.files != nil }.map { message in
            "**\(message.role == .user ? name ?? "Me" : Brand.name):** " + (message.files ?? []).map { "[\($0.name)] " }.joined() + message.content
        }
        return (["# " + title] + lines).joined(separator: "\n\n")
    }
}

// MARK: - Syncing

extension ChatStore {
    /// Whether this device shows a person's chats from the family's store.
    var isSynced: Bool { about != nil && !server.isDemo }

    /// Sends what changed here, then fetches what changed elsewhere. Problems wait for the next round.
    func sync() async {
        guard !isSyncing else { return syncAgain = true }
        isSyncing = true
        defer { isSyncing = false }
        repeat {
            syncAgain = false
            do { try await round() } catch { log.info("sync waits: \(error.localizedDescription)") }
        } while syncAgain && !Task.isCancelled
    }

    func syncSoon() {
        guard isSynced else { return }
        syncTimer?.cancel()
        syncTimer = Task {
            try? await Task.sleep(for: .seconds(0.4))
            if !Task.isCancelled { syncTimer = nil; await sync() }
        }
    }

    private func round() async throws {
        guard !server.isDemo, !server.key.isEmpty else { return }
        let asked = server.key
        learn(try await server.call("/api/me", patience: 10))
        guard isSynced, let me = state.person, server.key == asked else { return }
        #if os(iOS)
        if let token = Tell.token, token != sentToken, (try? await server.call("/api/push", Server.Nothing.self, json: Tell.Phone(token: token))) != nil { sentToken = token }
        #endif
        for gone in state.gone where gone.owner == me.id {
            _ = try await server.call("/api/chats/delete", Server.Nothing.self, json: ["id": gone.id])
            state.gone.removeAll { $0 == gone }
        }
        for i in chats.indices where chats[i].owner == nil { chats[i].owner = me.id; chats[i].edits = 1 }
        for chat in chats where chat.edits != nil {
            do { try await push(chat.id) } catch Server.Failure.message(let reason) { log.error("a chat wasn't synced: \(reason)") } // the others go on
        }
        try await pull(me)
        followCurrent()
    }

    func learn(_ found: Me) {
        about = found.about
        guard found.person != state.person else { return }
        let isSomeoneElse = found.person?.id != state.person?.id
        withAnimation(.smooth(duration: 0.3)) { state.person = found.person }
        if isSomeoneElse { arrange() }
    }

    private nonisolated struct Save: Encodable { let chat: SharedChat; let base: Int; let restore: Bool }
    private nonisolated struct Saved: Decodable, Sendable { let rev: Int; var chat: SharedChat?; var deleted: Bool? }
    private nonisolated struct Box: Codable, Sendable { var id: UUID?; var contents: FileContents? }

    private func push(_ id: Chat.ID) async throws {
        for file in chats.first(where: { $0.id == id })?.messages.flatMap({ $0.files ?? [] }) ?? [] where file.isKept != true {
            if let contents = contents(of: file) { _ = try await server.call("/api/files/save", Server.Nothing.self, json: Box(id: file.id, contents: contents), patience: 120) }
            update(id) { chat in
                for m in chat.messages.indices { for f in (chat.messages[m].files ?? []).indices where chat.messages[m].files?[f].id == file.id { chat.messages[m].files?[f].isKept = true } }
            }
        }
        guard let chat = chats.first(where: { $0.id == id }), let me = state.person else { return }
        var known = chat
        if elsewhere.contains(id), known.messages.last?.role == .assistant { known.messages.removeLast() } // half an answer, and the PC saves the whole one
        let out = try await server.call("/api/chats/save", Saved.self, json: Save(chat: SharedChat(known), base: chat.rev ?? 0, restore: chat.isBack == true), patience: 60)
        if out.deleted == true { return drop(id) }
        guard let now = chats.first(where: { $0.id == id }) else { return }
        if now.edits == chat.edits, !isAnswering(id), let fresh = out.chat { adopt(fresh, rev: out.rev, of: me) } else { update(id) { $0.rev = out.rev; $0.isBack = nil } }
        save(id, isChange: false)
    }

    private nonisolated struct Changes: Decodable, Sendable {
        struct Change: Decodable, Sendable { let id: UUID; let rev: Int; var chat: SharedChat?; var deleted: Bool? }
        let chats: [Change]
        let rev: Int
        let more: Bool
        let running: [UUID]
    }

    private func pull(_ me: Person) async throws {
        var isMore = true
        while isMore {
            let found = try await server.call("/api/chats?after=\(state.revs[me.id] ?? 0)", Changes.self, patience: 60)
            guard state.person?.id == me.id else { return }
            withAnimation(.smooth(duration: 0.3)) {
                for change in found.chats where !state.gone.contains(where: { $0.id == change.id }) {
                    let mine = chats.first { $0.id == change.id }
                    guard mine?.edits == nil, running[change.id] == nil, mine?.rev != change.rev else { continue }
                    if let fresh = change.chat { adopt(fresh, rev: change.rev, of: me); save(change.id, isChange: false) } else { drop(change.id) }
                }
                sort()
                elsewhere = Set(found.running).filter { running[$0] == nil }
            }
            state.revs[me.id] = found.rev
            isMore = found.more
        }
    }

    private func adopt(_ fresh: SharedChat, rev: Int, of me: Person) {
        let chat = fresh.chat(owner: me.id, rev: rev)
        if let i = chats.firstIndex(where: { $0.id == chat.id }) { if chats[i] != chat { chats[i] = chat } } else { chats.append(chat) }
    }

    /// It was deleted on another device.
    private func drop(_ id: Chat.ID) {
        guard running[id] == nil else { return }
        chats.removeAll { $0.id == id }
        if currentID == id { open(nil) }
        try? FileManager.default.removeItem(at: file(id))
    }

    /// The open chat is being answered, but not here: it was started on another device, or before the app was closed.
    func followCurrent() {
        guard !isAway, let id = currentID, elsewhere.contains(id), running[id] == nil else { return }
        follow(id)
    }

    /// What's inside a photo or file: from here, or from the family's store the first time.
    func fetched(_ file: Attachment) async -> FileContents? {
        if let here = contents(of: file) { return here }
        guard isSynced, let found = try? await server.call("/api/files?id=\(file.id.uuidString)", Box.self, patience: 60).contents else { return nil }
        keep(found, for: file)
        return found
    }

    // MARK: The person

    private nonisolated struct Change: Encodable { var callMe, instructions: String?; var memoryOn, notify: Bool? }
    private nonisolated struct Forget: Encodable { var id: String?; var all: Bool? }

    /// Shows the change at once, and takes it back if it didn't arrive. Returns what went wrong.
    private func change(_ path: String, _ body: some Encodable & Sendable, _ meanwhile: (inout About) -> Void) async -> String? {
        guard let old = about else { return nil }
        withAnimation(.smooth(duration: 0.25)) { about.map { var new = $0; meanwhile(&new); about = new } }
        do { learn(try await server.call(path, Me.self, json: body)); return nil } catch {
            withAnimation(.smooth(duration: 0.25)) { about = old }
            return error.localizedDescription
        }
    }

    func call(me name: String) async -> String? { await change("/api/me", Change(callMe: name)) { $0.callMe = name } }
    func instruct(_ text: String) async -> String? { await change("/api/me", Change(instructions: text)) { $0.instructions = text } }
    func remember(_ isOn: Bool) async -> String? { await change("/api/me", Change(memoryOn: isOn)) { $0.memoryOn = isOn } }
    func notifyPhone(_ isOn: Bool) async -> String? { await change("/api/me", Change(notify: isOn)) { $0.notify = isOn } }
    func forget(_ memory: About.Memory) async -> String? { await change("/api/me/forget", Forget(id: memory.id)) { $0.memories.removeAll { $0 == memory } } }
    func forgetEverything() async -> String? { await change("/api/me/forget", Forget(all: true)) { $0.memories = [] } }

    // MARK: Pinning, naming, and links from notifications

    func pin(_ id: Chat.ID) {
        withAnimation(.snappy(duration: 0.35)) { update(id) { $0.isPinned = $0.isPinned != true; $0.pinned = .now } }
        save(id)
    }

    func rename(_ id: Chat.ID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != chats.first(where: { $0.id == id })?.title else { return }
        withAnimation(.smooth(duration: 0.3)) { update(id) { $0.title = String(title.prefix(80)); $0.isNamed = true; $0.titled = .now } }
        save(id)
    }

    /// regianini://chat/ID or regianini://code/ID
    func open(_ link: URL) {
        guard link.scheme == "regianini" else { return }
        let id = link.lastPathComponent
        Task {
            if link.host() == "code" {
                await code.refresh()
                guard code.isAllowed else { return }
                isCoding = true
                if code.sessions.contains(where: { $0.id == id }) { code.open(id) }
            } else if let id = UUID(uuidString: id) {
                isCoding = false
                if chat(id) == nil { await sync() }
                if chat(id) != nil { withAnimation(.smooth(duration: 0.35)) { open(id) } }
            }
        }
    }
}
