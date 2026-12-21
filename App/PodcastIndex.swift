import CryptoKit
import Foundation
import Security
import SwiftUI

/// Podcast Index: an open directory with shows Apple doesn't list. Requests are signed with a free
/// key and secret from api.podcastindex.org, which you enter in Settings.
enum PodcastIndex {
    private static let service = "aux.podcastindex"

    static var key: String? { Secrets.read(service: service, account: "key") }
    static var secret: String? { Secrets.read(service: service, account: "secret") }
    static var isConfigured: Bool { !(key ?? "").isEmpty && !(secret ?? "").isEmpty }

    static func save(key: String, secret: String) {
        Secrets.write(key, service: service, account: "key")
        Secrets.write(secret, service: service, account: "secret")
    }

    static func remove() {
        Secrets.delete(service: service, account: "key")
        Secrets.delete(service: service, account: "secret")
    }

    enum PIError: LocalizedError {
        case notSetUp, rejected, http(Int)
        var errorDescription: String? {
            switch self {
            case .notSetUp: "Add a Podcast Index key in Settings first."
            case .rejected: "Podcast Index didn't accept that key and secret."
            case .http(let code): "Podcast Index answered with error \(code)."
            }
        }
    }

    static func search(_ term: String, key: String? = nil, secret: String? = nil) async throws -> [StoreShow] {
        guard let key = key ?? self.key, let secret = secret ?? self.secret, !key.isEmpty, !secret.isEmpty else {
            throw PIError.notSetUp
        }
        var components = URLComponents(string: "https://api.podcastindex.org/api/1.0/search/byterm")!
        components.queryItems = [URLQueryItem(name: "q", value: term), URLQueryItem(name: "max", value: "30")]
        var request = URLRequest(url: components.url!, timeoutInterval: 20)
        let date = String(Int(Date().timeIntervalSince1970))
        let signature = Insecure.SHA1.hash(data: Data((key + secret + date).utf8)).map { String(format: "%02x", $0) }.joined()
        request.setValue(FeedFetcher.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(key, forHTTPHeaderField: "X-Auth-Key")
        request.setValue(date, forHTTPHeaderField: "X-Auth-Date")
        request.setValue(signature, forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 { throw PIError.rejected }
            guard (200..<300).contains(http.statusCode) else { throw PIError.http(http.statusCode) }
        }
        struct Response: Decodable { var feeds: [Feed]? }
        struct Feed: Decodable {
            var id: Int?
            var title: String?
            var url: String?
            var author: String?
            var image: String?
            var artwork: String?
            var itunesId: Int?
            var episodeCount: Int?
            var categories: [String: String]?
            var dead: Int?
        }
        let feeds = try JSONDecoder().decode(Response.self, from: data).feeds ?? []
        return feeds.compactMap { feed in
            guard let url = feed.url, let title = feed.title, !title.isEmpty, feed.dead != 1 else { return nil }
            let art = [feed.artwork, feed.image].compactMap { $0 }.first { !$0.isEmpty }
            return StoreShow(id: feed.itunesId ?? Recommender.stableID(url), name: title, artist: feed.author ?? "",
                             feedURL: url, artworkURL: art, genre: feed.categories?.values.sorted().first,
                             episodeCount: feed.episodeCount)
        }
    }

    /// Same show, different spelling of its feed address: ignore scheme, "www." and a trailing slash.
    static func sameFeed(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return comparable(a) == comparable(b)
    }

    static func comparable(_ url: String) -> String {
        var s = url.lowercased()
        for prefix in ["https://", "http://"] where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
        if s.hasPrefix("www.") { s.removeFirst(4) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
}

/// Small secrets in the Keychain. LiveContainer can block Keychain access, so it falls back to app storage.
enum Secrets {
    private static func fallbackKey(_ service: String, _ account: String) -> String { "\(service).\(account)" }

    static func read(service: String, account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
            return String(data: data, encoding: .utf8)
        }
        return UserDefaults.standard.string(forKey: fallbackKey(service, account))
    }

    static func write(_ value: String, service: String, account: String) {
        delete(service: service, account: account)
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account, kSecValueData as String: Data(value.utf8),
                                   kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess {
            AuxLog.warning("Keychain unavailable (\(status)); keeping the Podcast Index key in app storage")
            UserDefaults.standard.set(value, forKey: fallbackKey(service, account))
        }
    }

    static func delete(service: String, account: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.removeObject(forKey: fallbackKey(service, account))
    }
}

struct PodcastIndexSettingsView: View {
    @State private var key = PodcastIndex.key ?? ""
    @State private var secret = PodcastIndex.secret ?? ""
    @State private var status: String?
    @State private var checking = false
    @State private var configured = PodcastIndex.isConfigured

    var body: some View {
        Form {
            Section {
                Link(destination: URL(string: "https://api.podcastindex.org/signup")!) {
                    Label("Get a Free Key", systemImage: "key")
                }
            } footer: {
                Text("Podcast Index is an open directory with shows Apple's doesn't list. Sign up with an email address and they send a key and a secret. Search then shows its extra results under the Apple ones.")
            }

            Section("Your Key") {
                TextField("API key", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                SecureField("API secret", text: $secret)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
            }

            Section {
                Button {
                    Task { await check() }
                } label: {
                    HStack {
                        Text("Check and Save")
                        if checking { Spacer(); ProgressView() }
                    }
                }
                .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty || secret.trimmingCharacters(in: .whitespaces).isEmpty || checking)
                if configured {
                    Button("Remove Key", role: .destructive) {
                        PodcastIndex.remove()
                        key = ""
                        secret = ""
                        configured = false
                        status = "Removed. Search uses Apple's directory only."
                    }
                }
            } footer: {
                if let status { Text(status) }
            }
        }
        .navigationTitle("Podcast Index")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func check() async {
        checking = true
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await PodcastIndex.search("history", key: k, secret: s)
            PodcastIndex.save(key: k, secret: s)
            configured = true
            status = "Working. Search now includes Podcast Index."
        } catch {
            status = error.localizedDescription
        }
        checking = false
    }
}
