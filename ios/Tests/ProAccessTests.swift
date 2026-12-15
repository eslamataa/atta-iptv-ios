import Foundation
import XCTest
#if !os(Linux)
@testable import AttaPlayer
#endif

final class ProAccessTests:XCTestCase {
    let r=String(repeating:"a",count:43)
    func testScheduledDebit()throws{
        let raw=#"{"trialEligible":false,"scheduled":true,"renewalEnabled":true,"firstChargeAt":300}"#
        let quote=try JSONDecoder().decode(ProQuote.self,from:Data(raw.utf8))
        XCTAssertEqual(quote.scheduledDebit(now:100,trial:300,paid:0,store:nil),300)
        XCTAssertNil(quote.scheduledDebit(now:100,trial:301,paid:0,store:nil))
        XCTAssertNil(quote.scheduledDebit(now:100,trial:300,paid:0,store:"GooglePlay"))
        XCTAssertNil(quote.scheduledDebit(now:300,trial:300,paid:0,store:nil))
        XCTAssertNil(quote.scheduledDebit(now:100,trial:300,paid:450,store:nil))
        let old=try JSONDecoder().decode(ProQuote.self,from:Data(#"{"trialEligible":true}"#.utf8))
        XCTAssertNil(old.scheduledDebit(now:100,trial:300,paid:0,store:nil))
    }
    func testAppleTiming(){
        func option(_ v:String="week", days:Int?=7, eligible:Bool=true, introduced:Bool=true,
                    allowSuppression:Bool=false, years:Int=1, price:Decimal=10, currency:String="USD")->ApplePurchase?{
            ApplePurchase.allowed(choice:v,termInYears:years,price:price,currency:currency,introductory:introduced,
                                  eligible:eligible,freeDays:days,canSuppress:allowSuppression)
        }
        XCTAssertEqual(option(),.introductoryWeek)
        XCTAssertEqual(option(price:500,currency:"EGP"),.introductoryWeek)
        XCTAssertNil(option("week",days:3))
        XCTAssertNil(option("week",days:14))
        XCTAssertNil(option("week",eligible:false))
        XCTAssertNil(option("week",introduced:false))
        XCTAssertNil(option("week",price:11))
        XCTAssertNil(option("week",years:2))
        XCTAssertNil(option("annual",price:0))
        XCTAssertNil(option("annual"))
        XCTAssertNil(option("monthly"))
        XCTAssertEqual(option("annual",allowSuppression:true),.annualWithoutIntro)
        XCTAssertEqual(option("annual",eligible:false),.annual)
        XCTAssertEqual(option("annual",introduced:false),.annual)
    }
    func testEntitlements(){
        XCTAssertEqual(Set(ProFeature.allCases.map(\.rawValue)),["broadcast","handoff","snapshot","record","download","ai"])
        for f in ProFeature.allCases {
            XCTAssertFalse(f.title(false).isEmpty)
            XCTAssertNotEqual(f.title(false),f.title(true))
        }
        XCTAssertTrue(ProStatus.valid(issued:1000,expires:2000,now:1999,checked:1000,elapsed:999))
        XCTAssertFalse(ProStatus.valid(issued:1000,expires:2000,now:2000,checked:1000,elapsed:1))
        XCTAssertFalse(ProStatus.valid(issued:1000,expires:2000,now:1999,checked:1000,elapsed:1000))
        XCTAssertFalse(ProStatus.valid(issued:1000,expires:2000,now:1000,checked:1000,elapsed:301))
        XCTAssertFalse(ProStatus.valid(issued:1000,expires:2000,now:1100,checked:1000,elapsed:-1))
    }
    func testOffers(){
        XCTAssertEqual(ProStatus.offer(now:100,trial:nil,paid:0,used:false,canTry:true),.eligible)
        XCTAssertEqual(ProStatus.offer(now:100,trial:nil,paid:0,used:true,canTry:true),.ended)
        XCTAssertEqual(ProStatus.offer(now:100,trial:150,paid:0,used:true,canTry:false),.link)
        XCTAssertEqual(ProStatus.offer(now:100,trial:100,paid:0,used:false,canTry:nil),.ended)
        XCTAssertEqual(ProStatus.offer(now:100,trial:99,paid:150,used:true,canTry:false),.link)
        XCTAssertEqual(ProStatus.offer(now:100,trial:nil,paid:100,used:false,canTry:false),.ended)
        XCTAssertEqual(ProStatus.offer(now:100,trial:nil,paid:0,used:false,canTry:false),.ended)
        XCTAssertEqual(ProStatus.offer(now:0,trial:nil,paid:0,used:false,canTry:nil),.ended)
    }
    func testSocialReturns() throws {
        let token=r+r
        let callback="atta-ai-iptv-ios://auth/result#otta="+token
        XCTAssertEqual(SocialWire.capsule(try XCTUnwrap(URL(string:callback))),token)
        for bad in [callback.replacingOccurrences(of:"#",with:"?"),callback+"/",callback+"%20",callback+"?",
                    callback.replacingOccurrences(of:"ios",with:"play"),callback.replacingOccurrences(of:"auth",with:"me@auth"),
                    callback.replacingOccurrences(of:"auth",with:"auth:80"),callback+String(repeating:"x",count:6200)] {
            XCTAssertNil(SocialWire.capsule(try XCTUnwrap(URL(string:bad))))
        }
        XCTAssertTrue(SocialWire.apple(state:"ios.apple."+r,nonce:r))
        XCTAssertFalse(SocialWire.apple(state:"ios.apple."+r,nonce:r+"\n"))
        XCTAssertFalse(SocialWire.apple(state:"web.apple."+r,nonce:r))
        XCTAssertFalse(SocialWire.apple(state:"ios.google."+r,nonce:r))
    }
    func testAuthDestination(){
        let auth="https://accounts.google.com/o/oauth2/v2/auth?client_id=12345-example1.apps.googleusercontent.com&redirect_uri=https%3A%2F%2Fattaiptv.com%2Fapi%2Fsign-in.php&response_type=code&state=ios.google."+r+"&nonce="+r+"&scope=openid&prompt=select_account&code_challenge="+r+"&code_challenge_method=S256"
        XCTAssertNotNil(SocialWire.google(auth))
        for change in [("ios.google","web.google"),("S256","plain"),("https:","http:"),("openid","email"),
                       ("accounts.google.com","accounts.google.com.evil.test"),("attaiptv.com","other.test"),
                       ("code&","token&"),("accounts.","user@accounts."),("ios.google","ios.apple")] {
            XCTAssertNil(SocialWire.google(auth.replacingOccurrences(of:change.0,with:change.1)))
        }
        XCTAssertNil(SocialWire.google(auth+"&prompt=select_account"))
        XCTAssertNil(SocialWire.google(auth+"#extra"))
    }
    func testGitHubDestination(){
        let auth="https://github.com/login/oauth/authorize?client_id=Ov23liLocalDemoTest1&redirect_uri=https%3A%2F%2Fattaiptv.com%2Fapi%2Fsign-in.php&state=ios.github."+r+"&scope=&prompt=select_account&code_challenge="+r+"&code_challenge_method=S256"
        XCTAssertNotNil(SocialWire.web("github",auth))
        XCTAssertNil(SocialWire.web("google",auth))
        for change in [("ios.github","web.github"),("S256","plain"),("https:","http:"),("scope=","scope=repo"),
                       ("github.com","github.com.evil.test"),("attaiptv.com","other.test"),("github.com","user@github.com")] {
            XCTAssertNil(SocialWire.github(auth.replacingOccurrences(of:change.0,with:change.1)))
        }
        XCTAssertNil(SocialWire.github(auth+"&scope="))
        XCTAssertNil(SocialWire.github(auth+"#extra"))
    }
    func testLibraryIsolation(){
        XCTAssertTrue(LibraryOwner.guest.valid)
        XCTAssertTrue(LibraryOwner(handle:"atta.demo",library:r).valid)
        XCTAssertTrue(LibraryOwner(handle:"atta.demo",library:String(repeating:"b",count:64)).valid)
        XCTAssertFalse(LibraryOwner(handle:"anyone",library:LibraryOwner.guest.library).valid)
        XCTAssertFalse(LibraryOwner(handle:"",library:r).valid)
        XCTAssertFalse(LibraryOwner(handle:"../user",library:r).valid)
        XCTAssertFalse(LibraryOwner(handle:"atta.demo",library:"").valid)
    }
}
#if os(Linux)
extension ProAccessTests {
    static var allTests = [
        ("testEntitlements",testEntitlements),("testOffers",testOffers),
        ("testSocialReturns",testSocialReturns),("testAuthDestination",testAuthDestination),
        ("testGitHubDestination",testGitHubDestination),
        ("testLibraryIsolation",testLibraryIsolation),("testAppleTiming",testAppleTiming),
        ("testScheduledDebit",testScheduledDebit)
    ]
}
@main enum PolicyRunner {
    static func main(){XCTMain([testCase(ProAccessTests.allTests)])}
}
#endif
