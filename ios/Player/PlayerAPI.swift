import Foundation
import CryptoKit
import UIKit

struct License: Codable, Equatable {
    let v: Int
    let iss: String
    let device: String
    let plan: String
    let iat: Int
    let exp: Int
    let until: Int

    private static let key = """
    ATTA_LICENSE_VERIFIER
    """

    @MainActor static func deviceID() throws -> String {
        guard let uuid = UIDevice.current.identifierForVendor?.uuidString, !uuid.hasPrefix("00000000-0000-0000-0000-000000000000") else { throw Problem("device") }
        return fingerprint("ATTA AI IPTV|v1|iOS|" + uuid.lowercased())
    }

    private static func decode64(_ segment: String) throws -> Data {
        var standard = segment.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
        standard += String(repeating:"=", count:(4 - standard.count % 4) % 4)
        guard let data = Data(base64Encoded:standard), !data.isEmpty,
              data.base64EncodedString() == standard, !segment.contains("=") else { throw Problem("license") }
        return data
    }

    static func verified(_ lease: String, device: String, now: Int = Int(Date().timeIntervalSince1970), publicKey: String = key) throws -> License {
        let parts = lease.components(separatedBy:".")
        guard lease.utf8.count <= 2048, parts.count == 2 else { throw Problem("license") }
        let signature = try P256.Signing.ECDSASignature(derRepresentation:decode64(parts[1]))
        let key = try P256.Signing.PublicKey(pemRepresentation:publicKey)
        guard key.isValidSignature(signature, for:Data(parts[0].utf8)) else { throw Problem("license") }
        let payload = try JSONDecoder().decode(License.self, from:decode64(parts[0]))
        guard payload.v == 1, payload.iss == "attaiptv.com", payload.device == device, ["annual","trial"].contains(payload.plan),
              payload.iat > 0, payload.iat <= now + 300, payload.exp > payload.iat,
              payload.exp - payload.iat <= 86400, payload.exp <= payload.until else { throw Problem("license") }
        guard payload.exp > now else { throw Problem("offline") }
        return payload
    }
}

struct LinkedUser: Codable {
    let handle: String
    let library: String
    let refresh: String
    let id: String
    var lease: String
    var seen: Int
    static func stored() throws -> LinkedUser? {
        guard let bytes = try SecureStore.read("linked") else { return nil }
        return try JSONDecoder().decode(Self.self, from:bytes)
    }
    func persist() throws { try SecureStore.write(JSONEncoder().encode(self), "linked") }
    static func clear() throws { try SecureStore.write(nil, "linked") }
}

struct LinkedDevice: Decodable, Identifiable {
    let id, label, platform: String
    let last_seen: Int
}

struct Account: Decodable {
    let handle: String
    let library: String
    let paidUntil: Int
    let trialEnd: Int?
    let devices: [LinkedDevice]
    let now: Int
    let store: String?
    let previousTrial: Bool?
    let pro: ProQuote?
    let signIn: SignInOptions?
    var offer:ProStatus {
        ProStatus.offer(now:now,trial:trialEnd,paid:paidUntil,used:previousTrial == true,canTry:pro?.trialEligible)
    }
}

struct Response: Decodable {
    let account: Account?
    let reference: String?
    let csrf, backup, error: String?
    let id, lease, refresh: String?
    let token, product, storeEnvironment: String?
    let storeChoice, offerTerms, declineSignature, reservation:String?
    let canDeclineIntro:Bool?
    let storeEnabled, canPurchase, accepted, removed, ok: Bool?
    let providers:[String]?
    let authorizationUrl,state,nonce,provider,agreement:String?
    let native,chooseAccount:Bool?
}

actor PlayerAPI {
    private static let origin = "https://attaiptv.com"
    private let session: URLSession
    private var csrf = ""

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 18
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieAcceptPolicy = .always
        session = URLSession(configuration:config, delegate:DirectRequest(), delegateQueue:nil)
    }

    func request(_ action: String, _ body: [String:String]? = nil) async throws -> Response {
        let guest = ["renew","unlink","feedback"].contains(action)
        guard ["me","login","register","recover","logout","ios-link","ios-plan","ios-order","ios-transaction","ios-abandon","remove","delete","renew","unlink","feedback",
            "idp-options","idp-begin","idp-finish","idp-resolve","idp-password","idp-unlink"].contains(action)
        else { throw Problem("request") }
        if body != nil && !guest && csrf.isEmpty { _ = try await request("me") }
        var request = URLRequest(url:URL(string:Self.origin + "/api/?do=" + action)!)
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField:"Content-Type")
            if !guest {
                request.setValue(Self.origin, forHTTPHeaderField:"Origin")
                request.setValue(csrf, forHTTPHeaderField:"X-CSRF-Token")
            }
            request.httpBody = try JSONEncoder().encode(body)
        }
        let bytes: Data, response: URLResponse
        do { (bytes,response) = try await session.data(for:request) }
        catch { throw Problem("offline") }
        guard let http = response as? HTTPURLResponse, http.url == request.url, bytes.count < 65536 else { throw Problem("request") }
        if (500...599).contains(http.statusCode) { throw Problem("service") }
        let reply = try JSONDecoder().decode(Response.self, from:bytes)
        if let token = reply.csrf {
            guard token.range(of:#"^[A-Za-z0-9_-]{43}$"#,options:.regularExpression) != nil else { throw Problem("csrf") }
            csrf = token
        }
        if action == "logout" || action == "delete" || reply.error == "csrf" { csrf = "" }
        if http.statusCode != 200 { throw Problem(reply.error ?? "request") }
        return reply
    }
}
