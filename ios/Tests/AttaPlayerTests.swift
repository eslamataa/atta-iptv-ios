import AVFoundation
import CryptoKit
import StoreKit
import XCTest
@testable import AttaPlayer

final class AttaPlayerTests: XCTestCase {
    func testStoreChannelsRemainIsolated() throws {
        let id = "com.attaproductlabs.iptv.ios"
        XCTAssertTrue(StoreChannel.production.accepts(.production, bundleID:id))
        XCTAssertTrue(StoreChannel.sandbox.accepts(.sandbox, bundleID:id))
        XCTAssertFalse(StoreChannel.production.accepts(.sandbox, bundleID:id))
        XCTAssertFalse(StoreChannel.sandbox.accepts(.production, bundleID:id))
        XCTAssertFalse(StoreChannel.production.accepts(.xcode, bundleID:id))
        XCTAssertFalse(StoreChannel.sandbox.accepts(.xcode, bundleID:id))
        XCTAssertFalse(StoreChannel.production.accepts(.production, bundleID:"org.example.invalid"))
        XCTAssertNil(StoreChannel(rawValue:"development"))
    }
    func testArtworkRules() throws {
        let body = """
        #EXTM3U
        #EXTINF:6 tvg-logo="picture.jpg",Local
        https://media.example.org/one.mp4
        #EXTINF:6 tvg-logo="https://media.example.org/art.jpg",Same video host
        https://media.example.org/two.mp4
        #EXTINF:6 tvg-logo="https://other.example.org/stat.png",Unrelated host
        https://media.example.org/three.mp4
        #EXTINF:6 tvg-logo="http://media.example.org/logo.png",Insecure
        https://media.example.org/four.mp4
        #EXTINF:6 tvg-logo="https://media.example.org:4321/logo.png",Different port
        https://media.example.org/five.mp4
        """
        let items = try Playlist.parse(Data(body.utf8),name:"Test",base:URL(string:"https://example.org/list.m3u"))
        XCTAssertEqual(items.count,5)
        XCTAssertEqual(items[0].logo?.absoluteString,"https://example.org/picture.jpg")
        XCTAssertEqual(items[1].logo?.absoluteString,"https://media.example.org/art.jpg")
        XCTAssertNil(items[2].logo)
        XCTAssertNil(items[3].logo)
        XCTAssertNil(items[4].logo)
        XCTAssertNil(FetchCover.decode(Data("not a picture".utf8)))
    }
    func testReadArabicAndEnglish() throws {
        let body = "\u{feff}#EXTM3U\r\n#EXTINF:-1 group-title=\"رياضة, عالمية\",مباراة اليوم\r\nhttps://example.org/1.m3u8\r\n#EXTINF:3,Series, part two\nhttps://example.org/2.mp4\n"
        let items = try Playlist.parse(Data(body.utf8),name:"TV")
        XCTAssertEqual(items.count,2)
        XCTAssertEqual(items[0].title,"مباراة اليوم")
        XCTAssertEqual(items[0].group,"رياضة, عالمية")
        XCTAssertEqual(items[1].title,"Series, part two")
    }

    func testRejectInvalidUrlsAndDedupe() throws {
        let body = "#EXTM3U\n#EXTINF:1,First\nhttps://example.org/one\nhttps://example.org/one\nhttp://example.org/2\nfile:///fake\n"
        let list = try Playlist.parse(Data(body.utf8),name:"Sample")
        XCTAssertEqual(list.count,1)
        for url in ["http://example.org/","file:///bad","about:test","data:hello","//example.org/x","https://person@example.org","https://example.org/a|header","https://example.org/a\nb"] {
            XCTAssertNil(Playlist.secureURL(url))
        }
    }

    func testRelativeRemoteAndHLS() throws {
        let link = URL(string:"https://example.org/folder/playlist")!
        let input = Data("#EXTM3U\n#EXTINF:-1,Item\nmedia/test.m3u8".utf8)
        XCTAssertEqual(try Playlist.parse(input,name:"List",base:link)[0].url.absoluteString,"https://example.org/folder/media/test.m3u8")
        let hls = Data("#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXTINF:5,\nhttps://example.org/001.ts\n".utf8)
        XCTAssertEqual(try Playlist.parse(hls,name:"Live",base:link).first?.url,link)
        XCTAssertThrowsError(try Playlist.parse(hls,name:"Local"))
        XCTAssertThrowsError(try Playlist.parse(Data("<html>blocked</html>".utf8),name:"Bad",base:link))
    }

