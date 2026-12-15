import AVKit
import SwiftUI
import Combine

struct FilmView:View {
    @EnvironmentObject var app:Session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var speaking
    @StateObject private var engine:Playback
    @State private var adjusting = ""
    @State private var baseline:CGFloat?
    @State private var leavingFor:LibraryRoute?
    @State private var pendingSeek:Double?
    @State private var leaving = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var photoReady = false
    #endif
    private let pulse = Timer.publish(every:0.4,on:.main,in:.common).autoconnect()
    init(item:Channel) { _engine = StateObject(wrappedValue:Playback(item)) }
    private var visible:Bool { (engine.showControls || speaking || !engine.issue.isEmpty) && !engine.locked }
    private var browsing:Bool { engine.panel != nil }
    private var valid:Bool { engine.channel == .demo || (app.libraryAvailable && (!engine.channel.fromHub || app.active)) }
    private func close(_ next:LibraryRoute? = nil) {
        guard !leaving else { return }
        leaving = true;leavingFor = next
        engine.close();dismiss()
    }
    var body:some View {
        ZStack {
            Color.black.ignoresSafeArea()
            NativeVideo(player:engine.player,fit:engine.size,floating:engine.floating)
                .ignoresSafeArea().allowsHitTesting(false)
            gestures
            if !engine.issue.isEmpty { failure }
            else if engine.loading && !engine.wasPaused {
                ProgressView().controlSize(.large).tint(.white)
                    .padding(14).background(.black.opacity(0.52),in:.circle).allowsHitTesting(false)
            }
            if let caption = engine.subtitle {
                VStack {
                    Spacer()
                    Text(verbatim:caption).font(.system(size:engine.subtitleSize,weight:.semibold))
                        .lineLimit(4).minimumScaleFactor(0.7).multilineTextAlignment(.center)
                        .padding(.horizontal,12).padding(.vertical,5)
                        .background(.black.opacity(0.74),in:.rect(cornerRadius:5))
                }.padding(.horizontal,30).padding(.bottom,visible ? 112:12).allowsHitTesting(false)
            }
            if visible && !browsing {
                MovieControls(engine:engine,clips:engine.clips,sharing:engine.broadcast,
                              pip:engine.floating,saves:app.saves,close:close)
            } else if engine.locked && engine.showControls {
                PlayerIcon("lock.fill",app.t("Unlock controls","فتح التحكم"),large:true) {
                    engine.locked = false;engine.resetOverlay()
                }.background(.black.opacity(0.65),in:.circle)
            }
            if !browsing { statusOverlays }
            if let panel = engine.panel {
                MovieDrawer(engine:engine,panel:panel,close:close).transition(.opacity)
            }
        }
        .foregroundStyle(.white).statusBarHidden(true)
        .persistentSystemOverlays(visible || browsing ? .automatic:.hidden)
        .onAppear {
            guard valid else { close();return }
            WideScreen.preferLandscape();engine.begin(app)
        }
        .onDisappear {
            engine.close()
            if let next = leavingFor {
                let account = app.mediaScope
                Task {
                    try? await Task.sleep(for:.milliseconds(380))
                    if app.libraryAvailable,app.mediaScope == account,app.playing == nil { app.route = next }
                }
            }
        }
        .onReceive(pulse) { _ in
            guard valid else { close();return }
            app.checkExpiration()
            engine.tick()
            #if DEBUG && targetEnvironment(simulator)
            if !photoReady,ProcessInfo.processInfo.environment["ATTA_GALLERY"] == "1",engine.running,engine.timeline.head > 1.1,
               engine.timeline.canSeek,engine.player.currentItem?.presentationSize.width ?? 0 > 0 {
                photoReady = true
                engine.pause()
                app.galleryPlayerReady = true
            }
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for:.AVPlayerItemDidPlayToEndTime)) { event in
            if let item = event.object as? AVPlayerItem { engine.reachedEnd(item) }
        }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { note in
            if let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               AVAudioSession.InterruptionType(rawValue:raw) == .began { engine.pause();engine.broadcast.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.routeChangeNotification)) { note in
            if let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               AVAudioSession.RouteChangeReason(rawValue:raw) == .oldDeviceUnavailable { engine.pause() }
        }
        .onReceive(engine.floating.$active.dropFirst()) { active in
            if !active && phase == .background { engine.background(false) }
        }
        .onChange(of:app.license) { _,_ in
            engine.player.allowsExternalPlayback=app.active
            if !app.active {
                engine.clips.cancel()
                engine.broadcast.stop()
                if engine.panel == .capture || engine.panel == .airplay { engine.panel=nil }
                if engine.channel.fromHub { close() }
            } else if engine.channel != .demo { app.relay.started(engine.channel,player:engine.player) }
        }
        .onChange(of:phase) { _,value in
            if value == .background { engine.background(false) }
            else if value == .active { if !valid { close() } else { engine.background(true) } }
        }
        .onChange(of:engine.panel) { _,value in
            if value == .guide { engine.guide() }
            engine.resetOverlay()
        }
        .onChange(of:engine.issue) { _,value in
            if !value.isEmpty { engine.locked = false;engine.panel = nil }
        }
        .onChange(of:engine.cues) { _,lines in
            if !lines.isEmpty,engine.panel == .captions {
                engine.subtitlesEnabled = true;engine.selectTrack(-1,captions:true)
            }
        }
        .accessibilityAction(.escape) { if browsing { engine.panel = nil } else { close() } }
    }
    private var gestures:some View {
        GeometryReader { proxy in
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count:2,coordinateSpace:.local) { point in
                    guard !engine.locked,!browsing,engine.isReady else { return }
                    let width = max(1,proxy.size.width)
                    if point.x > width*0.35 && point.x < width*0.65 { engine.toggle();return }
                    guard engine.timeline.canSeek,engine.mayMove else { return }
                    let jump = point.x < width / 2 ? -engine.jump:engine.jump
                    engine.seek(engine.timeline.head+Double(jump))
                    engine.show(TimeLabel.isolated((jump > 0 ? "+":"")+String(jump))+app.t(" sec"," ث"))
                }
                .onTapGesture { if !browsing { engine.toggleOverlay() } }
                .gesture(DragGesture(minimumDistance:18).onChanged { drag in
                    guard !engine.locked,!browsing,engine.isReady else { return }
                    let t = drag.translation
                    if adjusting.isEmpty {
                        if abs(t.height) > abs(t.width) {
                            adjusting = drag.startLocation.x < proxy.size.width / 2 ? "light":"volume"
                            baseline = adjusting == "light" ? engine.brightness:CGFloat(engine.volume)
                        } else if engine.mayMove && engine.timeline.canSeek {
                            adjusting = "position";pendingSeek = engine.timeline.head
                        } else { return }
                    }
                    if let baseline {
                        let value = baseline-t.height/max(75,proxy.size.height*0.76)
                        if adjusting == "light" { engine.changeBrightness(value) }
                        else { engine.changeVolume(Float(value)) }
                    } else if let pendingSeek {
                        let span = min(300,max(20,engine.timeline.length*0.2))
                        engine.drag = engine.timeline.clamp(pendingSeek+span*t.width/max(160,proxy.size.width))
                        engine.resetOverlay()
                    }
                }.onEnded { _ in
                    if pendingSeek != nil,let value = engine.drag { engine.seek(value) }
                    baseline = nil;adjusting = "";pendingSeek = nil
                })
                .accessibilityHidden(true)
        }
    }
    @ViewBuilder private var statusOverlays:some View {
        if !adjusting.isEmpty && adjusting != "position" {
            let percent = Int(100*(adjusting == "light" ? engine.brightness:CGFloat(engine.volume)))
            Label("\(percent)%",systemImage:adjusting == "light" ? "sun.max.fill":"speaker.wave.2.fill")
                .font(.headline.monospacedDigit()).padding().background(.black.opacity(0.82),in:.capsule).allowsHitTesting(false)
        } else if !engine.message.isEmpty {
            Text(verbatim:engine.message).font(.callout.bold()).lineLimit(3)
                .padding(.vertical,10).padding(.horizontal,17)
                .background(.black.opacity(0.86),in:.rect(cornerRadius:16))
                .frame(maxHeight:.infinity,alignment:.top).padding(.top,56).allowsHitTesting(false)
        }
        if engine.endSoon || (engine.done && engine.inSeries && engine.hasNext) {
            HStack(spacing:8) {
                if engine.autoCountdown > 0 {
                    PlayerIcon("xmark",app.t("Cancel autoplay","إلغاء التشغيل التلقائي")) { engine.cancelCountdown() }
                        .background(.black.opacity(0.7),in:.circle)
                }
                Button { engine.move(1) } label:{
                    let count = engine.autoCountdown > 0 ? "  \(engine.autoCountdown)":""
                    Label(app.t("Next episode","الحلقة التالية")+count,systemImage:"forward.end.fill")
                        .font(.subheadline.bold()).padding(.horizontal,14).frame(minHeight:44)
                        .background(Color.electric,in:.capsule)
                }.disabled(!engine.mayMove)
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomTrailing)
                .padding(.bottom,visible ? 116:10).padding(.horizontal,12)
        }
        if !visible {
            RecordingBadge(engine:engine,clips:engine.clips,sharing:engine.broadcast)
                .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topTrailing).padding(10)
        }
    }
    private var failure:some View {
        VStack(spacing:9) {
            Image(systemName:"play.slash").font(.title).foregroundStyle(Color.ice)
            Text(engine.issue == "provider_busy" ? app.t("No free connection","لا يوجد اتصال متاح"):
                    app.t("Unable to play this source","تعذّر تشغيل المصدر")).font(.headline)
            Text(engine.issue == "provider_busy" ? app.t("Stop playback on your other device, then retry.","أوقف المشاهدة على جهازك الآخر، ثم أعد المحاولة."):
                    engine.issue == "provider_denied" ? app.t("The provider denied access. Check the subscription and credentials.","المزوّد رفض الدخول. راجع الاشتراك وبيانات تسجيل الدخول."):
                    engine.issue == "provider_check" ? app.t("Connection availability could not be verified. Try again when the provider responds.","تعذّر التحقق من عدد الاتصالات. جرّب تاني لما المزوّد يستجيب."):
                    app.t("Check the source address, network and media format.","راجع عنوان المصدر والاتصال وصيغة الملف."))
                .font(.subheadline).foregroundStyle(Color.quiet)
            Button(app.t("Try again","إعادة المحاولة")) { engine.retryNow() }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }.padding(16).multilineTextAlignment(.center).background(.black.opacity(0.8),in:.rect(cornerRadius:20))
    }
}
