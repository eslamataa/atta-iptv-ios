import SwiftUI

enum LibrarySuggestions {
    static func shortlist(_ library:Library,similar:Channel? = nil,includeLive:Bool = false) -> [Channel] {
        let items = library.scope
        var ranking = [String:Int]()
        let seen = library.history
        if let similar { ranking[similar.group,default:0] += 20 }
        else {
            for value in items where !value.group.isEmpty {
                if library.starred.contains(value.id) { ranking[value.group,default:0] += 4 }
                if seen[value.id] != nil { ranking[value.group,default:0] += 1 }
            }
        }
        var scores = [String:Int]()
        let words = PublicText.terms(similar?.details?.synopsis ?? "")
        let choices = items.filter { value in
            value.id != similar?.id && (includeLive || value.kind != .live) && value.kind != .episode && seen[value.id]?.completed != true
        }
        for value in choices {
            if Task.isCancelled { return [] }
            let group = min(25,ranking[value.group] ?? 0)
            let common = words.isEmpty ? 0:words.intersection(PublicText.terms(value.details?.synopsis ?? "")).count
            let format = similar?.kind == value.kind ? 3:0
            scores[value.id] = group + min(common,10)*3 + format + (value.logo == nil ? 0:1)
        }
        let sorted = choices.sorted { (scores[$0.id] ?? 0) > (scores[$1.id] ?? 0) }
        var taken = [String:Int](), result = [Channel]()
        for row in sorted {
            if taken[row.group,default:0] >= 5 { continue }
            taken[row.group,default:0] += 1;result.append(row)
            if result.count == 24 { break }
        }
        if result.count < 12 {
            let first = Set(result.map(\.id))
            result += sorted.lazy.filter { !first.contains($0.id) }.prefix(12-result.count)
        }
        return result
    }
}
struct DiscoverPage: View {
    @EnvironmentObject var app: Session
    @State private var options = [Channel]()
    @State private var includeLive = false
    @State private var offset = 0
    @State private var loading = true
    var body: some View {
        LazyVStack(alignment:.leading,spacing:14) {
            HStack {
                Label(app.t("From your library","من مكتبتك"),systemImage:"sparkles").font(.title2.bold())
                Spacer()
                Button { offset += 1 } label:{ Image(systemName:"shuffle").frame(width:48,height:44) }.accessibilityLabel(app.t("Shuffle","تغيير الاقتراحات"))
            }
            Text(app.t("Based on the categories you watch and favorite. Pick a title to ask about it. Recommendations run on this device.",
                       "حسب الأقسام اللي بتشاهدها وتضيفها للمفضلة. اختر عنوانًا للسؤال عنه. الاقتراحات بتتجهز على جهازك.")).font(.callout).foregroundStyle(Color.quiet)
            Toggle(app.t("Include live TV","تضمين القنوات المباشرة"),isOn:$includeLive)
            if loading { ProgressView() }
            else if options.isEmpty { ContentUnavailableView(app.t("No new titles","مفيش عناوين جديدة"),systemImage:"film") }
            ForEach(options) { option in
                HStack {
                    ChannelRow(item:option) { app.openTitle(option,within:options) }
                    Button { app.route = .ask(option) } label:{ Image(systemName:"sparkles").frame(width:44,height:44) }.accessibilityLabel(app.t("Ask","اسأل"))
                }.padding(.horizontal,10).background(Color.surface,in:.rect(cornerRadius:15))
            }
        }.task(id:"\(includeLive)-\(offset)") {
            loading = true
            let lib = app.library,live = includeLive
            let rows = await Task.detached(priority:.userInitiated) { LibrarySuggestions.shortlist(lib,includeLive:live) }.value
            guard !Task.isCancelled else { return }
            options = offset > 0 ? rows.shuffled():rows
            loading = false
        }
    }
}

struct SubtitleBrowser: View {
    @EnvironmentObject var app: Session
    let item:Channel
    @Binding var cues:[SubtitleCue]
    let seek:(Double)->Void
    @State private var query = ""
    @State private var browser = false
    @State private var results = [SubtitleCue]()
    @State private var removing = false
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Button { browser = true } label:{ Label(app.t("Import SRT / VTT","استيراد SRT / VTT"),systemImage:"captions.bubble") }.buttonStyle(BlueButton(plain:true))
                if !cues.isEmpty {
                    Button(role:.destructive) { removing = true } label:{ Image(systemName:"trash").frame(width:44,height:44) }.accessibilityLabel(app.t("Delete subtitles","حذف الترجمة"))
                }
            }
            if !cues.isEmpty {
                TextField(app.t("Find a line…","ابحث عن جملة…"),text:$query).field()
                ForEach(results) { cue in
                    Button { seek(cue.start) } label:{
                        HStack(alignment:.top,spacing:12) {
                            Text(TimeLabel.isolated(TimeLabel.clock(cue.start))).font(.callout.monospacedDigit().bold()).foregroundStyle(Color.ice)
                            Text(verbatim:cue.text).foregroundStyle(.white).multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName:"play.fill")
                        }.padding(.vertical,7)
                    }.buttonStyle(.plain)
                }
            }
        }.task(id:query+"#\(cues.count)"+(cues.first?.id ?? "")) {
            let term = query,list = cues
            if !term.isEmpty { try? await Task.sleep(for:.milliseconds(170)) }
            guard !Task.isCancelled else { return }
            let rows = await Task.detached(priority:.userInitiated) { Dialogue.results(term,cues:list) }.value
            if !Task.isCancelled { results = rows }
        }.fileImporter(isPresented:$browser,allowedContentTypes:Dialogue.types) { result in
            guard case .success(let url) = result else { return }
            let scope = app.extraScope
            Task {
                do {
                    let list = try await Extras.shared.add(url,item:item,scope:scope)
                    if scope == app.extraScope { cues = list; query = ""; results = Dialogue.results("",cues:list) }
                } catch { app.notice = "subtitle" }
            }
        }.confirmationDialog(app.t("Delete these subtitles?","حذف الترجمة؟"),isPresented:$removing,titleVisibility:.visible) {
            Button(app.t("Delete","حذف"),role:.destructive) {
                Task { do { try await Extras.shared.removeSubtitles(item,app.extraScope); cues = [];results = [] } catch { app.show(error) } }
            }
        }
    }
}
