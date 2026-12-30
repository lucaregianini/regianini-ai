// The Mac version on TestFlight has to run in Apple's app sandbox, where this can't work, so it leaves it out (SANDBOXED).
#if os(macOS) && !SANDBOXED
import CryptoKit
import Foundation
import SwiftUI

/// Lets coding sessions use folders on this Mac. The PC runs the session and asks this Mac to read, change or run things.
/// This Mac only does that inside folders opened here, whatever the PC asks. The PC has the same five jobs in coding.py.
@Observable
final class Worker {
    private(set) var folders = UserDefaults.standard.stringArray(forKey: "folders") ?? [] { didSet { UserDefaults.standard.set(folders, forKey: "folders") } }
    /// Whether your phone and PC may start and steer sessions on this Mac.
    var isRemote = UserDefaults.standard.object(forKey: "code-remote") as? Bool ?? true { didSet { UserDefaults.standard.set(isRemote, forKey: "code-remote"); hurry() } }
    @ObservationIgnored var server = Server() { didSet { if server.key != oldValue.key || server.address != oldValue.address { hurry() } } }
    @ObservationIgnored private var wait: Task<Bool, Never>?
    @ObservationIgnored private var stops: [String: Stop] = [:]
    @ObservationIgnored private var awake: (any NSObjectProtocol)?

    private nonisolated struct Poll: Encodable { let folders: [String]; let remote: Bool; let wait: Int; let results: [Outcome]; let working: [String] }
    private nonisolated struct Orders: Decodable, Sendable { let jobs: [Job]; let cancel: [String] }
    nonisolated struct Job: Decodable, Sendable {
        struct Arguments: Decodable, Sendable { var path, text, expect, command: String?; var online: Bool?; var seconds: Double? }
        let id, op, folder: String
        let args: Arguments
    }
    nonisolated struct Outcome: Encodable, Sendable { var id = ""; var text, hash, error: String?; var code: Int32? }

    /// Returns what's wrong with the folder, or nil.
    func add(_ url: URL) -> String? {
        let path = url.resolvingSymlinksInPath().path(percentEncoded: false), clean = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        if (home + "/").hasPrefix(clean + "/") || clean == "/" { return "Pick a project folder, not your whole disk or home folder." }
        if clean.hasPrefix(home + "Library/") && !clean.contains("/Mobile Documents/") && !clean.contains("/scratch-workspaces/") || clean.hasPrefix(home + ".") { return "This folder holds private settings. Pick a project folder." }
        folders = [clean] + folders.filter { $0 != clean }
        hurry()
        return nil
    }

    func remove(_ folder: String) { folders.removeAll { $0 == folder }; hurry() }

    /// Asks the PC for work, for as long as the app is open.
    func run() async {
        while !Task.isCancelled {
            if folders.isEmpty || !isRemote, let awake { ProcessInfo.processInfo.endActivity(awake); self.awake = nil }
            if !folders.isEmpty, isRemote, awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Work sessions can use this Mac") }
            guard !server.key.isEmpty, !server.isDemo else { try? await Task.sleep(for: .seconds(2)); continue }
            let ask = Task { await exchange([], wait: 20) }
            wait = ask
            if await !ask.value, !ask.isCancelled { try? await Task.sleep(for: .seconds(5)) }
        }
    }

    private func hurry() { wait?.cancel() } // the PC hears about the change right away

    private func exchange(_ results: [Outcome], wait: Int) async -> Bool {
        guard let orders = try? await server.call("/api/code/computer", Orders.self, json: Poll(folders: folders, remote: isRemote, wait: wait, results: results, working: Array(stops.keys)), patience: 40) else { return false }
        for id in orders.cancel { stops[id]?.now = true }
        for job in orders.jobs where stops[job.id] == nil { start(job) }
        return true
    }

    private func start(_ job: Job) {
        let stop = Stop(), isOpen = folders.contains(job.folder)
        stops[job.id] = stop
        Task {
            var outcome = isOpen ? await Task.detached { LocalFolder(path: job.folder).perform(job, stop) }.value : Outcome(error: "This folder was closed on the Mac.")
            outcome.id = job.id
            for _ in 0..<4 {
                if await exchange([outcome], wait: 0) { break }
                try? await Task.sleep(for: .seconds(1))
            }
            stops[job.id] = nil // only now, so the PC doesn't hand it out again
        }
    }
}

