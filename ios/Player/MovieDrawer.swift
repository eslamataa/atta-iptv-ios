import AVFoundation
import SwiftUI

extension MoviePanel {
    func label(_ ar:Bool) -> String {
        switch self {
        case .sound:ar ? "الصوت والسطوع":"Audio & brightness"
        case .captions:ar ? "الترجمة والحوار":"Subtitles & dialogue"
        case .channels:ar ? "القنوات":"Live channels"
        case .airplay:ar ? "مشاركة المشاهدة":"Share playback"
        case .speed:ar ? "سرعة التشغيل":"Playback speed"
        case .quality:ar ? "جودة الفيديو":"Picture quality"
        case .capture:ar ? "تسجيل مقطع":"Make a clip"
        case .settings:ar ? "مؤقت النوم":"Sleep timer"
        case .guide:ar ? "دليل البرامج":"Program guide"
        case .episodes:ar ? "الحلقات":"Episodes"
        case .moments:ar ? "اللحظات المحفوظة":"Saved moments"
        case .jump:ar ? "انتقال لوقت محدد":"Jump to time"
        }
    }
}

struct MovieDrawer:View {
    @EnvironmentObject private var app:Session
    @ObservedObject var engine:Playback
    let panel:MoviePanel
    let close:(LibraryRoute?)->Void
    @State private var jump = ""
    private func hide() { withAnimation(.easeOut(duration:0.16)) { engine.panel = nil } }
    var body:some View {
        GeometryReader { geometry in
            let wide = panel == .captions || panel == .airplay || panel == .episodes
            let width = min(geometry.size.width,wide ? 460:364)
            ZStack(alignment:.trailing) {
                Color.black.opacity(0.25).ignoresSafeArea().contentShape(Rectangle()).onTapGesture { hide() }
                    .accessibilityHidden(true)
                VStack(spacing:0) {
                    HStack(spacing:10) {
                        Text(panel.label(app.arabic)).font(.headline).lineLimit(2)
                        Spacer(minLength:0)
                        PlayerIcon("xmark",app.t("Close","إغلاق")) { hide() }
                    }.padding(.leading,16).padding(.trailing,4).frame(minHeight:48)
                    Divider().overlay(.white.opacity(0.14))
                    if panel == .channels || panel == .episodes {
                        MovieList(engine:engine)
                    } else {
                        ScrollView {
                            VStack(alignment:.leading,spacing:12) { content }
                                .frame(maxWidth:.infinity,alignment:.leading).padding(16)
                        }.scrollDismissesKeyboard(.interactively)
                    }
                }.frame(width:width).frame(maxHeight:.infinity)
                    .background(Color.page.opacity(0.97).ignoresSafeArea())
                    .overlay(alignment:.leading) { Rectangle().fill(Color.brand.opacity(0.25)).frame(width:1) }
                    .accessibilityAddTraits(.isModal)
            }
        }
    }
    @ViewBuilder private var content:some View {
        switch panel {
        case .airplay:SharingControls(engine:engine,sender:engine.broadcast,agent:app.relay,close:close)
        case .capture:ClipControls(engine:engine,clips:engine.clips)
        case .quality:quality
        case .speed:speeds
        case .sound:sound
        case .captions:captions
        case .guide:guide
        case .settings:timer
        case .moments:moments
        case .jump:jumpControls
        case .episodes,.channels:EmptyView()
        }
    }
    private func option(_ text:String,_ selected:Bool = false,icon:String = "",_ action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack {
                if !icon.isEmpty { Image(systemName:icon).foregroundStyle(Color.ice) }
                Text(verbatim:text).lineLimit(3).multilineTextAlignment(.leading)
                Spacer(minLength:3)
                if selected { Image(systemName:"checkmark.circle.fill").foregroundStyle(Color.ice) }
            }.font(.subheadline.weight(.semibold)).frame(minHeight:44).padding(.horizontal,12)
                .background(selected ? Color.electric.opacity(0.34):.white.opacity(0.07),in:.rect(cornerRadius:13))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private var quality:some View {
        Group {
            if !engine.actualSize.isEmpty {
                Label(app.t("Now playing ","جودة التشغيل الآن ")+TimeLabel.isolated(engine.actualSize),systemImage:"display")
                    .font(.headline).foregroundStyle(Color.ice)
            }
            Text(app.t("Limits apply to adaptive streams. Available resolutions depend on the source and your connection.",
                       "الحدود تنطبق على البث المتكيّف. الدقة الفعلية تعتمد على المصدر والاتصال."))
                .font(.footnote).foregroundStyle(Color.quiet)
            ForEach([0,-1,2160,1080,720,480],id:\.self) { height in
                let title = height == 0 ? app.t("Best available","أعلى جودة متاحة"):height == -1 ? app.t("Automatic","تلقائي"):
                    app.t("Up to ","حتى ")+TimeLabel.isolated(height == 2160 ? "4K · 2160p":"\(height)p")
                option(title,engine.quality == height) { engine.setQuality(height);hide() }
            }
        }
    }
    private var speeds:some View {
        ForEach([0.5,0.75,1.0,1.1,1.25,1.5,1.75,2.0],id:\.self) { rate in
            option(TimeLabel.isolated(String(format:"%g×",rate))+(rate == 1 ? app.t("   Normal","   عادي"):""),engine.speed == rate) {
                engine.adjustSpeed(rate);hide()
            }
        }
    }
    private var sound:some View {
        Group {
            HStack {
                PlayerIcon(engine.mute ? "speaker.slash":"speaker.wave.3",app.t("Mute or unmute","كتم أو تشغيل الصوت")) {
                    engine.mute.toggle();engine.player.isMuted = engine.mute
                    if !engine.mute && engine.volume == 0 { engine.changeVolume(0.55) }
                }
                Slider(value:Binding(get:{ engine.mute ? 0:engine.volume },set:{ engine.changeVolume($0) }),in:0...1)
                    .accessibilityLabel(app.t("App volume","صوت التطبيق"))
                Text("\(Int(engine.volume*100))%").font(.footnote.monospacedDigit())
            }.environment(\.layoutDirection,.leftToRight)
            HStack {
                Image(systemName:"sun.max.fill").frame(width:44,height:44)
                Slider(value:Binding(get:{engine.brightness},set:{engine.changeBrightness($0)}),in:0.05...1)
                    .accessibilityLabel(app.t("Brightness","السطوع"))
                Text("\(Int(engine.brightness*100))%").font(.footnote.monospacedDigit())
            }.environment(\.layoutDirection,.leftToRight)
            Text(app.t("Audio tracks","المسارات الصوتية")).font(.headline)
            if let values = engine.audio,!values.options.isEmpty {
                tracks(values,captions:false)
            } else {
                Text(app.t("Original source audio","صوت المصدر الأصلي")).font(.callout).foregroundStyle(Color.quiet)
            }
        }
    }
    private func tracks(_ values:SelectionTracks,captions:Bool) -> some View {
        ForEach(values.options.indices,id:\.self) { index in
            option(values.options[index].displayName,(captions ? engine.chosenText:engine.chosenAudio) == index) {
                engine.selectTrack(index,captions:captions)
            }.disabled(engine.broadcast.running)
        }
    }
    @ViewBuilder private var captions:some View {
        option(app.t("Off","إيقاف"),engine.chosenText == -1 && (engine.cues.isEmpty || !engine.subtitlesEnabled)) {
            engine.selectTrack(-1,captions:true);engine.subtitlesEnabled = false
        }
        if let values = engine.subtitles { tracks(values,captions:true) }
        if !engine.cues.isEmpty {
            option(app.t("Imported subtitles","الترجمة المضافة"),engine.subtitlesEnabled,icon:"captions.bubble") {
                engine.selectTrack(-1,captions:true);engine.subtitlesEnabled = true
            }
            Stepper(value:$engine.offset,in:-30...30,step:0.25) {
                Text(app.t("Delay ","التأخير ")+TimeLabel.isolated(String(format:"%+.2f s",engine.offset))).monospacedDigit()
            }
            Stepper(value:$engine.subtitleSize,in:12...42,step:2) {
                Text(app.t("Text size ","حجم الخط ")+String(Int(engine.subtitleSize)))
            }
        }
        if app.libraryAvailable && engine.channel != .demo && !engine.live {
            SubtitleBrowser(item:engine.channel,cues:$engine.cues) { value in
                guard engine.mayMove else { return }
                engine.seek(value+engine.offset);hide()
            }
        } else if engine.subtitles == nil {
            Text(app.t("This source has no subtitle track.","المصدر مفيهوش مسار ترجمة.")).foregroundStyle(Color.quiet)
        }
    }
    @ViewBuilder private var guide:some View {
        if engine.loadingGuide { ProgressView() }
        else if engine.programs.isEmpty {
            Text(app.t("The source did not supply a schedule for this channel.","المصدر ما وفّرش جدول برامج للقناة دي.")).foregroundStyle(Color.quiet)
            if app.library.source(for:engine.channel)?.provider != nil {
                option(app.t("Refresh","تحديث"),icon:"arrow.clockwise") { engine.guide() }
            }
        } else {
            ForEach(engine.programs) { entry in
                VStack(alignment:.leading,spacing:5) {
                    Text(verbatim:TimeLabel.isolated(entry.start+" – "+entry.end)).font(.caption.bold()).foregroundStyle(Color.ice)
                    Text(verbatim:entry.name).font(.headline)
                    if !entry.synopsis.isEmpty { Text(verbatim:entry.synopsis).font(.footnote).foregroundStyle(Color.quiet) }
                }.padding(.vertical,5)
                Divider()
            }
        }
    }
    @ViewBuilder private var timer:some View {
        if let end = engine.timerEnd {
            Text(end,style:.timer).font(.title.bold().monospacedDigit()).foregroundStyle(Color.ice)
            option(app.t("Cancel timer","إلغاء المؤقت"),icon:"xmark") { engine.timerEnd = nil;hide() }
        }
        ForEach([5,10,15,30,45,60,90,120],id:\.self) { minutes in
            option(String(minutes)+app.t(" minutes"," دقيقة"),icon:"moon") {
                engine.timerEnd = Date().addingTimeInterval(Double(minutes*60));hide()
            }
        }
    }
    @ViewBuilder private var moments:some View {
        let saved = (app.library.moments ?? []).filter { $0.itemID == engine.channel.id }
        option(app.t("Save current position","حفظ الموضع الحالي"),icon:"bookmark") { engine.bookmark() }
        ForEach(saved) { mark in
            HStack {
                option(TimeLabel.isolated(TimeLabel.clock(mark.time)),icon:"play.fill") { engine.seek(mark.time);hide() }
                    .disabled(!engine.mayMove)
                PlayerIcon("trash",app.t("Remove moment","حذف اللحظة")) {
                    Task { do { try await app.removeMoment(mark.id) } catch { app.show(error) } }
                }
            }
        }
    }
    private var jumpControls:some View {
        let t = engine.timeline
        let desired = JumpTime.parse(jump,within:t)
        return Group {
            Text(app.t("Use minutes and seconds, or hours, minutes and seconds.","اكتب الدقائق والثواني أو الساعات والدقائق والثواني."))
                .foregroundStyle(Color.quiet).font(.callout)
            TextField("01:23:45",text:$jump).keyboardType(.numbersAndPunctuation).field().font(.title3.monospacedDigit())
            HStack {
                ForEach(["00",":","30"],id:\.self) { key in
                    Button(key) { if jump.count < 12 { jump += key } }.buttonStyle(.bordered)
                }
                Button { jump = "" } label:{ Image(systemName:"delete.left") }
                    .buttonStyle(.bordered).accessibilityLabel(app.t("Clear","مسح"))
            }.environment(\.layoutDirection,.leftToRight)
            Text(verbatim:TimeLabel.isolated("00:00 – "+TimeLabel.clock(t.length))).font(.footnote.monospacedDigit())
            option(app.t("Go to position","انتقال للموضع"),icon:"forward.fill") {
                if let desired { engine.seek(desired);hide() }
            }.disabled(desired == nil || !engine.mayMove).opacity(desired == nil ? 0.45:1)
        }
    }
}

enum JumpTime {
    static func parse(_ input:String,within t:Timeline) -> Double? {
        guard t.canSeek,!input.isEmpty,input.count <= 12 else { return nil }
        let raw = input.map { ch in ch.wholeNumberValue.map(String.init) ?? String(ch) }.joined()
        guard raw.range(of:#"^(?:[0-9]{1,3}:)?[0-9]{1,2}:[0-9]{1,2}$"#,options:.regularExpression) != nil,
              let value = Dialogue.time(raw),value <= t.length else { return nil }
        return t.start+value
    }
}
