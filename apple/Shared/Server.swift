import CryptoKit
import Foundation

/// Talks to server.py on the PC. See "API contract" and "Security" in docs/ARCHITECTURE.md.
/// At home it connects straight to the PC. Away, it goes through the Home Assistant link.
nonisolated struct Server: Sendable, Equatable {
    static let defaultAddress = "https://regianini.local:8788"

    var address = defaultAddress
    var key = ""
    var remote = "" // the Home Assistant link, learned while pairing
    var fingerprint = "" // the PC's own certificate, learned while pairing
    var home = "" // the PC's number on the home network, for when Wi-Fi loses the .local name
    var route = "" // the link that worked last

    var isAway: Bool { !remote.isEmpty && route == remote }

    var isDemo: Bool { address == Demo.address }
    private var homeRoutes: [String] { home.isEmpty || home == address ? [address] : [address, home] }
    private var routes: [String] {
        let all = (homeRoutes + [remote]).filter { !$0.isEmpty }
        return all.filter { $0 == route } + all.filter { $0 != route }
    }

    enum Failure: LocalizedError, Equatable {
        case badAddress, unreachable, needsKey, wrongPC, dropped, empty, message(String)

        var errorDescription: String? {
            switch self {
            case .badAddress: "This server address isn’t valid. Check it in Settings."
            case .unreachable: "Can’t reach your PC. Check that it’s on and the server is running."
            case .needsKey: "This device isn’t connected to your PC anymore. Get a new code on the PC."
            case .wrongPC: "This isn’t the PC you connected to before, so nothing was sent. If you reinstalled it, disconnect in Settings and connect again."
            case .dropped: "The connection dropped before the answer was finished."
            case .empty: "The model finished without writing an answer."
            case .message(let text): text
            }
        }

        static func explain(_ text: String) -> Failure {
            let lower = text.lowercased()
            if lower.contains("cannot reach ollama") { return .message("Ollama isn’t running on your PC. Start it, then try again.") }
            if lower.contains("model"), lower.contains("not found") { return .message("This model isn’t on your PC anymore. Pick another one.") }
            return .message(text)
        }
    }

    struct Part: Decodable, Sendable {
        struct Body: Decodable, Sendable { var content: String?; var thinking: String? }
        var message: Body?
        var done: Bool?
        var error: String?
        var thinkMs: Double? // how long it thought, with the first words of the answer
        var search: String? // it is looking this up on the web
        var reply: UUID? // which message this is, when following an answer that was already on its way
    }

    /// One message the way the model gets it: with its files' text in front, and its pictures.
    struct Line: Encodable, Sendable { let role: String; let content: String; var images: [Data]? }

    private struct ErrorBody: Decodable { let error: String }
    private struct ModelList: Decodable { let models: [AIModel]; let home: String? }
    private struct Question: Encodable { let model: String; let messages: [Line]; let think: Bool?; let chat, reply, after: UUID?; let typed: String?; let named: Bool? }
    /// Lets the PC go on with an answer when this app is closed, and put it in the right chat.
    struct Place: Sendable { let chat, reply: UUID; let after: UUID?; let typed: String; let isNamed: Bool }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 300 // loading a big model can take a while
        config.timeoutIntervalForResource = 3600
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }()

    /// Accepts what people type: "192.168.1.5:8787", a trailing slash, spaces.
    static func url(from address: String, path: String) -> URL? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if !text.contains("://") { text = "http://" + text }
        guard let url = URL(string: text + path), let host = url.host(), !host.isEmpty,
              ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }

    /// Turns "regianini.local" or an old http address into the encrypted one, so the key never travels in the open.
    static func normalized(_ address: String) -> String {
        guard address != Demo.address, let url = url(from: address, path: ""), let host = url.host() else { return address }
        if ["127.0.0.1", "localhost"].contains(host) { return url.absoluteString } // testing on this computer
        if url.scheme == "https", url.port != nil || !isLocal(host) { return url.absoluteString }
        return "https://\(host):8788"
    }

    private static func isLocal(_ host: String) -> Bool {
        host.hasSuffix(".local") || host.allSatisfy { $0.isNumber || $0 == "." }
    }

    private func request(_ path: String, on route: String) throws -> URLRequest {
        guard let url = Self.url(from: route, path: path) else { throw Failure.badAddress }
        var request = URLRequest(url: url)
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        return request
    }

    private func guardian(for route: String) -> Guardian {
        let host = Self.url(from: route, path: "")?.host() ?? ""
        return Guardian(pin: Self.isLocal(host) ? .exactly(fingerprint) : .publicWeb)
    }

    struct Found: Sendable { let models: [AIModel]; let home: String; let route: String }

    /// The models, and the link that reached them. Home first, so coming home switches back.
    func models() async throws -> Found {
        if isDemo { return Found(models: Demo.models, home: "", route: address) }
        do {
            return try await fastest(of: homeRoutes, patience: remote.isEmpty ? 10 : 3)
        } catch let failure as Failure where !remote.isEmpty && [.unreachable, .wrongPC].contains(failure) {
            do {
                return try await models(on: remote, patience: 10)
            } catch Failure.unreachable { throw failure } // "wrong PC" says more than "can't reach"
        }
    }

    /// Tries the name and the number together and takes whichever answers.
    private func fastest(of routes: [String], patience: TimeInterval) async throws -> Found {
        try await withThrowingTaskGroup(of: Result<Found, any Error>.self) { group in
            for route in routes {
                group.addTask {
                    do { return .success(try await models(on: route, patience: patience)) } catch { return .failure(error) }
                }
            }
            defer { group.cancelAll() }
            var failure: any Error = Failure.unreachable
            for try await result in group {
                switch result {
                case .success(let found): return found
                case .failure(let error): if error as? Failure != .unreachable { failure = error }
                }
            }
            try Task.checkCancellation()
            throw failure
        }
    }

    private func models(on route: String, patience: TimeInterval) async throws -> Found {
        var request = try request("/api/models", on: route)
        request.timeoutInterval = patience
        let guardian = guardian(for: route)
        do {
            let (data, response) = try await Self.session.data(for: request, delegate: guardian)
            try Self.check(response, body: data)
            guard let list = try? JSONDecoder().decode(ModelList.self, from: data) else {
                throw Failure.message("Something else is running at this address. Check it in Settings.")
            }
            // Only a number on the home network, so this can never point the app somewhere else.
            let home = list.home.flatMap { Self.isLocal($0) ? "https://\($0):8788" : nil } ?? home
            return Found(models: list.models, home: home, route: route)
        } catch {
            // Some other computer answered. Nothing was sent to it.
            throw guardian.wasRefused ? Failure.wrongPC : Self.translate(error, connected: false)
        }
    }

    /// Swaps the one-time code shown on the PC for this device's own key. Only works at home.
    func paired(code: String, name: String) async throws -> Server {
        struct Request: Encodable { let code: String; let name: String }
        struct Reply: Decodable { let key: String; let remote: String? }
        var paired = Server(address: address)
        var request = try paired.request("/api/pair", on: address)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Request(code: code, name: name))
        let guardian = Guardian(pin: .firstMeeting)
        do {
            let (data, response) = try await Self.session.data(for: request, delegate: guardian)
            try Self.check(response, body: data)
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw Failure.message("This PC runs an older version of the server. Update it, then try again.") }
            paired.key = reply.key
            paired.remote = reply.remote ?? ""
            paired.fingerprint = guardian.seen
            return paired
        } catch { throw Self.translate(error, connected: false) }
    }

    func ask(model: String, messages: [Line], think: Bool, place: Place? = nil) -> AsyncThrowingStream<Part, any Error> {
        if isDemo { return Demo.answer(to: messages.last?.content ?? "", think: think) }
        return parts(of: "/api/chat", asking: Question(
            model: model, messages: messages,
            think: think ? nil : false, // left out when on, so models that can't think still work
            chat: place?.chat, reply: place?.reply, after: place?.after, typed: place?.typed, named: place?.isNamed))
    }

    struct Named: Encodable, Sendable { let chat: UUID }

    /// An answer that the PC is already writing, from its beginning.
    func follow(_ chat: UUID) -> AsyncThrowingStream<Part, any Error> { parts(of: "/api/chat/follow", asking: Named(chat: chat)) }

    private func parts(of path: String, asking question: some Encodable & Sendable) -> AsyncThrowingStream<Part, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var connected = false
                do {
                    let (bytes, response) = try await onAnyRoute(path, sending: JSONEncoder().encode(question)) { try await Self.session.bytes(for: $0, delegate: $1) }
                    connected = true
                    if (response as? HTTPURLResponse)?.statusCode != 200 {
                        var body = Data()
                        for try await byte in bytes { body.append(byte) }
                        try Self.check(response, body: body)
                    }
                    var finished = false
                    for try await line in bytes.lines {
                        guard let part = try? JSONDecoder().decode(Part.self, from: Data(line.utf8)) else { continue }
                        if let error = part.error { throw Failure.explain(error) }
                        continuation.yield(part)
                        if part.done == true { finished = true }
                    }
                    try Task.checkCancellation()
                    if finished { continuation.finish() } else { throw Failure.dropped }
                } catch {
                    continuation.finish(throwing: Self.translate(error, connected: connected))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Tries the link that worked last, then the other ones if nobody answers there.
    private func onAnyRoute<Reply>(_ path: String, sending body: Data? = nil, as type: String = "application/json", headers: [String: String] = [:],
                                   patience: TimeInterval = 300, _ run: (URLRequest, Guardian) async throws -> Reply) async throws -> Reply {
        var failure: any Error = Failure.unreachable
        for route in routes {
            var request = try request(path, on: route)
            request.timeoutInterval = patience
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            if let body {
                request.httpMethod = "POST"
                request.setValue(type, forHTTPHeaderField: "Content-Type")
                request.httpBody = body
            }
            let guardian = guardian(for: route)
            do {
                return try await run(request, guardian)
            } catch {
                if guardian.wasRefused {
                    failure = Failure.wrongPC
                    continue
                }
                failure = error
                let retryable: [URLError.Code] = [.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet]
                guard let code = (error as? URLError)?.code, retryable.contains(code) else { throw error }
            }
        }
        throw failure
    }

    /// One short question to the server: JSON or a file in, JSON out.
    func call<Reply: Decodable & Sendable>(_ path: String, _ type: Reply.Type = Reply.self, sending body: Data? = nil, as kind: String = "application/json",
                                           headers: [String: String] = [:], patience: TimeInterval = 30) async throws -> Reply {
        if isDemo { throw Failure.message("This is the demo. Connect to your PC to use this.") }
        do {
            let (data, response) = try await onAnyRoute(path, sending: body, as: kind, headers: headers, patience: patience) { try await Self.session.data(for: $0, delegate: $1) }
            try Self.check(response, body: data)
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw Failure.message("Your PC runs an older version of the server. Update it, then try again.") }
            return reply
        } catch { throw Self.translate(error, connected: false) }
    }

    func call<Reply: Decodable & Sendable>(_ path: String, _ type: Reply.Type = Reply.self, json: some Encodable, patience: TimeInterval = 30) async throws -> Reply {
        try await call(path, type, sending: JSONEncoder().encode(json), patience: patience)
    }

    struct Nothing: Decodable, Sendable {}

    /// Whisper on the PC writes down what was said. The sound isn't kept.
    func written(_ wav: Data, language: String) async throws -> String {
        struct Reply: Decodable { let text: String }
        return try await call("/api/transcribe", Reply.self, sending: wav, as: "audio/wav", headers: ["X-Language": language], patience: 120).text
    }

    /// The PC reads a document: its text, or pictures of its pages when it is a scan.
    func read(_ file: Data) async throws -> FileContents { try await call("/api/attach", sending: file, as: "application/octet-stream", patience: 120) }

    func title(for text: String, model: String) async throws -> String {
        struct Ask: Encodable { let model, text: String }
        struct Reply: Decodable { let title: String }
        return try await call("/api/title", Reply.self, json: Ask(model: model, text: text), patience: 90).title
    }

    /// Loads the model while the question is still being written or spoken.
    func warm(_ model: String, speech: Bool) async {
        struct Ask: Encodable { let model: String; let speech: Bool }
        if !isDemo { _ = try? await call("/api/warm", Nothing.self, json: Ask(model: model, speech: speech), patience: 90) }
    }

    func stats() async throws -> Stats { isDemo ? Demo.stats : try await call("/api/stats", patience: 10) }

    private static func check(_ response: URLResponse, body: Data) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode, status != 200 else { return }
        if status == 401 { throw Failure.needsKey }
        if let body = try? JSONDecoder().decode(ErrorBody.self, from: body) { throw Failure.explain(body.error) }
        throw Failure.message("The server answered with error \(status).")
    }

    private static func translate(_ error: any Error, connected: Bool) -> any Error {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return CancellationError() }
        guard error is URLError else { return error }
        return connected ? Failure.dropped : Failure.unreachable
    }
}

