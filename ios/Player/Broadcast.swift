import SwiftUI
@preconcurrency import AVFoundation
import CoreImage.CIFilterBuiltins

enum BroadcastTransport {
    static func invitation(_ raw:String,link:DesktopLink) throws -> String {
        guard case .view(let host,_,_) = try NetworkCode.parse(raw),host == link.host else { throw Problem("broadcast") }
        return raw
    }
    static func acknowledge(_ response:JSONObject,sequence:Int) throws {
        guard response["ok"] as? Bool == true,response.number("seq") == sequence+1 else { throw Problem("broadcast") }
    }
    static func send(_ data:Data,link:DesktopLink,id:String,index:Int,transport:URLSession) async throws {
        guard UUID(uuidString:id) != nil,index >= 0 else { throw Problem("broadcast") }
        for n in 0..<3 {
            try Task.checkCancellation()
            do {
                let reply = try await link.send("/cast/\(id)/\(index)",bytes:data,client:transport)
                try acknowledge(reply,sequence:index)
                return
            } catch let error as Problem where error.code == "provider_denied" || error.code == "broadcast" { throw error }
            catch {
                guard n < 2 else { throw error }
                try await Task.sleep(for:.milliseconds(170*(n+1)))
            }
        }
    }
}

@MainActor
final class BroadcastController:ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var starting = false
    @Published private(set) var invite = ""
    @Published private(set) var until = Date.distantPast
    @Published private(set) var ready = false
    @Published private(set) var viewers = 0
    @Published private(set) var issue = ""
    private var encoder:SegmentEncoder?
    private var tap:ATTAAudioBridge?
    private var output:AVPlayerItemVideoOutput?
    private var oldMix:AVAudioMix?
    private weak var item:AVPlayerItem?
    private weak var player:AVPlayer?
    private weak var agent:TransferCoordinator?
    private var link:DesktopLink?
    private var client:URLSession?
    private var castID = ""
    private var identity = UUID()
    private var producer:Task<Void,Never>?
    private var stream:Task<Void,Never>?
    private var control:Task<Void,Never>?
    private var opening:Task<Void,Never>?
    private var closing:Task<Void,Never>?

    func begin(_ channel:Channel,app:Session,player:AVPlayer,videoOnly:Bool) {
        guard app.allow(.broadcast) else {return}
        guard !running,!starting,let link = app.library.link,!channel.fromHub,
              let item = player.currentItem,item.status == .readyToPlay,!item.isPlaybackBufferEmpty,
              player.rate == 1,!player.isExternalPlaybackActive,!app.relay.mediaBusy,!app.relay.offered else { issue = "busy";return }
        let fresh = UUID(),height = app.library.settings.castHeight
        issue = ""; identity = fresh
        self.agent = app.relay;app.relay.mediaBusy = true
        self.item = item; self.player = player;self.link = link
        starting = true
        let pending = closing
        opening = Task {
            do {
                await pending?.value
                guard !Task.isCancelled,try await !item.asset.load(.hasProtectedContent) else { throw Problem("capture") }
                let videoTrack = try await item.asset.loadTracks(withMediaType:.video).first
                let transform = try await videoTrack?.load(.preferredTransform) ?? .identity
                var tracks = [AVAssetTrack]()
                if !videoOnly { tracks = try await item.asset.loadTracks(withMediaType:.audio) }
                try Task.checkCancellation()
                guard identity == fresh,app.active,player.currentItem === item,app.library.link?.id == link.id else { return }
                let writer = try SegmentEncoder(quality:height,withAudio:!videoOnly,orientation:transform)
                encoder = writer
                if !videoOnly {
                    let track: AVAssetTrack?
                    if #available(iOS 27.0, *),
                       (item.asset as? AVURLAsset)?.url.pathExtension.lowercased() == "m3u8" {
                        // HLS can switch renditions while broadcasting.
                        track = nil
                    } else {
                        let audible = item.tracks.first { $0.isEnabled && $0.assetTrack?.mediaType == .audio }
                        track = audible?.assetTrack ?? (tracks.count == 1 ? tracks.first : nil)
                    }
                    guard let bridge = ATTAAudioBridge(track:track),let mix = bridge.mix else { throw Problem("no_audio") }
                    tap = bridge
                    oldMix = item.audioMix
                    item.audioMix = mix
                }
                let video = AVPlayerItemVideoOutput(pixelBufferAttributes:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
                video.suppressesPlayerRendering = false
                output = video;item.add(video)
                let transport = MediaHTTP.session(PinnedDesktop(link))
                client = transport
                let result = try await link.send("/cast",body:["title":PublicText.clean(channel.title,limit:120),"options":["quality":height]],client:transport)
                let id = result.field("id")
                guard UUID(uuidString:id) != nil else { throw Problem("broadcast") }
                guard fresh == identity,!Task.isCancelled else {
                    _ = try? await link.send("/cast",method:"DELETE");return
                }
                castID = id
                invite = try BroadcastTransport.invitation(result.mapValue("watch").field("url",550),link:link)
                until = Date().addingTimeInterval(120)
                starting = false;running = true
                pump(link:link,id:id,session:transport,writer:writer,token:fresh,withAudio:!videoOnly)
            } catch {
                if fresh == identity { stop(reason:(error as? Problem)?.code ?? "broadcast") }
            }
        }
    }
    private func pump(link:DesktopLink,id:String,session:URLSession,writer:SegmentEncoder,token:UUID,withAudio:Bool) {
        producer = Task { [weak self] in
            var videoTime = Date(),audioTime = Date(),prevFrame = 0,prevSound = 0
            while !Task.isCancelled {
                do {
                    guard let self,self.identity == token,let player = self.player,let item = self.item,let out = self.output,
                          player.currentItem === item,!player.isExternalPlaybackActive,item.status == .readyToPlay else { throw Problem("broadcast") }
                    if player.rate == 1 && player.timeControlStatus == .playing {
                        let t = player.currentTime()
                        if out.hasNewPixelBuffer(forItemTime:t),let frame = out.copyPixelBuffer(forItemTime:t,itemTimeForDisplay:nil) {
                            try writer.pushVideo(frame,time:t)
                        }
                        if let bridge = self.tap {
                            for _ in 0..<24 {
                                guard let sample = bridge.dequeueSample() else { break }
                                try writer.pushAudio(sample)
                            }
                        }
                        if writer.frames != prevFrame { videoTime = Date();prevFrame = writer.frames }
                        if writer.samples != prevSound { audioTime = Date();prevSound = writer.samples }
                        if -videoTime.timeIntervalSinceNow > 5 { throw Problem("broadcast") }
                        if withAudio && -audioTime.timeIntervalSinceNow > 4 { throw Problem("no_audio") }
                    } else if player.rate == 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                        videoTime = Date(); audioTime = Date()
                    } else { throw Problem("busy") }
                    try await Task.sleep(for:.milliseconds(31))
                } catch {
                    if let self,self.identity == token { self.stop(reason:(error as? Problem)?.code ?? "broadcast") }
                    break
                }
            }
        }
        stream = Task { [weak self] in
            do {
                var n = 0
                for try await bytes in writer.sink.feed {
                    guard self?.identity == token else { return }
                    try await BroadcastTransport.send(bytes,link:link,id:id,index:n,transport:session)
                    n += 1
                }
            } catch { if self?.identity == token { self?.stop(reason:"broadcast") } }
        }
        control = Task { [weak self] in
            var errors = 0
            while !Task.isCancelled,self?.identity == token {
                do {
                    try await Task.sleep(for:.seconds(2))
                    let paused = self?.player?.timeControlStatus != .playing
                    _ = try await link.send("/cast/"+id+"/heartbeat",body:["paused":paused],client:session)
                    let status = try await link.send("/cast",client:session)
                    guard status.field("id") == id,status.field("error").isEmpty,self?.identity == token else { throw Problem("broadcast") }
                    self?.ready = status["ready"] as? Bool == true
                    self?.viewers = status.list("viewers").count
                    errors = 0
                } catch {
                    errors += 1
                    if errors >= 2,self?.identity == token { self?.stop(reason:"broadcast");return }
                }
            }
        }
    }
    func refreshCode() async {
        guard running,let link,let client else { return }
        let tag = identity
        do {
            let reply = try await link.send("/cast/invite",body:[:],client:client)
            guard identity == tag else { return }
            invite = try BroadcastTransport.invitation(reply.field("url",550),link:link)
            until = Date().addingTimeInterval(120)
        } catch { if identity == tag { issue = "link" } }
    }
    func stop(reason:String = "") {
        guard running || starting || !castID.isEmpty else { return }
        let previous = castID,connection = link
        identity = UUID()
        running = false;starting = false;issue = reason;ready = false;invite = "";viewers = 0
        producer?.cancel();control?.cancel();stream?.cancel();opening?.cancel()
        producer = nil;control = nil;stream = nil;opening = nil
        if let output,let item { item.remove(output) }
        if tap != nil { item?.audioMix = oldMix }
        encoder?.stop();encoder = nil;oldMix = nil;tap = nil;output = nil
        client?.invalidateAndCancel();client = nil
        agent?.mediaBusy = false
        self.item = nil;player = nil;agent = nil;link = nil;castID = ""
        if !previous.isEmpty,let connection {
            closing = Task {
                guard let status = try? await connection.send("/cast"),status.field("id") == previous else { return }
                _ = try? await connection.send("/cast",method:"DELETE")
            }
        }
    }
}

struct TicketImage:View {
    let code:String
    @State private var qr:CGImage?
    static func make(_ text:String) -> CGImage? {
        guard case .view = try? NetworkCode.parse(text) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let image = output.transformed(by:CGAffineTransform(scaleX:7,y:7))
        return CIContext().createCGImage(image,from:image.extent)
    }
    var body:some View {
        Group {
            if let qr { Image(decorative:qr,scale:1).interpolation(.none).resizable().scaledToFit().padding(16).background(.white,in:.rect(cornerRadius:16)) }
            else { ProgressView() }
        }.aspectRatio(1,contentMode:.fit).privacySensitive().task(id:code) { qr = Self.make(code) }
    }
}
