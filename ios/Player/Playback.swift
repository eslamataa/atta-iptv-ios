@preconcurrency import AVFoundation
import Combine
import SwiftUI
import UIKit

enum PictureFit:String,CaseIterable {
    case full,fit,stretch
    var gravity:AVLayerVideoGravity {
        switch self { case .full:.resizeAspectFill;case .fit:.resizeAspect;case .stretch:.resize }
    }
    var icon:String {
        switch self { case .full:"arrow.up.left.and.arrow.down.right";case .fit:"arrow.down.right.and.arrow.up.left";case .stretch:"arrow.left.and.right" }
    }
    func label(_ ar:Bool) -> String {
        switch self { case .full:ar ? "ملء":"Fill";case .fit:ar ? "احتواء":"Fit";case .stretch:ar ? "تمدد":"Stretch" }
    }
}
enum MoviePanel:String,Identifiable {
    case sound,captions,channels,airplay,speed,quality,capture,settings,guide,episodes,moments,jump
    var id:String { rawValue }
}
struct Timeline:Equatable {
    var start = 0.0
    var end = 0.0
    var head = 0.0
    var cached = 0.0
    var length:Double { max(0,end-start) }
    var canSeek:Bool { length > 1 }
    var progress:Double { length > 0 ? min(1,max(0,(head-start)/length)):0 }
    var buffer:Double { length > 0 ? min(1,max(0,(cached-start)/length)):0 }
    var remaining:Double { max(0,end-head) }
    func clamp(_ value:Double) -> Double { min(end,max(start,value.isFinite ? value:start)) }
    func time(at fraction:Double) -> Double { clamp(start+length*min(1,max(0,fraction))) }
    func completion(rate:Double,now:Date = Date()) -> Date { now.addingTimeInterval(remaining/max(0.1,rate)) }
    static func measure(_ item:AVPlayerItem,head:Double,live:Bool) -> Self {
        var from = 0.0,to = item.duration.seconds
        if !to.isFinite || live {
            if let range = item.seekableTimeRanges.last?.timeRangeValue,
               range.start.isNumeric,range.end.isNumeric { from = range.start.seconds;to = range.end.seconds }
            else { to = 0 }
        }
        let position = head.isFinite ? max(0,head):0
        let range = item.loadedTimeRanges.map(\.timeRangeValue).first { $0.start.seconds <= position+0.35 && $0.end.seconds >= position }
        let cached = range?.end.seconds ?? position
        return Timeline(start:from,end:max(from,to),head:position,cached:cached.isFinite ? cached:position)
    }
}
struct SelectionTracks {
    let group:AVMediaSelectionGroup
    let options:[AVMediaSelectionOption]
}
@MainActor
final class Playback:ObservableObject {
    let player = AVPlayer()
    let floating = FloatingPlayer()
    let broadcast = BroadcastController()
    let clips = ClipController()
    @Published var channel:Channel
    @Published var timeline = Timeline()
    @Published var drag:Double?
    @Published var index = 0
    @Published var running = false
    @Published var loading = true
    @Published var issue = ""
    @Published var done = false
    @Published var showControls = true
    @Published var locked = false
    @Published var panel:MoviePanel?
    @Published var size = PictureFit.fit
    @Published var speed = 1.0
    @Published var jump = 10
    @Published var quality = 0
    @Published var actualSize = ""
    @Published var audio:SelectionTracks?
    @Published var subtitles:SelectionTracks?
    @Published var chosenAudio = -1
    @Published var chosenText = -1
    @Published var subtitlesEnabled = true
    @Published var offset = 0.0
    @Published var cues = [SubtitleCue]()
    @Published var subtitleSize:Double = 18
    @Published var message = ""
    @Published var timerEnd:Date?
    @Published var mute = false
    @Published var attempt = 0
    @Published var loadingGuide = false
    @Published var programs = [ProgramEntry]()
    @Published var mode = "all"
    @Published var category = ""
    @Published var volume:Float = 1
    @Published var brightness:CGFloat = 0.5
    @Published var autoNext = false
    @Published var wasPaused = false
    @Published var autoCountdown = 0
    private var initialBrightness:CGFloat?
    private var startOffset = 0.0
    private var allowAutoCountdown = true
    private var observation:AnyCancellable?
    private var loaded:Task<Void,Never>?
    private var retry:Task<Void,Never>?
    private var admission:Task<Void,Never>?
    private var fetching:Task<Void,Never>?
    private var wait:Task<Void,Never>?
    private var endTime:Task<Void,Never>?
    private var messageTask:Task<Void,Never>?
    private var startup = Date()
    private var lastMovement = Date()
    private var lastSaved = 0.0
    private var generation = UUID()
    private var leaving = false
    private var ready = false
    private var seeking = false
    private var switching = false
    private var closing = false
    private var cameFromBackground = false
    private(set) weak var app:Session?
    private var owner: Extras.Scope?
    private var expectedNext = false
    private var idle = false
    var live:Bool { channel.kind == .live || channel.fromHub }
    var inSeries:Bool { channel.kind == .episode }
    var personal:Bool { guard let owner else { return false };return AssetRights.capture(channel,scope:owner) }
    var catalog:[Channel] { app?.catalog ?? [] }
    var hasNext:Bool { catalog.indices.contains(index+1) }
    var hasPrevious:Bool { index > 0 && catalog.indices.contains(index-1) }
    var mayMove:Bool { !clips.exporting && !clips.recording && !broadcast.running && !broadcast.starting && !switching }
    var endSoon:Bool { inSeries && hasNext && !done && ready && timeline.length > 30 && timeline.remaining < min(60,max(18,timeline.length*0.06)) }
    var subtitle:String? {
        if !subtitlesEnabled || cues.isEmpty { return nil }
        return Dialogue.at(timeline.head-offset,cues:cues)?.text
    }
    var isReady:Bool { ready && !loading && issue.isEmpty }
    init(_ channel:Channel) { self.channel = channel }
    func begin(_ app:Session) {
        guard self.app == nil else { return }
        self.app = app
        owner = app.extraScope
        let config = app.library.settings
        idle = UIApplication.shared.isIdleTimerDisabled
        let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen ?? UIScreen.main
        brightness = screen.brightness;initialBrightness = brightness
        speed = live ? 1:min(2,max(0.5,config.speed))
        jump = [5,10,15,30].contains(config.jump) ? config.jump:10
        quality = config.highQuality ? 0:-1
        size = config.fill ? .full:.fit
        autoNext = config.autoNext
        mode = config.liveFilter
        category = config.liveGroup
        let audioSession = AVAudioSession.sharedInstance()
        try? audioSession.setCategory(.playback,mode:.moviePlayback)
        try? audioSession.setActive(true)
        player.allowsExternalPlayback = app.active
        player.automaticallyWaitsToMinimizeStalling = true
        let start = app.initialPosition
        app.initialPosition = nil
        play(channel,at:start)
    }
    private func play(_ item:Channel,at seconds:Double? = nil,reconnecting:Bool = false) {
        guard let app,!leaving,(item == .demo || (app.libraryAvailable && owner == app.extraScope && (!item.fromHub || app.active))) else { return }
        disconnect()
        channel = item
        index = catalog.firstIndex(where:{$0.id == item.id}) ?? 0
        if !reconnecting {
            attempt = 0;programs = [];cues = [];chosenText = -1;chosenAudio = -1
            allowAutoCountdown = true;offset = 0;expectedNext = false
        }
        issue = "";done = false;ready = false;loading = true;wasPaused = false;seeking = false;autoCountdown = 0
        timeline = Timeline();drag = nil;actualSize = "";audio = nil;subtitles = nil
        startOffset = max(0,seconds ?? (app.library.settings.keepPlace ? app.library.history[item.id]?.seek ?? 0:0))
        lastSaved = startOffset
        startup = Date();lastMovement = startup
        let token = UUID()
        generation = token
        guard let address = try? app.library.playbackURL(for:item),
              address.scheme == "https" || item.fromHub || AssetRights.capture(item,scope:app.extraScope) else { problem("media");return }
        if item.details != nil,!item.isLocalCopy,!item.fromHub,let provider = app.library.source(for:item)?.provider {
            admission = Task { [weak self] in
                let verdict = await AdmissionGate.wait(
                    check:{ try await provider.summary(timeout:4) },
                    pause:{ [weak self] in
                        guard let self,self.generation == token else { throw CancellationError() }
                        self.show(app.t("Waiting for a free connection","في انتظار اتصال متاح"))
                        try await Task.sleep(for:.seconds(2))
                    })
                guard let self,!Task.isCancelled,!self.leaving,self.generation == token,
                      self.owner == app.extraScope,app.libraryAvailable, !item.fromHub || app.active else { return }
                self.admission = nil
                guard verdict == .available else {
                    self.problem(verdict.rawValue)
                    return
                }
                self.install(item,address:address,token:token,app:app)
            }
        } else { install(item,address:address,token:token,app:app) }
    }
    private func install(_ item:Channel,address:URL,token:UUID,app:Session) {
        guard generation == token,!leaving else { return }
        startup = Date();lastMovement = startup
        let asset = AVURLAsset(url:address)
        let next = AVPlayerItem(asset:asset)
        next.preferredForwardBufferDuration = item.fromHub ? 2.5:live ? 4:12
        if #available(iOS 18.0,*) { next.canUseNetworkResourcesForLiveStreamingWhilePaused = item.fromHub }
        configureQuality(next)
        player.replaceCurrentItem(with:next)
        if app.active && item != .demo { app.relay.started(item,player:player) }
        observation = next.publisher(for:\.status,options:[.initial,.new]).receive(on:DispatchQueue.main).sink { [weak self,weak next] status in
            guard let self,let next,self.generation == token,self.player.currentItem === next else { return }
            if status == .failed { self.problem("media");return }
            guard status == .readyToPlay,!self.ready else { return }
            self.ready = true
            self.lastMovement = Date()
            self.readTracks(next,token:token)
            let duration = next.duration.seconds
            if !self.live,self.startOffset > 0,duration.isFinite,self.startOffset < duration-0.4 {
                self.seeking = true
                self.player.seek(to:CMTime(seconds:self.startOffset,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero) { [weak self] _ in
                    Task { @MainActor in
                        guard let self,self.generation == token else { return }
                        self.seeking = false
                        if !self.wasPaused { self.resume() }
                    }
                }
            } else if !self.wasPaused { self.resume() }
        }
        if !live,app.libraryAvailable {
            let current = owner
            Task { [weak self] in
                guard let current else { return }
                let lines = (try? await Extras.shared.subtitles(item,current)) ?? []
                guard let self,token == self.generation else { return }
                self.cues = lines
                self.subtitlesEnabled = app.library.settings.preferredSubtitles != "off"
                if !lines.isEmpty,self.subtitlesEnabled { self.selectTrack(-1,captions:true) }
            }
        }
        resetOverlay()
    }
    private func readTracks(_ item:AVPlayerItem,token:UUID) {
        loaded?.cancel()
        loaded = Task { [weak self] in
            for type:AVMediaCharacteristic in [.audible,.legible] {
                guard let group = try? await item.asset.loadMediaSelectionGroup(for:type),!Task.isCancelled,
                      let self,token == self.generation,item === self.player.currentItem else { continue }
                let model = SelectionTracks(group:group,options:group.options)
                let selected = group.options.firstIndex { $0 == item.currentMediaSelection.selectedMediaOption(in:group) } ?? -1
                if type == .audible {
                    self.audio = model;self.chosenAudio = selected
                    let lang = self.app?.library.settings.localLanguage ?? ""
                    if !lang.isEmpty,let idx = group.options.firstIndex(where: { $0.extendedLanguageTag?.hasPrefix(lang) == true }) { self.selectTrack(idx,captions:false) }
                } else {
                    self.subtitles = model;self.chosenText = selected
                    let lang = self.app?.library.settings.preferredSubtitles ?? ""
                    if lang == "off" || (!self.cues.isEmpty && self.subtitlesEnabled) { self.selectTrack(-1,captions:true) }
                    else if !lang.isEmpty,let idx = group.options.firstIndex(where: { $0.extendedLanguageTag?.hasPrefix(lang) == true }) { self.selectTrack(idx,captions:true) }
                }
            }
        }
    }
    func selectTrack(_ idx:Int,captions:Bool) {
        guard let tracks = captions ? subtitles:audio,idx < tracks.options.count,idx >= 0 || tracks.group.allowsEmptySelection else { return }
        player.currentItem?.select(idx < 0 ? nil:tracks.options[idx],in:tracks.group)
        if captions { chosenText = idx;if idx >= 0 { subtitlesEnabled = false } }
        else { chosenAudio = idx }
    }
    func changeVolume(_ level:Float) {
        volume = min(1,max(0,level))
        mute = volume == 0
        player.volume = volume;player.isMuted = mute;resetOverlay()
    }
    func changeBrightness(_ level:CGFloat) {
        brightness = min(1,max(0.05,level))
        let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen ?? UIScreen.main
        screen.brightness = brightness
        resetOverlay()
    }
    func adjustSpeed(_ value:Double) {
        guard !live,mayMove,(0.5...2).contains(value) else { return }
        speed = value
        if running { player.rate = Float(speed) }
        resetOverlay()
    }
    func setQuality(_ height:Int) {
        quality = height
        if let item = player.currentItem { configureQuality(item) }
    }
    private func configureQuality(_ item:AVPlayerItem) {
        item.preferredPeakBitRate = quality == -1 ? 0:quality == 0 ? 80_000_000:quality <= 480 ? 1_500_000:quality <= 720 ? 5_000_000:quality <= 1080 ? 10_000_000:40_000_000
        item.preferredMaximumResolution = quality > 0 ? CGSize(width:Double(quality)*16/9,height:Double(quality)):.zero
    }
    func move(_ delta:Int) { if catalog.indices.contains(index+delta) { transition(to:catalog[index+delta]) } }
    func transition(to item:Channel) {
        guard mayMove,!leaving,item.id != channel.id,let app,app.libraryAvailable,!item.fromHub || app.active else { return }
        switching = true
        panel = nil
        let old = channel,t = timeline,valid = ready && !loading && !old.fromHub
        disconnect()
        let token = generation
        Task {
            defer { switching = false }
            if valid { await app.remember(old,seconds:t.head,duration:old.kind == .live ? 0:t.end) }
            guard generation == token,!leaving,owner == app.extraScope else { return }
            play(item)
        }
    }
    func resume() {
        guard ready,!leaving else { return }
        if done { done = false;seek(0) }
        if channel.fromHub,timeline.canSeek,timeline.head < timeline.start { seek(timeline.start+0.2) }
        wasPaused = false
        lastMovement = Date()
        player.playImmediately(atRate:Float(live ? 1:speed))
        resetOverlay()
    }
    func pause() {
        wasPaused = true
        player.pause()
        running = false
        showControls = true;loading = false
        UIApplication.shared.isIdleTimerDisabled = idle
        save()
    }
    func toggle() {
        if done { cancelCountdown();resume() }
        else if running || player.rate > 0 { pause() }
        else { resume() }
    }
    func seek(_ position:Double) {
        guard ready,timeline.canSeek,mayMove,position.isFinite else { drag = nil;return }
        let value = timeline.clamp(position)
        drag = nil;done = false;seeking = true;cancelCountdown();lastMovement = Date()
        let token = generation
        let tolerance = CMTime(seconds:channel.fromHub ? 0.8:0.12,preferredTimescale:600)
        player.seek(to:CMTime(seconds:value,preferredTimescale:600),toleranceBefore:tolerance,toleranceAfter:tolerance) { [weak self] ok in
            Task { @MainActor in
                guard let self,self.generation == token else { return }
                self.seeking = false
                if ok { self.timeline.head = value;self.save() }
                if !self.wasPaused,self.player.rate == 0 { self.resume() }
            }
        }
        resetOverlay()
    }
    func latest() { seek(max(0,timeline.end-1));resume() }
    private func problem(_ code:String) {
        guard !leaving,retry == nil else { return }
        broadcast.stop()
        if clips.recording { finishClip() }
        let maxRetry = channel.fromHub ? 5:1
        let error = player.currentItem?.error as? URLError
        if (channel.fromHub || error?.code == .networkConnectionLost || error?.code == .timedOut || code == "stall"),
           attempt < maxRetry,!wasPaused,!channel.isLocalCopy {
            let pos = ready && !seeking ? timeline.head:startOffset
            let target = channel
            attempt += 1
            disconnect()
            loading = true
            let token = generation
            retry = Task { [weak self] in
                do { try await Task.sleep(for:.milliseconds(min(2600,750*(self?.attempt ?? 1)))) } catch { return }
                guard let self,!self.leaving,self.generation == token else { return }
                self.retry = nil
                self.play(target,at:pos,reconnecting:true)
            }
            return
        }
        app?.relay.ready(channel,success:false)
        disconnect()
        issue = code;showControls = true;loading = false
    }
    func retryNow() { if !leaving { play(channel,at:startOffset) } }
    func tick() {
        guard !leaving,let item = player.currentItem,!switching,issue.isEmpty,!done else { return }
        if let timerEnd,timerEnd <= Date() {
            self.timerEnd = nil;pause()
            if let app { show(app.t("Sleep timer finished","انتهى مؤقت النوم")) }
            return
        }
        if !ready { if -startup.timeIntervalSinceNow > 23 { problem("stall") };return }
        let t = player.currentTime().seconds
        let state = player.timeControlStatus
        if t.isFinite,!seeking {
            let previous = timeline.head
            timeline = Timeline.measure(item,head:t,live:live)
            if abs(t-previous) > 0.05 { lastMovement = Date() }
        }
        let advancing = state == .playing
        if advancing && (loading || !running) {
            loading = false;running = true
            UIApplication.shared.isIdleTimerDisabled = true
            if !expectedNext { expectedNext = true;app?.relay.ready(channel,success:true) }
            resetOverlay()
        } else if !advancing && !seeking {
            running = false
            if state == .waitingToPlayAtSpecifiedRate && !wasPaused { loading = true }
        }
        if !wasPaused && !seeking && !cameFromBackground && -lastMovement.timeIntervalSinceNow > 19 { problem("stall");return }
        if item.presentationSize.height > 0,item.presentationSize.height.isFinite {
            let label = "\(Int(min(100000,item.presentationSize.height)))p"
            if actualSize != label { actualSize = label }
        }
        if !live && !seeking && !loading && abs(timeline.head-lastSaved) >= 25 { save() }
        if clips.recording && clips.exceededLimit(at:timeline.head) { finishClip() }
    }
    func reachedEnd(_ item:AVPlayerItem) {
        guard item === player.currentItem,!leaving,!done else { return }
        if live { problem("stall");return }
        if clips.recording { finishClip() }
        broadcast.stop()
        done = true;running = false;wasPaused = true;loading = false
        if timeline.length > 0 { timeline.head = timeline.end }
        showControls = true;save()
        UIApplication.shared.isIdleTimerDisabled = idle
        if inSeries,autoNext,hasNext,allowAutoCountdown {
            autoCountdown = 5
            endTime = Task { [weak self] in
                for i in (0...4).reversed() {
                    do { try await Task.sleep(for:.seconds(1)) } catch { return }
                    guard let self,!self.leaving,self.done else { return }
                    self.autoCountdown = i
                    if i == 0 { self.move(1) }
                }
            }
        }
    }
    func cancelCountdown() {
        if autoCountdown > 0 { allowAutoCountdown = false }
        endTime?.cancel();endTime = nil;autoCountdown = 0
    }
    func save() {
        guard !switching,ready,!seeking,channel != .demo,!channel.fromHub,let app,app.extraScope == owner else { return }
        let current = channel,t = timeline,limit = live ? 0:t.end
        guard live || t.head > 0 else { return }
        lastSaved = t.head
        Task { await app.remember(current,seconds:t.head,duration:limit) }
    }
    func bookmark() {
        guard let app,!live else { return }
        Task { do { try await app.bookmark(channel,at:timeline.head);show(app.t("Moment saved","تم حفظ اللحظة")) } catch { app.show(error) } }
    }
    func guide() {
        guard let provider = app?.library.source(for:channel)?.provider else { return }
        let item = channel
        fetching?.cancel()
        loadingGuide = true
        fetching = Task {
            defer { if !Task.isCancelled { loadingGuide = false } }
            let rows = (try? await provider.schedule(item)) ?? []
            guard !Task.isCancelled,item.id == channel.id else { return }
            programs = rows
        }
    }
    func show(_ value:String) {
        message = value;messageTask?.cancel()
        messageTask = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(3)) } catch { return }
            self?.message = ""
        }
    }
    func resetOverlay() {
        wait?.cancel()
        if !locked { showControls = true }
        guard running,!done,!wasPaused,panel == nil,!locked else { return }
        wait = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(4)) } catch { return }
            guard let self,self.drag == nil,!self.locked,self.panel == nil,self.running else { return }
            withAnimation(.easeOut(duration:0.22)) { self.showControls = false }
        }
    }
    func toggleOverlay() {
        if showControls { wait?.cancel();showControls = false }
        else { showControls = true;resetOverlay() }
    }
    func background(_ active:Bool) {
        if !active {
            cameFromBackground = true
            if !player.isExternalPlaybackActive && !floating.playing { pause();broadcast.stop() }
        } else if cameFromBackground { cameFromBackground = false;lastMovement = Date() }
    }
    func disconnect() {
        admission?.cancel();admission = nil
        if ready,!seeking,timeline.head.isFinite { startOffset = max(0,timeline.head) }
        generation = UUID()
        cancelCountdown();observation?.cancel();observation = nil
        loaded?.cancel();loaded = nil;retry?.cancel();retry = nil;fetching?.cancel();fetching = nil
        wait?.cancel();wait = nil
        broadcast.stop()
        app?.relay.ended(player)
        player.pause();player.replaceCurrentItem(with:nil)
        ready = false;running = false;loadingGuide = false
        UIApplication.shared.isIdleTimerDisabled = idle
    }
    func close() {
        guard !closing else { return }
        closing = true
        save();leaving = true;floating.detach()
        if clips.recording { finishClip() }
        disconnect()
        messageTask?.cancel()
        if let initialBrightness { changeBrightness(initialBrightness) }
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
    }
}
