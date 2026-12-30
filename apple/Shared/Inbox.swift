#if os(iOS)
import Foundation

/// Things sent here from another app's share sheet. The share extension puts them in a folder that only it and the app can reach,
/// and the app takes them out the next time it's open.
nonisolated enum Inbox {
    struct Item: Codable, Sendable { let file, name: String; let isPhoto: Bool }
    struct Note: Codable, Sendable { var text = ""; var items: [Item] = [] }

    static let link = URL(string: "regianini://shared")!
    static let mostFiles = 8
    static let biggest = 20 << 20

    private static var home: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.lucar.localai")?.appending(path: "Inbox") }

    /// An empty folder for one share. Its name says when, so old ones can be cleared.
    static func newFolder() throws -> URL {
        guard let home else { throw CocoaError(.fileNoSuchFile) }
        let folder = home.appending(path: "\(Int(Date.now.timeIntervalSince1970))-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return folder
    }

    /// The note goes in last, so the app never takes half a share.
    static func finish(_ note: Note, in folder: URL) throws {
        try JSONEncoder().encode(note).write(to: folder.appending(path: "note.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Everything that's waiting, oldest first. Each share is handed out once, and its folder goes when its last file has been read.
    static func take() -> [(folder: URL, note: Note)] {
        guard let home, let names = try? FileManager.default.contentsOfDirectory(atPath: home.path) else { return [] }
        return names.sorted().compactMap { name in
            let folder = home.appending(path: name), file = folder.appending(path: "note.json")
            guard let data = try? Data(contentsOf: file), let note = try? JSONDecoder().decode(Note.self, from: data) else {
                let age = Date.now.timeIntervalSince1970 - (Double(name.prefix { $0 != "-" }) ?? 0)
                if age > 3600 { try? FileManager.default.removeItem(at: folder) } // the share was broken off
                return nil
            }
            try? FileManager.default.removeItem(at: note.items.isEmpty ? folder : file)
            return (folder, note)
        }
    }

    static func read(_ item: Item, in folder: URL) throws -> Data {
        let file = folder.appending(path: item.file)
        defer {
            try? FileManager.default.removeItem(at: file)
            if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? FileManager.default.removeItem(at: folder) }
        }
        return try Data(contentsOf: file)
    }
}
#endif