/// Decides which computer to trust. The PC's certificate is its own, so instead of asking a public
/// authority, the app remembers it from pairing and accepts nothing else at home.
private nonisolated final class Guardian: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    enum Pin { case publicWeb, firstMeeting, exactly(String) }

    let pin: Pin
    private(set) var seen = ""
    private(set) var wasRefused = false

    init(pin: Pin) { self.pin = pin }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { return (.performDefaultHandling, nil) }
        seen = SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02x", $0) }.joined()
        switch pin {
        case .publicWeb: return (.performDefaultHandling, nil)
        case .firstMeeting: return (.useCredential, URLCredential(trust: trust))
        case .exactly(let known):
            if seen == known { return (.useCredential, URLCredential(trust: trust)) }
            wasRefused = true
            return (.cancelAuthenticationChallenge, nil)
        }
    }

    /// Never follow a redirect: it could carry the key somewhere else.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}

/// Sample answers for people who can't reach a PC, such as a tester away from home. Nothing leaves the device.
nonisolated enum Demo {
    static let address = "demo"
    static let models = [
        AIModel(name: "demo-everyday", label: "Everyday", about: "Fastest, up to 75 pages"),
        AIModel(name: "demo-long", label: "Long Read", about: "More room, up to 100 pages"),
        AIModel(name: "demo-marathon", label: "Marathon", about: "Slowest, up to 300 pages"),
    ]

    static var stats: Stats {
        Stats(gpuName: "Sample graphics card", gpu: .random(in: 20...60), gpuTemperature: 52, vramUsed: 9.4e9, vramTotal: 16e9, ramUsed: 14e9, ramTotal: 32e9, cpu: .random(in: 5...20), model: "Everyday")
    }

    static func answer(to question: String, think: Bool) -> AsyncThrowingStream<Server.Part, any Error> {
        let thought = "This is the demo, so there is no AI behind it. I’ll show what an answer looks like."
        let text = """
        This is a **sample answer**. The demo shows how the app looks and works, without an AI behind it.

        When \(Brand.name) is connected to your own PC:

        1. Your question goes straight to that PC and nowhere else
        2. The answer appears here as it’s written
        3. The chat is saved only on this device

        ```swift
        let you = "in charge of your own AI"
        ```

        To connect, open **Chats**, then **Settings**, and leave the demo.
        """
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if think {
                        for word in thought.split(separator: " ") {
                            try await Task.sleep(for: .milliseconds(45))
                            continuation.yield(.init(message: .init(thinking: word + " ")))
                        }
                    }
                    for word in text.split(separator: " ", omittingEmptySubsequences: false) {
                        try await Task.sleep(for: .milliseconds(35))
                        continuation.yield(.init(message: .init(content: word + " ")))
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
