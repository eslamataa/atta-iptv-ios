import AVFoundation
import SwiftUI

enum HandoffIdentity {
    static func description(_ item: Channel) throws -> JSONObject {
        guard item.playable, !item.isLocalCopy, !item.fromHub, !item.title.isEmpty,
              !item.title.contains("://"), !item.title.contains("password=") else { throw Problem("link") }
        var descriptor: JSONObject = ["kind":item.kind.rawValue,"title":item.title]
        if item.kind == .episode {
            guard let info = item.details, let parent = info.parentTitle, !parent.isEmpty, !parent.contains("://"),
                  let season = info.season, let number = info.number, (0...10000).contains(season), (1...10000).contains(number) else { throw Problem("episodes") }
            descriptor["parent"] = parent
            descriptor["season"] = season
            descriptor["episode"] = number
        }
        return descriptor
    }
    static func key(_ item: Channel) -> String? {
        guard let d = try? description(item) else { return nil }
        if item.kind == .episode {
            return fingerprint(["episode",LinkedCatalogue.normalized(d.field("parent")),d.field("season"),d.field("episode")].joined(separator:"\n"))
        }
        return LinkedCatalogue.key(item)
    }
    static func resolve(_ key: String, in items: [Channel], kind: String) -> Channel? {
        var found: Channel?
        for item in items where item.kind.rawValue == kind {
            if Self.key(item) == key {
                if found != nil { return nil }
                found = item
            }
        }
        return found
    }
}

struct TransferRequest: Identifiable {
    let id: String
    let key: String
    let item: Channel
    let expires: Date
}
struct TransferPeer: Identifiable {
    let id: String
    let name: String
    let playing: Bool
}

@MainActor
final class TransferCoordinator: ObservableObject {
    @Published var incoming: TransferRequest?
    @Published private(set) var peers = [TransferPeer]()
    @Published private(set) var status = ""
    @Published private(set) var offered = false
    @Published private(set) var connected = false
    @Published private(set) var receiving = false
    var mediaBusy = false
    private var identity = ""
    private var current: Channel?
    private weak var player: AVPlayer?
    private var lastLink: DesktopLink?
    private var client: URLSession?
    private var stopped = [String:JSONObject]()
    private var accepted: TransferRequest?
    private var claimedID: String?
    private var confirmed = Set<String>()
    private var finished = Set<String>()
    private var outgoingID: String?
    private var sequence = UUID()
    private var polling = false
    private var nextCheck = Date.distantPast

    func reset() {
        sequence = UUID()
        client?.invalidateAndCancel()
        client = nil; lastLink = nil
        player = nil; current = nil; incoming = nil; accepted = nil; claimedID = nil
        identity = ""; status = ""; offered = false; connected = false; receiving = false; mediaBusy = false; outgoingID = nil
        stopped.removeAll(); finished.removeAll(); confirmed.removeAll(); peers = []
    }

    func started(_ item: Channel, player: AVPlayer) {
        identity = UUID().uuidString.lowercased()
        current = item
        self.player = player
    }

    func ended(_ owner: AVPlayer) {
        guard player === owner else { return }
        current = nil
        player = nil
        identity = ""
        mediaBusy = false
    }

    func ready(_ item: Channel, success: Bool) {
        guard let id = claimedID, let target = accepted, target.item.id == item.id else { return }
        if success {
            confirmed.insert(id)
            status = "received"
        }
        receiving = false
        Task {
            if success { _ = try? await send(id+"/complete") }
            else { await fail(id, "PLAYBACK_FAILED") }
        }
    }