    func testBoundsAndText() {
        XCTAssertThrowsError(try Playlist.parse(Data(repeating:42,count:Playlist.maxBytes+1),name:"Huge"))
        XCTAssertThrowsError(try Playlist.parse(Data([0,0,254]),name:"Bad"))
        let item = Channel(title:String(repeating:"A",count:999),url:Channel.demo.url)
        XCTAssertEqual(item.title.count,180)
        XCTAssertEqual(item.id.count,64)
        XCTAssertFalse(item.id.contains("https"))
    }

    func testWatchProgress() {
        var point = ResumePoint(seconds:414,duration:1200,touched:Date())
        XCTAssertEqual(point.seek,414)
        point.seconds = 1199; XCTAssertEqual(point.seek,0)
        point.duration = .infinity; XCTAssertEqual(point.seek,0)
        point.seconds = .nan; XCTAssertEqual(point.seek,0)
    }

    func testCleanupAfterRemoval() {
        var library = Library()
        library.collections = [CollectionItem(name:"A",remote:nil,items:[.demo]), CollectionItem(name:"B",remote:nil,items:[.demo])]
        library.starred = [Channel.demo.id,"gone"]
        library.history["gone"] = ResumePoint(seconds:2,duration:5,touched:Date())
        library.clean()
        XCTAssertEqual(library.channels.count,1)
        XCTAssertTrue(library.history.isEmpty)
        XCTAssertEqual(library.starred,[Channel.demo.id])
        library.collections = []; library.clean()
        XCTAssertTrue(library.starred.isEmpty)
    }

    func testEncryptedLibraryIsolationAndRemoval() async throws {
        let first = LibraryStorage(owner:UUID().uuidString), other = LibraryStorage(owner:UUID().uuidString)
        var library = Library()
        library.collections = [CollectionItem(name:"Example",remote:nil,items:[.demo])]
        try await first.write(library)
        let restored = try await first.read(), isolated = try await other.read()
        XCTAssertEqual(restored.channels,[.demo])
        XCTAssertTrue(isolated.collections.isEmpty)
        try await first.erase()
        let removed = try await first.read()
        XCTAssertTrue(removed.collections.isEmpty)
    }

    func testSignatureTimeAndDevice() throws {
        let key = P256.Signing.PrivateKey()
        let pub = key.publicKey.pemRepresentation
        let device = fingerprint("simulator")
        let make: (String,Int,String) throws -> String = { plan,end, issuer in
            let claims = License(v:1, iss:issuer, device:device, plan:plan, iat:10000, exp:end, until:614800)
            let payload = try JSONEncoder().encode(claims).base64url
            let signature = try key.signature(for:Data(payload.utf8)).derRepresentation.base64url
            return payload+"."+signature
        }
        let lease = try make("trial",96400,"attaiptv.com")
        let grant = try License.verified(lease,device:device,now:10100,publicKey:pub)
        XCTAssertEqual(grant.until-grant.iat,7*86400)
        XCTAssertThrowsError(try License.verified(lease,device:"wrong",now:10100,publicKey:pub))
        XCTAssertThrowsError(try License.verified(lease,device:device,now:10100))
        XCTAssertThrowsError(try License.verified(lease,device:device,now:96400,publicKey:pub))
        XCTAssertThrowsError(try License.verified(lease,device:device,now:5000,publicKey:pub))
        XCTAssertThrowsError(try License.verified(lease+"x",device:device,now:10100,publicKey:pub))
        XCTAssertThrowsError(try License.verified(make("trial",96401,"attaiptv.com"),device:device,now:10100,publicKey:pub))
        XCTAssertThrowsError(try License.verified(make("trial",96400,"example.org"),device:device,now:10100,publicKey:pub))
        XCTAssertThrowsError(try License.verified(make("other",96400,"attaiptv.com"),device:device,now:10100,publicKey:pub))
    }

    func testDemoVideoPlaysOverHTTPS() async throws {
        let asset = AVURLAsset(url:Channel.demo.url)
        let ready = try await asset.load(.isPlayable)
        XCTAssertTrue(ready)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds,30,accuracy:0.5)
        let frame = try await AVAssetImageGenerator(asset:asset).image(at:CMTime(seconds:7,preferredTimescale:600)).image
        XCTAssertGreaterThanOrEqual(frame.width,1280)
    }
}

private extension Data {
    var base64url: String {
        base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
}
