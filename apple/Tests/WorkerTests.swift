import Foundation
import Testing
@testable import LocalAI

/// The Mac's side of coding sessions: what the PC may do in a folder, and above all what it may not.
@Suite(.serialized) struct WorkerTests {
    let base: URL, folder: LocalFolder

    init() throws {
        base = URL(filePath: NSTemporaryDirectory()).appending(path: "worker-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: base.appending(path: "project/.git/hooks"), withIntermediateDirectories: true)
        try "secret".write(to: base.appending(path: "outside.txt"), atomically: true, encoding: .utf8)
        try "print('hi')\n".write(to: base.appending(path: "project/a.py"), atomically: true, encoding: .utf8)
        try "KEY=1".write(to: base.appending(path: "project/.env"), atomically: true, encoding: .utf8)
        folder = LocalFolder(path: base.appending(path: "project").path)
    }

    private func perform(_ op: String, path: String? = nil, text: String? = nil, expect: String? = nil, command: String? = nil, online: Bool = false, seconds: Double = 20, stop: Stop = Stop()) -> Worker.Outcome {
        folder.perform(.init(id: "1", op: op, folder: "", args: .init(path: path, text: text, expect: expect, command: command, online: online, seconds: seconds)), stop)
    }

    @Test func readsAndChangesFiles() {
        let read = perform("read", path: "a.py")
        #expect(read.text == "print('hi')\n")
        #expect(perform("write", path: "a.py", text: "x", expect: "wrong").error?.contains("in the meantime") == true)
        let written = perform("write", path: "a.py", text: "print('yo')\n", expect: read.hash)
        #expect(written.error == nil)
        #expect(perform("read", path: "a.py").hash == written.hash)
        let new = perform("write", path: "deep/er/b.txt", text: "new", expect: "")
        #expect(perform("list").text?.contains("deep/er/b.txt  3") == true)
        #expect(perform("write", path: "deep/er/b.txt", expect: new.hash).error == nil)
        #expect(perform("read", path: "deep/er/b.txt").error == "There is no such file.")
        #expect(perform("search", text: "YO").text == "a.py:1: print('yo')")
    }

    @Test(arguments: ["../outside.txt", "/etc/passwd", "link/outside.txt", "toFile", "a/../../outside.txt", "broken"]) func staysInside(path: String) throws {
        let project = base.appending(path: "project").path
        try FileManager.default.createSymbolicLink(atPath: project + "/link", withDestinationPath: base.path)
        try FileManager.default.createSymbolicLink(atPath: project + "/toFile", withDestinationPath: base.path + "/outside.txt")
        try FileManager.default.createSymbolicLink(atPath: project + "/broken", withDestinationPath: base.path + "/made.txt")
        #expect(perform("read", path: path).error != nil)
        #expect(perform("write", path: path, text: "x", expect: "").error != nil)
        #expect(try String(contentsOf: base.appending(path: "outside.txt"), encoding: .utf8) == "secret")
        #expect(!FileManager.default.fileExists(atPath: base.path + "/made.txt"))
    }

    @Test(arguments: ["python3 a.py", "git --version", "/bin/ls", "echo ok > new.txt && cat new.txt", "awk 'BEGIN{print 1}'", "mktemp"]) func runs(command: String) {
        let done = perform("run", command: command)
        #expect(done.code == 0, "\(command): \(done.text ?? "") \(done.error ?? "")")
    }

    @Test func compilesSwift() {
        let done = perform("run", command: "echo 'print(\"swift \\(6*7)\")' > m.swift && swiftc m.swift -o m && ./m", seconds: 90)
        #expect(done.text?.contains("swift 42") == true, "\(done.text ?? "")")
    }

    @Test(arguments: [
        "cat ../outside.txt", "echo x > ../made.txt", "cat .env", "ls /Users/$(id -un)/Documents", "ls /Users/$(id -un)/Library", "cat /Users/$(id -un)/.zshrc", "cat /Users/$(id -un)/.ssh/config",
        "echo x > .git/hooks/post-commit", "echo x > .git/config", "curl -sS -m 5 https://example.com", "curl -sS -m 5 http://1.1.1.1", "nc -z -w 3 1.1.1.1 443", "python3 -c \"import socket; socket.create_connection(('1.1.1.1', 443), 3)\"", "nc -u -w 1 1.1.1.1 53 < a.py", "python3 -c \"import socket; s=socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.sendto(b'x', ('1.1.1.1', 53))\"", "security find-generic-password -s com.lucar.localai.access-key -w",
        "open -a Calculator", "osascript -e 'tell application \"Finder\" to get name of home'", "launchctl submit -l x -- /bin/ls", "crontab -l", "screencapture ../s.png", "pbpaste | grep .", "defaults write com.lucar.localai.mac x 1", "ln -s ../outside.txt l && cat l",
    ]) func cannotBreakOut(command: String) {
        let done = perform("run", command: command)
        #expect(done.code != 0, "\(command) got through: \(done.text ?? "")")
        #expect(done.text?.contains("secret") != true)
        #expect(!FileManager.default.fileExists(atPath: base.path + "/made.txt"))
    }

    @Test func goesOnlineOnlyWhenAllowed() { #expect(perform("run", command: "curl -sS -m 10 -o /dev/null -w '%{http_code}' https://example.com", online: true).text == "200") }

    @Test func stopsWithEverythingItStarted() async throws {
        let stop = Stop()
        Task.detached { try? await Task.sleep(for: .seconds(1)); stop.now = true }
        let start = Date.now
        let done = perform("run", command: "(sleep 5; echo late > late.txt) & sleep 60", stop: stop)
        #expect(done.code == -1)
        #expect(Date.now.timeIntervalSince(start) < 4)
        try await Task.sleep(for: .seconds(5))
        #expect(!FileManager.default.fileExists(atPath: base.path + "/project/late.txt"))
        #expect(perform("run", command: "sleep 30", seconds: 1).text?.contains("didn’t finish") == true)
    }
}
