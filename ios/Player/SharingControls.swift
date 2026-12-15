import SwiftUI
import AVFoundation

struct SharingControls:View {
    @EnvironmentObject var app:Session
    @ObservedObject var engine:Playback
    @ObservedObject var sender:BroadcastController
    @ObservedObject var agent:TransferCoordinator
    let close:(LibraryRoute?)->Void
    private var allowed:Bool { !agent.mediaBusy && !agent.offered && engine.isReady && engine.running &&
        !engine.floating.playing && !engine.player.isExternalPlaybackActive && engine.speed == 1 }
    private var canRelay:Bool { app.active && engine.channel != .demo && !engine.channel.fromHub }
    var body:some View {
        if sender.starting || sender.running { streaming }
        else {
            HStack {
                AirPlayPicker().frame(width:48,height:48)
                VStack(alignment:.leading,spacing:3) {
                    Text("AirPlay").font(.headline)
                    Text(app.t("Select a nearby TV or speaker.","اختار تلفزيون أو سماعة قريبة.")).font(.subheadline).foregroundStyle(Color.quiet)
                }
            }
            if canRelay {
                Divider()
                if app.library.link == nil {
                    Text(app.t("To send a QR broadcast, link this profile to ATTA Desktop on the same Wi-Fi.",
                               "علشان تبث بكود QR، اربط الملف ده ببرنامج ATTA على الكمبيوتر على نفس الواي فاي."))
                        .font(.subheadline).foregroundStyle(Color.quiet)
                    Button { close(.devices) } label:{
                        Label(app.t("Close player and link","إغلاق المشغّل والربط"),systemImage:"link")
                    }.buttonStyle(BlueButton()).disabled(!engine.mayMove)
                } else {
                    RelayStatus(agent:agent)
                    sharingOptions
                    if !engine.channel.isLocalCopy,let link = app.library.link,
                       app.library.source(for:engine.channel)?.id == link.source {
                        transfer
                    }
                }
            }
        }
    }
    @ViewBuilder private var sharingOptions:some View {
        Text(app.t("Broadcast on Wi-Fi","بث على الواي فاي")).font(.headline)
        Text(app.t("The linked desktop relays this picture to devices you invite. Only share media you may broadcast. A new code admits one viewer for two minutes.",
                   "الكمبيوتر المرتبط بيوصل الصورة للأجهزة اللي تدعوها. شارك بس اللي عندك حق تبثه. كل كود صالح لاستخدام واحد خلال دقيقتين."))
            .font(.footnote).foregroundStyle(Color.quiet)
        if !sender.issue.isEmpty {
            let audio = sender.issue == "no_audio"
            Text(audio ? app.t("This track can't share audio. Use AirPlay or send picture only.",
                               "الصوت مش متاح للمشاركة في المسار ده. استخدم AirPlay أو ابعت الصورة بس."):
                app.t("Unable to start. Check Wi-Fi, the desktop and source permissions.",
                      "تعذّر البدء. راجع الواي فاي والكمبيوتر وسماح المصدر بالمشاركة."))
                .font(.subheadline).foregroundStyle(.orange)
        }
        if !allowed {
            Text(app.t("Play at normal speed on this screen. Stop any recording, Picture in Picture or pending transfer.",
                       "شغّل بالسرعة العادية على الشاشة دي، وأنهِ أي تسجيل أو نافذة عائمة أو نقل معلّق."))
                .font(.footnote).foregroundStyle(Color.ice)
            if engine.mayMove,!engine.floating.playing,!engine.player.isExternalPlaybackActive {
                Button(app.t("Resume at 1×","تشغيل بالسرعة العادية")) {
                    if !engine.live { engine.adjustSpeed(1) }
                    engine.resume()
                }.buttonStyle(.bordered)
            }
        }
        Button { start(silent:false) } label:{
            Label(app.t("Share video and audio","مشاركة الصوت والصورة"),systemImage:"dot.radiowaves.left.and.right")
        }.buttonStyle(BlueButton()).disabled(!allowed || !agent.connected)
        Button { start(silent:true) } label:{
            Label(app.t("Share picture only","مشاركة الصورة فقط"),systemImage:"speaker.slash")
        }.buttonStyle(BlueButton(plain:true)).disabled(!allowed || !agent.connected)
    }
    private func start(silent:Bool) {
        guard allowed else { return }
        sender.begin(engine.channel,app:app,player:engine.player,videoOnly:silent)
    }
    @ViewBuilder private var streaming:some View {
        HStack {
            if sender.ready { Circle().fill(.mint).frame(width:10,height:10) }
            else { ProgressView().controlSize(.small) }
            Text(sender.ready ? app.t("Live on Wi-Fi","بث على الواي فاي"):app.t("Preparing broadcast…","تجهيز البث…")).font(.headline)
            Spacer()
            Label("\(sender.viewers)",systemImage:"person.2.fill").monospacedDigit()
        }
        if sender.ready,!sender.invite.isEmpty {
            TVDestination(code:sender.invite,expires:sender.until) { await sender.refreshCode() }
            TimelineView(.periodic(from:.now,by:1)) { context in
                let left = max(0,Int(ceil(sender.until.timeIntervalSince(context.date))))
                VStack(spacing:10) {
                    if left > 0 {
                        TicketImage(code:sender.invite).frame(width:181,height:181)
                        Text(app.t("Scan on the other device","امسح الكود بالجهاز التاني")).font(.headline)
                        Text(app.t("Single use  ·  ","استخدام واحد  ·  ")+TimeLabel.isolated(TimeLabel.clock(Double(left))))
                            .monospacedDigit().font(.subheadline).foregroundStyle(Color.ice)
                    } else { Text(app.t("Code expired. Connected viewers can keep watching.","انتهت صلاحية الكود. الأجهزة المتصلة تقدر تكمّل.")) }
                }.frame(maxWidth:.infinity)
            }
            Button { Task { await sender.refreshCode() } } label:{
                Label(app.t("New code","كود جديد"),systemImage:"arrow.clockwise")
            }.buttonStyle(BlueButton(plain:true))
        }
        Button { sender.stop() } label:{ Label(app.t("Stop broadcast","إيقاف البث"),systemImage:"stop.circle.fill") }
            .buttonStyle(BlueButton())
    }
    @ViewBuilder private var transfer:some View {
        Divider()
        Text(app.t("Move playback","نقل التشغيل")).font(.headline)
        Text(app.t("The other device must accept. This stream closes before the other starts.",
                   "الجهاز التاني لازم يوافق. التشغيل هنا بيقف قبل ما يبدأ هناك.")).font(.footnote).foregroundStyle(Color.quiet)
        if agent.peers.isEmpty {
            Text(app.t("Open ATTA on the linked device.","افتح ATTA على الجهاز المرتبط.")).foregroundStyle(Color.ice)
        }
        ForEach(agent.peers) { peer in
            Button { Task { await agent.offer(peer,app:app) } } label:{
                HStack {
                    Image(systemName:"arrow.right.arrow.left")
                    Text(verbatim:peer.name).lineLimit(2)
                    Spacer()
                    if peer.playing { Text(app.t("Busy","مشغول")).font(.caption) }
                }
            }.buttonStyle(BlueButton(plain:true))
                .disabled(peer.playing || agent.offered || !agent.connected || !engine.mayMove || !engine.isReady || engine.floating.playing)
        }
    }
}

