import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

// MARK: - In a message

/// Files and pictures shared in a message. Pictures show inline; tap one to see it full
/// size. Files open in Quick Look, where you can also share or save them.
struct AttachmentsView: View {
    @Environment(AppStore.self) private var store
    let attachments: [Attachment]
    var alignTrailing = false

    @State private var previewURL: URL?
    @State private var opening: UUID?

    var body: some View {
        let pictures = attachments.filter(\.isImage)
        let files = attachments.filter { !$0.isImage }

        VStack(alignment: alignTrailing ? .trailing : .leading, spacing: 6) {
            if !pictures.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(pictures) { picture in
                            AttachmentThumbnail(attachment: picture)
                                .onTapGesture { open(picture) }
                        }
                    }
                }
                .scrollClipDisabled()
            }
            ForEach(files) { file in
                Button { open(file) } label: {
                    FileChip(attachment: file, isLoading: opening == file.id)
                }
                .buttonStyle(.plain)
            }
        }
        .quickLookPreview($previewURL)
    }

    private func open(_ attachment: Attachment) {
        guard opening == nil else { return }
        opening = attachment.id
        Task {
            previewURL = await store.localCopy(of: attachment)
            if previewURL == nil {
                store.problem = "Couldn't open \(attachment.name). It may have been deleted from the server."
            }
            opening = nil
        }
    }
}

struct AttachmentThumbnail: View {
    @Environment(AppStore.self) private var store
    let attachment: Attachment
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .overlay { ProgressView() }
            }
        }
        .frame(width: 180, height: 140)
        .clipShape(.rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.08)))
        .contentShape(.rect(cornerRadius: 16))
        .task(id: attachment.id) {
            guard image == nil, let data = await store.data(for: attachment) else { return }
            let decoded = await Task.detached { UIImage(data: data)?.preparingThumbnail(of: CGSize(width: 540, height: 420)) }.value
            withAnimation(.easeOut(duration: 0.25)) { image = decoded }
        }
        .accessibilityLabel("Picture: \(attachment.name)")
    }
}

struct FileChip: View {
    let attachment: Attachment
    var isLoading = false

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.15))
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: attachment.symbol).foregroundStyle(Color.accentColor)
                }
            }
            .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.name).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(attachment.sizeText).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(maxWidth: 260)
        .background(.thinMaterial, in: .rect(cornerRadius: 14))
        .accessibilityLabel("File: \(attachment.name), \(attachment.sizeText)")
    }
}

// MARK: - Composer

/// Files waiting to go with your next message. Tap the x to drop one.
struct PendingFilesBar: View {
    @Binding var files: [OutgoingFile]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(files) { file in
                    HStack(spacing: 6) {
                        if file.isImage, let image = UIImage(data: file.data) {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: 34, height: 34).clipShape(.rect(cornerRadius: 8))
                        } else {
                            Image(systemName: "doc").frame(width: 34, height: 34)
                        }
                        Text(file.name).font(.caption).lineLimit(1).frame(maxWidth: 110)
                        Button {
                            withAnimation(.snappy) { files.removeAll { $0.id == file.id } }
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(file.name)")
                    }
                    .padding(6)
                    .background(.thinMaterial, in: .capsule)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal)
        }
    }
}

/// The + button: pictures from Photos, or any file from Files.
struct AttachMenu: View {
    @Binding var files: [OutgoingFile]
    var tint: Color

    @State private var pickingPhotos = false
    @State private var pickingFiles = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var problem: String?

    var body: some View {
        Menu {
            Button("Photos", systemImage: "photo.on.rectangle") { pickingPhotos = true }
            Button("Files", systemImage: "folder") { pickingFiles = true }
        } label: {
            Image(systemName: "plus")
                .font(.title3.weight(.semibold))
                .frame(width: 40, height: 40)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .tint(tint)
        .accessibilityLabel("Attach")
        .photosPicker(isPresented: $pickingPhotos, selection: $photoItems, maxSelectionCount: 6, matching: .images)
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            add(files: (try? result.get()) ?? [])
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await add(photos: items) }
        }
        .alert("Couldn't attach that", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func add(photos items: [PhotosPickerItem]) async {
        var added: [OutgoingFile] = []
        for (index, item) in items.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            // Big photos are shrunk: plenty for the model to see, quick to send.
            let jpeg = await Task.detached { Self.shrunkJPEG(data) }.value
            added.append(OutgoingFile(name: "Photo \(index + 1).jpg", mimeType: "image/jpeg", data: jpeg ?? data))
        }
        photoItems = []
        withAnimation(.snappy) { files += added }
    }

    private func add(files urls: [URL]) {
        var added: [OutgoingFile] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { continue }
            guard data.count <= 25_000_000 else {
                problem = "\(url.lastPathComponent) is over 25 MB."
                continue
            }
            let type = UTType(filenameExtension: url.pathExtension)
            added.append(OutgoingFile(name: url.lastPathComponent,
                                      mimeType: type?.preferredMIMEType ?? "application/octet-stream", data: data))
        }
        withAnimation(.snappy) { files += added }
    }

    nonisolated private static func shrunkJPEG(_ data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, 2048 / longest)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let resized = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return resized.jpegData(compressionQuality: 0.85)
    }
}
