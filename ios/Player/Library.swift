import CryptoKit
import Foundation
import Security
import UniformTypeIdentifiers

struct Problem: Error, Equatable {
    let code: String
    init(_ code: String) { self.code = code }
}

enum SecureStore {
    private static let service = "com.attaproductlabs.iptv.ios.secure.v1"

    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: key,
         kSecAttrSynchronizable as String: false]
    }

    static func read(_ key: String) throws -> Data? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let result = SecItemCopyMatching(q as CFDictionary, &item)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = item as? Data else { throw Problem("storage") }
        return data
    }

    static func write(_ value: Data?, _ key: String) throws {
        let q = query(key)
        guard let value else {
            let status = SecItemDelete(q as CFDictionary)
            guard [errSecSuccess, errSecItemNotFound].contains(status) else { throw Problem("storage") }
            return
        }
        let fields = [kSecValueData as String: value as Any,
                      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly as Any]
        var result = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(q.merging(fields) { $1 } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw Problem("storage") }
    }

    static func key(_ name: String, create: Bool) throws -> SymmetricKey {
        if let data = try read(name) {
            guard data.count == 32 else { throw Problem("storage") }
            return SymmetricKey(data: data)
        }
        guard create else { throw Problem("storage") }
        let key = SymmetricKey(size: .bits256)
        try write(key.withUnsafeBytes { Data($0) }, name)
        return key
    }
}

func fingerprint(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

struct Channel: Hashable, Codable, Identifiable {
    let id: String
    let title: String
    let group: String
    let url: URL
    let logo: URL?
    var details: MediaDetails?
    var kind: MediaKind { isLocalCopy ? .movie:(details?.kind ?? MediaKind.infer(title, url, group)) }
    var sourceID: UUID? { details?.sourceID }
    var playable: Bool { kind != .series }
    var isLocalCopy: Bool { url.isFileURL }
    var searchable: String { (title + " " + group).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current) }
    init(title: String, group: String = "", url: URL, logo: URL? = nil, details: MediaDetails? = nil, stableID: String? = nil) {
        self.id = stableID ?? fingerprint(url.absoluteString)
        self.details = details
        self.title = String(title.prefix(180))
        self.group = String(group.prefix(100))
        self.url = url
        self.logo = logo
    }

    static let demo = Channel(title: "ATTA AI IPTV", url: URL(string: "https://attaiptv.com/assets/demo.mp4")!)
}

struct CollectionItem: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var remote: URL?
    var items: [Channel]
    var updated: Date
    var provider: ProviderSource?
    var snapshot: ProviderSummary?

    init(name: String, remote: URL?, items: [Channel], id: UUID = UUID()) {
        self.id = id
        self.name = String(name.prefix(64))
        self.remote = remote
        self.items = items
        self.updated = Date()
    }
}

struct ResumePoint: Codable, Equatable {
    var seconds: Double
    var duration: Double
    var touched: Date
    var watched: Bool? = nil
    var completed: Bool { watched ?? (duration > 0 && seconds >= duration * 0.95) }

    var seek: Double {
        guard !completed, duration.isFinite, seconds.isFinite, seconds > 5, duration > 30,
              seconds < duration - 10, seconds < 0.97 * duration else { return 0 }
        return seconds
    }
}

struct Library: Codable {
    var collections: [CollectionItem] = []
    var starred = Set<String>()
    var history: [String: ResumePoint] = [:]
    var profiles: [ViewerState]?
    var currentProfile: UUID?
    var preferences: WatchSettings?
    var moments: [SavedMoment]?
    var link: DesktopLink?
    var activeSource: UUID?

    var channels: [Channel] {
        var ids = Set<String>()
        return collections.flatMap(\.items).filter { ids.insert($0.id).inserted }
    }

    mutating func clean() {
        let ids = Set(channels.map(\.id))
        starred.formIntersection(ids)
        history = history.filter { ids.contains($0.key) }
        moments = moments?.filter { ids.contains($0.itemID) }
        if let source = activeSource, !collections.contains(where:{ $0.id == source }) { activeSource = nil }
        if let link, !collections.contains(where: { $0.id == link.source }) { self.link = nil }
        if var others = profiles {
            for i in others.indices {
                others[i].stars.formIntersection(ids)
                others[i].history = others[i].history.filter { ids.contains($0.key) }
                others[i].moments = others[i].moments.filter { ids.contains($0.itemID) }
                if let l = others[i].link, !collections.contains(where:{ $0.id == l.source }) { others[i].link = nil }
            }
            profiles = others
        }
        if history.count > 5_000 {
            let recent = history.sorted { $0.value.touched > $1.value.touched }.prefix(5_000)
            history = Dictionary(uniqueKeysWithValues: recent.map { ($0.key, $0.value) })
        }
    }
}

enum Playlist {
    static let maxBytes = 12 * 1024 * 1024
    static let maxItems = 30_000
    static let localTypes: [UTType] = [UTType(filenameExtension: "m3u"), UTType(filenameExtension: "m3u8"), .plainText, .data].compactMap { $0 }

