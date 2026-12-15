import SwiftUI

struct PreparedQuestion {
    let query:WorkQuery
    let user:String
    let web:WorkChoice?
    let ar:Bool
    let spoilers:Bool
    let excerpts:[String]
    var rating:String? {
        if let score = web?.rating { return "TVmaze  "+String(format:"%.1f / 10",score) }
        return nil
    }
    var evidence:JSONObject {
        var data:JSONObject = ["language":ar ? "Arabic":"English","title":query.title,"type":query.kind.rawValue,"year":query.year.map(String.init) ?? "",
                               "question":PublicText.clean(user,limit:600),"allowSpoilers":spoilers,"catalogue":query.summary]
        if let web {
            data["chosenWork"] = web.effectiveTitle
            data["webYear"] = web.year
            data["summary"] = PublicText.clean(ar && !web.arabicSummary.isEmpty ? web.arabicSummary:web.summary,limit:1150)
            data["press"] = PublicText.clean(web.reception,limit:950)
            data["rating"] = rating ?? ""
            data["sources"] = web.sources.enumerated().map { "[\($0.offset+1)] "+$0.element.label }
        }
        if !excerpts.isEmpty { data["dialogue"] = excerpts.prefix(6).map { PublicText.clean($0,limit:190) } }
        return data
    }
    var fallback:String {
        var lines = [String]()
        if !query.summary.isEmpty { lines.append(query.summary) }
        if let web {
            let summary = web.snippet(ar)
            if !summary.isEmpty,summary != query.summary { lines.append(summary) }
            if let rating { lines.append(rating) }
            if !web.reception.isEmpty { lines.append(web.reception) }
            else { lines.append(ar ? "لم أجد آراء موثوقة ضمن المصادر المطابقة.":"No reliable reception text was available for this edition.") }
        }
        if !excerpts.isEmpty { lines.append(excerpts.prefix(3).joined(separator:"\n")) }
        if lines.isEmpty { lines = [query.title,ar ? "لا يوجد وصف محفوظ. جرّب مطابقة الويب أو استيراد الترجمة.":"No saved description. Try web matching or import subtitles."] }
        return lines.joined(separator:"\n\n")
    }
}

