import Foundation
import Security

/// Where the app finds your server. With no server saved, the app runs in demo mode.
/// The address lives in UserDefaults; the token lives in the Keychain.
enum BackendConfiguration {
    static let serverURLKey = "serverURL"

    static var serverURL: URL? {
        guard let raw = UserDefaults.standard.string(forKey: serverURLKey) else { return nil }
        return normalizedURL(raw)
    }

    static var token: String? {
        ServerToken.read()
    }

    static func save(url: URL, token: String) {
        UserDefaults.standard.set(url.absoluteString, forKey: serverURLKey)
        ServerToken.write(token)
        shareWithExtensions()
    }

    static func forget() {
        UserDefaults.standard.removeObject(forKey: serverURLKey)
        ServerToken.delete()
        shareWithExtensions()
    }

    /// The share sheet extension reads the address from the App Group (the token it reads from
    /// the Keychain group the app shares with it). Runs on every launch too, for servers saved
    /// before the extension existed.
    static func shareWithExtensions() {
        let shared = UserDefaults(suiteName: WidgetBridge.group)
        if let url = serverURL {
            shared?.set(url.absoluteString, forKey: serverURLKey)
        } else {
            shared?.removeObject(forKey: serverURLKey)
        }
    }

    /// The live client when a server is saved, even if it's offline right now:
    /// everything lives on the server, so the app waits for it instead of faking it.
    static func makeClient() -> (client: any BackendClient, isDemo: Bool) {
        if let url = serverURL, let token {
            return (LiveBackend(baseURL: url, token: token), false)
        }
        return (MockBackend(), true)
    }

    /// Accepts "mac.tailnet.ts.net", "https://mac.tailnet.ts.net/" and the like.
    static func normalizedURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), url.host() != nil else { return nil }
        return url
    }
}

/// The API token, kept in the Keychain rather than in plain preferences.
private enum ServerToken {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "house-elves-server",
        kSecAttrAccount as String: "api-token",
    ]

    static func read() -> String? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ token: String) {
        delete()
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
