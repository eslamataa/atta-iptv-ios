import Foundation
import CryptoKit
import Security

enum NetworkCode: Equatable {
    case pair(host: String, port: Int, pin: String, ticket: String)
    case view(host: String, port: Int, ticket: String)

    static func localIP(_ address: String) -> Bool {
        let p = address.split(separator:".",omittingEmptySubsequences:false)
        guard p.count == 4, p.allSatisfy({ v in
            guard let n = UInt8(v) else { return false }
            return String(n) == v
        }) else { return false }
        return p[0] == "10" || (p[0] == "192" && p[1] == "168") ||
            (p[0] == "172" && (16...31).contains(Int(p[1]) ?? 0))
    }

    static func token(_ value: String) -> Bool {
        value.utf8.count == 43 && value.range(of:#"^[a-zA-Z0-9_-]{43}$"#,options:.regularExpression) != nil
    }

    static func parse(_ raw: String) throws -> NetworkCode {
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.utf8.count <= 550, !text.contains("%"), !text.contains("\\"),
              let c = URLComponents(string:text), c.user == nil, c.password == nil else { throw Problem("invalid_qr") }
        if c.scheme == "atta", c.host == "link", c.path.isEmpty, c.port == nil, c.fragment == nil {
            var values = [String:String]()
            for field in c.queryItems ?? [] {
                guard let value = field.value, values[field.name] == nil else { throw Problem("invalid_qr") }
                values[field.name] = value
            }
            guard values.count == 5, values["v"] == "1", let host = values["host"], localIP(host),
                  let port = Int(values["port"] ?? ""), (1024...65535).contains(port),
                  let pin = values["pin"], pin.utf8.count == 64, pin.range(of:#"^[0-9a-f]{64}$"#,options:.regularExpression) != nil,
                  let ticket = values["ticket"], token(ticket) else { throw Problem("invalid_qr") }
            return .pair(host:host,port:port,pin:pin,ticket:ticket)
        }
        guard c.scheme == "http", let host = c.host, localIP(host), let port = c.port, (1024...65535).contains(port),
              c.query == nil, c.path == "/", let ticket = c.fragment, token(ticket) else { throw Problem("invalid_qr") }
        return .view(host:host,port:port,ticket:ticket)
    }

    func mediaURL(_ value: String) throws -> URL {
        guard case let .view(host,port,_) = self, let c = URLComponents(string:value),
              value.count <= 250, c.scheme == "http", c.host == host, c.port == port, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil, c.percentEncodedPath.range(of:#"^/media/[A-Za-z0-9_-]{43}/index\.m3u8$"#,options:.regularExpression) != nil,
              let url = c.url else { throw Problem("invalid_qr") }
        return url
    }

    func join() async throws -> Channel {
        guard case let .view(host,port,ticket) = self, let url = URL(string:"http://\(host):\(port)/join") else { throw Problem("invalid_qr") }
        var r = URLRequest(url:url,timeoutInterval:8)
        r.httpMethod = "POST"
        r.setValue("application/json",forHTTPHeaderField:"Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject:["ticket":ticket])
        guard let result = try await MediaHTTP.json(r,limit:8192) as? JSONObject else { throw Problem("invalid_qr") }
        let stream = try mediaURL(result.field("url"))
        return Channel(title:"ATTA • LAN",group:"ATTA",url:stream)
    }
}

// A pairing QR pins the full DER certificate. Never extend this policy to public network requests.
final class PinnedDesktop: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let host: String
    let port: Int
    let pin: String
    init(_ target: DesktopLink) {
        host = target.host
        port = target.port
        pin = target.pin
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        authorize(challenge,completionHandler:completionHandler)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let requested = task.currentRequest?.url,requested.scheme == "https",requested.host == host,requested.port == port else {
            completionHandler(.cancelAuthenticationChallenge,nil)
            return
        }
        authorize(challenge,completionHandler:completionHandler)
    }
    func matches(_ server:DesktopLink)->Bool {
        host == server.host && port == server.port && pin == server.pin && NetworkCode.localIP(host)
    }
    private func authorize(_ challenge:URLAuthenticationChallenge,
                   completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard NetworkCode.localIP(host),space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == host,space.port == port,challenge.previousFailureCount == 0,
              let trust = space.serverTrust,SecTrustSetNetworkFetchAllowed(trust,false) == errSecSuccess,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            #if DEBUG
            print("Local TLS refused protection space",space.host == host,space.port == port,challenge.previousFailureCount)
            #endif
            completionHandler(.cancelAuthenticationChallenge,nil)
            return
        }
        let fingerprint = SHA256.hash(data:SecCertificateCopyData(leaf) as Data).map { String(format:"%02x",$0) }.joined()
        guard fingerprint == pin else {
            #if DEBUG
            print("Local TLS refused a different certificate")
            #endif
            completionHandler(.cancelAuthenticationChallenge,nil);return
        }
        // The desktop uses a rotating, self-signed certificate. The QR binds the IP, port
        // and exact DER leaf. Never add this anchor to Keychain or other network sessions.
        guard SecTrustSetPolicies(trust,SecPolicyCreateBasicX509()) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust,[leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust,true) == errSecSuccess,
              SecTrustEvaluateWithError(trust,nil) else {
            #if DEBUG
            print("Local TLS refused invalid trust")
            #endif
            completionHandler(.cancelAuthenticationChallenge,nil);return
        }
        #if DEBUG
        print("Local TLS matched the paired desktop")
        #endif
        completionHandler(.useCredential,URLCredential(trust:trust))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct DesktopLink: Codable, Equatable {
    let host: String
    let port: Int
    let pin: String
    let source: UUID
    var token: String = ""
    var id: String = ""
    var synced: Date? = nil

    static func pair(_ code: NetworkCode, source: UUID, name: String) async throws -> DesktopLink {
        guard case let .pair(host,port,pin,ticket) = code else { throw Problem("invalid_qr") }
        var link = DesktopLink(host:host,port:port,pin:pin,source:source)
        let result = try await link.send("/pair",body:["ticket":ticket,"name":String(name.prefix(48))])
        guard NetworkCode.token(result.field("token")), UUID(uuidString:result.field("id")) != nil else { throw Problem("invalid_qr") }
        link.token = result.field("token")
        link.id = result.field("id")
        return link
    }

    func send(_ path: String, method: String? = nil, body: JSONObject? = nil, bytes: Data? = nil,
              client: URLSession? = nil) async throws -> sending JSONObject {
        guard NetworkCode.localIP(host), (1024...65535).contains(port),
              path.range(of:#"^/(?:pair|sync|link|device-health|handoff/(?:poll|offer|[a-f0-9-]{36}/(?:accept|decline|claim|stopped|fail|complete))|cast(?:/invite|/[A-Za-z0-9_-]{8,80}/(?:[0-9]{1,12}|heartbeat))?)$"#,options:.regularExpression) != nil,
              (path == "/pair" ? token.isEmpty:NetworkCode.token(token)),
              let url = URL(string:"https://\(host):\(port)"+path) else { throw Problem("invalid_qr") }
        let transport = client ?? MediaHTTP.session(PinnedDesktop(self))
        defer { if client == nil { transport.invalidateAndCancel() } }
        guard let verification = transport.delegate as? PinnedDesktop,verification.matches(self) else { throw Problem("link") }
        var r = URLRequest(url:url,timeoutInterval:bytes == nil ? 10:6)
        r.httpMethod = method ?? (bytes != nil ? "PUT":body == nil ? "GET":"POST")
        if !token.isEmpty { r.setValue("Bearer "+token,forHTTPHeaderField:"Authorization") }
        if let bytes {
            guard !bytes.isEmpty, bytes.count <= 8 * 1024 * 1024 else { throw Problem("broadcast") }
            r.httpBody = bytes
            r.setValue("application/octet-stream",forHTTPHeaderField:"Content-Type")
        } else if let body {
            r.httpBody = try JSONSerialization.data(withJSONObject:body)
            r.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        guard let json = try await MediaHTTP.json(r,limit:2_000_000,using:transport) as? JSONObject else { throw Problem("link") }
        return json
    }
    func health() async throws -> Int {
        let start = Date()
        let reply = try await send("/device-health")
        guard reply.field("service") == "atta-lan", reply.number("protocol") == 1, reply["linked"] as? Bool == true else { throw Problem("link") }
        return max(1, Int(-start.timeIntervalSinceNow * 1000))
    }
}

enum LinkedCatalogue {
    static func normalized(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.lowercased().split(whereSeparator:\.isWhitespace).joined(separator:" ")
    }
    static func key(_ item: Channel) -> String {
        fingerprint(item.kind.rawValue + "\n" + normalized(item.title))
    }
    static func index(_ items: [Channel]) -> [String:Channel] {
        var unique = [String:Channel](), conflicts = Set<String>()
        for item in items {
            let id = key(item)
            if unique.updateValue(item,forKey:id) != nil { conflicts.insert(id) }
        }
        for id in conflicts { unique.removeValue(forKey:id) }
        return unique
    }
    static func outgoing(_ lookup: [String:Channel], library: Library) -> [JSONObject] {
        let byID = Dictionary(lookup.map { ($0.value.id,$0.key) },uniquingKeysWith:{ first,_ in first })
        let changed = library.history.sorted { $0.value.touched > $1.value.touched }.map(\.key)
        var output = [JSONObject]()
        for id in changed + library.starred.filter({ library.history[$0] == nil }) {
            guard let name = byID[id], let item = lookup[name] else { continue }
            let p = library.history[id]
            output.append(["key":name,"kind":item.kind.rawValue,"favorite":library.starred.contains(id),
                           "position":max(0,min(604800,p?.seconds ?? 0)),"duration":max(0,min(604800,p?.duration ?? 0)),
                           "watched":p?.completed ?? false,"updated":Int((p?.touched.timeIntervalSince1970 ?? 0)*1000)])
            if output.count == 5000 { break }
        }
        return output
    }
    static func merge(_ rows: [JSONObject], lookup: [String:Channel], into old: Library, now: Date = Date()) throws -> (Library,Int) {
        guard rows.count <= 5000 else { throw Problem("link") }
        var seen = Set<String>(), merged = old, matched = 0
        for row in rows {
            let key = row.field("key")
            guard seen.insert(key).inserted else { throw Problem("link") }
            guard let item = lookup[key], item.kind.rawValue == row.field("kind") else { continue }
            matched += 1
            if row["favorite"] as? Bool == true { merged.starred.insert(item.id) }
            guard item.kind == .movie || item.kind == .episode, let ms = row.number("updated"), ms > 0 else { continue }
            let stamp = Date(timeIntervalSince1970:Double(ms)/1000)
            guard stamp <= now.addingTimeInterval(300), stamp > (old.history[item.id]?.touched ?? .distantPast) else { continue }
            let pos = (row["position"] as? NSNumber)?.doubleValue ?? 0
            let duration = (row["duration"] as? NSNumber)?.doubleValue ?? 0
            let watched = row["watched"] as? Bool == true
            guard pos.isFinite,duration.isFinite,(0...604800).contains(pos),(0...604800).contains(duration) else { throw Problem("link") }
            if watched || pos > 0 || duration > 0 {
                merged.history[item.id] = ResumePoint(seconds:pos,duration:duration,touched:stamp,watched:watched)
            }
        }
        merged.link?.synced = now
        return (merged,matched)
    }
}
extension Channel {
    var fromHub: Bool { url.scheme == "http" && NetworkCode.localIP(url.host ?? "") && url.path.hasPrefix("/media/") }
}

@MainActor
extension Session {
    func pair(_ code: NetworkCode, source: UUID, label: String) async throws {
        guard library.link == nil, library.collections.contains(where: { $0.id == source }) else { throw Problem("link") }
        let scope = mediaScope
        let connection = try await DesktopLink.pair(code,source:source,name:label)
        guard libraryAvailable, scope == mediaScope, library.link == nil else {
            _ = try? await connection.send("/link",method:"DELETE")
            throw Problem("link")
        }
        var data = library
        data.link = connection
        do { try await save(data) } catch {
            _ = try? await connection.send("/link",method:"DELETE")
            throw error
        }
    }

    func disconnectDesktop() async throws {
        guard let connection = library.link else { return }
        _ = try? await connection.send("/link",method:"DELETE")
        guard library.link == connection else { return }
        var data = library
        data.link = nil
        try await save(data)
    }
    func syncDesktop() async throws -> Int {
        guard let connection = library.link, let source = library.collections.first(where:{ $0.id == connection.source }) else { throw Problem("link") }
        let lib = library
        let index = await Task.detached(priority:.utility) { LinkedCatalogue.index(source.items) }.value
        let items = LinkedCatalogue.outgoing(index,library:lib)
        let reply = try await connection.send("/sync",body:["items":items])
        guard library.link == connection, library.collections.first(where:{ $0.id == connection.source })?.updated == source.updated,
              let incoming = reply["items"] as? [JSONObject] else { throw Problem("link") }
        let (data,count) = try LinkedCatalogue.merge(incoming,lookup:index,into:library)
        try await save(data)
        return count
    }
}
