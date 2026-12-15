import SwiftUI

struct LibraryDestination: View {
    @State private var answerNumber = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var app: Session
    @Environment(\.dismiss) private var dismiss
    let route: LibraryRoute
    var heading:String {
        switch route {
        case .ask: app.t("Ask ATTA","اسأل ATTA")
        case .devices: app.t("Devices & sharing","الأجهزة والمشاركة")
        case .studio: app.t("Watch center","مركز المشاهدة")
        case .views:app.t("Viewing profiles","ملفات المشاهدة")
        case .preferences:app.t("Preferences","التفضيلات")
        case .episode(let item):item.title
        case .provider:app.t("Subscriptions","الاشتراكات")
        case .moments:app.t("Saved moments","اللحظات المحفوظة")
        case .discover:app.t("Discover","اكتشف")
        case .sources:app.t("Playlists","القوائم")
        }
    }
    @ViewBuilder private var content: some View {
        switch route {
        case .devices: DevicesPage(agent:app.relay)
        case .studio: WatchCenter()
        case .provider: SubscriptionHub()
        case .ask(let item): if app.active { AskPage(item:item) { answerNumber += 1 } } else { ProInvitation(feature:.ai) }
        case .views: ProfilePicker()
        case .preferences: PreferencePage()
        case .moments: MomentsPage()
        case .episode(let item): EpisodesPage(parent:item)
        case .discover: DiscoverPage()
        case .sources: EmptyView()
        }
    }
    var body: some View {
        if case .sources = route { SourcesView() }
        else {
            VStack(spacing:0) {
                HStack(spacing:12) {
                    Mark(size:32)
                    Text(verbatim:heading).font(.headline).lineLimit(1)
                    Spacer()
                    if app.working { ProgressView() }
                    Button { dismiss() } label:{ Image(systemName:"xmark").frame(width:44,height:44).background(Color.surface,in:.circle) }
                        .accessibilityLabel(app.t("Close","إغلاق"))
                }.padding(.horizontal,20).padding(.vertical,5)
                Divider()
                Notice().padding(.horizontal)
                ScrollViewReader { reader in
                    ScrollView {
                        content.frame(maxWidth:920,alignment:.leading).padding(.horizontal,22).padding(.vertical,16).frame(maxWidth:.infinity)
                    }.scrollDismissesKeyboard(.interactively).disabled(app.working)
                    .onChange(of:answerNumber) { _,_ in
                        withAnimation(reduceMotion ? nil:.easeOut(duration:0.2)) { reader.scrollTo("latest-answer",anchor:.top) }
                    }
                }
            }.background(Color.page.ignoresSafeArea())
                .overlay { if case .devices = route { IncomingTransfer(app:app,agent:app.relay) } }
                .interactiveDismissDisabled(app.working)
        }
    }
}

struct ProfilePicker: View {
    @EnvironmentObject var app: Session
    @State private var name = ""
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text(app.t("Everyone shares playlists. Favorites, playback, linked devices and settings stay separate. Profiles are for organization, not access control.",
                       "كل الملفات تشترك في المصادر. لكل ملف مفضلاته وسجله وربطه وإعداداته. الملفات لتنظيم المشاهدة ولا تتطلب رقمًا سريًا."))
                .font(.callout).foregroundStyle(Color.quiet)
            if app.library.profiles?.isEmpty ?? true {
                Label(app.t("Main","الرئيسي"),systemImage:"person.crop.circle.fill").foregroundStyle(Color.ice)
            }
            ForEach(app.library.profiles ?? []) { p in
                Button {
                    Task { await app.perform { try await app.chooseProfile(p.id); app.route = nil } }
                } label:{
                    HStack {
                        Label(p.name,systemImage:"person.crop.circle")
                        Spacer()
                        if app.library.currentProfile == p.id { Image(systemName:"checkmark.circle.fill") }
                    }
                }.buttonStyle(BlueButton(plain:app.library.currentProfile != p.id))
            }
            TextField(app.t("New profile name","اسم الملف الجديد"),text:$name).field()
            Button { Task { await app.perform { try await app.createProfile(name); app.route = nil } } } label:{
                Label(app.t("Add and switch","إضافة وتبديل"),systemImage:"person.badge.plus")
            }.buttonStyle(BlueButton()).disabled(name.isEmpty || app.working)
        }.panel()
    }
}