struct AskPage: View {
    @EnvironmentObject var app: Session
    @State private var title:Channel?
    @State private var search = ""
    @State private var results = [Channel]()
    @State private var question = ""
    @State private var spoilers = false
    @State private var lookup = false
    @State private var allowCloud = false
    @State private var includeLines = false
    @State private var dialogue = false
    @State private var work = [WorkChoice]()
    @State private var selected:WorkChoice?
    @State private var searched = false
    @State private var busy = false
    @State private var response:AnswerLog?
    @State private var routing = ""
    @State private var activity:Task<Void,Never>?
    @State private var history = [AnswerLog]()
    @State private var suggestions = [Channel]()
    @State private var cues = [SubtitleCue]()
    @State private var deleteHistory = false
    @State private var options = false
    @State private var more = false
    @State private var alias = ""
    @State private var lastQuery = ""
    @State private var expandDescription = false
    @State private var flag:AnswerLog?
    @State private var width:CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height
    private let reveal: () -> Void
    init(item:Channel?,reveal:@escaping ()->Void = {}) { _title = State(initialValue:item);self.reveal = reveal }
    private var settings:WatchSettings { app.library.settings }
    private var destination:String {
        ModelRoute.order(for:settings).filter(\.remote).map { $0.name(app.arabic) }.joined(separator:", ")
    }
    private func stop() {
        activity?.cancel(); activity = nil; busy = false
    }
    private func choose(_ channel:Channel?) {
        stop();title = channel;question = "";alias = "";lastQuery = ""
        searched = false;selected = nil;work = [];lookup = false;includeLines = false
        allowCloud = false;dialogue = false;response = nil; routing = ""
        cues = [];suggestions = [];app.notice = "";more = false;expandDescription = false
    }
    private func candidates(_ item:Channel) {
        guard app.allow(.ai) else { return }
        guard !busy else { return }
        let candidate = WorkQuery(item)
        let input = PublicText.title(alias)
        let q = input.isEmpty ? candidate:candidate.withTitle(input)
        guard !q.title.isEmpty else { return }
        let scope = app.extraScope,ar = app.arabic
        busy = true;work = [];selected = nil;response = nil;searched = false;lastQuery = q.title
        app.notice = ""
        activity = Task {
            let matches = await TitleResearch.find(q,ar:ar)
            guard !Task.isCancelled,title?.id == item.id,scope == app.extraScope else { return }
            work = matches
            searched = true; busy = false
        }
    }
    private func confirm(_ row:WorkChoice) {
        guard !busy else { return }
        busy = true
        let ar = app.arabic,scope = app.extraScope
        activity = Task {
            let enriched = await TitleResearch.reviews(row,ar:ar)
            guard !Task.isCancelled,scope == app.extraScope else { return }
            selected = enriched;busy = false;response = nil
        }
    }
    private func answer(_ item:Channel) {
        guard app.allow(.ai) else { return }
        let scope = app.extraScope, prefs = settings,ar = app.arabic
        let text = question.trimmingCharacters(in:.whitespacesAndNewlines)
        let sample = PreviewFacts.summary(item,ar:ar) != nil
        let quick = sample ? app.t("Describe this scene.","اوصف المشهد ده."):app.t("Give a short overview and distinguish reviews from ratings.","لخّص العمل باختصار وفرّق بين آراء الناس والتقييمات.")
        let content = text.isEmpty ? quick:text
        guard !busy, destination.isEmpty || allowCloud, !lookup || selected != nil else { return }
        let excerpt = includeLines ? Dialogue.results(content,cues:cues).prefix(6).map { TimeLabel.clock($0.start)+" "+$0.text }:[]
        let edition = lookup ? selected:nil
        let prepared = PreparedQuestion(query:WorkQuery(item,arabic:ar),user:content,web:edition,ar:ar,spoilers:spoilers,excerpts:excerpt)
        let links = edition?.sources ?? []
        busy = true;app.notice = "";response = nil;routing = ""
        activity = Task {
            do {
                guard app.active && scope==app.extraScope else {throw CancellationError()}
                let result = try await AssistantEngine.shared.run(scope:scope.slot,settings:prefs,data:prepared.evidence,localSummary:prepared.fallback)
                try Task.checkCancellation()
                guard app.extraScope == scope,title?.id == item.id else { return }
                let source = result.fallback ? app.t("Source excerpts","مقتطفات من المصادر"):result.provider.name(ar)
                let entry = AnswerLog(itemID:item.id,title:item.title,question:content,answer:result.answer,source:source,links:links)
                response = entry
                reveal()
                routing = result.attempts.compactMap { ModelRoute(rawValue:$0)?.name(ar) }.joined(separator:ar ? " ← ":" → ")
                try await Extras.shared.save(entry,scope)
                history = try await Extras.shared.history(scope)
            } catch { if !Task.isCancelled { app.show(error) } }
            if !Task.isCancelled { busy = false }
        }
    }
    private func links(_ values:[ResearchLink]) -> some View {
        VStack(alignment:.leading,spacing:2) {
            ForEach(Array(values.enumerated()),id:\.element.id) { index,row in
                if let checked = ResearchLink.checked(row.label,row.url.absoluteString) {
                    Link(destination:checked.url) { Label("[\(index+1)] "+checked.label,systemImage:"arrow.up.right.square").font(.callout.weight(.medium)).frame(minHeight:38) }
                        .foregroundStyle(Color.ice)
                }
            }
        }
    }
    private var librarySearch:some View {
        LazyVStack(alignment:.leading,spacing:11) {
            Text(app.t("Choose a title from your library first.","اختار عملًا من مكتبتك أولًا.")).font(.title3.bold())
            HStack {
                TextField(app.t("Movie, series or live channel","فيلم أو مسلسل أو قناة"),text:$search).autocorrectionDisabled()
                VoiceInput(text:$search)
            }.padding(.horizontal,12).background(Color.surface,in:.rect(cornerRadius:14))
            if results.isEmpty { Text(app.t("No match in this source.","مفيش نتيجة في المصدر ده.")).foregroundStyle(Color.quiet) }
            ForEach(results) { item in
                Button { choose(item) } label: {
                    HStack(spacing:13) {
                        CoverArt(url:item.logo)
                        VStack(alignment:.leading,spacing:5) {
                            Text(verbatim:item.title).lineLimit(2).bold()
                            Text(item.kind.label(app.arabic)+" · "+item.group).font(.footnote).lineLimit(1).foregroundStyle(Color.quiet)
                        }
                        Spacer()
                        Image(systemName:"chevron.forward")
                    }.multilineTextAlignment(.leading).padding(10).background(Color.surface,in:.rect(cornerRadius:14))
                }.buttonStyle(.plain)
            }
        }.task(id:search) {
            let text = search,lib = app.library
            if !text.isEmpty { try? await Task.sleep(for:.milliseconds(145)) }
            guard !Task.isCancelled else { return }
            let rows = await Task.detached(priority:.userInitiated) {
                let clean = PublicText.userTitle(text)
                return Array(MediaSearch.search(lib.scope,clean.isEmpty ? text:clean).prefix(48))
            }.value
            if !Task.isCancelled { results = rows }
        }
    }
    private func selectedTitle(_ item:Channel) -> some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                CoverArt(url:item.logo)
                VStack(alignment:.leading,spacing:5) {
                    Text(verbatim:item.title).font(.headline)
                    Text(item.kind.label(app.arabic)+" · "+item.group).font(.caption).foregroundStyle(Color.quiet)
                }
                Spacer()
                Button { choose(nil) } label:{ Label(app.t("Change","تغيير"),systemImage:"magnifyingglass") }.frame(minHeight:44)
                Button { app.openTitle(item,within:app.library.scope) } label:{ Image(systemName:"play.fill").frame(width:46,height:46).background(Color.electric,in:.circle).foregroundStyle(.white) }
                    .accessibilityLabel(app.t("Open","فتح"))
            }
            if let summary = PreviewFacts.summary(item,ar:app.arabic) ?? item.details?.synopsis,!summary.isEmpty {
                Button { expandDescription.toggle() } label:{
                    Text(verbatim:summary).lineLimit(expandDescription ? nil:3).multilineTextAlignment(.leading).font(.subheadline).foregroundStyle(Color.quiet)
                }.buttonStyle(.plain)
            }
        }.panel()
    }
    private func candidateCard(_ row:WorkChoice) -> some View {
        Button { confirm(row) } label:{
            HStack(alignment:.center,spacing:14) {
                CoverArt(url:row.poster ?? title?.logo,hero:true).frame(width:88,height:120)
                VStack(alignment:.leading,spacing:5) {
                    Text(verbatim:row.display(app.arabic)).font(.headline)
                    Text(verbatim:row.effectiveTitle+" · "+(row.year.map(String.init) ?? "—")).font(.caption.bold()).foregroundStyle(Color.ice)
                    Text(verbatim:row.snippet(app.arabic)).font(.footnote).lineLimit(5).foregroundStyle(Color.quiet)
                }
                Spacer()
                Image(systemName:"checkmark.circle").font(.title2)
            }.padding(12).background(Color.surface,in:.rect(cornerRadius:14)).multilineTextAlignment(.leading)
        }.buttonStyle(.plain)
    }
    private func matching(_ item:Channel) -> some View {
        let query = WorkQuery(item)
        return VStack(alignment:.leading,spacing:13) {
            Toggle(app.t("Match on the web","مطابقة على الإنترنت"),isOn:$lookup)
            if lookup {
                if let current = selected {
                    HStack {
                        Label(current.display(app.arabic),systemImage:"checkmark.seal.fill").foregroundStyle(Color.ice)
                        Spacer()
                        Button(app.t("Other editions","اختيار آخر")) { selected = nil;response = nil }
                    }
                    if let rating = current.rating { Text("TVmaze  "+String(format:"%.1f / 10",rating)).font(.headline.monospacedDigit()) }
                    if !current.reception.isEmpty {
                        Text(verbatim:current.reception).font(.callout).lineLimit(spoilers ? nil:3).foregroundStyle(Color.quiet)
                    }
                    links(current.sources)
                    if !current.criticLinks.isEmpty {
                        DisclosureGroup(app.t("More reviews at the original sites","آراء إضافية في المواقع الأصلية")) { links(current.criticLinks) }
                    }
                } else {
                    Text(app.t("Search uses a cleaned title at Wikidata, Wikipedia and TVmaze. Year and description are matched on device. Selecting an edition loads public information, artwork and available press coverage.",
                               "هنبحث بالاسم المنقّح في Wikidata وWikipedia وTVmaze، ونطابق السنة والوصف على الجهاز. عند اختيار النسخة نحمّل بياناتها العامة وصورتها والتغطية الصحفية المتاحة."))
                        .font(.footnote).foregroundStyle(Color.quiet)
                    HStack {
                        TextField(query.title,text:$alias).field()
                        Button(app.t("Find matches","بحث عن تطابق")) { candidates(item) }.buttonStyle(BlueButton())
                    }
                    if searched && !work.isEmpty {
                        Text(app.t("Confirm the edition before using ratings.","حدّد النسخة قبل عرض التقييمات.")).font(.callout.bold())
                        ForEach(work) { row in candidateCard(row) }
                    } else if searched {
                        Text(app.t("No reliable match for “","لا يوجد تطابق موثوق لـ «")+lastQuery+app.t("”. Try its original title, or turn off web matching.","». جرّب الاسم الأصلي أو أوقف المطابقة.")).foregroundStyle(Color.quiet)
                    }
                }
            }
        }
    }
    private func prompts(_ item:Channel) -> [String] {
        if PreviewFacts.summary(item,ar:app.arabic) != nil {
            return [app.t("Describe the scene","اوصف المشهد"),app.t("What sets the mood?","إيه أجواء المشهد؟"),app.t("What stands out?","إيه أبرز تفصيلة؟")]
        }
        return [app.t("Spoiler-free summary","ملخص بدون حرق"),app.t("What do viewers think?","ما رأي الجمهور؟"),app.t("Explain the characters","اشرح الشخصيات")]
    }
    private func prompt(_ item:Channel) -> some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                TextField(app.t("Ask about this title…","اسأل عن العمل…"),text:$question,axis:.vertical)
                    .lineLimit(1...5)
                    .onChange(of:question) { _,next in if next.count > 600 { question = String(next.prefix(600)) } }
                VoiceInput(text:$question)
            }.padding(.horizontal,14).padding(.vertical,3).background(Color.surface,in:.rect(cornerRadius:14))
            ScrollView(.horizontal,showsIndicators:false) {
                HStack {
                    ForEach(prompts(item),id:\.self) { example in
                        Button(example) { question = example }.padding(.horizontal,12).frame(minHeight:40).background(Color.surface,in:.capsule)
                    }
                }
            }
            if PreviewFacts.summary(item,ar:app.arabic) == nil { Toggle(app.t("Allow spoilers","السماح بحرق الأحداث"),isOn:$spoilers) }
            if !cues.isEmpty { Toggle(app.t("Include up to six matching subtitle excerpts","أرفق حتى ست جمل ترجمة مطابقة للسؤال"),isOn:$includeLines) }
            if !destination.isEmpty {
                Toggle(isOn:$allowCloud) {
                    Text(app.t("Allow my title, year, synopsis, question and chosen excerpts to go to the following services for this title ","أسمح بإرسال العنوان والسنة والوصف والسؤال والمقتطفات المختارة لهذا العمل إلى الخدمات التالية ")+destination)
                        .font(.callout)
                }.onChange(of:destination) { _,_ in allowCloud = false }
            }
            Button { answer(item) } label:{
                Label(question.isEmpty ? app.t("Summarize","لخّص العمل"):app.t("Ask ATTA","اسأل ATTA"),systemImage:"sparkles")
            }.buttonStyle(BlueButton()).disabled((lookup && selected == nil) || (!destination.isEmpty && !allowCloud))
        }
    }
    private func output(_ row:AnswerLog) -> some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(verbatim:row.source).font(.headline).foregroundStyle(Color.ice)
                Spacer()
                Text(row.date,style:.time).font(.caption)
            }
            Text(verbatim:row.question).font(.subheadline.bold())
            Text(verbatim:row.answer).textSelection(.enabled).lineSpacing(4).frame(maxWidth:.infinity,alignment:.leading)
            if !routing.isEmpty && row.id == response?.id { Text(verbatim:routing).font(.caption).foregroundStyle(Color.quiet) }
            links(row.links)
            Button { flag = row } label:{
                Label(app.t("Report answer","إبلاغ عن الإجابة"),systemImage:"flag")
                    .font(.callout).frame(minHeight:44)
            }.buttonStyle(.borderless).tint(Color.ice)
        }.panel()
    }
    private var answers:some View {
        DisclosureGroup(app.t("Question history on this profile","سجل الأسئلة لهذا الملف")) {
            if history.isEmpty { Text(app.t("No questions saved yet.","لا يوجد سجل بعد.")).font(.callout).foregroundStyle(Color.quiet) }
            ForEach(history) { row in
                DisclosureGroup(row.title+" · "+row.question) { output(row) }.padding(.vertical,7)
            }
            if !history.isEmpty { Button(app.t("Clear question history","مسح سجل الأسئلة"),role:.destructive) { deleteHistory = true }.frame(minHeight:44) }
        }.confirmationDialog(app.t("Clear saved answers?","مسح الإجابات المحفوظة؟"),isPresented:$deleteHistory,titleVisibility:.visible) {
            Button(app.t("Clear","مسح"),role:.destructive) { Task { await app.perform { try await Extras.shared.clear(app.extraScope);history = [];response = nil } } }
        }
    }
    private func compactTitle(_ item:Channel,preview:Bool) -> some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:10) {
                Button { app.openTitle(item,within:app.library.scope) } label:{
                    ZStack {
                        CoverArt(url:item.logo,hero:true).frame(width:88,height:63).clipShape(.rect(cornerRadius:12))
                        Image(systemName:"play.fill").frame(width:34,height:34).background(.black.opacity(0.65),in:.circle).foregroundStyle(.white)
                    }
                }.accessibilityLabel(app.t("Open","فتح"))
                VStack(alignment:.leading,spacing:3) {
                    Text(verbatim:item.title).font(.headline).lineLimit(2)
                    Text(verbatim:preview ? app.t("ATTA preview","معاينة ATTA"):item.kind.label(app.arabic)).font(.caption).foregroundStyle(Color.ice)
                }.frame(maxWidth:.infinity,alignment:.leading)
                Button { choose(nil) } label:{ Image(systemName:"arrow.triangle.2.circlepath").frame(width:44,height:44) }
                    .accessibilityLabel(app.t("Change title","تغيير العمل"))
            }
            if let summary = PreviewFacts.summary(item,ar:app.arabic) ?? item.details?.synopsis,!summary.isEmpty {
                Button { expandDescription.toggle() } label:{
                    Text(verbatim:summary).lineLimit(expandDescription ? nil:3).multilineTextAlignment(.leading).font(.subheadline)
                        .foregroundStyle(Color.quiet).frame(maxWidth:.infinity,alignment:.leading)
                }.buttonStyle(.plain)
            }
            if !preview && item.kind != .live { matching(item) }
        }.frame(width:max(246,min(345,width*0.4))).panel()
    }
    var body: some View {
        VStack(alignment:.leading,spacing:height == .compact ? 12:17) {
            DisclosureGroup(isExpanded:$options) { AISettings().padding(.top,8) } label:{
                Label((ModelRoute(rawValue:settings.aiMode) ?? .local).name(app.arabic),systemImage:"slider.horizontal.3").foregroundStyle(Color.ice)
            }.disabled(busy)
            if busy {
                HStack {
                    ProgressView()
                    Text(app.t("Checking your selection…","براجع اختيارك…")).foregroundStyle(Color.quiet)
                    Spacer()
                    Button(app.t("Cancel","إلغاء")) { stop() }.frame(minHeight:44)
                }
            }
            if let item = title {
                let sample = PreviewFacts.summary(item,ar:app.arabic) != nil
                Group {
                    if width >= 660 && !typeSize.isAccessibilitySize && !lookup {
                        HStack(alignment:.top,spacing:20) {
                            compactTitle(item,preview:sample)
                            prompt(item).frame(maxWidth:.infinity)
                        }
                    } else {
                        selectedTitle(item)
                        if item.kind != .live && !sample { matching(item) }
                        prompt(item)
                    }
                }.disabled(busy)
                if let value = response { output(value).id("latest-answer") }
                if item.playable && item.kind != .live {
                    DisclosureGroup(app.t("Find a line in subtitles","البحث عن جملة في الترجمة"),isExpanded:$dialogue) {
                        SubtitleBrowser(item:item,cues:$cues) { time in app.openTitle(item,within:[item],at:time) }
                    }
                }
                if !suggestions.isEmpty {
                    DisclosureGroup(app.t("Similar titles in your library","أعمال مشابهة من مكتبتك"),isExpanded:$more) {
                        ForEach(suggestions.prefix(8)) { row in ChannelRow(item:row) { choose(row) } }
                    }
                }
            } else { librarySearch }
            Divider()
            answers
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .background(GeometryReader { geo in Color.clear.onChange(of:geo.size.width,initial:true){ _,value in width = value } })
        .onChange(of:lookup) { _,value in
            if !value { selected = nil;work = [];searched = false;response = nil }
            allowCloud = false
        }
        .task(id:title?.id) {
            let scope = app.extraScope
            lookup = settings.aiWeb && title?.kind != .live && title.flatMap{PreviewFacts.summary($0,ar:app.arabic)} == nil
            history = (try? await Extras.shared.history(scope)) ?? []
            if let item = title {
                cues = (try? await Extras.shared.subtitles(item,scope)) ?? []
                let lib = app.library
                let nearby = await Task.detached(priority:.utility) { LibrarySuggestions.shortlist(lib,similar:item,includeLive:item.kind == .live) }.value
                if !Task.isCancelled { suggestions = nearby }
            }
        }.sheet(item:$flag) { report in
            ReportAnswer(text:report.answer,scope:app.extraScope).language(app)
        }.onDisappear { stop() }
    }
}

extension WorkQuery {
    func withTitle(_ alias:String) -> WorkQuery {
        WorkQuery(title:alias,year:year,kind:kind,summary:summary,arabicEdition:false,turkish:turkish)
    }
    private init(title:String,year:Int?,kind:MediaKind,summary:String,arabicEdition:Bool,turkish:Bool) {
        self.title = title;self.year = year;self.kind = kind;self.summary = summary
        self.arabicEdition = arabicEdition;self.turkish = turkish
    }
}
