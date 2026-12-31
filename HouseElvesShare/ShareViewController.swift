import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The share sheet's "House Elves" entry: what you shared (text, a link, pictures, files)
/// goes to Dobby's main chat, with a note if you add one.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let host = UIHostingController(rootView: ShareView(items: items) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        } cancel: { [weak self] in
            self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

struct ShareView: View {
    let items: [NSExtensionItem]
    let done: () -> Void
    let cancel: () -> Void

    @State private var note = ""
    @State private var shared = SharedContent()
    @State private var isSending = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Your note") {
                    TextField("What should Dobby do with this?", text: $note, axis: .vertical)
                        .lineLimit(2...6)
                }
                Section("Sharing") {
                    if !shared.text.isEmpty {
                        Text(shared.text).lineLimit(6).font(.callout)
                    }
                    ForEach(shared.files, id: \.name) { file in
                        Label(file.name, systemImage: file.mimeType.hasPrefix("image/") ? "photo" : "doc")
                    }
                    if shared.text.isEmpty && shared.files.isEmpty {
                        ProgressView()
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Send to Dobby")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { Task { await send() } }
                        .disabled(isSending)
                }
            }
        }
        .task { shared = await SharedContent.load(from: items) }
    }

    private func send() async {
        isSending = true
        defer { isSending = false }
        let text = [note.trimmingCharacters(in: .whitespacesAndNewlines), shared.text]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        do {
            try await ShareClient.send(text: text, files: shared.files)
            done()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct SharedFile: Sendable {
    let name: String
    let mimeType: String
    let data: Data
}

struct SharedContent: Sendable {
    var text = ""
    var files: [SharedFile] = []

    static func load(from items: [NSExtensionItem]) async -> SharedContent {
        var content = SharedContent()
        var texts: [String] = []
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let url = await provider.sharedURL() {
                if url.isFileURL, let data = try? Data(contentsOf: url) {
                    let type = UTType(filenameExtension: url.pathExtension)
                    content.files.append(SharedFile(name: url.lastPathComponent,
                                                    mimeType: type?.preferredMIMEType ?? "application/octet-stream",
                                                    data: data))
                } else {
                    texts.append(url.absoluteString)
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                      let data = try? await provider.loadDataRepresentation(for: .image),
                      let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.8) {
                content.files.append(SharedFile(name: "Shared photo \(content.files.count + 1).jpg",
                                                mimeType: "image/jpeg", data: jpeg))
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                      let text = await provider.sharedText() {
                texts.append(text)
            }
        }
        content.text = texts.joined(separator: "\n")
        return content
    }
}

private extension NSItemProvider {
    // A link or text from the share sheet (loadItem is deprecated in iOS 27). Converted to URL
    // and String inside the callback, so only Sendable values cross back.
    func sharedURL() async -> URL? {
        await withCheckedContinuation { continuation in
            _ = loadObject(ofClass: NSURL.self) { object, _ in
                continuation.resume(returning: (object as? NSURL).map { $0 as URL })
            }
        }
    }

    func sharedText() async -> String? {
        await withCheckedContinuation { continuation in
            _ = loadObject(ofClass: NSString.self) { object, _ in
                continuation.resume(returning: (object as? NSString).map { $0 as String })
            }
        }
    }

    func loadDataRepresentation(for type: UTType) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            _ = loadDataRepresentation(for: type) { data, error in
                if let data { continuation.resume(returning: data) } else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                }
            }
        }
    }
}

/// Posts to the orchestrator's main chat. The server address comes from the App Group, and the
/// token from the Keychain group the app shares with this extension.
enum ShareClient {
    static let group = "group.com.thewintershadow.house.elves"

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static func send(text: String, files: [SharedFile]) async throws {
        guard let raw = UserDefaults(suiteName: group)?.string(forKey: "serverURL"), let url = URL(string: raw),
              let token = readToken() else {
            throw Failure(errorDescription: "Open House Elves once and connect to your server first.")
        }
        var lookup = URLRequest(url: url.appending(path: "agents"))
        lookup.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: lookup)
        let agents = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        guard let id = agents.first(where: { (($0["role"] as? [String: Any])?["id"] as? String) == "orchestrator" })?["id"]
            as? String else {
            throw Failure(errorDescription: "Couldn't reach your server.")
        }
        var post = URLRequest(url: url.appending(path: "threads/\(id)/messages"))
        post.httpMethod = "POST"
        post.timeoutInterval = 120
        post.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.httpBody = try JSONSerialization.data(withJSONObject: [
            "text": text,
            "attachments": files.map { ["name": $0.name, "mimeType": $0.mimeType, "data": $0.data.base64EncodedString()] },
            "timeZone": TimeZone.current.identifier, "locale": Locale.current.identifier,
        ] as [String: Any])
        let (_, response) = try await URLSession.shared.data(for: post)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw Failure(errorDescription: "Your server didn't take it.")
        }
    }

    private static func readToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "house-elves-server",
            kSecAttrAccount as String: "api-token",
            kSecAttrAccessGroup as String: "7VH47ZWV4T.com.thewintershadow.house.elves",
            kSecReturnData as String: true,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
