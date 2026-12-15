import Foundation

// The callback is an opaque, encrypted, one-use response. The ATTA session and
// anti-CSRF proof remain in the app, separate from the system browser.
enum SocialWire {
    static let methods=["apple","google","github"]
    static func title(_ method:String) -> String {
        switch method {
        case "apple": return "Apple"
        case "google": return "Google"
        case "github": return "GitHub"
        default: return "ATTA"
        }
    }
    static let agreement="atta-membership-v2"
    static let callbackScheme="atta-ai-iptv-ios"
    private static let random=#"^[A-Za-z0-9_-]{43}\z"#
    static func apple(state:String,nonce:String) -> Bool {
        state.range(of:#"^ios\.apple\.[A-Za-z0-9_-]{43}\z"#,options:.regularExpression) != nil &&
        nonce.range(of:random,options:.regularExpression) != nil
    }
    static func web(_ method:String,_ text:String) -> URL? {
        switch method {
        case "google": return google(text)
        case "github": return github(text)
        default: return nil
        }
    }
    static func github(_ text:String) -> URL? {
        guard text.utf8.count<=4096,text.hasPrefix("https://github.com/login/oauth/authorize?"),
              let u=URLComponents(string:text),u.scheme=="https",u.host=="github.com",
              u.percentEncodedPath=="/login/oauth/authorize",u.port==nil,u.user==nil,u.password==nil,
              u.fragment==nil,let items=u.queryItems,items.count==7 else {return nil}
        var fields:[String:String]=[:]
        for item in items {
            guard let value=item.value,fields[item.name]==nil else {return nil}
            fields[item.name]=value
        }
        guard fields["scope"]=="",fields["prompt"]=="select_account",
              fields["client_id"]?.range(of:#"^[a-zA-Z0-9_]{16,42}\z"#,options:.regularExpression) != nil,
              fields["redirect_uri"]=="https://attaiptv.com/api/sign-in.php",
              fields["state"]?.range(of:#"^ios\.github\.[A-Za-z0-9_-]{43}\z"#,options:.regularExpression) != nil,
              fields["code_challenge_method"]=="S256",
              fields["code_challenge"]?.range(of:random,options:.regularExpression) != nil else {return nil}
        return u.url
    }
    static func google(_ text:String) -> URL? {
        guard text.utf8.count<=4096,text.hasPrefix("https://accounts.google.com/o/oauth2/v2/auth?"),
              let url=URLComponents(string:text),url.scheme=="https",url.host=="accounts.google.com",
              url.percentEncodedPath=="/o/oauth2/v2/auth",url.port==nil,url.user==nil,url.password==nil,url.fragment==nil,
              let items=url.queryItems else {return nil}
        var fields:[String:String]=[:]
        for entry in items {
            guard let value=entry.value,fields[entry.name]==nil else {return nil}
            fields[entry.name]=value
        }
        guard fields.count==9, fields["scope"]=="openid",fields["prompt"]=="select_account",
              fields["client_id"]?.range(of:#"^[0-9]{4,24}-[a-z0-9_-]{8,100}\.apps\.googleusercontent\.com\z"#,options:.regularExpression) != nil,
              fields["redirect_uri"]=="https://attaiptv.com/api/sign-in.php",fields["response_type"]=="code",
              fields["state"]?.range(of:#"^ios\.google\.[A-Za-z0-9_-]{43}\z"#,options:.regularExpression) != nil,
              fields["nonce"]?.range(of:random,options:.regularExpression) != nil,
              fields["code_challenge_method"]=="S256",
              fields["code_challenge"]?.range(of:random,options:.regularExpression) != nil else {return nil}
        return url.url
    }
    static func capsule(_ url:URL) -> String? {
        let marker=callbackScheme+"://auth/result#otta="
        let raw=url.absoluteString
        guard raw.utf8.count<=6200,raw.hasPrefix(marker) else {return nil}
        let value=String(raw.dropFirst(marker.count))
        guard value.range(of:#"^[A-Za-z0-9_-]{60,6144}\z"#,options:.regularExpression) != nil else {return nil}
        return value
    }
}
