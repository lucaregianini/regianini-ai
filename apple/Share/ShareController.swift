import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Regianini AI" in the share sheet of other apps. It hands what you picked to the app and opens it, where you ask your question.
final class ShareController: UIViewController {
    @Observable final class Progress { var problem: String?; var isWaiting = false; @ObservationIgnored var open: OpenURLAction? }
    private let progress = Progress()

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark // like the app, whatever the iPhone is set to
        view.backgroundColor = Self.page
        let host = UIHostingController(rootView: ShareCard(progress: progress) { [weak self] in self?.close() })
        host.view.backgroundColor = .clear
        addChild(host)
        view.addSubview(host.view)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.didMove(toParent: self)
        Task { await handOver() }
    }

    private func close() { extensionContext?.completeRequest(returningItems: nil) }

    private func handOver() async {
        var folder: URL?
        do {
            let place = try Inbox.newFolder()
            folder = place
            let (note, tooBig) = try await collect(into: place)
            guard !note.items.isEmpty || !note.text.isEmpty else {
                try? FileManager.default.removeItem(at: place)
                return progress.problem = tooBig ? "This is too big. The limit is 20 MB for each file." : "This can’t be shared with \(Self.name). It takes photos, files, links and text."
            }
            try Inbox.finish(note, in: place)
            if await openApp() { close() } else { progress.isWaiting = true } // it's there the next time the app is open
        } catch {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            progress.problem = "This couldn’t be shared. Free up some space on this iPhone, then try again."
        }
    }

    static let page = UIColor(white: 0x15 / 255, alpha: 1) // the app's own background, so going there is one movement
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "the app"

    private func collect(into folder: URL) async throws -> (Inbox.Note, tooBig: Bool) {
        var note = Inbox.Note(), words: [String] = [], tooBig = false
        for provider in (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap({ $0.attachments ?? [] }) {
            let isPhoto = provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
            let isFile = isPhoto || provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            if !isFile, provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                if let url = await provider.object(URL.self) { words.append(url.absoluteString) }
            } else if !isFile, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                if let text = await provider.object(String.self) { words.append(text) }
            } else if note.items.count < Inbox.mostFiles {
                let file = "\(note.items.count)"
                guard let name = try await provider.save(isPhoto: isPhoto, to: folder.appending(path: file)) else { continue }
                let size = (try? FileManager.default.attributesOfItem(atPath: folder.appending(path: file).path)[.size] as? Int) ?? 0
                if size > Inbox.biggest {
                    tooBig = true
                    try? FileManager.default.removeItem(at: folder.appending(path: file))
                } else { note.items.append(.init(file: file, name: name, isPhoto: isPhoto)) }
            }
        }
        var seen = Set<String>()
        note.text = words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "\n")
        return (note, tooBig)
    }

    /// iOS decides whether a share may open the app.
    private func openApp() async -> Bool {
        if await extensionContext?.open(Inbox.link) == true { return true }
        guard let open = progress.open else { return false }
        return await withCheckedContinuation { done in open(Inbox.link) { done.resume(returning: $0) } }
    }
}

private extension NSItemProvider {
    func object<T: _ObjectiveCBridgeable>(_ type: T.Type) async -> T? where T._ObjectiveCType: NSItemProviderReading, T: Sendable {
        await withCheckedContinuation { done in _ = loadObject(ofClass: type) { value, _ in done.resume(returning: value) } }
    }

    /// Copies the file without reading it into memory, and returns its name. nil when it can't be had as a file.
    func save(isPhoto: Bool, to place: URL) async throws -> String? {
        let type = isPhoto ? registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true } ?? UTType.image.identifier
            : registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .data) == true } ?? UTType.data.identifier
        let given = suggestedName
        let copied: Result<String, any Error>? = await withCheckedContinuation { done in
            loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                guard let url else { return done.resume(returning: nil) }
                done.resume(returning: Result { try FileManager.default.copyItem(at: url, to: place); return url.lastPathComponent })
            }
        }
        if let copied { return try copied.get() }
        // A file that comes only as its address, or a picture that was never a file, like a fresh screenshot.
        if let url = await object(URL.self), url.isFileURL {
            let isOpen = url.startAccessingSecurityScopedResource()
            defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
            try FileManager.default.copyItem(at: url, to: place)
            return url.lastPathComponent
        }
        guard isPhoto, let jpeg = await picture() else { return nil }
        try jpeg.write(to: place)
        return (given ?? "Photo") + ".jpg"
    }

    private func picture() async -> Data? {
        await withCheckedContinuation { done in _ = loadObject(ofClass: UIImage.self) { image, _ in done.resume(returning: (image as? UIImage)?.jpegData(compressionQuality: 0.9)) } }
    }
}

/// Only seen for a moment, unless something is in the way.
private struct ShareCard: View {
    let progress: ShareController.Progress
    let close: () -> Void
    @State private var isShown = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        let isDone = progress.problem != nil || progress.isWaiting
        ZStack {
            if isDone || isShown {
                VStack(spacing: 16) {
                    if isDone {
                        Image(systemName: progress.problem == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").font(.largeTitle)
                            .foregroundStyle(progress.problem == nil ? Color.green : .yellow).accessibilityHidden(true)
                        Text(progress.problem ?? "Ready in \(ShareController.name). Open the app to ask about it.").multilineTextAlignment(.center)
                        Button(action: close) { Text("OK").frame(maxWidth: .infinity, minHeight: 32) }.buttonStyle(.glass)
                    } else {
                        ProgressView().controlSize(.large)
                        Text("Opening \(ShareController.name)…").foregroundStyle(.secondary)
                    }
                }
                .padding(24)
                .frame(maxWidth: 320)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
        .animation(.spring(duration: 0.35, bounce: 0.15), value: isDone)
        .animation(.smooth(duration: 0.25), value: isShown)
        .onAppear { progress.open = openURL }
        .task { try? await Task.sleep(for: .seconds(0.2)); isShown = true }
    }
}