struct PreferencePage: View {
    @EnvironmentObject var app: Session
    private func setting<T>(_ key:WritableKeyPath<WatchSettings,T>) -> Binding<T> {
        Binding(get:{ app.library.settings[keyPath:key] },set:{ value in
            Task { do { try await app.updatePreferences { $0[keyPath:key] = value } } catch { app.show(error) } }
        })
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            VStack(alignment:.leading,spacing:16) {
                HStack { Label(app.t("Language","اللغة"),systemImage:"globe"); Spacer()
                    Button(app.t("العربية","English")) { app.arabic.toggle() }.foregroundStyle(Color.ice)
                }
                Divider()
                Text(app.t("Player","المشغل")).font(.title3.bold())
                Toggle(app.t("Fill the screen (crop edges)","ملء الشاشة مع قص الحواف"),isOn:setting(\.fill))
                Toggle(app.t("Prefer highest available quality","تفضيل أعلى جودة متاحة"),isOn:setting(\.highQuality))
                Toggle(app.t("Resume where I left off","استكمال المشاهدة تلقائياً"),isOn:setting(\.keepPlace))
                Toggle(app.t("Play the next episode","تشغيل الحلقة التالية تلقائياً"),isOn:setting(\.autoNext))
                HStack {
                    Text(app.t("Playback speed","سرعة العرض")); Spacer()
                    Picker("",selection:setting(\.speed)) {
                        ForEach([0.5,0.75,1.0,1.25,1.5,1.75,2.0],id:\.self) { rate in Text(String(format:"%g×",rate)).tag(rate) }
                    }.labelsHidden()
                }
                HStack {
                    Text(app.t("Skip interval","فاصل التقديم")); Spacer()
                    Picker("",selection:setting(\.jump)) {
                        ForEach([5,10,15,30],id:\.self) { n in Text("\(n) s").tag(n) }
                    }.labelsHidden()
                }
                HStack {
                    Text(app.t("Subtitles","الترجمة")); Spacer()
                    Picker("",selection:setting(\.preferredSubtitles)) {
                        Text(app.t("Automatic","تلقائي")).tag("")
                        Text("العربية").tag("ar")
                        Text("English").tag("en")
                        Text(app.t("Off","إيقاف")).tag("off")
                    }.labelsHidden()
                }
                Divider()
                Toggle(app.t("Wi-Fi only for offline saves","الحفظ دون إنترنت على واي فاي فقط"),isOn:setting(\.wifiOnly))
                HStack {
                    Label(app.t("Broadcast quality","جودة البث"),systemImage:"airplayvideo")
                    Spacer()
                    Picker("",selection:setting(\.castHeight)) {
                        Text("720p").tag(720)
                        Text("1080p").tag(1080)
                    }.labelsHidden()
                }
            }.panel()
            AISettings()
            LegalLinks()
        }
    }
}

struct MomentsPage: View {
    @EnvironmentObject var app: Session
    var body: some View {
        let lookup = Dictionary(uniqueKeysWithValues:app.library.channels.map { ($0.id,$0) })
        LazyVStack(spacing:12) {
            if app.library.moments?.isEmpty ?? true {
                ContentUnavailableView(app.t("No bookmarks yet","لم تحفظ أي لحظات بعد"),systemImage:"bookmark",
                    description:Text(app.t("Tap the bookmark during playback to return to a moment.","اضغط على رمز العلامة في المشغل للعودة إلى نفس اللحظة.")))
            }
            ForEach(app.library.moments ?? []) { moment in
                if let item = lookup[moment.itemID] {
                    HStack(spacing:13) {
                        Button { app.openTitle(item,within:[item],at:moment.time) } label:{
                            HStack {
                                CoverArt(url:item.logo)
                                VStack(alignment:.leading,spacing:7) {
                                    Text(verbatim:moment.label).font(.headline).lineLimit(2)
                                    Text(TimeLabel.isolated(TimeLabel.clock(moment.time))).monospacedDigit().foregroundStyle(Color.ice)
                                }
                                Spacer()
                                Image(systemName:"play.fill")
                            }
                        }.buttonStyle(.plain)
                        Button(role:.destructive) { Task { await app.perform { try await app.removeMoment(moment.id) } } } label:{
                            Image(systemName:"trash").frame(width:44,height:44)
                        }.accessibilityLabel(app.t("Remove bookmark","إزالة العلامة"))
                    }.padding(12).background(Color.surface,in:.rect(cornerRadius:15))
                }
            }
        }
    }
}

