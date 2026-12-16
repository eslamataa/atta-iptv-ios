import SwiftUI
import UniformTypeIdentifiers

enum MediaSearch {
    static func normalize(_ raw:String) -> String {
        let folded = raw.folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX")).lowercased()
        var text = ""
        for c in folded.unicodeScalars {
            switch c.value {
            case 0x640,0x64b...0x65f,0x670,0x200b...0x200f,0x202a...0x202e,0x2066...0x2069:continue
            case 0x622,0x623,0x625,0x671:text.append("ا")
            case 0x649:text.append("ي")
            case 0x629:text.append("ه")
            case 0x660...0x669:text += String(c.value-0x660)
            case 0x6f0...0x6f9:text += String(c.value-0x6f0)
            default:
                if CharacterSet.alphanumerics.contains(c) { text.unicodeScalars.append(c) }
                else if !text.isEmpty,text.last != " " { text.append(" ") }
            }
        }
        return text.trimmingCharacters(in:.whitespaces)
    }
    static func search(_ items: [Channel], _ query: String) -> [Channel] {
        let term = normalize(query)
        if term.isEmpty { return items }
        let words = term.split(separator:" ").prefix(16).map(String.init)
        var perfect = [Channel](), prefix = [Channel](), contains = [Channel](), other = [Channel]()
        for item in items {
            if Task.isCancelled { return [] }
            let title = normalize(item.title)
            if title == term { perfect.append(item) }
            else if title.hasPrefix(term) { prefix.append(item) }
            else if title.contains(term) { contains.append(item) }
            else if words.allSatisfy({ title.contains($0) || normalize(item.group).contains($0) }) { other.append(item) }
        }
        return perfect + prefix + contains + other
    }
}

private enum Shelf: String, CaseIterable {
    case all, live, movie, series, favorites, progress, recent
    var icon: String {
        switch self {
        case .all: "square.grid.2x2.fill"
        case .favorites: "heart.fill"
        case .progress: "play.circle"
        case .recent: "clock.arrow.circlepath"
        case .live: MediaKind.live.symbol
        case .movie: MediaKind.movie.symbol
        case .series: MediaKind.series.symbol
        }
    }
    func name(_ ar: Bool) -> String {
        switch self {
        case .all: ar ? "مكتبتي":"Library"
        case .favorites: ar ? "المفضلة":"Favorites"
        case .progress: ar ? "كمّل المشاهدة":"Continue"
        case .recent: ar ? "السجل":"History"
        case .live: MediaKind.live.label(ar)
        case .movie: MediaKind.movie.label(ar)
        case .series: MediaKind.series.label(ar)
        }
    }
}

private struct Filter: Equatable {
    let selection: Shelf
    let collection: UUID?
    let group: String?
    let query: String
    let sources: [Date]
    let stars: Set<String>
    let history: [String:ResumePoint]
    let viewer: UUID?
    func matches(_ library: Library) -> ([Channel],[String]) {
        var list = library.scope
        switch selection {
        case .favorites: list = list.filter { stars.contains($0.id) }
        case .progress,.recent:
            list = list.filter { (selection == .progress ? (history[$0.id]?.seek ?? 0) > 0:history[$0.id] != nil) }
                .sorted { (history[$0.id]?.touched ?? .distantPast) > (history[$1.id]?.touched ?? .distantPast) }
        case .movie: list = list.filter { $0.kind == .movie }
        case .series: list = list.filter { $0.kind == .series || ($0.kind == .episode && $0.details?.parentID == nil) }
        case .live: list = list.filter { $0.kind == .live }
        case .all:
            if query.isEmpty { list.removeAll { $0.details?.parentID != nil && (history[$0.id]?.seek ?? 0) <= 0 } }
        }
        let groups = Set(list.lazy.map(\.group).filter { !$0.isEmpty }).sorted()
        if let group { list = list.filter { $0.group == group } }
        return (MediaSearch.search(list,query),groups)
    }
}

// Measure the free area after the sidebar and toolbar, including split windows.
struct LibraryWelcomeLayout {
    let split: Bool
    let paired: Bool
    let width: CGFloat
    let gap: CGFloat
    let inset: CGFloat
    let artworkWidth: CGFloat