    private func send(_ path: String, _ body: JSONObject = [:]) async throws -> JSONObject {
        guard let link = lastLink, let client else { throw Problem("link") }
        return try await link.send("/handoff/"+path,body:body,client:client)
    }
    func answer(_ request: TransferRequest, app: Session, accept: Bool) async {
        guard request.id == incoming?.id else { return }
        incoming = nil
        guard accept, request.expires > Date(), app.playing == nil, !mediaBusy, app.active else {
            finished.insert(request.id)
            _ = try? await send(request.id+"/decline")
            return
        }
        do {
            accepted = request
            receiving = true
            let result = try await send(request.id+"/accept",["key":request.key])
            guard result.field("state") == "accepted" || result.field("state") == "stopped" else { throw Problem("link") }
            status = "accept"
        } catch {
            receiving = false; accepted = nil
            await fail(request.id,"RECEIVER_BUSY")
        }
    }
    func offer(_ peer: TransferPeer, app: Session) async {
        guard app.allow(.handoff) else {return}
        guard !offered, !mediaBusy, current != nil, player != nil, lastLink != nil else { status = "busy"; return }
        let id = UUID().uuidString.lowercased()
        offered = true; outgoingID = id; status = "waiting"
        do {
            try await poll(app)
            guard outgoingID == id else { return }
            _ = try await send("offer",["target":peer.id,"requestId":id])
        } catch { offered = false; outgoingID = nil; status = "busy" }
    }

    func monitor(_ app: Session) async {
        if lastLink?.id != app.library.link?.id { reset() }
        guard let link = app.library.link else { return }
        lastLink = link
        client = MediaHTTP.session(PinnedDesktop(link))
        let token = sequence
        var failures = 0
        while !Task.isCancelled, sequence == token, app.library.link?.id == link.id {
            if app.active && UIApplication.shared.applicationState == .active {
                do {
                    try await poll(app)
                    if token == sequence { connected = true; failures = 0 }
                } catch {
                    if token != sequence || Task.isCancelled { return }
                    failures += 1
                    if failures > 1 {
                        connected = false; peers = []
                        if failures >= 3 { incoming = nil; accepted = nil; receiving = false; offered = false; outgoingID = nil }
                    }
                }
            }
            let moving = incoming != nil || accepted != nil || offered
            let interval = failures > 0 ? min(16, failures * 3) * 1000 : moving ? 850 : 3500
            do { try await Task.sleep(for:.milliseconds(interval)) } catch { break }
        }
    }