struct EpisodesPage: View {
    @EnvironmentObject var app: Session
    let parent:Channel
    @State private var season:Int?
    @State private var loading = false
    @State private var filter = ""
    @State private var unseenOnly = false
    @State private var loadKey = 0
    @State private var episodes = [Channel]()
    private func open(_ item:Channel) { app.openTitle(item,within:episodes) }
    private var resume:Channel? {
        let points = app.library.history
        return episodes.filter { (points[$0.id]?.seek ?? 0) > 0 }.max {
            (points[$0.id]?.touched ?? .distantPast) < (points[$1.id]?.touched ?? .distantPast)
        } ?? episodes.first { points[$0.id]?.completed != true } ?? episodes.first
    }
    private func card(_ item:Channel) -> some View {
        HStack {
            ChannelRow(item:item) { open(item) }
            let completed = app.library.history[item.id]?.completed == true
            Button { Task { await app.perform { try await app.toggleWatched(item) } } } label:{
                Image(systemName:completed ? "checkmark.circle.fill":"circle")
                    .foregroundStyle(completed ? Color.ice:Color.quiet).frame(width:44,height:44)
            }.accessibilityLabel(completed ? app.t("Mark unwatched","تعليم كغير مشاهد"):app.t("Mark watched","تعليم كمشاهد"))
        }.padding(.horizontal,10).background(Color.surface,in:.rect(cornerRadius:14)).contextMenu {
            Button(app.t("Start over","تشغيل من البداية")) { app.openTitle(item,within:episodes,at:0) }
            Button(app.t("Ask ATTA","اسأل ATTA")) { if app.allow(.ai) {app.route = .ask(item)} }
            if app.library.history[item.id] != nil {
                Button(app.t("Remove progress","إزالة التقدم"),role:.destructive) { Task { await app.perform { try await app.forget(item) } } }
            }
        }
    }
    var body: some View {
        let seasons = Set(episodes.compactMap { $0.details?.season }).sorted()
        let selection = episodes.filter { (season == nil || $0.details?.season == season) && (!unseenOnly || app.library.history[$0.id]?.completed != true) }
        LazyVStack(alignment:.leading,spacing:12) {
            HStack(spacing:15) {
                CoverArt(url:parent.logo,wide:true).frame(maxWidth:168)
                VStack(alignment:.leading,spacing:8) {
                    Text(verbatim:parent.details?.synopsis ?? parent.group).font(.callout).lineLimit(4).foregroundStyle(Color.quiet)
                    let count = episodes.filter { app.library.history[$0.id]?.completed == true }.count
                    Text(app.t("Watched ","شاهدت ")+TimeLabel.isolated("\(count) / \(episodes.count)")).foregroundStyle(Color.ice).font(.caption.bold())
                    ProgressView(value:Double(count),total:Double(max(1,episodes.count))).tint(Color.ice)
                }
                Spacer()
                Button { if app.allow(.ai) {app.route = .ask(parent)} } label:{ Image(systemName:"sparkles").frame(width:44,height:44) }.accessibilityLabel(app.t("Ask ATTA","اسأل ATTA"))
                Button { loadKey += 1 } label:{ Image(systemName:"arrow.clockwise").frame(width:44,height:44) }.accessibilityLabel(app.t("Refresh","تحديث")).disabled(loading)
            }
            if loading { ProgressView() }
            if let item = resume {
                Button { open(item) } label:{
                    Label(((app.library.history[item.id]?.seek ?? 0) > 0 ? app.t("Resume  •  ","استكمال  •  "):app.t("Play  •  ","تشغيل  •  "))+item.title,systemImage:"play.fill").lineLimit(1)
                }.buttonStyle(BlueButton())
            }
            HStack {
                TextField(app.t("Search episodes","ابحث في الحلقات"),text:$filter).field()
                Picker(app.t("Season","الموسم"),selection:$season) {
                    Text(app.t("All seasons","كل المواسم")).tag(nil as Int?)
                    ForEach(seasons,id:\.self) { n in Text(app.t("Season ","الموسم ")+String(n)).tag(Optional(n)) }
                }
                Toggle(app.t("Unwatched","لم تُشاهد"),isOn:$unseenOnly).fixedSize()
            }
            ForEach(MediaSearch.search(selection,filter)) { item in card(item) }
        }.task(id:loadKey) {
            let library = app.library
            let available = await Task.detached { library.episodes(for:parent.id) }.value
            guard !Task.isCancelled else { return }
            episodes = available
            if available.isEmpty || loadKey > 0 {
                loading = true
                defer { loading = false }
                do {
                    try await app.refreshEpisodes(parent)
                    episodes = app.library.episodes(for:parent.id)
                } catch { if !Task.isCancelled { app.show(error) } }
            }
        }
    }
}
