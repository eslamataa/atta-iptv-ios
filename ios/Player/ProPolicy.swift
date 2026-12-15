import Foundation

enum ProFeature: String, CaseIterable, Identifiable {
    case broadcast, handoff, snapshot, record, download, ai
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .broadcast: "airplayvideo"
        case .handoff: "arrow.left.arrow.right"
        case .snapshot: "camera"
        case .record: "record.circle"
        case .download: "arrow.down.circle"
        case .ai: "sparkles"
        }
    }
    func title(_ ar: Bool) -> String {
        switch self {
        case .broadcast: ar ? "مشاركة البث":"Broadcast sharing"
        case .handoff: ar ? "نقل التشغيل":"Playback handoff"
        case .snapshot: ar ? "التقاط الصور":"Screenshots"
        case .record: ar ? "تسجيل الفيديو والصوت":"Video and audio recording"
        case .download: ar ? "التحميل بدون إنترنت":"Offline downloads"
        case .ai: ar ? "ذكاء ATTA":"ATTA AI"
        }
    }
}

// Presentation never grants access. Only the verified, device-bound lease does.
enum ProStatus: Equatable {
    case eligible, link, ended
    static func offer(now:Int, trial:Int?, paid:Int, used:Bool, canTry:Bool?) -> Self {
        guard now > 0 else {return .ended}
        if max(trial ?? 0,paid) > now { return .link }
        if (trial ?? 0) == 0 && paid == 0 && !used && canTry != false { return .eligible }
        return .ended
    }
    static func valid(issued:Int,expires:Int,now:Int,checked:Int,elapsed:Int) -> Bool {
        elapsed >= 0 && now >= issued-300 && now < expires &&
        elapsed < expires-checked && now >= checked+elapsed-300
    }
}

// Local choice is not a login, does not mint access and never contains a refresh token.
struct LibraryOwner:Codable,Equatable {
    let handle: String
    let library: String
    static let guest = Self(handle:"",library:"local-guest-v1")
    var valid: Bool {
        self == Self.guest || (handle.range(of:#"^[a-z0-9][a-z0-9._-]{3,31}$"#,options:.regularExpression) != nil &&
        library.range(of:#"^([A-Fa-f0-9]{64}|[A-Za-z0-9_-]{43})$"#,options:.regularExpression) != nil)
    }
}

struct SignInOptions: Decodable {
    let password, recent, canLink: Bool
    let linked: [String]
}
struct ProQuote: Decodable {
    let trialEligible:Bool
    let scheduled,renewalEnabled:Bool?
    let firstChargeAt:Int?
    func scheduledDebit(now:Int,trial:Int?,paid:Int,store:String?)->Int? {
        guard now>0,paid<=now,store==nil,scheduled==true,renewalEnabled==true,
              let firstChargeAt,firstChargeAt==trial,firstChargeAt>now else {return nil}
        return firstChargeAt
    }
}

// A missing or incompatible introductory offer always hides the purchase.
// The annual price is read from StoreKit. Localized prices use the storefront currency.
enum ApplePurchase: Equatable {
    case introductoryWeek, annual, annualWithoutIntro
    static let terms="atta-pro-apple-annual-3-v2"
    var choice:String { self == .introductoryWeek ? "week":"annual" }
    static func allowed(choice:String?, termInYears:Int, price:Decimal, currency:String,
                        introductory:Bool, eligible:Bool, freeDays:Int?, canSuppress:Bool) -> Self? {
        guard termInYears==1, price>0, !price.isNaN, currency.range(of:"^[A-Z]{3}$",options:.regularExpression) != nil,
              currency != "USD" || price==10 else {return nil}
        switch choice {
        case "week": return introductory && eligible && freeDays==7 ? .introductoryWeek:nil
        case "annual":
            if !introductory || !eligible {return .annual}
            return canSuppress ? .annualWithoutIntro:nil
        default: return nil
        }
    }
}
