import CoreTransferable
import ImageIO
import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum Photo {
    /// A photo as a JPEG the model can use, at most 1536 pixels on its long side. Its location and other details are left out.
    static func smaller(_ data: Data, longest: Int = 1536) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longest,
              ] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(writer) ? out as Data : nil
    }

    /// Copies for Quick Look, gone when the photo closes and cleared at launch.
    static let opened = URL.temporaryDirectory.appending(path: "Opened photos")

    static func image(_ data: Data) -> Image? { read(data).map { Image(decorative: $0, scale: 1) } }

    fileprivate static func read(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
}

/// A whole picture in its own shape, never cropped. Tapping it opens it large in Quick Look, to zoom, save or share.
struct PhotoButton: View {
    let name: String
    let radius: CGFloat
    private let data: Data
    private let picture: CGImage
    private let size: CGSize
    @State private var opened: URL?

    init?(_ data: Data?, name: String, fitting limit: CGSize, radius: CGFloat) {
        guard let data, let picture = Photo.read(data), picture.width > 0, picture.height > 0 else { return nil }
        let scale = min(1, limit.width / CGFloat(picture.width), limit.height / CGFloat(picture.height))
        size = CGSize(width: max(24, CGFloat(picture.width) * scale), height: max(24, CGFloat(picture.height) * scale))
        (self.data, self.picture, self.name, self.radius) = (data, picture, name, radius)
    }

    var body: some View {
        Button(action: open) {
            Image(decorative: picture, scale: 1).resizable().scaledToFit().frame(width: size.width, height: size.height).clipShape(.rect(cornerRadius: radius))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(name)
        .accessibilityHint("Opens the photo")
        .help("Open the photo")
        .quickLookPreview($opened)
        #if DEBUG
        .task { if UserDefaults.standard.bool(forKey: "open-photo"), name.hasPrefix("wide") { try? await Task.sleep(for: .seconds(2)); open() } }
        #endif
        .onChange(of: opened) { old, new in if let old, new == nil { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) } } // no copy stays behind
    }

    /// Quick Look only opens files.
    private func open() {
        let folder = Photo.opened.appending(path: UUID().uuidString)
        let title = (name as NSString).deletingPathExtension.replacing("/", with: "-")
        let file = folder.appending(path: (title.isEmpty ? "Photo" : title) + ".jpg")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file)
            opened = file
        } catch { try? FileManager.default.removeItem(at: folder) }
    }
}

/// The + button: photos, camera and files.
struct AttachButton: View {
    @Environment(ChatStore.self) private var store
    @State private var isPickingPhotos = false
    @State private var isPickingFiles = false
    @State private var isTakingPhoto = false
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
        Menu {
            Button("Photos", systemImage: "photo.on.rectangle") { isPickingPhotos = true }
            #if os(iOS)
            if UIImagePickerController.isSourceTypeAvailable(.camera) { Button("Camera", systemImage: "camera") { isTakingPhoto = true } }
            #endif
            Button("Files", systemImage: "doc") { isPickingFiles = true }
        } label: {
            Image(systemName: "plus").font(.system(size: 18, weight: .medium)).foregroundStyle(Color.ink).frame(width: 44, height: 44).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        #if os(macOS)
        .fixedSize()
        #endif
        .accessibilityLabel("Add photos and files")
        .help("Add photos and files")
        .photosPicker(isPresented: $isPickingPhotos, selection: $photos, maxSelectionCount: 8, matching: .images)
        .onChange(of: photos) { _, picked in
            guard !picked.isEmpty else { return }
            photos = []
            for item in picked { store.attach(.photo, named: "Photo") { try await item.loadTransferable(type: Data.self) } }
        }
        .fileImporter(isPresented: $isPickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            for url in (try? result.get()) ?? [] { store.attach(url) }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $isTakingPhoto) {
            Camera { data in store.attach(.photo, named: "Photo") { data } }.ignoresSafeArea()
        }
        #endif
    }
}

#if os(iOS)
private struct Camera: UIViewControllerRepresentable {
    let take: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.delegate = context.coordinator
        return camera
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(take: take, dismiss: dismiss) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let take: (Data) -> Void
        let dismiss: DismissAction
        init(take: @escaping (Data) -> Void, dismiss: DismissAction) { self.take = take; self.dismiss = dismiss }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let photo = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.9) { take(photo) }
            dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { dismiss() }
    }
}
#endif

/// What is about to be sent, above the text.
struct PendingFiles: View {
    @Environment(ChatStore.self) private var store

    var body: some View {
        let files = store.pending[store.spot] ?? []
        if !files.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(files) { file in
                        if file.info.kind == .photo, let photo = PhotoButton(file.contents?.images?.first, name: file.info.name, fitting: CGSize(width: 200, height: 88), radius: 14) {
                            photo.overlay(alignment: .topTrailing) {
                                Button { withAnimation(.snappy(duration: 0.25)) { store.detach(file.id) } } label: {
                                    Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.white).frame(width: 24, height: 24).background(.black.opacity(0.65), in: .circle).padding(6).frame(width: 44, height: 44, alignment: .topTrailing)
                                }
                                .buttonStyle(PressStyle(scale: 0.9))
                                .accessibilityLabel("Remove \(file.info.name)")
                            }
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                        } else {
                        HStack(spacing: 8) {
                            Image(systemName: file.info.kind == .photo ? "photo" : "doc.text").symbolEffect(.pulse, isActive: file.contents == nil).frame(width: 24)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(file.info.name).lineLimit(1).truncationMode(.middle)
                                if let line = file.contents == nil ? "Reading…" : file.contents?.note { Text(line).font(.caption).foregroundStyle(Color.ink2).lineLimit(2) }
                            }
                            .font(.footnote)
                            .frame(maxWidth: 160, alignment: .leading)
                            .fixedSize(horizontal: true, vertical: false)
                            Button { withAnimation(.snappy(duration: 0.25)) { store.detach(file.id) } } label: {
                                Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(Color.ink2).frame(width: Metrics.target, height: 44)
                            }
                            .buttonStyle(PressStyle(scale: 0.9))
                            .accessibilityLabel("Remove \(file.info.name)")
                        }
                        .padding(.leading, 8)
                        .background(Color.white.opacity(0.1), in: .rect(cornerRadius: 16))
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                        }
                    }
                }
                .padding(4)
            }
            .padding(.bottom, 4)
        }
    }
}

/// Photos and files on a message you sent.
struct SentFiles: View {
    @Environment(ChatStore.self) private var store
    let files: [Attachment]

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(files) { file in
                if file.kind == .photo { SentPhoto(file: file) } else { FileChip(name: file.name) }
            }
        }
    }

    /// From this device, or from the family's store when it was sent on another one.
    private struct SentPhoto: View {
        @Environment(ChatStore.self) private var store
        let file: Attachment
        @State private var fetched: Data?

        var body: some View {
            Group {
                if let photo = PhotoButton(fetched ?? store.contents(of: file)?.images?.first, name: file.name, fitting: CGSize(width: 280, height: 340), radius: 18) {
                    photo
                } else {
                    FileChip(name: file.name).task { fetched = await store.fetched(file)?.images?.first }
                }
            }
        }
    }
}

struct FileChip: View {
    let name: String
    var body: some View {
        Label(name, systemImage: "doc.text").font(.subheadline).lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, Metrics.chip).frame(minHeight: 44)
            .background(Color.bubble, in: .rect(cornerRadius: 16))
    }
}