struct ClipControls:View {
    @EnvironmentObject var app:Session
    @ObservedObject var engine:Playback
    @ObservedObject var clips:ClipController
    @State private var from = 0.0
    @State private var to = 0.0
    @State private var trim = false
    @State private var kind = ClipMode.combined
    var body:some View {
        let limit = engine.timeline.end
        Text(app.t("Save the media itself, without controls or notifications. Up to one hour per clip.",
                   "احفظ المقطع الأصلي من غير أزرار أو إشعارات، لحد ساعة لكل مقطع."))
            .font(.footnote).foregroundStyle(Color.quiet)
        Toggle(app.t("Also save images and videos in Photos","إضافة الصور والفيديو لتطبيق الصور كمان"),isOn:$clips.savePhotos)
            .font(.subheadline).tint(Color.electric)
        if engine.channel.isLocalCopy,limit > 1 {
            Picker(app.t("Mode","الوضع"),selection:$trim) {
                Text(app.t("Record from here","من الموضع الحالي")).tag(false)
                Text(app.t("Trim","اقتطاع")).tag(true)
            }.pickerStyle(.segmented)
        }
        if trim && limit > 1 {
            timeSlider(app.t("From","من"),value:$from,range:0...max(0.1,limit-0.5))
                .onChange(of:from) { _,value in to = max(value+0.5,min(to,value+ClipRange.limit,limit)) }
            timeSlider(app.t("To","إلى"),value:$to,range:from...max(from+0.5,min(limit,from+ClipRange.limit)))
            Text(app.t("Length ","مدة المقطع ")+TimeLabel.isolated(TimeLabel.clock(to-from))).foregroundStyle(Color.ice)
            Picker(app.t("Format","نوع التسجيل"),selection:$kind) {
                ForEach(ClipMode.allCases) { mode in Text(mode.name(app.arabic)).tag(mode) }
            }.pickerStyle(.segmented)
            Button(app.t("Save selection","حفظ الجزء المحدد")) {
                guard let asset = engine.player.currentItem?.asset,engine.personal,engine.mayMove else { return }
                do {
                    let cut = try ClipRange(start:from,end:to,duration:limit)
                    try clips.begin(engine.channel,asset:asset,at:cut.start,scope:app.extraScope,mode:kind)
                    clips.finish(at:cut.stop,app:app) { [weak engine] value in engine?.show(value) }
                    engine.panel = nil
                } catch { engine.show(app.t("Check the selected range","راجع بداية ونهاية المقطع")) }
            }.buttonStyle(BlueButton()).disabled(to-from < 0.35 || !engine.mayMove)
        } else {
            ForEach(ClipMode.allCases) { mode in
                Button { engine.startClip(mode) } label:{
                    Label(mode.name(app.arabic),systemImage:mode.symbol)
                }.buttonStyle(BlueButton(plain:mode != .combined)).disabled(!engine.mayMove || engine.done)
            }
            Text(app.t("Tap the red stop icon to finish. Audio files stay in Watch center.",
                       "اضغط زر الإيقاف الأحمر للحفظ. ملفات الصوت هتلاقيها في مركز المشاهدة."))
                .font(.footnote).foregroundStyle(Color.quiet)
        }
        Color.clear.frame(height:1).onAppear {
            from = max(0,min(engine.timeline.head,limit-1))
            to = min(limit,from+30)
        }
    }
    private func timeSlider(_ title:String,value:Binding<Double>,range:ClosedRange<Double>) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(title+"  "+TimeLabel.isolated(TimeLabel.clock(value.wrappedValue))).font(.subheadline.monospacedDigit())
            Slider(value:value,in:range).environment(\.layoutDirection,.leftToRight).accessibilityLabel(title)
        }
    }
}
