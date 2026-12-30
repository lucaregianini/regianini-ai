import Foundation
import Testing
@testable import LocalAI

struct MarkdownTests {
    @Test func headingsRulesParagraphs() {
        #expect(Markdown.parse("# Hi\nline one\nline two\n\n---\nend") == [.heading(1, "Hi"), .paragraph("line one\nline two"), .rule, .paragraph("end")])
    }

    @Test func halfWrittenCodeStillShowsAsCode() {
        #expect(Markdown.parse("```js\nlet a = 1;\n\n# no") == [.code(language: "js", text: "let a = 1;\n\n# no")])
        #expect(Markdown.parse("```\nx\n```\nafter").count == 2)
    }

    @Test func loneDashWaitsForItsText() {
        #expect(Markdown.parse("- one\n-") == Markdown.parse("- one"))
        #expect(Markdown.parse("-").count == 1)
    }

    @Test func listsAndTasks() throws {
        guard case .list(let start, let items) = try #require(Markdown.parse("1. one\n   - a\n   - b\n2. two\n\n   more").first) else { Issue.record("no list"); return }
        #expect(start == 1)
        #expect(items.map(\.blocks.count) == [2, 2])
        guard case .list(nil, let tasks) = try #require(Markdown.parse("- [x] done\n- [ ] todo").first) else { Issue.record("no list"); return }
        #expect(tasks.map(\.checked) == [true, false])
    }

    @Test func numberingSurvivesCodeBetweenItems() {
        let starts = Markdown.parse("1. a\n\n```\nx\n```\n\n2. b").compactMap { if case .list(let s, _) = $0 { s } else { nil } }
        #expect(starts == [1, 2])
    }

    @Test func tables() {
        #expect(Markdown.parse("| A | B |\n|:--|--:|\n| 1 | `x|y` |\n| 2 |") == [
            .table(head: ["A", "B"], alignments: [.leading, .trailing], rows: [["1", "`x|y`"], ["2", ""]])])
    }

    @Test func linksAreSafe() {
        #expect(Markdown.inline("[x](javascript:alert)").runs.allSatisfy { $0.link == nil })
        #expect(Markdown.inline("![p](https://a.b/c.png)").runs.allSatisfy { $0.imageURL == nil })
        #expect(Markdown.inline("see https://a.b/c. ok").runs.compactMap(\.link) == [URL(string: "https://a.b/c")!])
        #expect(String(Markdown.inline("this is **bol").characters) == "this is **bol")
    }

    @Test(.timeLimit(.minutes(1))) func longInput() {
        #expect(Markdown.parse(String(repeating: "- a **b** `c`\n", count: 3000)).count == 1)
    }
}

struct ServerTests {
    @Test func addressesPeopleType() {
        #expect(Server.url(from: " 192.168.1.5:8787/ ", path: "/api/models")?.absoluteString == "http://192.168.1.5:8787/api/models")
        #expect(Server.url(from: "https://ai.example.com", path: "/x")?.absoluteString == "https://ai.example.com/x")
        #expect(Server.url(from: "", path: "/x") == nil)
        #expect(Server.url(from: "ftp://a", path: "/x") == nil)
    }

    @Test func theKeyNeverTravelsUnencrypted() {
        for typed in ["regianini.local", "http://regianini.local", "http://regianini.local:8787/"] { #expect(Server.normalized(typed) == "https://regianini.local:8788") }
        #expect(Server.normalized("192.168.1.5:8787") == "https://192.168.1.5:8788")
        #expect(Server.normalized("https://regianini.local:8788") == Server.defaultAddress)
        #expect(Server.normalized("https://ai.example.com") == "https://ai.example.com")
        #expect(Server.normalized(Demo.address) == Demo.address)
    }

    @Test func demoAnswersWithoutAServer() async throws {
        var text = ""
        for try await part in Demo.answer(to: "hi", think: false) { text += part.message?.content ?? "" }
        #expect(text.contains("sample answer"))
    }

    @MainActor @Test func everyChatKeepsItsModel() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try #require(UserDefaults(suiteName: folder.lastPathComponent))
        let store = ChatStore(folder: folder, defaults: defaults), first = UUID(), second = UUID()
        store.modelName = "long"
        store.open(first)
        store.open(nil)
        store.modelName = "everyday" // a new chat, on another model
        store.think = false
        store.open(second)
        #expect(store.modelName == "everyday" && !store.think)
        store.open(first)
        #expect(store.modelName == "long" && store.think)
        store.modelName = "marathon"
        store.open(second)
        #expect(store.modelName == "everyday")
        store.isCoding = true // a new session starts with the last one picked
        #expect(store.modelName == "marathon")
        store.modelName = "long"
        store.isCoding = false
        #expect(store.modelName == "everyday")
    }

