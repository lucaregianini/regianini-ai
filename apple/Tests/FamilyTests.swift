import Foundation
import Testing
@testable import LocalAI

struct FamilyTests {
    @Test func aChatSurvivesTheTripToAnotherDevice() throws {
        let photo = Attachment(name: "a.jpg", kind: .photo)
        var chat = Chat(title: "Paraty", updated: Date(timeIntervalSince1970: 1_798_000_000.123))
        chat.messages = [Message(role: .user, content: "olá", files: [photo]),
                         Message(role: .assistant, content: "Oi", thinking: "hm", thinkingSeconds: 2.5, searches: ["paraty"]), Message(role: .assistant, isLive: true)]
        (chat.isPinned, chat.pinned, chat.isNamed) = (true, .now, true)
        let sent = try JSONEncoder().encode(SharedChat(chat))
        let back = try JSONDecoder().decode(SharedChat.self, from: sent).chat(owner: "luca", rev: 7)
        #expect(back.messages.count == 2) // the unfinished one stays here
        #expect(back.messages[0].files?.first?.id == photo.id && back.messages[0].files?.first?.isKept == true)
        #expect(back.messages[1].thinkingSeconds == 2.5 && back.messages[1].searches == ["paraty"])
        #expect(abs(back.updated.timeIntervalSince(chat.updated)) < 0.01)
        #expect(back.isPinned == true && back.isNamed == true && back.owner == "luca" && back.rev == 7 && back.edits == nil)
    }

    @Test func readsWhatTheWebAppSaved() throws {
        let json = #"{"id":"0ABBE9D3-1ABE-4740-A832-D09AC9EB13DE","title":"T","titleAt":0,"named":false,"pinned":false,"pinnedAt":0,"updated":1798000000000,"messages":[{"id":"67CDB670-C993-4CFB-AF8B-1D880821F42E","role":"user","content":"hi","started":0}]}"#
        let chat = try JSONDecoder().decode(SharedChat.self, from: Data(json.utf8)).chat(owner: "ana", rev: 1)
        #expect(chat.messages.first?.content == "hi" && chat.messages.first?.files == nil)
    }

    @Test func aDeviceThatChangesHandsHidesTheOldChats() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (title, owner) in [("Luca's", "luca"), ("Ana's", "ana"), ("Nobody's", nil)] {
            var chat = Chat(title: title)
            chat.owner = owner
            try JSONEncoder().encode(chat).write(to: folder.appending(path: chat.id.uuidString + ".json"))
        }
        try JSONEncoder().encode(SyncState(person: Person(id: "ana", name: "Ana"))).write(to: folder.appending(path: "sync"))
        let store = ChatStore(folder: folder, defaults: UserDefaults(suiteName: "test-family")!)
        #expect(Set(store.chats.map(\.title)) == ["Ana's", "Nobody's"])
        let json = #"{"person":{"id":"luca","name":"Luca"},"limited":false,"callMe":"","instructions":"","memoryOn":true,"notify":true,"memories":[]}"#
        store.learn(try JSONDecoder().decode(Me.self, from: Data(json.utf8)))
        #expect(Set(store.chats.map(\.title)) == ["Luca's", "Nobody's"])
        #expect(Greeting.text(at: Date(timeIntervalSince1970: 0), name: "Luca").contains("Luca"))
    }

    @Test func aSharedChatReadsLikeAConversation() {
        var chat = Chat(title: "Plan")
        chat.messages = [Message(role: .user, content: "hi"), Message(role: .assistant, content: "hello", thinking: "secret thoughts")]
        #expect(chat.shared(by: "Luca") == "# Plan\n\n**Luca:** hi\n\n**\(Brand.name):** hello")
    }

    @Test func limitedDevicesOnlyGetAName() throws {
        let me = try JSONDecoder().decode(Me.self, from: Data(#"{"person":{"id":"luca","name":"Luca"},"limited":true}"#.utf8))
        #expect(me.person?.name == "Luca" && me.about == nil)
        #expect(try JSONDecoder().decode(Me.self, from: Data(#"{"person":null,"limited":false}"#.utf8)).person == nil)
    }
}
