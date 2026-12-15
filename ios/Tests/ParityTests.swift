import AVFoundation
import Foundation
import XCTest
@testable import AttaPlayer

final class ParityTests:XCTestCase {
    private func movie(_ name:String = "Orbit",_ url:String = "https://example.org/movie/a.mp4") -> Channel {
        Channel(title:name,group:"Movies",url:URL(string:url)!)
    }
    private func show(_ label:String = "قوة الحب / TS",synopsis:String = "") -> Channel {
        Channel(title:label,group:"Talk Show",url:URL(string:"https://example.org")!,
                details:MediaDetails(kind:.series,sourceID:UUID(),locator:"7",synopsis:synopsis))
    }
    func testProfileIsolationAndBackwardsCompatibility() throws {
        var lib = try JSONDecoder().decode(Library.self,from:Data(#"{"collections":[],"starred":[],"history":{}}"#.utf8))
        let entry = movie()
        let source = CollectionItem(name:"Test",remote:nil,items:[entry])
        lib.collections = [source];lib.starred.insert(entry.id);lib.activeSource = source.id
        lib.history[entry.id] = ResumePoint(seconds:180,duration:1500,touched:Date())
        var p = WatchSettings();p.aiMode = "auto";p.speed = 1.5
        lib.preferences = p
        try lib.addViewer("Two",defaultName:"One")
        let first = try XCTUnwrap(lib.profiles?.first?.id)
        XCTAssertTrue(lib.starred.isEmpty)
        XCTAssertTrue(lib.history.isEmpty)
        XCTAssertEqual(lib.settings.speed,1)
        XCTAssertNil(lib.link)
        XCTAssertThrowsError(try lib.addViewer("two",defaultName:"One"))
        var loaded = try JSONDecoder().decode(Library.self,from:JSONEncoder().encode(lib))
        try loaded.selectProfile(first)
        XCTAssertEqual(loaded.starred,[entry.id])
        XCTAssertEqual(loaded.history[entry.id]?.seek,180)
        XCTAssertEqual(loaded.settings.speed,1.5)
        XCTAssertEqual(loaded.activeSource,source.id)
        loaded.collections = [];loaded.clean()
        XCTAssertTrue(loaded.starred.isEmpty)
        XCTAssertTrue(loaded.profiles?.allSatisfy { $0.history.isEmpty } == true)
        XCTAssertNil(loaded.activeSource)
    }
    func testWatchedAndTime() {
        XCTAssertEqual(ResumePoint(seconds:959,duration:1000,touched:Date()).seek,0)
        XCTAssertTrue(ResumePoint(seconds:0,duration:0,touched:Date(),watched:true).completed)
        XCTAssertEqual(ResumePoint(seconds:359,duration:3600,touched:Date()).seek,359)
        XCTAssertEqual(TimeLabel.clock(3673.1),"1:01:13")
        XCTAssertEqual(TimeLabel.clock(.nan),"00:00")
        XCTAssertEqual(TimeLabel.isolated("12:44"),"\u{2066}12:44\u{2069}")
    }
    func testProviderOriginCredentialsAndEpisodeIDs() throws {
        XCTAssertThrowsError(try ProviderSource(address:"http://example.org",username:"a",password:"b"))
        XCTAssertThrowsError(try ProviderSource(address:"https://example.org/api?x=1",username:"a",password:"b"))
        let s = try ProviderSource(address:"https://example.org:443",username:"a+b",password:"t &/#")
        let id = UUID()
        let channel = try XCTUnwrap(s.entry(["stream_id":17,"name":"News"],source:id,kind:.live,group:"TV"))
        XCTAssertEqual(channel.url.absoluteString,s.root.absoluteString)
        XCTAssertFalse(channel.id.contains("a+b"))
        let url = try s.mediaURL(for:XCTUnwrap(channel.details))
        XCTAssertEqual(url.absoluteString,"https://example.org:443/live/a%2Bb/t%20%26%2F%23/17.m3u8")
        XCTAssertTrue(try s.endpoint("get_live_streams").absoluteString.contains("a%2Bb"))
        XCTAssertNil(s.entry(["stream_id":"8/.." as String],source:id,kind:.live,group:""))
        let series = try XCTUnwrap(s.entry(["series_id":4,"name":"Example"],source:id,kind:.series,group:"TV"))
        XCTAssertThrowsError(try s.mediaURL(for:XCTUnwrap(series.details)))
        let episode = try XCTUnwrap(s.entry(["id":18,"title":"New","episode_num":5],source:id,kind:.episode,group:"TV",parent:series,season:2,index:1))
        XCTAssertEqual(episode.details?.number,5)
        XCTAssertNotNil(HandoffIdentity.key(episode))
        XCTAssertEqual(episode.details?.parentID,series.id)
    }
    func testActiveConnectionCountAndExpiration() throws {
        let data:JSONObject = ["user_info":["auth":1,"status":"Active","active_cons":"1","max_connections":1,"current_ip":"192.168.40.3"] as JSONObject]
        let info = try ProviderSummary(data)
        XCTAssertTrue(info.busy);XCTAssertTrue(info.playable)
        XCTAssertEqual(info.reportedIP,"192.168.40.3")
        XCTAssertThrowsError(try ProviderSummary(["user_info":["auth":0]]))
        XCTAssertFalse(try ProviderSummary(["user_info":["auth":1,"exp_date":2]]).playable)
    }
    func testStrictPairingAndViewerCode() throws {
        let ticket = String(repeating:"a",count:43),pin = String(repeating:"0",count:64)
        let base = "atta://link?v=1&host=192.168.66.22&port=3051&pin="+pin+"&ticket="+ticket
        let pair = try NetworkCode.parse(base)
        XCTAssertEqual(pair,.pair(host:"192.168.66.22",port:3051,pin:pin,ticket:ticket))
        XCTAssertThrowsError(try NetworkCode.parse(base+"&pin="+pin))
        for addr in ["127.0.0.1","10.1.01.1","8.8.8.8","169.254.169.254","172.32.0.1","0.0.0.0","192.168.66.22.example.org"] {
            XCTAssertThrowsError(try NetworkCode.parse(base.replacingOccurrences(of:"192.168.66.22",with:addr)))
        }
        let url = "http://10.5.2.1:35032/#"+ticket
        let code = try NetworkCode.parse(url)
        XCTAssertNoThrow(try code.mediaURL("http://10.5.2.1:35032/media/"+ticket+"/index.m3u8"))
        XCTAssertThrowsError(try code.mediaURL("http://10.5.2.2:35032/media/"+ticket+"/index.m3u8"))
        XCTAssertThrowsError(try code.mediaURL("http://10.5.2.1:35032/media/"+ticket+"/index.m3u8?key=x"))
        XCTAssertThrowsError(try code.mediaURL("http://10.5.2.1:35032/other"))
        XCTAssertThrowsError(try NetworkCode.parse("https://example.org/#"+ticket))
        let link = DesktopLink(host:"10.5.2.1",port:3020,pin:pin,source:UUID())
        XCTAssertNoThrow(try BroadcastTransport.invitation(url,link:link))
        XCTAssertThrowsError(try BroadcastTransport.invitation(url.replacingOccurrences(of:"10.5.2.1",with:"10.5.2.3"),link:link))
        XCTAssertNoThrow(try BroadcastTransport.acknowledge(["ok":true,"seq":2,"replayed":true],sequence:1))
        XCTAssertThrowsError(try BroadcastTransport.acknowledge(["ok":true,"seq":5],sequence:1))
    }
    func testUnambiguousSyncAndHandoff() throws {
        let a = movie(),b = movie(" Orbit  ","https://example.com/b.mp4")
        XCTAssertTrue(LinkedCatalogue.index([a,b]).isEmpty)
        XCTAssertNil(HandoffIdentity.resolve(LinkedCatalogue.key(a),in:[a,b],kind:"movie"))
        let lookup = LinkedCatalogue.index([a])
        var library = Library()
        library.collections = [CollectionItem(name:"A",remote:nil,items:[a])]
        let now = Date(timeIntervalSince1970:15000)
        let row:JSONObject = ["kind":"movie","key":LinkedCatalogue.key(a),"favorite":true,"updated":12000000,"position":187.5,"duration":1440,"watched":false]
        let (merged,count) = try LinkedCatalogue.merge([row],lookup:lookup,into:library,now:now)
        XCTAssertEqual(count,1);XCTAssertEqual(merged.history[a.id]?.seek,187.5)
        XCTAssertTrue(merged.starred.contains(a.id))
        let raw = try JSONSerialization.data(withJSONObject:LinkedCatalogue.outgoing(lookup,library:merged))
        XCTAssertFalse(String(decoding:raw,as:UTF8.self).contains("example.org"))
        XCTAssertThrowsError(try LinkedCatalogue.merge([row,row],lookup:lookup,into:library,now:now))
    }
    func testTitleSelectionAndSafety() {
        XCTAssertEqual(PublicText.title("قوة الحب / TS [1080p]"),"قوة الحب")
        XCTAssertEqual(PublicText.title("1917"),"1917")
        XCTAssertEqual(MediaSearch.normalize("قُــوّة الحُبّ ٥"),"قوه الحب 5")
        let a = show(),b = movie("Another")
        XCTAssertEqual(MediaSearch.search([a,b],PublicText.userTitle("عايز مسلسل قوة الحب")).map(\.id),[a.id])
        XCTAssertFalse(PublicText.clean("https://example.org/stream user=toy password=toy").contains("toy"))
        XCTAssertNil(ResearchLink.checked("IMDb","https://www.imdb.com.evil.example/title/tt1234567/"))
        XCTAssertNil(ResearchLink.checked("IMDb","https://www.imdb.com/title/tt1234567/?user=sample"))
        XCTAssertNotNil(ResearchLink.checked("IMDb","https://www.imdb.com/title/tt1234567/reviews/"))
    }
    func testEditionAndYearCollision() {
        let q = WorkQuery(show(synopsis:"The Power of Love يحصل المتسابقين على الجائزة الأسبوعية أو يغادرون المنزل"))
        XCTAssertTrue(q.arabicEdition)
        let other = WorkChoice(id:"Q411",kind:.series,title:"قوة الحب",year:2026)
        XCTAssertEqual(other.score(q),-1)
        let without = WorkQuery(show())
        XCTAssertFalse(without.arabicEdition)
        let a = WorkChoice(id:"Q1221",kind:.series,title:"قوة الحب",year:2025)
        XCTAssertEqual(WorkChoice.rank([a,other],for:without).count,2)
        let wanted = WorkQuery(show("قوة الحب (2025)"))
        XCTAssertEqual(WorkChoice.rank([a,other],for:wanted).map(\.id),["Q1221"])
        XCTAssertEqual(TitleResearch.reception("Intro\n== Reception ==\nPositive reviews.\n== Episodes ==\nSecret"),"Positive reviews.")
    }
    func testDialogueParsingAndSeeking() throws {
        let raw = "WEBVTT\n\n00:00:01.000 --> 00:00:02.400\n<i>أهلاً</i> بالعالم\n\n00:04.000 --> 00:06.750 align:start\nAn orbit\n"
        let rows = try Dialogue.parse(raw)
        XCTAssertEqual(rows.count,2)
        XCTAssertEqual(Dialogue.at(1.9,cues:rows)?.text,"أهلاً بالعالم")
        XCTAssertEqual(Dialogue.at(5,cues:rows)?.start,4)
        XCTAssertNil(Dialogue.at(3,cues:rows))
        XCTAssertEqual(Dialogue.results("اهلا",cues:rows).first?.start,1)
        XCTAssertThrowsError(try Dialogue.parse("00:00:07,000 --> 00:00:01,000\nwrong"))
    }
    func testEndpointPinningAndChoice() throws {
        var settings = WatchSettings()
        settings.aiMode = "auto";settings.aiAllowed = ["openrouter","groq"]
        XCTAssertEqual(ModelRoute.order(for:settings),[.groq,.openrouter,.local])
        settings.aiOrder = "free"
        XCTAssertEqual(ModelRoute.order(for:settings),[.openrouter,.local])
        for target in ModelRoute.cloud {
            let key = "synthetic-testing-only"
            let r = try target.request(key:key,model:target.defaultModel,prompt:"test")
            XCTAssertEqual(r.url?.scheme,"https")
            XCTAssertFalse(r.url!.absoluteString.contains(key))
            XCTAssertFalse(String(decoding:r.httpBody!,as:UTF8.self).contains(key))
            XCTAssertThrowsError(try target.request(key:key,model:"https://example.net",prompt:""))
        }
        XCTAssertFalse(ModelRoute.openrouter.valid("other/premium"))
        XCTAssertThrowsError(try ModelRoute.openai.parse(["output":[["role":"assistant","type":"message","content":[["type":"refusal"]]] as JSONObject]]))
        XCTAssertEqual(try ModelRoute.groq.parse(["choices":[["finish_reason":"stop","message":["content":"Yes"]] as JSONObject]]),"Yes")
    }
    func testFallbackAndRefusals() async throws {
        var config = WatchSettings()
        config.aiMode = "auto";config.aiAllowed = ["groq","openrouter"]
        let service = AssistantEngine()
        let result = try await service.run(scope:"one",settings:config,data:["title":"A"],localSummary:"limited") { target,_ in
            if target == .groq { throw Problem("rate") }
            return "success"
        }
        XCTAssertEqual(result.attempts,["groq","openrouter"])
        XCTAssertEqual(result.provider,.openrouter)
        let next = try await service.run(scope:"one",settings:config,data:[:],localSummary:"") { _,_ in "ok" }
        XCTAssertEqual(next.attempts,["openrouter"])
        do {
            _ = try await service.run(scope:"two",settings:config,data:[:],localSummary:"") { route,_ in
                if route == .groq { throw Problem("refused") }
                return "wrong"
            }
            XCTFail("A refusal must not cause a provider retry.")
        } catch let problem as Problem { XCTAssertEqual(problem.code,"refused") }
        config.aiMode = "local"
        let local = try await service.run(scope:"three",settings:config,data:[:],localSummary:"local only") { _,_ in throw Problem("ai") }
        XCTAssertTrue(local.fallback)
        XCTAssertEqual(local.answer,"local only")
    }
    func testAssetRestrictions() {
        XCTAssertTrue(AssetRights.download(movie("clip","https://attaiptv.com/samples/match.mp4")))
        XCTAssertFalse(AssetRights.download(movie("clip","https://attaiptv.com/samples/not-authorized.mp4")))
        XCTAssertFalse(AssetRights.download(movie("clip","https://attaiptv.com/samples/match.mp4?access=0")))
        XCTAssertFalse(AssetRights.download(movie()))
    }
}
