import Foundation

nonisolated enum Brand {
    /// Set once in project.yml (APP_DISPLAY_NAME).
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Local AI"
}

nonisolated struct Message: Codable, Identifiable, Equatable, Sendable {
    enum Role: String, Codable, Sendable { case user, assistant }

    var id = UUID()
    let role: Role
    var content = ""
    var thinking = ""
    var started = Date.now
    var thinkingStarted: Date?
    var thinkingSeconds: Double?
    var isLive = false
    var wasStopped = false
    var error: String?
    var files: [Attachment]? // optional, so chats saved by older versions still open
    var searches: [String]?
}

/// A photo or file on a message. What's inside is kept in its own file, so saving a chat stays quick.
nonisolated struct Attachment: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case photo, file }

    var id = UUID()
    var name: String
    let kind: Kind
    var isKept: Bool? // true once the family's store has it too
}

nonisolated struct FileContents: Codable, Equatable, Sendable {
    var text: String?
    var images: [Data]?
    var note: String?

    func forModel(named name: String) -> String { text.map { "[File: \(name)]\n\($0)\n[End of \(name)]" } ?? "" }
}

/// Something waiting in the message box.
struct PendingFile: Identifiable, Equatable {
    var info: Attachment
    var contents: FileContents?
    var id: UUID { info.id }
}

/// How busy the PC is. Any of these can be missing.
nonisolated struct Stats: Decodable, Sendable {
    var gpuName: String?
    var gpu: Double?
    var gpuTemperature: Double?
    var vramUsed: Double?
    var vramTotal: Double?
    var ramUsed: Double?
    var ramTotal: Double?
    var cpu: Double?
    var model: String?
}

/// Which model answers, and whether it thinks first. Every chat and session keeps its own.
nonisolated struct Setup: Codable, Equatable, Sendable { var model: String; var think: Bool }

/// What the message box belongs to: a chat or a coding session. nil is a new one.
enum Spot: Hashable { case chat(Chat.ID?), code(String?) }

nonisolated struct Chat: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var updated = Date.now
    var messages: [Message] = []
    var isNamed: Bool? // true once the AI or you gave it a title
    var titled: Date?
    var isPinned: Bool?
    var pinned: Date? // when it was last pinned or unpinned
    var owner: String? // whose it is, see Family.swift
    var rev: Int? // the version the family's store has
    var edits: Int? // changes that the store doesn't have yet
    var isBack: Bool? // deleted, then undone
}

nonisolated struct AIModel: Codable, Identifiable, Hashable, Sendable {
    struct Details: Codable, Hashable, Sendable {
        var parameterSize: String?
        enum CodingKeys: String, CodingKey { case parameterSize = "parameter_size" }
    }

    let name: String
    var details: Details?
    var label: String? // the friendly name, and what the model is good for
    var about: String?
    var id: String { name }
    var title: String { label ?? Self.label(name) }

    static func label(_ name: String) -> String {
        (name.split(separator: "/").last.map(String.init) ?? name)
            .replacing(":latest", with: "")
            .replacing("-GGUF", with: "")
            .replacing(":", with: " ")
    }
}
