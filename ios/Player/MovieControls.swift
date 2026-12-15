import AVFoundation
import SwiftUI

struct RecordingBadge:View {
    @EnvironmentObject var app:Session
    @ObservedObject var engine:Playback
    @ObservedObject var clips:ClipController
    @ObservedObject var sharing:BroadcastController
    var body:some View {
        if clips.recording {
            Button { engine.finishClip() } label:{
                Label(TimeLabel.isolated(TimeLabel.clock(engine.timeline.head-clips.start)),systemImage:"stop.circle.fill")
                    .monospacedDigit().foregroundStyle(.white).padding(.horizontal,12).frame(minHeight:40)
                    .background(Color.red.opacity(0.85),in:.capsule)
            }.accessibilityLabel(app.t("Stop and save","إيقاف وحفظ"))
        } else if clips.exporting {
            ProgressView().tint(.white).frame(width:42,height:42).accessibilityLabel(app.t("Saving","جارٍ الحفظ"))
        } else if sharing.running || sharing.starting {
            Button { engine.panel = .airplay } label:{
                Label("\(sharing.viewers)",systemImage:"dot.radiowaves.left.and.right").font(.footnote.bold())
                    .foregroundStyle(.white).padding(.horizontal,14).frame(minHeight:40)
                    .background(Color.electric.opacity(0.92),in:.capsule)
            }.accessibilityLabel(app.t("Manage broadcast","إدارة البث"))
        }
    }
}

