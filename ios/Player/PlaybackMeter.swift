import AVFoundation
import SwiftUI

struct PlaybackMeter:View {
    @ObservedObject var engine:Playback
    @EnvironmentObject var app:Session
    private var clock:Timeline { engine.timeline }
    private var now:Double { engine.drag ?? clock.head }
    private var fraction:Double { clock.canSeek ? min(1,max(0,(now-clock.start)/clock.length)):0 }
    private var edge:Bool { clock.remaining < 3 }
    var body:some View {
        VStack(spacing:0) {
            if clock.canSeek {
                GeometryReader { geo in
                    let width = max(2,geo.size.width)
                    let thickness:CGFloat = engine.drag == nil ? 4.5:7
                    ZStack(alignment:.leading) {
                        Capsule().fill(.white.opacity(0.26)).frame(height:thickness)
                        Capsule().fill(.white.opacity(0.28)).frame(width:width*clock.buffer,height:thickness)
                        Capsule().fill(LinearGradient(colors:[Color.electric,Color.ice],startPoint:.leading,endPoint:.trailing))
                            .frame(width:width*fraction,height:thickness)
                        Circle().fill(.white).frame(width:engine.drag == nil ? 13:17,height:engine.drag == nil ? 13:17)
                            .shadow(color:Color.brand.opacity(0.8),radius:4).offset(x:width*fraction-(engine.drag == nil ? 6.5:8.5))
                    }.frame(height:34)
                        .overlay(alignment:.bottomLeading) {
                            if let time = engine.drag {
                                ScrubInfo(item:engine.channel,asset:engine.player.currentItem?.asset,position:time,relative:time-clock.start)
                                    .frame(width:152)
                                    .offset(x:max(0,min(width-152,width*fraction-76)),y:-27).allowsHitTesting(false)
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance:0,coordinateSpace:.local)
                            .onChanged { drag in
                                guard engine.mayMove else { return }
                                engine.drag = clock.time(at:drag.location.x/width)
                            }
                            .onEnded { drag in
                                engine.seek(clock.time(at:drag.location.x/width))
                            })
                }.frame(height:34).environment(\.layoutDirection,.leftToRight)
                    .accessibilityElement(children:.ignore)
                    .accessibilityLabel(app.t("Playback position","موضع التشغيل"))
                    .accessibilityValue(TimeLabel.clock(now-clock.start))
                    .accessibilityAdjustableAction { direction in
                        engine.seek(clock.head+Double(engine.jump)*(direction == .increment ? 1:-1))
                    }
            }
            HStack(spacing:16) {
                if engine.live {
                    Button { if clock.canSeek { engine.latest() } } label:{
                        HStack(spacing:7) {
                            Circle().fill(edge ? Color.red:.orange).frame(width:8,height:8)
                            Text(edge ? app.t("LIVE","مباشر"):app.t("Go live","العودة للمباشر")).bold()
                        }.padding(.horizontal,11).frame(minHeight:28)
                            .background(.white.opacity(0.13),in:.capsule)
                    }.buttonStyle(.plain)
                    Spacer(minLength:0)
                    if clock.canSeek {
                        metric(app.t("Behind live","التأخير"),TimeLabel.clock(clock.end-now))
                        Spacer(minLength:0)
                        metric(app.t("Available","المتاح"),TimeLabel.clock(clock.length))
                    }
                } else {
                    Text(verbatim:TimeLabel.isolated(TimeLabel.clock(now-clock.start)+"  /  "+(clock.canSeek ? TimeLabel.clock(clock.length):"--:--")))
                        .font(.system(.subheadline,design:.rounded).bold())
                        .accessibilityLabel(app.t("Elapsed and total","المنقضي والمدة"))
                        .accessibilityValue(TimeLabel.clock(now-clock.start)+" / "+TimeLabel.clock(clock.length))
                    if clock.canSeek {
                        Spacer(minLength:0)
                        metric(app.t("Remaining","المتبقي"),TimeLabel.clock(max(0,clock.end-now)))
                        Spacer(minLength:0)
                        if engine.running {
                            let date = Date().addingTimeInterval(max(0,clock.end-now)/max(0.5,engine.speed))
                            metric(app.t("Ends","الانتهاء"),date.formatted(.dateTime.hour().minute().locale(Locale(identifier:app.arabic ? "ar_EG":"en_US"))))
                        } else {
                            Label(engine.done ? app.t("Finished","انتهى"):engine.loading ? app.t("Loading","جارٍ الفتح"):app.t("Paused","متوقف مؤقتًا"),
                                  systemImage:engine.done ? "checkmark.circle.fill":engine.loading ? "hourglass":"pause.circle.fill")
                                .foregroundStyle(Color.ice)
                        }
                    } else { Spacer(minLength:0) }
                }
            }.font(.footnote.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.76)
                .shadow(color:.black,radius:3,y:1).frame(minHeight:20)
        }
    }
    private func metric(_ title:String,_ value:String) -> some View {
        HStack(spacing:7) {
            Text(verbatim:title).foregroundStyle(.white)
            Text(verbatim:TimeLabel.isolated(value)).foregroundStyle(Color.ice).font(.system(.subheadline,design:.rounded).bold())
        }.accessibilityElement(children:.combine)
    }
}

private struct ScrubInfo:View {
    let item:Channel
    let asset:AVAsset?
    let position:Double
    let relative:Double
    @State private var frame:CGImage?
    var body:some View {
        VStack(spacing:3) {
            if let frame {
                Image(decorative:frame,scale:1).resizable().scaledToFit().frame(width:140,height:76).clipShape(.rect(cornerRadius:7))
            }
            Text(verbatim:TimeLabel.clock(relative)).font(.caption.bold().monospacedDigit())
        }.padding(6).background(.black.opacity(0.88),in:.rect(cornerRadius:10))
        .task(id:Int(min(604800,max(0,position))*2)) {
            // Only read from a local file. Never seek a second provider connection.
            guard item.isLocalCopy,let source = asset as? AVURLAsset,source.url.isFileURL else { return }
            do { try await Task.sleep(for:.milliseconds(105)) } catch { return }
            let generator = AVAssetImageGenerator(asset:source)
            generator.maximumSize = CGSize(width:360,height:180)
            generator.appliesPreferredTrackTransform = true
            let time = CMTime(seconds:position,preferredTimescale:600)
            let result = try? await generator.image(at:time)
            if !Task.isCancelled { frame = result?.image }
        }
    }
}