    /// Needs tests/mock_ollama.py and server.py on port 8790 (see docs/ARCHITECTURE.md).
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["MOCK_SERVER"] != nil), .timeLimit(.minutes(1)))
    func conversation() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try #require(UserDefaults(suiteName: folder.lastPathComponent))
        defaults.set(ProcessInfo.processInfo.environment["MOCK_SERVER"], forKey: "server")
        func wait(_ store: ChatStore) async throws { while store.isAnswering(store.currentID) { try await Task.sleep(for: .milliseconds(20)) } }

        let store = ChatStore(folder: folder, defaults: defaults)
        await store.refresh()
        #expect(store.connection == .online)
        store.send("Plan my weekend")
        try await wait(store)
        var last = try #require(store.current?.messages.last)
        #expect(last.content.contains("Old town") && !last.thinking.isEmpty && last.error == nil && !last.isLive)

        store.think = false
        store.send("please drop")
        try await wait(store)
        last = try #require(store.current?.messages.last)
        #expect(last.error == Server.Failure.dropped.errorDescription && last.thinking.isEmpty && !last.content.isEmpty)

        store.send("please error")
        try await wait(store)
        #expect(store.current?.messages.last?.error == "model runner ran out of memory")

        store.retry(try #require(store.currentID))
        #expect(store.current?.messages.count == 6)
        store.stopCurrent()
        try await wait(store)
        store.send("long one")
        try await Task.sleep(for: .seconds(1.5))
        store.stopCurrent()
        try await wait(store)
        #expect(store.current?.messages.last?.wasStopped == true)

        let id = try #require(store.currentID)
        #expect(ChatStore(folder: folder, defaults: defaults).chats == store.chats)
        store.delete(id)
        #expect(ChatStore(folder: folder, defaults: defaults).chats.isEmpty)
        store.undoDelete()
        #expect(ChatStore(folder: folder, defaults: defaults).chats.count == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MOCK_SERVER"] != nil), .timeLimit(.minutes(1)))
    func aTemporaryChatLeavesNothingBehind() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try #require(UserDefaults(suiteName: folder.lastPathComponent))
        defaults.set(ProcessInfo.processInfo.environment["MOCK_SERVER"], forKey: "server")
        func wait(_ store: ChatStore) async throws { while store.isAnswering(store.currentID) { try await Task.sleep(for: .milliseconds(20)) } }
        func files() -> [String] { (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".json") } }

        let store = ChatStore(folder: folder, defaults: defaults)
        await store.refresh()
        store.startTemporary(true)
        #expect(store.isTemporary && store.isHome)
        let file = PendingFile(info: Attachment(name: "a.txt", kind: .file), contents: FileContents(text: "zebra"))
        store.send("Plan my weekend", [file])
        try await wait(store)
        let id = try #require(store.currentID)
        #expect(store.isTemporary && store.chats.isEmpty && store.current?.messages.last?.content.contains("Old town") == true)
        #expect(store.contents(of: file.info)?.text == "zebra" && files().isEmpty)
        store.send("again")
        try await wait(store)
        #expect(store.current?.messages.count == 4 && store.current?.title == "Temporary Chat" && files().isEmpty)

        store.send("long one") // leaving while it answers ends it
        store.open(nil)
        #expect(!store.isTemporary && store.current == nil && store.chat(id) == nil && store.contents(of: file.info) == nil)
        try await Task.sleep(for: .seconds(0.5))
        #expect(!store.isAnswering(id) && store.chats.isEmpty && files().isEmpty)
        #expect(defaults.data(forKey: "setups").map { !String(decoding: $0, as: UTF8.self).contains(id.uuidString) } ?? true)

        store.send("Plan my weekend") // the next one is a normal chat again
        try await wait(store)
        #expect(store.chats.count == 1 && files().count == 1)
    }
}