struct MovieControls:View {
    @EnvironmentObject var app:Session
    @ObservedObject var engine:Playback
    @ObservedObject var clips:ClipController
    @ObservedObject var sharing:BroadcastController
    @ObservedObject var pip:FloatingPlayer
    @ObservedObject var saves:SaveQueue
    let close:(LibraryRoute?)->Void
    private var item:Channel { engine.channel }
    private var inLibrary:Bool { app.libraryAvailable && item != .demo && !item.isLocalCopy && !item.fromHub }
    private var selected:Bool { app.library.starred.contains(item.id) }
    private var ready:Bool { engine.isReady && !pip.playing }
    private var move:Bool { engine.mayMove && !pip.playing && !app.relay.offered }
    private var allowCut:Bool { app.libraryAvailable && item != .demo && engine.personal && !engine.live }
    private var moments:Bool { inLibrary && !engine.live }
    var body:some View {
        ZStack {
            LinearGradient(stops:[
                .init(color:.black.opacity(0.79),location:0),
                .init(color:.clear,location:0.26),
                .init(color:.clear,location:0.55),
                .init(color:.black.opacity(0.52),location:0.75),
                .init(color:.black.opacity(0.92),location:1)
            ],startPoint:.top,endPoint:.bottom).ignoresSafeArea().allowsHitTesting(false)
            if engine.issue.isEmpty && !engine.loading && !pip.playing {
                center.frame(maxWidth:.infinity,maxHeight:.infinity).ignoresSafeArea()
            }
            VStack(spacing:0) {
                top
                Spacer(minLength:0)
                if engine.issue.isEmpty {
                    PlaybackMeter(engine:engine).padding(.horizontal,9)
                    tray
                }
            }.padding(.horizontal,10)
        }
    }
    private var top:some View {
        HStack(spacing:6) {
            PlayerIcon("chevron.down",app.t("Close player","إغلاق المشغّل")) { close(nil) }
            VStack(alignment:.leading,spacing:1) {
                Text(verbatim:item.title).font(.headline).lineLimit(1).shadow(color:.black,radius:2)
                if item.kind == .episode,let s = item.details?.season,let n = item.details?.number {
                    Text(app.t("Season \(s)  ·  Episode \(n)","الموسم \(s)  ·  الحلقة \(n)"))
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.ice)
                } else if !item.group.isEmpty && !item.fromHub {
                    Text(verbatim:item.group).font(.caption.weight(.medium)).lineLimit(1).foregroundStyle(Color.ice)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
            RecordingBadge(engine:engine,clips:clips,sharing:sharing)
            if inLibrary {
                PlayerIcon(selected ? "heart.fill":"heart",app.t("Favorite","المفضلة"),active:selected) {
                    let target = item
                    Task {
                        do { try await app.star(target);engine.resetOverlay() }
                        catch { engine.show(app.t("Unable to save changes","تعذّر حفظ التغييرات")) }
                    }
                }
            }
            if engine.inSeries || (engine.live && !item.fromHub) {
                PlayerIcon("list.bullet.rectangle",engine.live ? app.t("Channels","القنوات"):app.t("Episodes","الحلقات")) {
                    engine.panel = engine.live ? .channels:.episodes
                }
            }
            PlayerIcon("rectangle.on.rectangle",app.t("Share or transfer playback","مشاركة أو نقل المشاهدة"),active:sharing.running) { if app.allow(.broadcast) { engine.panel = .airplay } }
            if app.active && !sharing.running && !sharing.starting { AirPlayPicker().frame(width:44,height:44) }
        }.frame(minHeight:48)
    }
    private var center:some View {
        HStack(spacing:14) {
            if engine.catalog.count > 1 {
                PlayerIcon("backward.end.fill",app.t("Previous","السابق"),disable:!move || !engine.hasPrevious) { engine.move(-1) }
            }
            if engine.timeline.canSeek {
                skip(-1)
            }
            Button { engine.toggle() } label:{
                Image(systemName:engine.done ? "arrow.counterclockwise":engine.running ? "pause.fill":"play.fill")
                    .flipsForRightToLeftLayoutDirection(false).font(.system(size:28,weight:.bold)).foregroundStyle(.white)
                    .frame(width:66,height:66).background(.black.opacity(0.47),in:.circle)
                    .overlay(Circle().stroke(.white.opacity(0.45),lineWidth:1.3))
            }.buttonStyle(.plain).accessibilityLabel(engine.running ? app.t("Pause","إيقاف مؤقت"):app.t("Play","تشغيل"))
            if engine.timeline.canSeek { skip(1) }
            if engine.catalog.count > 1 {
                PlayerIcon("forward.end.fill",app.t("Next","التالي"),disable:!move || !engine.hasNext) { engine.move(1) }
            }
        }.environment(\.layoutDirection,.leftToRight)
    }
    private func skip(_ n:Int) -> some View {
        let seconds = engine.jump
        let symbol = (n > 0 ? "goforward.":"gobackward.")+String(seconds)
        let label = n > 0 ? app.t("Forward \(seconds) seconds","تقديم \(seconds) ثانية"):app.t("Back \(seconds) seconds","رجوع \(seconds) ثانية")
        return PlayerIcon(symbol,label,large:true,disable:!move) {
            engine.seek(engine.timeline.head+Double(n*seconds))
        }.background(.black.opacity(0.35),in:.circle)
    }
    private var tray:some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:5) {
                playbackButtons
                editingButtons
                extras
            }.frame(minHeight:46).padding(.horizontal,3)
        }.scrollBounceBehavior(.basedOnSize,axes:.horizontal)
            .defaultScrollAnchor(.leading)
            .fixedSize(horizontal:false,vertical:true)
    }
    @ViewBuilder private var playbackButtons:some View {
        PlayerIcon(engine.mute ? "speaker.slash.fill":"speaker.wave.2.fill",app.t("Volume and audio","الصوت والمسارات")) { engine.panel = .sound }
        if !engine.live {
            Button { engine.panel = .speed } label:{
                Text(verbatim:TimeLabel.isolated(String(format:"%g×",engine.speed))).font(.subheadline.bold()).monospacedDigit()
                    .frame(minWidth:46,minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!move).accessibilityLabel(app.t("Playback speed","سرعة التشغيل"))
        }
        PlayerIcon("captions.bubble",app.t("Subtitles and dialogue","الترجمة والحوار"),active:engine.chosenText >= 0 || (!engine.cues.isEmpty && engine.subtitlesEnabled)) { engine.panel = .captions }
        if !item.isLocalCopy {
            Button { engine.panel = .quality } label:{
                Text(verbatim:TimeLabel.isolated(engine.actualSize.isEmpty ? "HD":engine.actualSize))
                    .font(.system(.caption,design:.rounded).bold()).padding(.horizontal,7).padding(.vertical,3)
                    .overlay(RoundedRectangle(cornerRadius:5).stroke(.white.opacity(0.7)))
                    .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(app.t("Picture quality","جودة الفيديو"))
        }
        PlayerIcon(engine.size.icon,engine.size.label(app.arabic)) {
            switch engine.size { case .full:engine.size = .fit;case .fit:engine.size = .stretch;case .stretch:engine.size = .full }
            engine.show(engine.size.label(app.arabic));engine.resetOverlay()
        }
        if pip.supported {
            PlayerIcon(pip.active ? "pip.exit":"pip.enter",app.t("Picture in Picture","نافذة عائمة"),active:pip.active,
                       disable:!move && !pip.active || !pip.available && !pip.active || pip.pending) { pip.toggle() }
        }
        if engine.live && !item.fromHub {
            PlayerIcon("calendar",app.t("Program guide","دليل البرامج")) { engine.panel = .guide }
        }
        if inLibrary {
            PlayerIcon("sparkles",app.t("Ask ATTA","اسأل ATTA"),disable:!move) { if app.allow(.ai) {close(.ask(item))} }
        }
    }
    @ViewBuilder private var editingButtons:some View {
        if allowCut {
            PlayerIcon("camera",app.t("Save frame","حفظ لقطة"),disable:!ready || !move) { engine.captureFrame() }
            PlayerIcon(clips.recording ? "stop.circle.fill":"record.circle",app.t("Make a clip","تسجيل مقطع"),active:clips.recording,
                       disable:!clips.recording && (!ready || !move)) {
                if clips.recording { engine.finishClip() } else if app.allow(.record) { engine.panel = .capture }
            }
        }
        if inLibrary && AssetRights.download(item) {
            PlayerIcon("arrow.down.circle",app.t("Download","تحميل"),active:saves.running,disable:saves.running) {
                guard app.allow(.download) else { return }
                saves.add([item],app:app)
                engine.show(app.t("Added to downloads","اتضاف للتحميلات"))
            }
        }
        if moments {
            PlayerIcon("bookmark",app.t("Save moment","حفظ لحظة"),disable:!ready) { engine.bookmark() }
            PlayerIcon("bookmark.square",app.t("Saved moments","اللحظات المحفوظة")) { engine.panel = .moments }
        }
    }
    @ViewBuilder private var extras:some View {
        if engine.timeline.canSeek {
            PlayerIcon("clock.arrow.circlepath",app.t("Jump to time","انتقال لوقت محدد"),disable:!move) { engine.panel = .jump }
        }
        PlayerIcon("moon.zzz",app.t("Sleep timer","مؤقت النوم"),active:engine.timerEnd != nil) { engine.panel = .settings }
        PlayerIcon("sun.max",app.t("Brightness","السطوع")) { engine.panel = .sound }
        PlayerIcon("lock.open",app.t("Lock controls","قفل التحكم")) { engine.locked = true;engine.showControls = false }
    }
}
