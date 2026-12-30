import SwiftUI

/// Coding sessions. They live on the PC (coding.py), so every device shows and steers the same ones.
@Observable
final class CodeStore {
    nonisolated struct Computer: Decodable, Identifiable, Equatable, Sendable { let id, name: String; let online, mine: Bool; let folders: [String] }
    nonisolated struct Session: Decodable, Identifiable, Equatable, Sendable {
        let id: String
        var title, folder, computerName, mode, state, computer: String
        var updated: Double?
        var model: String?
        var think: Bool?
        var setup: Setup? { model.map { Setup(model: $0, think: think ?? true) } }
        var last: String? // what it wants to do, or how it ended
        var isWorking: Bool { state != "idle" }
        var needsYou: Bool { state == "asking" }
        var permission: Permission { Permission(rawValue: mode) ?? .ask }
    }
    /// What it may do without asking. coding.py on the PC decides what each one lets through.
    nonisolated enum Permission: String, Sendable {
        case ask, auto, full
        case edits // only after "Allow All Edits"
        static let choices: [Permission] = [.ask, .auto, .full]

        var name: String {
            switch self { case .ask: "Ask First"; case .auto: "Auto"; case .full: "Full Access"; case .edits: "Edits Files" }
        }
        var about: String {
            switch self {
            case .ask: "You approve every step"
            case .auto: "Asks only when it’s risky"
            case .full: "Never asks, runs anything"
            case .edits: "Changes go through, commands ask"
            }
        }
        var symbol: String {
            switch self { case .ask: "hand.raised"; case .auto: "checkmark.shield"; case .full: "bolt.fill"; case .edits: "pencil.line" }
        }
        var color: Color {
            switch self { case .ask: .ink2; case .auto: Color(hex: 0x8FB4FF); case .full: Color(hex: 0xFF9466); case .edits: Palette.yellow }
        }
    }
    nonisolated struct Item: Decodable, Identifiable, Equatable, Sendable {
        let id, kind: String
        var text, state, tool, title, diff, command, output: String?
        var names: [String]?
        var photos: [Int]? // for each name, which picture it is, or -1
        var plus, minus: Int?
        var online, canUndo: Bool?
    }
    nonisolated struct Overview: Decodable, Sendable { let allowed: Bool; let computers: [Computer]; let sessions: [Session] }
    private nonisolated struct Changes: Decodable, Sendable { let session: Session; let items: [Item]; let rev: Int }

    var server = Server()
    /// Turned on for this device on the PC, which checks it for every request. Without it, Work isn't shown at all.
    private(set) var isAllowed = UserDefaults.standard.bool(forKey: "work") { didSet { UserDefaults.standard.set(isAllowed, forKey: "work") } }
    private(set) var computers: [Computer] = []
    private(set) var sessions: [Session] = []
    private(set) var currentID: String?
    private(set) var items: [Item] = []
    private(set) var problem: String?
    private(set) var deleted: Session? // it can still come back
    @ObservationIgnored private var going: Set<String> = [] // the PC may still list these for a moment
    @ObservationIgnored private var undoTimer: Task<Void, Never>?
    /// For a new session: the last one picked on this device.
    private var startsWith = UserDefaults.standard.string(forKey: "code-mode").flatMap(Permission.init) ?? .ask {
        didSet { UserDefaults.standard.set(startsWith.rawValue, forKey: "code-mode") }
    }
    /// The folder a new session will work in, together with its computer.
    var place: Place? { didSet { UserDefaults.standard.set(place.map { [$0.computer, $0.folder] }, forKey: "code-place") } }
    @ObservationIgnored var onFinish: (String) -> Void = { _ in }
    @ObservationIgnored var onNews: (Session) -> Void = { _ in } // a session finished or needs an OK
    @ObservationIgnored private var states: [String: String] = [:]
    private var rev = 0

    struct Place: Hashable { let computer, folder: String }

    init() {
        if let saved = UserDefaults.standard.stringArray(forKey: "code-place"), saved.count == 2 { place = Place(computer: saved[0], folder: saved[1]) }
    }

    private var places: [Place] { computers.flatMap { c in c.online ? c.folders.map { Place(computer: c.id, folder: $0) } : [] } }

    /// Its messages are still on their way.
    var isOpening: Bool { currentID != nil && rev == 0 && problem == nil }
    var current: Session? { sessions.first { $0.id == currentID } }