    init(size: CGSize, type: DynamicTypeSize) {
        let standard = type <= .xLarge
        let sideBySide = standard && size.height < 560 && size.width >= 475
        let small = size.height < 350
        let padding:CGFloat = sideBySide ? (small ? 10:16):(size.width < 420 ? 12:24)
        let room = max(0, size.width - 2 * padding)
        let panel = min(room, sideBySide ? 920:800)
        let space:CGFloat = sideBySide ? (small ? 14:24):20
        split = sideBySide
        paired = standard && !sideBySide && panel >= 555 && size.height < 960
        inset = padding
        gap = space
        width = panel
        artworkWidth = sideBySide ? min((panel - space) * 0.48, max(170, (size.height - 120) * 2.08)) : panel
    }
}

struct LibraryView: View {
    @EnvironmentObject var app: Session
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var welcomeType
    @State private var selection = Shelf.all
    @State private var group: String?
    @State private var query = ""
    @State private var showingClear = false
    @State private var matches: [Channel] = []
    @State private var groups: [String] = []
    @State private var filtering = true
    @State private var showSearch = false
    @FocusState private var typing: Bool
    @State private var dense = false
    private var featured: Channel? {
        guard selection == .all, query.isEmpty, group == nil, matches.count > 2 else { return nil }
        if let last = app.library.history.filter({ $0.value.seek > 0 }).max(by:{ $0.value.touched < $1.value.touched }),
           let next = matches.first(where:{ $0.id == last.key }) { return next }
        return matches.first(where:{ $0.logo != nil })
    }
    private var filter: Filter {
        Filter(selection:selection,collection:app.library.activeSource,group:group,query:query,
               sources:app.library.collections.map(\.updated),stars:app.library.starred,history:app.library.history,viewer:app.library.currentProfile)
    }
    private var narrow: Bool { height == .compact }
    private func open(_ item:Channel) { app.openTitle(item,within:matches) }