nonisolated final class Stop: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var now: Bool { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
}

/// The five basic jobs, inside one folder.
nonisolated struct LocalFolder {
    struct Refused: Error { let text: String; init(_ text: String) { self.text = text } }

    private let root: URL
    private static let skipped: Set = [".git", "node_modules", ".build", "DerivedData", "__pycache__", ".venv", "venv", ".gradle", ".idea", "Pods", ".next", "xcuserdata"]
    private static let biggest = 2_000_000

    init(path: String) { root = Self.real(URL(filePath: path, directoryHint: .isDirectory)) }

    func perform(_ job: Worker.Job, _ stop: Stop) -> Worker.Outcome {
        do {
            switch job.op {
            case "list": return try list(job.args.path ?? ".")
            case "read": return try read(job.args.path ?? "")
            case "write": return try write(job.args.path ?? "", job.args.text, expect: job.args.expect ?? "")
            case "search": return try search(job.args.text ?? "", in: job.args.path ?? ".", stop)
            case "run": return try run(job.args.command ?? "", online: job.args.online ?? false, seconds: job.args.seconds ?? 180, stop)
            default: throw Refused("This Mac can’t do that. Update the app.")
            }
        } catch let error as Refused { return .init(error: error.text) } catch { return .init(error: "That didn’t work: \(error.localizedDescription)") }
    }

    /// The real place on disk, with every link followed, also for a file that doesn't exist yet.
    private static func real(_ url: URL) -> URL {
        if let path = realpath(url.path(percentEncoded: false), nil) { defer { free(path) }; return URL(filePath: String(cString: path)) }
        let parent = url.deletingLastPathComponent()
        return parent == url || url.path == "/" ? url : real(parent).appending(path: url.lastPathComponent)
    }

    private func place(_ path: String) throws -> URL {
        guard !path.contains("\0") else { throw Refused("That is not a file name.") }
        let full = Self.real((path.hasPrefix("/") ? URL(filePath: path) : root.appending(path: path)).standardizedFileURL)
        // A broken link would be followed only when writing, so it is refused here.
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: full.path)) != nil { throw Refused("That is a link to somewhere else.") }
        guard full.path == root.path || full.path.hasPrefix(root.path + "/") else { throw Refused("That is outside the project folder. Only files inside it can be used.") }
        return full
    }

    private func name(_ url: URL) -> String { String(url.path.dropFirst(root.path.count + 1)) }

    /// Every normal file below `top`, in order. Links aren't followed.
    private func files(below top: URL, _ visit: (URL, Int) -> Bool) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        func walk(_ folder: URL) -> Bool {
            let inside = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
            var folders: [URL] = []
            for url in inside {
                guard let info = try? url.resourceValues(forKeys: Set(keys)), info.isSymbolicLink != true else { continue }
                if info.isDirectory == true { if !Self.skipped.contains(url.lastPathComponent) { folders.append(url) } } else if !visit(folder.appending(path: url.lastPathComponent), info.fileSize ?? 0) { return false }
            }
            for folder in folders where !walk(folder) { return false }
            return true
        }
        _ = walk(top)
    }

    private func list(_ path: String) throws -> Worker.Outcome {
        let top = try place(path)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: top.path, isDirectory: &isFolder), isFolder.boolValue else { throw Refused("There is no such folder.") }
        var out: [String] = []
        files(below: top) { url, size in out.append("\(name(url))  \(size)"); return out.count < 500 }
        if out.count >= 500 { out.append("(There are more files. List one folder at a time.)") }
        return .init(text: out.isEmpty ? "(empty)" : out.joined(separator: "\n"))
    }

    private static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private func contents(_ url: URL) throws -> Data? {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { return nil }
        return try Data(contentsOf: url)
    }

    private func read(_ path: String) throws -> Worker.Outcome {
        let url = try place(path)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size > Self.biggest { throw Refused("This file is too big to read.") }
        guard let data = try contents(url) else { throw Refused("There is no such file.") }
        guard let text = String(data: data, encoding: .utf8) else { throw Refused("This is not a text file.") }
        return .init(text: text, hash: Self.hash(data))
    }

    private func write(_ path: String, _ text: String?, expect: String) throws -> Worker.Outcome {
        let url = try place(path)
        guard try contents(url).map(Self.hash) ?? "" == expect else { throw Refused("The file changed in the meantime. Read it again first.") }
        guard let text else { // undoing a new file
            if !expect.isEmpty { try FileManager.default.removeItem(at: url) }
            return .init(hash: "")
        }
        let data = Data(text.utf8), mode = try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        if let mode { try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
        return .init(hash: Self.hash(data))
    }

    private func search(_ text: String, in path: String, _ stop: Stop) throws -> Worker.Outcome {
        let top = try place(path), end = Date.now.addingTimeInterval(15)
        var out: [String] = [], more: String?
        func look(_ url: URL, _ size: Int) -> Bool {
            if stop.now || .now > end { more = "(Stopped early. Search in one folder.)"; return false }
            guard size <= Self.biggest, let data = try? Data(contentsOf: url), let all = String(data: data, encoding: .utf8), all.range(of: text, options: .caseInsensitive) != nil else { return true }
            for (i, line) in all.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where line.range(of: text, options: .caseInsensitive) != nil {
                out.append("\(name(url)):\(i + 1): \(line.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))")
                if out.count >= 100 { more = "(There is more. Look for something more exact.)"; return false }
            }
            return true
        }
        if try contents(top) != nil { _ = look(top, 0) } else { files(below: top, look) }
        return .init(text: out.isEmpty && more == nil ? "Nothing found." : (out + [more].compactMap(\.self)).joined(separator: "\n"))
    }

    // MARK: Commands

    /// What a command may touch: this folder, a scratch folder and the developer tools. Not your other files, and the internet only when you allowed that.
    static func rules(root: String, scratch: String, home: String, online: Bool, hasGit: Bool) -> String {
        func quoted(_ s: String) -> String { "\"" + s.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\"" }
        let tools = ["/usr", "/bin", "/sbin", "/System", "/Library/Apple", "/Library/Developer", "/Library/Frameworks", "/Library/Java", "/Library/Preferences", "/Applications/Xcode.app", "/opt",
                     "/private/etc", "/private/var/db/timezone", "/private/var/db/xcode_select_link", "/private/var/select", "/dev"]
            + [".cargo/bin", ".rustup", ".nvm", ".pyenv", ".rbenv", ".bun", ".deno", ".volta", ".local/bin", ".local/share/uv", "go", "Library/Python"].map { home + "/" + $0 }
        return """
        (version 1)
        (deny default)
        (allow process-info* (target same-sandbox))
        (allow process-exec* process-fork)
        (allow signal (target same-sandbox))
        (allow sysctl-read file-read-metadata ipc-posix-sem ipc-posix-shm user-preference-read)
        (allow file-ioctl (subpath "/dev"))
        (allow mach-lookup (global-name "com.apple.system.opendirectoryd.libinfo") (global-name "com.apple.system.opendirectoryd.membership") (global-name "com.apple.system.logger") (global-name "com.apple.system.notification_center") (global-name "com.apple.bsd.dirhelper") (global-name "com.apple.SystemConfiguration.configd") (global-name "com.apple.trustd.agent") (global-name "com.apple.dnssd.service"))
        (allow file-read* (literal "/") \(tools.map { "(subpath \(quoted($0)))" }.joined(separator: " ")))
        (allow file-write* (literal "/dev/null") (literal "/dev/tty") (literal "/dev/dtracehelper"))
        (allow file-read* file-write* (subpath \(quoted(root))) (subpath \(quoted(scratch))))
        (allow file-read* file-write* (regex #"^/private/var/folders/[^/]+/[^/]+/T/(tmp\\.[A-Za-z0-9]+|xcrun_db[^/]*)(/|$)"))
        (deny file-read* file-write* (regex #"/\\.env(\\.[^/]*)?$") (regex #"\\.(p8|p12|pfx|pem|jks|keystore|mobileprovision)$") (regex #"/(id_rsa|id_ed25519|id_ecdsa|\\.netrc|\\.npmrc|\\.pypirc)$"))
        (allow file-read* (regex #"/\\.env\\.(example|sample|template)$") (subpath "/usr") (subpath "/System") (subpath "/opt") (subpath "/private/etc/ssl"))
        \(hasGit ? "(deny file-write* (subpath \(quoted(root + "/.git/hooks"))) (literal \(quoted(root + "/.git/config"))))" : "")
        \(online ? "(allow network-outbound) (allow system-socket)" : "(allow network-bind network-inbound (local ip \"localhost:*\")) (allow network-outbound (remote ip \"localhost:*\"))")
        """
    }

    private func run(_ command: String, online: Bool, seconds: Double, _ stop: Stop) throws -> Worker.Outcome {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let scratch = Self.real(FileManager.default.temporaryDirectory).appending(path: "code-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        // The output goes outside the scratch folder, so the command can't replace it.
        let log = scratch.deletingLastPathComponent().appending(path: scratch.lastPathComponent + ".log")
        defer { try? FileManager.default.removeItem(at: log) }
        let rules = Self.rules(root: root.path, scratch: scratch.path, home: home, online: online, hasGit: FileManager.default.fileExists(atPath: root.path + "/.git"))

        var actions: posix_spawn_file_actions_t?, settings: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&settings)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&settings) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        posix_spawn_file_actions_addchdir(&actions, root.path)
        posix_spawnattr_setflags(&settings, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)) // its own group, so everything it starts can be stopped
        posix_spawnattr_setpgroup(&settings, 0)
        let path = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", home + "/.cargo/bin", home + "/.bun/bin", home + "/.local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
        let environment = ["PATH=" + path, "HOME=" + scratch.path, "TMPDIR=" + scratch.path, "LANG=en_US.UTF-8", "CI=1", "NO_COLOR=1", "GIT_TERMINAL_PROMPT=0", "PYTHONDONTWRITEBYTECODE=1", "CLANG_MODULE_CACHE_PATH=" + scratch.path + "/clang"]
        var words = (["/usr/bin/sandbox-exec", "-p", rules, "/bin/sh", "-c", command].map { strdup($0) } as [UnsafeMutablePointer<CChar>?]) + [nil]
        var variables = (environment.map { strdup($0) } as [UnsafeMutablePointer<CChar>?]) + [nil]
        defer { for word in words + variables { free(word) } }
        var id: pid_t = 0
        guard posix_spawn(&id, "/usr/bin/sandbox-exec", &actions, &settings, &words, &variables) == 0 else { throw Refused("The command didn’t start.") }

        let end = Date.now.addingTimeInterval(min(max(seconds, 1), 220))
        var status: Int32 = 0, note = ""
        while waitpid(id, &status, WNOHANG) == 0 {
            let size = (try? FileManager.default.attributesOfItem(atPath: log.path)[.size] as? Int) ?? 0
            if stop.now || .now > end || size > 50_000_000 {
                note = stop.now ? "\n(Stopped.)" : "\n(Stopped, because it didn’t finish by itself.)"
                kill(-id, SIGKILL)
                waitpid(id, &status, 0)
                break
            }
            usleep(50_000)
        }
        kill(-id, SIGKILL) // whatever it left running
        let text = Self.shorten(String(decoding: (try? Data(contentsOf: log, options: .mappedIfSafe)) ?? Data(), as: UTF8.self))
        let code = status & 0x7F == 0 ? (status >> 8) & 0xFF : 128 + (status & 0x7F)
        return .init(text: text + note, code: note.isEmpty ? code : -1)
    }

    private static func shorten(_ text: String, most: Int = 12000) -> String {
        let clean = text.replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "").replacing("\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count <= most ? clean : clean.prefix(most / 3) + "\n…\n" + clean.suffix(most * 2 / 3)
    }
}
#endif
