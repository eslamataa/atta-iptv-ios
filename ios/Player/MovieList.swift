import SwiftUI

struct OnAirFilter:Equatable {
    let mode,group,query:String
    func apply(_ catalog:[Channel],_ starred:Set<String>,_ history:[String:ResumePoint]) -> [Channel] {
        let value = query.trimmingCharacters(in:.whitespacesAndNewlines).folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale:.current)
        var list = catalog.filter { row in
            if mode == "favorites" && !starred.contains(row.id) { return false }
            if mode == "recent" && history[row.id] == nil { return false }
            return (group.isEmpty || row.group == group) && (value.isEmpty || row.searchable.contains(value))
        }
        if mode == "recent" {
            list.sort { (history[$0.id]?.touched ?? .distantPast) > (history[$1.id]?.touched ?? .distantPast) }
        }
        return list
    }
}

struct MovieList:View {
    @EnvironmentObject var app:Session
    @ObservedObject var engine:Playback
    @State private var search = ""
    @State private var rows = [Channel]()
    @State private var groups = [String]()
    @State private var pending = true
    @State private var version = 0
    private var filter:OnAirFilter {
        OnAirFilter(mode:engine.live ? engine.mode:"all",group:engine.live ? engine.category:"",query:search)
    }
    var body:some View {
        VStack(spacing:9) {
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(Color.quiet)
                TextField(app.t("Search","بحث"),text:$search).autocorrectionDisabled()
                if !search.isEmpty { PlayerIcon("xmark.circle.fill",app.t("Clear","مسح")) { search = "" } }
            }.padding(.horizontal,12).frame(minHeight:44).background(.white.opacity(0.08),in:.rect(cornerRadius:13))
            if engine.live { refinements }
            if pending { ProgressView().padding() }
            else if rows.isEmpty {
                Button(app.t("No matches. Reset filters","مفيش نتائج. إلغاء الفلاتر")) {
                    search = "";engine.category = "";engine.mode = "all"
                }.buttonStyle(BlueButton(plain:true))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing:4) {
                        ForEach(rows) { item in row(item).id(item.id) }
                    }
                }.scrollDismissesKeyboard(.immediately)
                    .onChange(of:version) { _,_ in
                        if search.isEmpty { proxy.scrollTo(engine.channel.id,anchor:.center) }
                    }
            }
        }.padding(.horizontal,12).padding(.vertical,8)
        .task {
            let source = engine.catalog
            guard engine.live else { return }
            groups = await Task.detached { Set(source.map(\.group).filter { !$0.isEmpty }).sorted() }.value
            if !groups.contains(engine.category) { engine.category = "" }
        }
        .task(id:filter) {
            if !search.isEmpty { do { try await Task.sleep(for:.milliseconds(150)) } catch { return } }
            let test = filter,items = engine.catalog,stars = app.library.starred,history = app.library.history
            let matches = await Task.detached { test.apply(items,stars,history) }.value
            if !Task.isCancelled { rows = matches;pending = false;version += 1 }
        }
        .onDisappear {
            let group = engine.category,mode = engine.mode,settings = app.library.settings
            if engine.live && (settings.liveGroup != group || settings.liveFilter != mode) {
                Task { try? await app.updatePreferences { $0.liveGroup = group;$0.liveFilter = mode } }
            }
        }
    }
    @ViewBuilder private var refinements:some View {
        Picker(app.t("Show","عرض"),selection:$engine.mode) {
            Text(app.t("All","الكل")).tag("all")
            Text(app.t("Favorites","المفضلة")).tag("favorites")
            Text(app.t("Recent","الأخيرة")).tag("recent")
        }.pickerStyle(.segmented)
        if !groups.isEmpty {
            HStack(spacing:10) {
                Menu {
                    Picker(app.t("Categories","التصنيفات"),selection:$engine.category) {
                        Text(app.t("All categories","كل التصنيفات")).tag("")
                        ForEach(groups,id:\.self) { group in Text(verbatim:group).tag(group) }
                    }
                } label:{
                    Label(engine.category.isEmpty ? app.t("All categories","كل التصنيفات"):engine.category,systemImage:"line.3.horizontal.decrease.circle")
                        .lineLimit(1)
                }
                Spacer()
                Text("\(rows.count)").foregroundStyle(Color.ice).monospacedDigit()
            }.font(.subheadline.weight(.semibold)).frame(minHeight:36)
        }
    }
    private func row(_ item:Channel) -> some View {
        let current = engine.channel.id == item.id
        let progress = app.library.history[item.id]
        let watched = progress?.completed == true
        let favorite = app.library.starred.contains(item.id)
        return HStack(spacing:5) {
            Button {
                if current { engine.panel = nil }
                else { engine.transition(to:item) }
            } label:{
                HStack(spacing:11) {
                    CoverArt(url:item.logo,wide:false).frame(width:44,height:50).clipped().clipShape(.rect(cornerRadius:9))
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:item.title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                        if current { Label(app.t("Now playing","يُعرض الآن"),systemImage:"waveform").foregroundStyle(Color.ice) }
                        else if engine.inSeries,let p = progress {
                            Text(watched ? app.t("Watched","تمت المشاهدة"):app.t("Resume ","استكمال ")+TimeLabel.isolated(TimeLabel.clock(p.seek))).foregroundStyle(Color.ice)
                            if !watched,p.duration > 0 { ProgressView(value:min(1,max(0,p.seconds/p.duration))).tint(Color.ice) }
                        } else { Text(verbatim:item.group).foregroundStyle(Color.quiet).lineLimit(1) }
                    }.font(.caption)
                    Spacer(minLength:0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!current && !engine.mayMove)
            if engine.inSeries {
                PlayerIcon(watched ? "checkmark.circle.fill":"checkmark.circle",watched ? app.t("Mark unwatched","تعليم كغير مشاهَد"):app.t("Mark watched","تعليم كمشاهَد"),active:watched,disable:current) {
                    Task { do { try await app.toggleWatched(item) } catch { app.show(error) } }
                }
            } else {
                PlayerIcon(favorite ? "heart.fill":"heart",app.t("Favorite","المفضلة"),active:favorite) {
                    Task {
                        do {
                            try await app.star(item)
                            if engine.mode == "favorites" { rows.removeAll { $0.id == item.id } }
                        } catch { app.show(error) }
                    }
                }
            }
        }.padding(8).background(current ? Color.electric.opacity(0.27):.white.opacity(0.045),in:.rect(cornerRadius:14))
    }
}
