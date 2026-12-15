import XCTest
@testable import AttaPlayer

final class MobileTrustTests:XCTestCase {
    func testPreviewDescriptionIsNotInferredFromTitleOrLookalikeURL() {
        let movie = Channel(title:"Beyond Orbit",url:URL(string:"https://attaiptv.com/samples/orbit.mp4")!)
        let other = Channel(title:movie.title,url:URL(string:"https://example.org/samples/orbit.mp4")!)
        let altered = Channel(title:movie.title,url:URL(string:"https://attaiptv.com/samples/orbit.mp4?test=1")!)
        XCTAssertTrue(WorkQuery(movie,arabic:true).summary.contains("فضاء"))
        XCTAssertTrue(WorkQuery(movie).summary.contains("astronaut"))
        XCTAssertNil(PreviewFacts.summary(other,ar:false))
        XCTAssertNil(PreviewFacts.summary(altered,ar:true))
    }
    func testSampleAnswerRemainsUsefulWithoutAGenerativeModel() async throws {
        let movie = Channel(title:"Blue North",url:URL(string:"https://attaiptv.com/samples/ocean.mp4")!)
        let prompt = PreparedQuestion(query:WorkQuery(movie,arabic:true),user:"اوصف المشهد",web:nil,ar:true,spoilers:false,excerpts:[])
        let result = try await AssistantEngine.shared.run(scope:UUID().uuidString,settings:WatchSettings(),
                                data:prompt.evidence,localSummary:prompt.fallback) { route,_ in
            XCTAssertEqual(route,.local)
            throw Problem("ai")
        }
        XCTAssertTrue(result.fallback)
        XCTAssertTrue(result.answer.contains("حوت"))
        XCTAssertEqual(result.provider,.local)
        XCTAssertFalse(result.answer.contains("https://"))
    }
    private func account(_ count:Int,limit:Int=1,status:String="Active") throws -> ProviderSummary {
        try ProviderSummary(["user_info":["auth":1,"status":status,"active_cons":count,"max_connections":limit] as JSONObject])
    }
    @MainActor func testOnlyConnectAfterRelease()async throws {
        var counts = [1,1,0]
        var waited = 0
        let gate = await AdmissionGate.wait(check:{try self.account(counts.removeFirst())},pause:{waited += 1})
        XCTAssertEqual(gate,.available)
        XCTAssertEqual(waited,2)
        XCTAssertTrue(counts.isEmpty)
        let second = await AdmissionGate.wait(check:{try self.account(1,limit:2)},pause:{XCTFail()})
        XCTAssertEqual(second,.available)
    }
    @MainActor func testBusyAndDeniedNeverOpenAStream()async {
        var requests = 0
        let high = await AdmissionGate.wait(check:{requests += 1;return try self.account(1)},pause:{})
        XCTAssertEqual(high,.busy)
        XCTAssertEqual(requests,6)
        let disabled = await AdmissionGate.wait(check:{try self.account(0,status:"Disabled")},pause:{XCTFail()})
        XCTAssertEqual(disabled,.denied)
        let denied = await AdmissionGate.wait(check:{throw Problem("provider_denied")},pause:{XCTFail()})
        XCTAssertEqual(denied,.denied)
        let unknown = await AdmissionGate.wait(check:{throw URLError(.timedOut)},pause:{XCTFail()})
        XCTAssertEqual(unknown,.unknown)
    }
    @MainActor func testNoRetryAfterCancellationOrUncertainRelease()async {
        let cancelled = await AdmissionGate.wait(check:{try self.account(1)},pause:{throw CancellationError()})
        XCTAssertEqual(cancelled,.cancelled)
        var round = 0
        let failure = await AdmissionGate.wait(check:{
            round += 1
            if round > 1 { throw URLError(.timedOut) }
            return try self.account(1)
        },pause:{})
        XCTAssertEqual(failure,.busy)
        XCTAssertEqual(round,2)
    }
    func testSanitizedExcerpt() {
        let text = "تجربة\nonly https://example.invalid/video?token=test a@b.invalid 123456789 token=hidden"
        let output = AssistantReport.excerpt(text)
        XCTAssertEqual(output,"تجربة only [redacted] [redacted] [redacted] [redacted]")
        XCTAssertEqual(AssistantReport.excerpt(output),output)
        XCTAssertEqual(AssistantReport.excerpt(String(repeating:"🙂",count:930)).unicodeScalars.count,900)
        XCTAssertEqual(AssistantReport.excerpt(" \n\t "), "")
        XCTAssertEqual(ReportReason.allCases.count,6)
    }
    func testTVOnlyAcceptsOneUseLANMedia()throws {
        let key = String(repeating:"L",count:43),pin = String(repeating:"3",count:64)
        let base = "http://192.168.20.2:43000",entry = base+"/#"+key
        let viewer = try TVInvitation.validate(entry,expires:.distantFuture)
        XCTAssertThrowsError(try TVInvitation.validate(entry,expires:.distantPast))
        XCTAssertThrowsError(try TVInvitation.validate("atta://link?v=1&host=192.168.20.2&port=43001&pin=\(pin)&ticket=\(key)",expires:nil))
        XCTAssertThrowsError(try TVInvitation.validate("https://example.org/live.m3u8",expires:nil))
        let address = base+"/media/"+key+"/index.m3u8"
        XCTAssertEqual(try viewer.mediaURL(address).absoluteString,address)
        for url in [address+"?a=1",address+"#hi",address.replacingOccurrences(of:"43000",with:"43001"),
                    address.replacingOccurrences(of:"20.2",with:"20.3"),base+"/live/playlist.m3u8"] {
            XCTAssertThrowsError(try viewer.mediaURL(url))
        }
    }
}