    static func name(of folder: String) -> String { folder.split { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? folder }

    func refresh() async {
        guard !server.isDemo, !server.key.isEmpty else { // not connected anymore, so nothing of it stays on the screen
            (isAllowed, computers, sessions) = (false, [], [])
            return open(nil)
        }
        guard let found = try? await server.call("/api/code", Overview.self, patience: 10) else { return }
        (isAllowed, computers, sessions) = (found.allowed, found.computers, found.sessions.filter { $0.id != deleted?.id && !going.contains($0.id) })
        sessions.forEach(notice)
        // Only the first choice is made for you. If that computer is away later, the app asks instead of quietly using another one.
        if place == nil {
            #if os(macOS) && !SANDBOXED
            place = places.first { p in computers.contains { $0.id == p.computer && $0.mine } }
            #else
            place = places.first
            #endif
        }
    }

    private func notice(_ session: Session) {
        let old = states.updateValue(session.state, forKey: session.id)
        if let old, old != session.state, session.needsYou || !session.isWorking { onNews(session) }
    }

    func open(_ id: String?) {
        guard id != currentID else { return }
        currentID = id
        items = []
        rev = 0
        problem = nil
    }

    /// Whether someone is looking. If not, the phone is told what happens.
    private static var isWatched: Bool {
        #if os(macOS)
        NSApp.isActive
        #else
        true
        #endif
    }

    /// Follows the open session until the task is cancelled.
    func watch() async {
        guard let id = currentID else { return }
        while !Task.isCancelled, currentID == id {
            do {
                let new = try await server.call("/api/code/session?id=\(id)&after=\(rev)\(Self.isWatched ? "&wait=20" : "&wait=2&away=1")", Changes.self, patience: 40)
                guard !Task.isCancelled, currentID == id else { return }
                let wasWorking = rev > 0 && current?.isWorking == true
                rev = new.rev
                problem = nil
                withAnimation(.snappy(duration: 0.3)) {
                    for item in new.items {
                        if let i = items.firstIndex(where: { $0.id == item.id }) { items[i] = item } else { items.append(item) }
                    }
                    if let i = sessions.firstIndex(where: { $0.id == id }) { sessions[i] = new.session } else { sessions.insert(new.session, at: 0) }
                }
                notice(new.session)
                if wasWorking, !new.session.isWorking { onFinish(id) }
            } catch is CancellationError { return } catch {
                if case .message = error as? Server.Failure { // deleted somewhere else, or not allowed anymore
                    await refresh()
                    if !sessions.contains(where: { $0.id == id }) { return open(nil) }
                }
                problem = error.localizedDescription
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: Steering

    /// Where a new session works, and what it may do.
    struct Start { let place: Place?, mode: Permission }
    var start: Start { Start(place: place, mode: startsWith) }

    private struct Words: Encodable { var id, computer, folder, mode: String?; let text, model: String; let think: Bool; let files: String; let images: [Data]; let names: [String]; let photos: [Int] }
    private struct Choice: Encodable { let id: String; var item, mode: String?; var allow, always: Bool? }

    /// Starts a session, or adds to the one with this `id`. Returns false when nothing was sent.
    func send(_ text: String, files: [PendingFile], setup: Setup, to id: String?, start: Start, opens: () -> Bool) async -> Bool {
        var count = 0, photos: [Int] = []
        for file in files {
            photos.append(file.info.kind == .photo ? count : -1)
            count += file.contents?.images?.count ?? 0
        }
        var words = Words(text: text, model: setup.model, think: setup.think,
                          files: files.map { $0.contents?.forModel(named: $0.info.name) ?? "" }.filter { !$0.isEmpty }.joined(separator: "\n\n"),
                          images: files.flatMap { $0.contents?.images ?? [] }, names: files.map(\.info.name), photos: photos)
        if id == currentID { sent = Sent(text: text, images: words.images, older: Set(items.map(\.id))) }
        do {
            if let id {
                words.id = id
                _ = try await server.call("/api/code/say", Server.Nothing.self, json: words, patience: 60)
                if let i = sessions.firstIndex(where: { $0.id == id }) { (sessions[i].model, sessions[i].think) = (setup.model, setup.think) }
            } else {
                guard isAllowed else { problem = "Work isn’t on for this device."; return false }
                guard let place = start.place, places.contains(place) else { problem = "Pick a folder first."; return false }
                (words.computer, words.folder, words.mode) = (place.computer, place.folder, start.mode.rawValue)
                let session = try await server.call("/api/code/new", Session.self, json: words, patience: 60)
                sessions.insert(session, at: 0)
                if opens() { withAnimation(.spring(duration: 0.5, bounce: 0.1)) { open(session.id) } }
            }
            problem = nil
            return true
        } catch { problem = error.localizedDescription; return false }
    }

    /// The pictures of the message just sent, so they show at once. An older message with the same words keeps its own.
    private struct Sent { let text: String, images: [Data], older: Set<String>; var item: String? }
    @ObservationIgnored private var sent: Sent?
    @ObservationIgnored private let pictures = NSCache<NSString, NSData>()

    /// A picture that was sent along, when it's already here.
    func picture(_ number: Int, of item: Item) -> Data? {
        if let known = pictures.object(forKey: "\(item.id) \(number)" as NSString) { return known as Data }
        if let sent, sent.item == nil, sent.text == item.text, !sent.older.contains(item.id) { self.sent?.item = item.id }
        guard let sent, sent.item == item.id, sent.images.indices.contains(number) else { return nil }
        return sent.images[number]
    }

    /// The PC keeps the pictures with the session.
    func fetchPicture(_ number: Int, of item: Item) async -> Data? {
        nonisolated struct Reply: Decodable, Sendable { let image: Data }
        guard let currentID, let found = try? await server.call("/api/code/session?id=\(currentID)\(item.id)" + String(format: "%02x", number), Reply.self, patience: 60).image else { return nil }
        pictures.setObject(found as NSData, forKey: "\(item.id) \(number)" as NSString)
        return found
    }

    func answer(_ item: Item, allow: Bool, always: Bool = false) {
        change(item.id) { $0.state = allow ? "running" : "refused" } // shown at once, put back if it didn't arrive
        post("answer", Choice(id: currentID ?? "", item: item.id, allow: allow, always: always)) { self.change(item.id) { $0.state = "asking" } }
    }

    func undo(_ item: Item) { post("undo", Choice(id: currentID ?? "", item: item.id)) }
    func stop() { if let currentID { post("stop", Choice(id: currentID)) } }

    var permission: Permission { current?.permission ?? startsWith }

    func allow(_ permission: Permission) {
        startsWith = permission
        guard let id = currentID, let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        let old = sessions[i].mode
        sessions[i].mode = permission.rawValue
        post("mode", Choice(id: id, mode: sessions[i].mode)) { if let i = self.sessions.firstIndex(where: { $0.id == id }) { self.sessions[i].mode = old } }
    }

    func delete(_ id: String) {
        finishDelete() // the one before
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        if session.isWorking { post("stop", Choice(id: id)) } // at once, not when the time to undo is over
        deleted = session
        sessions.removeAll { $0.id == id }
        if currentID == id { open(nil) }
        undoTimer = Task {
            try? await Task.sleep(for: .seconds(7))
            if !Task.isCancelled { finishDelete() }
        }
    }

    func undoDelete() {
        guard let session = deleted else { return }
        undoTimer?.cancel()
        deleted = nil
        putBack(session)
    }

    /// The PC forgets it now. Also when the app is left, because nobody can undo it from there.
    func finishDelete() {
        guard let session = deleted else { return }
        undoTimer?.cancel()
        deleted = nil
        going.insert(session.id)
        let hold = BackgroundHold("Deleting a session")
        Task {
            defer { hold.end() }
            do { _ = try await server.call("/api/code/delete", Server.Nothing.self, json: Choice(id: session.id)) } catch {
                going.remove(session.id)
                putBack(session)
                problem = error.localizedDescription
            }
        }
    }

    private func putBack(_ session: Session) {
        guard !sessions.contains(where: { $0.id == session.id }) else { return }
        sessions.append(session)
        sessions.sort { ($0.updated ?? .infinity) > ($1.updated ?? .infinity) }
    }

    private func change(_ id: String, _ edit: (inout Item) -> Void) {
        if let i = items.firstIndex(where: { $0.id == id }) { withAnimation(.snappy(duration: 0.25)) { edit(&items[i]) } }
    }

    private func post(_ path: String, _ choice: Choice, orElse undo: @escaping () -> Void = {}) {
        problem = nil
        Task {
            do { _ = try await server.call("/api/code/" + path, Server.Nothing.self, json: choice) } catch {
                undo()
                problem = error.localizedDescription
            }
        }
    }
}