    static func secureURL(_ text: String, relativeTo base: URL? = nil) -> URL? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf8.count <= 4096, !clean.contains("|"),
              !clean.hasPrefix("//"), !clean.contains("\\"),
              clean.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URL(string: clean, relativeTo: base)?.absoluteURL,
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func parse(_ data: Data, name: String, base: URL? = nil) throws -> [Channel] {
        guard data.count <= maxBytes else { throw Problem("list_size") }
        guard !data.isEmpty, var text = String(data: data, encoding: .utf8),
              !text.contains("\0") else { throw Problem("list_format") }
        if text.first == "\u{feff}" { text.removeFirst() }
        let prefix = text.prefix(100_000)
        if prefix.contains("#EXT-X-STREAM-INF:") || prefix.contains("#EXT-X-TARGETDURATION:") ||
            prefix.contains("#EXT-X-MEDIA-SEQUENCE:") {
            guard let base else { throw Problem("use_remote") }
            return [Channel(title: name, url: base)]
        }
        var title = "", group = "", art = ""
        var items: [Channel] = [], seen = Set<String>()
        let groupPattern = try NSRegularExpression(pattern: #"(?i)(?:^|\s)group-title\s*=\s*"([^"]*)""#)
        let logoPattern = try NSRegularExpression(pattern: #"(?i)(?:^|\s)tvg-logo\s*=\s*"([^"]*)""#)
        for line in text.split(whereSeparator: \.isNewline) {
            let s = line.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty, s.utf8.count <= 8192 else { continue }
            if s.hasPrefix("#EXTINF:") {
                group = ""; art = ""
                var quoted = false
                title = ""
                for (index, char) in zip(s.indices, s) {
                    if char == "\"" { quoted.toggle() }
                    if char == "," && !quoted {
                        title = s[s.index(after:index)...].trimmingCharacters(in: .whitespaces)
                        break
                    }
                }
                if let match = groupPattern.firstMatch(in: s, range: NSRange(s.startIndex..., in:s)),
                   let range = Range(match.range(at:1), in:s) { group = String(s[range]) }
                if let match = logoPattern.firstMatch(in:s,range:NSRange(s.startIndex...,in:s)),
                   let range = Range(match.range(at:1),in:s) { art = String(s[range]) }
                continue
            }
            if s.hasPrefix("#EXTGRP:") { group = String(s.dropFirst(8)); continue }
            if s.hasPrefix("#") { continue }
            defer { title = ""; group = ""; art = "" }
            guard s.hasPrefix("https://") || (!title.isEmpty && base != nil && !s.contains("://")),
                  let url = secureURL(s, relativeTo: base) else { continue }
            // Do not send a request to an unrelated analytics host from a playlist.
            var cover: URL?
            if !art.isEmpty, (art.hasPrefix("https://") || base != nil), let logo = secureURL(art,relativeTo:base),
               [url,base].compactMap({ $0 }).contains(where:{
                    $0.host?.lowercased() == logo.host?.lowercased() && ($0.port ?? 443) == (logo.port ?? 443)
               }) { cover = logo }
            let value = Channel(title: title.isEmpty ? "\(name) · \(items.count+1)" : title, group: group, url: url, logo:cover)
            guard seen.insert(value.id).inserted else { continue }
            guard items.count < maxItems else { throw Problem("list_size") }
            items.append(value)
        }
        guard !items.isEmpty else { throw Problem("list_format") }
        return items
    }

    static func file(_ url: URL) throws -> Data {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw Problem("list_size") }
        return data
    }

    static func fetch(_ url: URL, name: String) async throws -> [Channel] {
        guard secureURL(url.absoluteString) != nil else { throw Problem("https") }
        if ["m3u8","mp4","mov","m4v"].contains(url.pathExtension.lowercased()) {
            return [Channel(title:name, url:url)]
        }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 35
        config.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: config, delegate: DirectRequest(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw Problem("list_network") }
        if http.mimeType?.lowercased().hasPrefix("video/") == true { return [Channel(title:name, url:url)] }
        guard response.expectedContentLength <= Int64(maxBytes) else { throw Problem("list_size") }
        var data = Data()
        data.reserveCapacity(262144)
        for try await byte in bytes {
            guard data.count < maxBytes else { throw Problem("list_size") }
            if data.count % 32_768 == 0 { try Task.checkCancellation() }
            data.append(byte)
        }
        return try parse(data, name:name, base:url)
    }
}

// Neither authentication nor user-entered playlist credentials follow a redirect.
final class DirectRequest: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor LibraryStorage {
    private let name: String
    init(owner: String) { name = "library-" + fingerprint(owner) }
    private func location() throws -> URL {
        let root = try FileManager.default.url(for:.applicationSupportDirectory, in:.userDomainMask, appropriateFor:nil, create:true)
        var folder = root.appendingPathComponent("PrivatePlayer", isDirectory:true)
        try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:true, attributes:[.protectionKey:FileProtectionType.complete])
        var settings = URLResourceValues()
        settings.isExcludedFromBackup = true
        try folder.setResourceValues(settings)
        return folder.appendingPathComponent(name)
    }

    func read() throws -> Library {
        let file = try location()
        if !FileManager.default.fileExists(atPath:file.path) { return Library() }
        let encrypted = try Data(contentsOf:file)
        let box = try AES.GCM.SealedBox(combined:encrypted)
        let data = try AES.GCM.open(box, using:SecureStore.key(name,create:false))
        return try JSONDecoder().decode(Library.self, from:data)
    }

    func write(_ library: Library) throws {
        let plain = try JSONEncoder().encode(library)
        guard plain.count < 40 * 1024 * 1024 else { throw Problem("list_size") }
        let encrypted = try AES.GCM.seal(plain, using:SecureStore.key(name,create:true))
        guard let data = encrypted.combined else { throw Problem("storage") }
        try data.write(to:location(), options:[.atomic,.completeFileProtection])
    }

    func erase() throws {
        let url = try location()
        if FileManager.default.fileExists(atPath:url.path) { try FileManager.default.removeItem(at:url) }
        try SecureStore.write(nil, name)
    }
}