    private func railButton(_ icon:String, _ title:String, selected:Bool = false, mini:Bool = false, action:@escaping ()->Void) -> some View {
        Button(action:action) {
            HStack(spacing:9) {
                Image(systemName:icon).frame(width:24)
                if !mini { Text(title).font(.subheadline.weight(selected ? .bold:.medium)).lineLimit(2).minimumScaleFactor(0.82); Spacer(minLength:0) }
            }.padding(.horizontal,mini ? 8:12).frame(maxWidth:.infinity,minHeight:45)
                .background(selected ? Color.electric.opacity(0.82):.clear,in:.rect(cornerRadius:12))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(selected ? .white:Color.quiet).accessibilityLabel(title)
            .accessibilityAddTraits(selected ? .isSelected:[])
    }
    private func rail(_ mini:Bool) -> some View {
        ScrollView(showsIndicators:false) {
            VStack(alignment:.leading,spacing:4) {
                Button { selection = .all; query = ""; group = nil } label:{
                    Group {
                        if mini { Mark(size:37) }
                        else { ATTAWordmark(maxWidth:narrow ? 140:180).offset(y:-3) }
                    }.frame(maxWidth:.infinity,minHeight:50,alignment:mini ? .center:.leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("ATTA AI IPTV").padding(.horizontal,mini ? 0:7).padding(.bottom,7)
                ForEach(Shelf.allCases,id:\.self) { shelf in
                    railButton(shelf.icon,shelf.name(app.arabic),selected:selection == shelf,mini:mini) {
                        selection = shelf; group = nil; query = ""; showSearch = false
                    }
                }
                Divider().padding(.vertical,7)
                railButton("sparkles",app.t("Ask ATTA","اسأل ATTA"),mini:mini) { if app.allow(.ai) { app.route = .ask(nil) } }
                railButton("safari",app.t("Discover","اكتشف"),mini:mini) { app.route = .discover }
                railButton("antenna.radiowaves.left.and.right",app.t("Share & sync","مشاركة وربط"),mini:mini) { app.route = .devices }
                railButton("bookmark",app.t("Moments","اللحظات"),mini:mini) { app.route = .moments }
                railButton("square.and.arrow.down",app.t("Watch center","مركز المشاهدة"),mini:mini) { app.route = .studio }
                Divider().padding(.vertical,7)
                railButton("person.text.rectangle",app.t("Subscriptions","الاشتراكات"),mini:mini) { app.route = .provider }
                railButton("rectangle.stack.badge.plus",app.t("Playlists","القوائم"),mini:mini) { app.route = .sources }
                railButton("person.2",app.t("Profiles","ملفات المشاهدة"),mini:mini) { app.route = .views }
                railButton("slider.horizontal.3",app.t("Preferences","التفضيلات"),mini:mini) { app.route = .preferences }
                railButton("person.crop.circle",app.t("Account & Pro","حسابي وPro"),mini:mini) { app.showingAccount = true }
            }.padding(.vertical,9).padding(.horizontal,mini ? 5:9)
        }
        .frame(width:mini ? 61:(narrow ? 158:202))
        .background(LinearGradient(colors:[Color.surface,Color.page],startPoint:.top,endPoint:.bottom))
        .overlay(alignment:.trailing) { Color.white.opacity(0.07).frame(width:1) }
    }

    private var sourcePicker: some View {
        Menu {
            Button(app.t("All playlists","كل القوائم")) { choose(nil) }
            ForEach(app.library.collections) { list in
                Button { choose(list.id) } label:{ Label(list.name,systemImage:app.library.activeSource == list.id ? "checkmark":"rectangle.stack") }
            }
            Divider()
            Button { app.route = .provider } label:{ Label(app.t("Subscriptions","الاشتراكات"),systemImage:"person.text.rectangle") }
            Button { app.route = .sources } label:{ Label(app.t("Add a playlist","أضف قائمة تشغيل"),systemImage:"plus") }
        } label:{
            HStack(spacing:6) {
                Image(systemName:"rectangle.stack")
                Text(app.library.collections.first(where:{ $0.id == app.library.activeSource })?.name ?? app.t("All sources","كل المصادر"))
                    .lineLimit(1).truncationMode(.tail).frame(maxWidth:narrow ? 96:165,alignment:.leading)
                Image(systemName:"chevron.down").imageScale(.small)
            }.font(.footnote.weight(.medium)).foregroundStyle(Color.ice)
                .padding(.horizontal,10).frame(minHeight:36).background(Color.brand.opacity(0.13),in:.capsule)
        }
    }
    private func choose(_ id:UUID?) {
        group = nil; query = ""
        Task { await app.perform { try await app.useSource(id) } }
    }
    private func icon(_ symbol:String, _ label:String, _ action:@escaping () -> Void) -> some View {
        Button(action:action) { Image(systemName:symbol).frame(width:42,height:44).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }
    private var toolbar: some View {
        HStack(spacing:3) {
            if showSearch {
                HStack(spacing:8) {
                    Image(systemName:"magnifyingglass")
                    TextField(app.t("Search your library","ابحث في مكتبتك"),text:$query)
                        .focused($typing).autocorrectionDisabled().submitLabel(.search)
                        .onSubmit { typing = false }
                    VoiceInput(text:$query)
                    if !query.isEmpty { icon("xmark.circle.fill",app.t("Clear","مسح")) { query = "" } }
                }.padding(.horizontal,10).frame(height:42).background(Color.surface,in:.rect(cornerRadius:13))
                Button(app.t("Done","تم")) { showSearch = false; query = "" }.padding(.horizontal,10)
            } else {
                Text(selection.name(app.arabic)).font(narrow ? .title3.bold():.title.bold()).lineLimit(1).minimumScaleFactor(0.75)
                if filtering { ProgressView().scaleEffect(0.7) }
                Spacer(minLength:0)
                sourcePicker
                icon("magnifyingglass",app.t("Search","بحث")) { showSearch = true; typing = true }
                icon("sparkles",app.t("Ask ATTA","اسأل ATTA")) { if app.allow(.ai) { app.route = .ask(nil) } }.foregroundStyle(Color.ice)
                icon("airplayvideo",app.t("Share & sync","مشاركة وربط")) { app.route = .devices }
                Menu {
                    Button { app.arabic.toggle() } label:{ Label(app.t("العربية","English"),systemImage:"globe") }
                    Button { app.route = .views } label:{ Label(app.t("Profiles","ملفات المشاهدة"),systemImage:"person.2") }
                    Button { app.route = .preferences } label:{ Label(app.t("Preferences","التفضيلات"),systemImage:"slider.horizontal.3") }
                    Button { app.showingAccount = true } label:{ Label(app.t("Account & Pro","الحساب وPro"),systemImage:"person.circle") }
                    Button { dense.toggle() } label: { Label(dense ? app.t("Cards","بطاقات"):app.t("List","قائمة"),systemImage:dense ? "square.grid.2x2":"list.bullet") }
                    if selection == .recent { Button(app.t("Clear history","مسح السجل"),role:.destructive) { showingClear = true } }
                } label:{ Image(systemName:"person.crop.circle").font(.title3).frame(width:42,height:44) }
                    .accessibilityLabel(app.t("Profile and settings","الملف والإعدادات"))
            }
        }.padding(.horizontal,narrow ? 10:20).padding(.top,narrow ? 2:9)
    }
    @ViewBuilder private func chips() -> some View {
        if !groups.isEmpty && (selection != .all || group != nil) {
            ScrollView(.horizontal,showsIndicators:false) {
                LazyHStack(spacing:7) {
                    ForEach([""]+groups,id:\.self) { value in
                        let active = (group ?? "") == value
                        Button(value.isEmpty ? app.t("All","الكل"):value) { group = value.isEmpty ? nil:value }
                            .font(.subheadline.weight(.medium)).lineLimit(1).foregroundStyle(active ? .white:Color.quiet)
                            .padding(.horizontal,14).frame(minHeight:36).background(active ? Color.electric:Color.surface,in:.capsule)
                    }
                }.padding(.horizontal,narrow ? 12:20)
            }.frame(height:40)
        }
    }
    private func banner(_ item:Channel) -> some View {
        let resume = (app.library.history[item.id]?.seek ?? 0) > 0
        let label = resume ? app.t("Continue watching","كمّل المشاهدة"):app.t("From your library","من مكتبتك")
        return Button { open(item) } label: {
            ZStack(alignment:.bottomLeading) {
                CoverArt(url:item.logo,hero:true)
                LinearGradient(colors:[.black.opacity(0.88),.black.opacity(0.44),.black.opacity(0.02)],startPoint:.leading,endPoint:.trailing)
                LinearGradient(colors:[.clear,.black.opacity(0.52)],startPoint:.top,endPoint:.bottom)
                VStack(alignment:.leading,spacing:narrow ? 7:13) {
                    Text(label).font(.caption.bold()).foregroundStyle(Color.ice)
                    Text(verbatim:item.title).font(narrow ? .title2.bold():.largeTitle.bold()).lineLimit(2)
                        .multilineTextAlignment(.leading).foregroundStyle(.white)
                    HStack(spacing:9) {
                        Label(resume ? app.t("Resume","استكمال"):item.kind == .series ? app.t("Episodes","الحلقات"):app.t("Play now","شغّل الآن"),systemImage:"play.fill")
                            .font(.subheadline.bold()).padding(.vertical,9).padding(.horizontal,17)
                            .foregroundStyle(Color.page).background(.white,in:.capsule)
                        Text(verbatim:item.group).lineLimit(1).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                    }
                }.padding(narrow ? 18:30)
            }.frame(maxWidth:.infinity).frame(height:narrow ? 152:280).clipShape(.rect(cornerRadius:20))
                .overlay(RoundedRectangle(cornerRadius:20).stroke(.white.opacity(0.11)))
        }.buttonStyle(.plain)
    }
    @ViewBuilder private func actions(_ item:Channel) -> some View {
        Button { open(item) } label:{ Label(item.kind == .series ? app.t("Episodes","الحلقات"):app.t("Play","تشغيل"),systemImage:item.kind.symbol) }
        if item.playable && item.kind != .live {
            Button { app.openTitle(item,within:matches,at:0) } label:{ Label(app.t("Start over","من البداية"),systemImage:"arrow.counterclockwise") }
            Button { Task { await app.perform { try await app.toggleWatched(item) } } } label:{
                Label(app.library.history[item.id]?.completed == true ? app.t("Mark unwatched","تعليم كغير مشاهد"):app.t("Mark watched","تعليم كمشاهد"),systemImage:"checkmark.circle")
            }
        }
        Button { if app.allow(.ai) { app.route = .ask(item) } } label:{ Label(app.t("Ask ATTA","اسأل ATTA"),systemImage:"sparkles") }
        if AssetRights.download(item) {
            Button { app.saves.add([item],app:app) } label:{ Label(app.t("Save offline","حفظ دون إنترنت"),systemImage:"arrow.down.circle") }
        }
        if app.library.history[item.id] != nil {
            Button(role:.destructive) { Task { await app.perform { try await app.forget(item) } } } label:{ Label(app.t("Remove from history","إزالة من السجل"),systemImage:"minus.circle") }
        }
    }
    @ViewBuilder private var results: some View {
        if app.library.collections.isEmpty { empty }
        else if filtering && matches.isEmpty { Spacer();ProgressView();Spacer() }
        else if matches.isEmpty {
            ContentUnavailableView(app.t("No items","مفيش عناوين هنا"),systemImage:selection.icon,description:Text(app.t("Choose a different source, section or search.","اختار مصدر أو قسم تاني أو غيّر البحث.")))
        } else {
            ScrollView {
                LazyVStack(spacing:narrow ? 12:20) {
                    if let item = featured, !dense { banner(item).contextMenu { actions(item) } }
                    if dense || selection == .live || selection == .progress || selection == .recent {
                        ForEach(matches) { item in
                            HStack {
                                ChannelRow(item:item) { open(item) }
                                if selection == .progress || selection == .recent {
                                    icon("minus.circle",app.t("Remove","إزالة")) { Task { await app.perform { try await app.forget(item) } } }
                                }
                            }.padding(.horizontal,10).background(Color.surface,in:.rect(cornerRadius:15)).contextMenu { actions(item) }
                        }
                    } else {
                        let cols = [GridItem(.adaptive(minimum:narrow ? 164:218,maximum:354),spacing:12)]
                        LazyVGrid(columns:cols,spacing:14) {
                            ForEach(matches) { item in
                                ChannelCard(item:item) { open(item) }.contextMenu { actions(item) }
                            }
                        }
                    }
                }.padding(.horizontal,narrow ? 12:20).padding(.vertical,6).padding(.bottom,16)
            }.scrollDismissesKeyboard(.interactively).id(selection.rawValue + (group ?? "")+(app.library.activeSource?.uuidString ?? ""))
        }
    }
    var body: some View {
        GeometryReader { geo in
            HStack(spacing:0) {
                rail(geo.size.width < 748)
                VStack(spacing:narrow ? 4:10) {
                    toolbar
                    if app.offline { Label(app.t("Offline • Reconnect to verify access","بدون اتصال • اتصل للتحقق من الترخيص"),systemImage:"wifi.slash").font(.caption).foregroundStyle(.orange) }
                    Notice().padding(.horizontal,10)
                    chips()
                    results
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            }
        }.background(Color.page)
        #if DEBUG && targetEnvironment(simulator)
        .onReceive(NotificationCenter.default.publisher(for:.init("ATTAStoreShelf"))) { note in
            guard ProcessInfo.processInfo.environment["ATTA_GALLERY"] == "1" else { return }
            selection = note.object as? String == "favorites" ? .favorites:.all
        }
        #endif
        .task(id:filter) {
            let request = filter, data = app.library
            filtering = true
            if !request.query.isEmpty { try? await Task.sleep(for:.milliseconds(175)) }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority:.userInitiated) { request.matches(data) }.value
            guard !Task.isCancelled else { return }
            matches = result.0; groups = result.1; filtering = false
        }
        .onChange(of:app.mediaScope) { _,_ in group = nil; query = ""; matches = []; selection = .all }
        .onChange(of:app.library.activeSource) { _,_ in group = nil; query = "" }
        .sheet(isPresented:$app.showingAccount) { AccountDeck().language(app) }
        .fullScreenCover(item:$app.route,onDismiss:{app.presentAccountIfNeeded()}) { route in LibraryDestination(route:route).proSheet(app,.destination).language(app) }
        .confirmationDialog(app.t("Clear this device’s history?","تمسح سجل المشاهدة على الجهاز ده؟"),isPresented:$showingClear,titleVisibility:.visible) {
            Button(app.t("Clear history","مسح السجل"),role:.destructive) { Task { await app.perform { try await app.clearHistory() } } }
        }
    }
    private func welcomeStory(_ plan: LibraryWelcomeLayout) -> some View {
        VStack(alignment:.leading,spacing:plan.split ? 9:16) {
            Image("Orbit").resizable().scaledToFit()
                .clipShape(.rect(cornerRadius:plan.split ? 16:22))
                .overlay(RoundedRectangle(cornerRadius:plan.split ? 16:22).stroke(.white.opacity(0.12),lineWidth:1))
                .accessibilityHidden(true)
            Text(app.t("Make this your library.","ابدأ مكتبتك."))
                .font(plan.split ? .title2.bold():.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(app.t("Add your playlist or try a sample. Your library stays encrypted on this device.",
                       "أضف قائمتك أو جرّب مقطعًا. تبقى مكتبتك مشفّرة على هذا الجهاز."))
                .font(plan.split ? .subheadline:.body).foregroundStyle(Color.quiet).lineSpacing(2)
        }.frame(width:plan.artworkWidth,alignment:.leading).fixedSize(horizontal:false,vertical:true)
    }
    private var addPlaylist: some View {
        Button { app.route = .sources } label: {
            Label(app.t("Add a playlist","أضف قائمة تشغيل"),systemImage:"plus")
        }.buttonStyle(BlueButton())
    }
    private var connectProvider: some View {
        Button { app.route = .provider } label: {
            Label(app.t("Connect a subscription","أضف اشتراكك"),systemImage:"person.text.rectangle")
        }.buttonStyle(BlueButton(plain:true))
    }
    private var previewSample: some View {
        Button { app.openTitle(.demo,within:[.demo]) } label: {
            Label(app.t("Watch the preview","شاهد المعاينة"),systemImage:"play.fill")
        }.buttonStyle(BlueButton(plain:true))
    }
    private var trySamples: some View {
        Button { Task { await app.perform { try await app.addSamples() } } } label: {
            Label(app.t("Try the 5 sample clips","جرّب قائمة من ٥ مقاطع"),systemImage:"rectangle.stack.fill")
        }.buttonStyle(BlueButton(plain:true)).disabled(app.working)
    }
    private func welcomeActions(_ plan: LibraryWelcomeLayout) -> some View {
        VStack(spacing:plan.split ? 9:13) {
            if plan.paired {
                HStack(spacing:13) { addPlaylist; connectProvider }
                HStack(spacing:13) { previewSample; trySamples }
            } else {
                addPlaylist
                connectProvider
                previewSample
                trySamples
            }
            if let grant = app.license {
                Text((grant.plan == "trial" ? app.t("Pro trial through ","تجربة Pro حتى "):app.t("Access through ","الترخيص حتى "))+app.date(grant.until))
                    .font(.footnote.weight(.medium)).foregroundStyle(Color.ice).frame(maxWidth:.infinity)
            }
        }.fixedSize(horizontal:false,vertical:true)
    }
    private var empty: some View {
        GeometryReader { area in
            let plan = LibraryWelcomeLayout(size:area.size,type:welcomeType)
            ScrollView {
                Group {
                    if plan.split {
                        HStack(alignment:.center,spacing:plan.gap) {
                            welcomeStory(plan)
                            welcomeActions(plan)
                        }
                    } else {
                        VStack(alignment:.leading,spacing:plan.gap) {
                            welcomeStory(plan)
                            welcomeActions(plan)
                        }
                    }
                }
                .frame(width:plan.width)
                .padding(.vertical,plan.inset)
                .frame(maxWidth:.infinity,minHeight:area.size.height,alignment:.center)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }

}

struct ChannelCard: View {
    @EnvironmentObject var app: Session
    let item: Channel
    let open: () -> Void
    var body: some View {
        VStack(spacing:8) {
            Button(action:open) {
                CoverArt(url:item.logo,wide:true)
                    .overlay(alignment:.bottomLeading) {
                        Image(systemName:"play.fill").flipsForRightToLeftLayoutDirection(false)
                            .font(.subheadline).foregroundStyle(.white).frame(width:38,height:38)
                            .background(.ultraThinMaterial,in:.circle).padding(11)
                    }
            }.buttonStyle(.plain).accessibilityLabel(item.title)
            HStack(spacing:8) {
                Button(action:open) {
                    VStack(alignment:.leading,spacing:5) {
                        Text(verbatim:item.title).font(.subheadline.bold()).lineLimit(1)
                        if !item.group.isEmpty {
                            Text(verbatim:item.group).font(.subheadline).lineLimit(1).foregroundStyle(Color.quiet)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.buttonStyle(.plain)
                let favorite = app.library.starred.contains(item.id)
                Button { Task { await app.perform { try await app.star(item) } } } label: {
                    Image(systemName:favorite ? "heart.fill":"heart").foregroundStyle(favorite ? .pink:Color.quiet)
                        .frame(width:44,height:44)
                }.buttonStyle(.plain)
                    .accessibilityLabel(favorite ? app.t("Remove favorite","إزالة من المفضلة"):app.t("Add favorite","إضافة للمفضلة"))
            }.padding(.horizontal,8).padding(.vertical,3)
            if app.library.history[item.id]?.completed == true {
                Label(app.t("Watched","تمت المشاهدة"),systemImage:"checkmark.circle.fill").foregroundStyle(Color.ice).font(.caption.bold())
            } else if let point = app.library.history[item.id], point.seek > 0 {
                ProgressView(value:point.seconds,total:point.duration).tint(Color.ice)
            }
        }.padding(8).background(Color.surface,in:.rect(cornerRadius:20))
            .overlay(RoundedRectangle(cornerRadius:20).stroke(.white.opacity(0.08)))
    }
}

struct ChannelRow: View {
    @EnvironmentObject var app: Session
    let item: Channel
    let open: () -> Void
    var body: some View {
        HStack(spacing:10) {
            Button(action:open) {
                HStack(spacing:13) {
                    CoverArt(url:item.logo)
                    VStack(alignment:.leading,spacing:5) {
                        Text(verbatim:item.title).font(.headline).lineLimit(2)
                        if !item.group.isEmpty { Text(verbatim:item.group).font(.caption).lineLimit(1).foregroundStyle(Color.quiet) }
                        if app.library.history[item.id]?.completed == true {
                            Label(app.t("Watched","تمت المشاهدة"),systemImage:"checkmark.circle.fill").foregroundStyle(Color.ice).font(.caption.bold())
                        } else if let p = app.library.history[item.id], p.seek > 0 {
                            Text(app.t("Resume ","استكمال ") + TimeLabel.isolated(TimeLabel.clock(p.seconds))).font(.caption.monospacedDigit()).foregroundStyle(Color.ice)
                            ProgressView(value:p.seconds,total:p.duration).tint(Color.ice)
                        }
                    }
                    Spacer(minLength:0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            let favorite = app.library.starred.contains(item.id)
            Button { Task { await app.perform { try await app.star(item) } } } label: {
                Image(systemName:favorite ? "heart.fill":"heart").foregroundStyle(favorite ? .pink:Color.quiet)
                    .frame(width:42,height:46)
            }.buttonStyle(.plain)
                .accessibilityLabel(favorite ? app.t("Remove favorite","إزالة من المفضلة"):app.t("Add favorite","إضافة للمفضلة"))
        }.padding(.vertical,7)
    }
}

struct SourcesView: View {
    @EnvironmentObject var app: Session
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var link = ""
    @State private var showURL = false
    @State private var browser = false
    @State private var deleting: CollectionItem?
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    Notice()
                    VStack(alignment:.leading,spacing:13) {
                        Text(app.t("Add your source","أضف مصدرك")).font(.title2.bold())
                        TextField(app.t("Playlist name","اسم القائمة"),text:$name).field().textInputAutocapitalization(.words)
                        HStack {
                            Group {
                                if showURL { TextField("https://…",text:$link) }
                                else { SecureField("https://…",text:$link) }
                            }.keyboardType(.URL).field().privacySensitive()
                            Button { showURL.toggle() } label: { Image(systemName:showURL ? "eye.slash":"eye").frame(width:42,height:46) }
                                .accessibilityLabel(app.t("Toggle address visibility","إخفاء أو إظهار الرابط"))
                        }
                        Button(app.t("Open HTTPS link","افتح رابط HTTPS")) {
                            let value = link
                            Task {
                                await app.perform {
                                    guard let url = Playlist.secureURL(value) else { throw Problem("https") }
                                    let label = label(fallback:app.t("My playlist","قائمتي"))
                                    let items = try await Playlist.fetch(url,name:label)
                                    try await app.add(CollectionItem(name:label,remote:url,items:items))
                                    link = ""; dismiss()
                                }
                            }
                        }.buttonStyle(BlueButton()).disabled(link.isEmpty)
                        Button { browser = true } label: { Label(app.t("Import M3U file","استيراد ملف M3U"),systemImage:"folder") }
                            .buttonStyle(BlueButton(plain:true))
                        Text(app.t("Use a direct HTTPS M3U playlist, HLS stream or MP4 link. Insecure streams are skipped. This app doesn’t include channels.",
                                   "استخدم رابط HTTPS مباشرًا لقائمة M3U أو بث HLS أو فيديو MP4. يتم تجاهل الروابط غير الآمنة. المشغّل لا يضم قنوات."))
                            .foregroundStyle(Color.quiet).font(.footnote).lineSpacing(3)
                    }.panel()
                    ForEach(app.library.collections) { list in
                        HStack(spacing:12) {
                            VStack(alignment:.leading,spacing:5) {
                                Text(verbatim:list.name).font(.headline)
                                Text(list.items.count.formatted()+" • "+app.date(Int(list.updated.timeIntervalSince1970)))
                                    .font(.caption).foregroundStyle(Color.quiet)
                            }
                            Spacer()
                            if let remote = list.remote {
                                Button {
                                    Task { await app.perform {
                                        let values = try await Playlist.fetch(remote,name:list.name)
                                        try await app.add(CollectionItem(name:list.name,remote:remote,items:values,id:list.id))
                                    } }
                                } label: { Image(systemName:"arrow.clockwise").frame(width:40,height:44) }
                                    .accessibilityLabel(app.t("Refresh","تحديث"))
                            }
                            Button(role:.destructive) { deleting = list } label: { Image(systemName:"trash").frame(width:40,height:44) }
                                .accessibilityLabel(app.t("Remove playlist","حذف القائمة"))
                        }.panel()
                    }
                }.frame(maxWidth:570).padding(18).frame(maxWidth:.infinity)
            }.background(Color.page)
                .navigationTitle(app.t("Playlists","القوائم")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button(app.t("Done","تم")) { dismiss() } } }
                .overlay { if app.working { ProgressView().padding(28).background(.regularMaterial,in:.rect(cornerRadius:16)) } }
                .disabled(app.working).interactiveDismissDisabled(app.working)
                .fileImporter(isPresented:$browser, allowedContentTypes:Playlist.localTypes) { result in
                    guard case .success(let url) = result else { return }
                    Task { await app.perform {
                        let title = label(fallback:url.deletingPathExtension().lastPathComponent)
                        let values = try await Task.detached(priority:.userInitiated) {
                            try Playlist.parse(Playlist.file(url),name:title)
                        }.value
                        try await app.add(CollectionItem(name:title,remote:nil,items:values))
                        dismiss()
                    } }
                }
                .confirmationDialog(app.t("Remove this playlist and its history?","حذف القائمة وسجل مشاهدتها؟"),
                    isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting = nil }}),titleVisibility:.visible,presenting:deleting) { list in
                    Button(app.t("Remove","حذف"),role:.destructive) {
                        Task { await app.perform { try await app.removeCollection(list.id) } }
                    }
                }
        }
    }
    private func label(fallback: String) -> String {
        let text = name.trimmingCharacters(in:.whitespacesAndNewlines)
        return text.isEmpty ? fallback:text
    }
}