    private func position() -> Double {
        guard let value = player?.currentTime().seconds, value.isFinite else { return 0 }
        return max(0,min(value,604800))
    }
    private func poll(_ app: Session) async throws {
        guard !polling, let link = lastLink else { return }
        polling = true
        defer { polling = false }
        let key = sequence
        var body: JSONObject = ["busy":mediaBusy || app.working || app.playing != nil || (app.route != nil && app.route?.id != "devices"),"playback":NSNull()]
        if let item = current, !mediaBusy, let player, player.currentItem?.status == .readyToPlay,
           app.library.source(for:item)?.id == link.source, let d = try? HandoffIdentity.description(item) {
            body["playback"] = ["content":d,"session":identity,"position":position()] as JSONObject
        }
        let reply = try await send("poll",body)
        guard key == sequence, app.active, !Task.isCancelled else { return }
        peers = reply.list("peers").prefix(12).map { TransferPeer(id:$0.field("id"),name:$0.field("name",72),playing:$0["playing"] as? Bool == true) }
        for row in reply.list("transfers").prefix(100) {
            guard key == sequence, !Task.isCancelled else { return }
            await handle(row:row,link:link,app:app)
        }
        if let request = incoming, request.expires < Date() { incoming = nil }
        if finished.count > 500 { finished.removeAll(keepingCapacity:true) }
    }
    private func fail(_ id: String,_ reason:String) async {
        finished.insert(id)
        _ = try? await send(id+"/fail",["reason":reason])
        if accepted?.id == id { accepted = nil; claimedID = nil; receiving = false }
        if outgoingID == id { offered = false; outgoingID = nil }
        status = "failed"
    }
    private func handle(row: JSONObject, link: DesktopLink, app: Session) async {
        let id = row.field("id"), step = row.field("state"), sender = row.field("role") == "sender"
        guard UUID(uuidString:id) != nil, !finished.contains(id) else { return }
        if ["failed","declined","complete","expired"].contains(step) {
            finished.insert(id); stopped.removeValue(forKey:id); confirmed.remove(id)
            if incoming?.id == id { incoming = nil }
            if accepted?.id == id || outgoingID == id { status = step == "complete" ? "done":"failed" }
            if accepted?.id == id { accepted = nil; receiving = false; claimedID = nil }
            if outgoingID == id { offered = false; outgoingID = nil }
            return
        }
        if sender {
            guard step == "accepted", outgoingID == id else { return }
            if stopped[id] == nil {
                guard let player, let item = current, identity == row.field("session"), !mediaBusy else {
                    await fail(id,"PLAYBACK_CHANGED"); return
                }
                let pos = position(), length = player.currentItem?.duration.seconds ?? 0
                stopped[id] = ["session":identity,"position":pos]
                player.pause()
                player.replaceCurrentItem(with:nil)
                ended(player)
                app.playing = nil
                await app.remember(item,seconds:pos,duration:length)
            }
            guard let proof = stopped[id], link.id == lastLink?.id else { return }
            _ = try? await send(id+"/stopped",proof)
            return
        }
        if step == "offered", incoming == nil, accepted == nil {
            guard app.playing == nil, !mediaBusy, !app.working, app.route == nil || app.route?.id == "devices" else { await fail(id,"RECEIVER_BUSY"); return }
            let descriptor = row.mapValue("content"), target = row.field("key")
            guard let list = app.library.collections.first(where:{ $0.id == link.source }) else { await fail(id,"CONTENT_NOT_FOUND");return }
            let item = await Task.detached {
                HandoffIdentity.resolve(target,in:list.items,kind:descriptor.field("kind"))
            }.value
            guard link.id == lastLink?.id else { return }
            guard let item else { await fail(id,"CONTENT_NOT_FOUND");return }
            incoming = TransferRequest(id:id,key:target,item:item,expires:Date(timeIntervalSince1970:Double(row.number("expires") ?? 0)/1000))
            return
        }
        guard let chosen = accepted, chosen.id == id, chosen.key == row.field("key") else { return }
        if confirmed.contains(id), step == "claimed" { _ = try? await send(id+"/complete"); return }
        guard (step == "stopped" || step == "claimed"), Double(row.number("startAfter") ?? 0) <= Date().timeIntervalSince1970*1000, claimedID == nil else { return }
        guard app.playing == nil, !mediaBusy else { await fail(id,"RECEIVER_BUSY");return }
        do {
            if let provider = app.library.source(for:chosen.item)?.provider {
                guard nextCheck <= Date() else { return }
                nextCheck = Date().addingTimeInterval(3)
                let info = try await provider.summary()
                guard info.playable, !info.busy else { status = "busy"; return }
            }
            let response = try await send(id+"/claim")
            guard response.field("state") == "claimed", link.id == lastLink?.id, app.playing == nil, app.active,
                  let seconds = (response["position"] as? NSNumber)?.doubleValue,seconds.isFinite,(0...604800).contains(seconds) else {
                throw Problem("link")
            }
            claimedID = id
            app.openTitle(chosen.item,within:app.library.scope,at:seconds)
        } catch { status = "busy" }
    }
}

struct IncomingTransfer: View {
    @ObservedObject var app: Session
    @ObservedObject var agent: TransferCoordinator
    var body: some View {
        Color.clear.allowsHitTesting(false)
            .alert(item:Binding(get:{ agent.incoming },set:{ _ in })) { value in
                Alert(title:Text(app.t("Continue on this device?","تكمّل على الجهاز ده؟")),
                      message:Text(value.item.title + "\n" + app.t("Playback stops on the other device first.","التشغيل هيقف على الجهاز التاني الأول.")),
                      primaryButton:.default(Text(app.t("Continue","استكمال"))) { Task { await agent.answer(value,app:app,accept:true) } },
                      secondaryButton:.cancel(Text(app.t("Decline","رفض"))) { Task { await agent.answer(value,app:app,accept:false) } })
            }
    }
}
