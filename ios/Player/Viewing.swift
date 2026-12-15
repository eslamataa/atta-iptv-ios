import Foundation

enum MediaKind: String, Codable, Hashable, CaseIterable {
    case live, movie, series, episode

    static func infer(_ title: String, _ url: URL, _ group: String) -> Self {
        let path = url.path.lowercased(), label = (group + " " + title).lowercased()
        if path.contains("/series/") || label.range(of:#"(?i)\bs[0-9]{1,2}\s*e[0-9]{1,3}\b"#,options:.regularExpression) != nil { return .episode }
        if path.contains("/movie/") || ["mp4","m4v","mov","mkv","webm"].contains(url.pathExtension.lowercased()) || group.lowercased().contains("movies") || group.contains("أفلام") { return .movie }
        return .live
    }

    var symbol: String {
        switch self { case .live: "dot.radiowaves.left.and.right"; case .movie: "film"; case .series: "rectangle.stack"; case .episode: "play.rectangle" }
    }

    func label(_ ar: Bool) -> String {
        switch self {
        case .live: ar ? "مباشر":"Live TV"
        case .movie: ar ? "أفلام":"Movies"
        case .series: ar ? "مسلسلات":"Series"
        case .episode: ar ? "حلقات":"Episodes"
        }
    }
}

struct MediaDetails: Codable, Hashable {
    var kind: MediaKind
    var sourceID: UUID
    var locator: String
    var container: String = "mp4"
    var synopsis: String? = nil
    var year: Int? = nil
    var parentID: String? = nil
    var parentTitle: String? = nil
    var season: Int? = nil
    var number: Int? = nil
    var reference: String? = nil
}

struct WatchSettings: Codable, Equatable {
    var speed: Double = 1
    var fill = false
    var highQuality = true
    var autoNext = false
    var jump = 10
    var keepPlace = true
    var localLanguage = ""
    var preferredSubtitles = ""
    var liveFilter = "all"
    var liveGroup = ""
    var castHeight = 720
    var wifiOnly = true
    var aiMode = "local"
    var aiWeb = false
    var aiOrder: String?
    var aiModels: [String:String]?
    var aiAllowed: [String] = []
}

struct SavedMoment: Identifiable, Codable, Hashable {
    let id: UUID
    let itemID: String
    let time: Double
    let label: String
    let added: Date
}

struct ViewerState: Codable, Identifiable {
    var id = UUID()
    var name: String
    var stars: Set<String> = []
    var history: [String:ResumePoint] = [:]
    var moments: [SavedMoment] = []
    var preferences = WatchSettings()
    var link: DesktopLink?
    var source: UUID?
}

extension Library {
    var settings: WatchSettings { preferences ?? WatchSettings() }
    var profileName: String? { profiles?.first(where:{ $0.id == currentProfile })?.name }
    var scope: [Channel] {
        if let activeSource, let list = collections.first(where:{ $0.id == activeSource }) { return list.items }
        return channels
    }
    func source(for item: Channel) -> CollectionItem? {
        if let source = item.sourceID { return collections.first { $0.id == source } }
        return collections.first { $0.items.contains(where: { value in value.id == item.id }) }
    }
    func playbackURL(for item: Channel) throws -> URL {
        guard let details = item.details else { return item.url }
        guard let config = source(for:item)?.provider else { throw Problem("list_format") }
        return try config.mediaURL(for:details)
    }
    func episodes(for parent: String) -> [Channel] {
        channels.filter { $0.details?.parentID == parent }.sorted {
            ($0.details?.season ?? 0,$0.details?.number ?? 0,$0.title) < ($1.details?.season ?? 0,$1.details?.number ?? 0,$1.title)
        }
    }
    mutating func selectProfile(_ id: UUID) throws {
        guard var list = profiles, let next = list.first(where: { $0.id == id }) else { throw Problem("storage") }
        if currentProfile == id { return }
        if let old = list.firstIndex(where: { $0.id == currentProfile }) {
            list[old].stars = starred
            list[old].history = history
            list[old].moments = moments ?? []
            list[old].preferences = settings
            list[old].source = activeSource
            list[old].link = link
        }
        starred = next.stars
        history = next.history
        moments = next.moments
        preferences = next.preferences
        link = next.link
        activeSource = next.source
        profiles = list
        currentProfile = id
        clean()
    }

    mutating func addViewer(_ input: String, defaultName: String) throws {
        let name = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 36, (profiles?.count ?? 0) < 8 else { throw Problem("profile") }
        if profiles?.isEmpty ?? true {
            let primary = ViewerState(name:defaultName)
            profiles = [primary]
            currentProfile = primary.id
        }
        guard profiles?.contains(where:{ $0.name.caseInsensitiveCompare(name) == .orderedSame }) != true else { throw Problem("profile") }
        let next = ViewerState(name:name)
        profiles?.append(next)
        try selectProfile(next.id)
    }
}

enum TimeLabel {
    static func clock(_ value: Double) -> String {
        let n = Int(value.isFinite ? min(604800,max(value,0)):0)
        return n >= 3600 ? String(format:"%d:%02d:%02d",n/3600,(n/60)%60,n%60) : String(format:"%02d:%02d",n/60,n%60)
    }
    static func isolated(_ value: String) -> String { "\u{2066}" + value + "\u{2069}" }
}

enum LibraryRoute: Identifiable {
    case sources, devices, ask(Channel?), moments, studio, views, episode(Channel), preferences, discover, provider

    var id: String {
        switch self {
        case .episode(let series): return "episode."+series.id
        case .ask(let item): return "ask."+(item?.id ?? "")
        case .sources: return "sources"
        case .devices: return "devices"
        case .moments: return "moments"
        case .studio: return "studio"
        case .views: return "views"
        case .preferences: return "preferences"
        case .discover: return "discover"
        case .provider: return "provider"
        }
    }
}

@MainActor
extension Session {
    var mediaScope: String {
        let slot = library.currentProfile == library.profiles?.first?.id ? "default":(library.currentProfile?.uuidString ?? "default")
        return fingerprint((ownerScope ?? "inactive")+"|"+slot)
    }
    func updatePreferences(_ edit: (inout WatchSettings) -> Void) async throws {
        var data = library, prefs = data.settings
        edit(&prefs)
        data.preferences = prefs
        try await save(data)
    }
    func useSource(_ source: UUID?) async throws {
        var data = library
        data.activeSource = source
        try await save(data)
    }
    func chooseProfile(_ id: UUID) async throws {
        guard playing == nil else { throw Problem("busy") }
        var data = library
        try data.selectProfile(id)
        saves.cancel()
        try await save(data)
    }
    func createProfile(_ name: String) async throws {
        guard playing == nil else { throw Problem("busy") }
        var data = library
        try data.addViewer(name,defaultName:t("Main","الرئيسي"))
        saves.cancel()
        try await save(data)
    }
    func toggleWatched(_ item: Channel) async throws {
        var data = library
        let old = data.history[item.id]
        if old?.completed == true { data.history.removeValue(forKey:item.id) }
        else {
            data.history[item.id] = ResumePoint(seconds:old?.duration ?? 0,duration:old?.duration ?? 0,touched:Date(),watched:true)
        }
        try await save(data)
    }
    func forget(_ item: Channel) async throws {
        var data = library
        data.history.removeValue(forKey:item.id)
        try await save(data)
    }
    func bookmark(_ item: Channel, at seconds: Double) async throws {
        guard seconds.isFinite, seconds >= 0, seconds <= 604800, library.source(for:item) != nil else { throw Problem("storage") }
        var data = library
        let moment = SavedMoment(id:UUID(),itemID:item.id,time:seconds,label:item.title,added:Date())
        data.moments = [moment] + (data.moments ?? []).prefix(999)
        try await save(data)
    }
    func removeMoment(_ id: UUID) async throws {
        var data = library
        data.moments?.removeAll { $0.id == id }
        try await save(data)
    }

    func openTitle(_ item: Channel, within list: [Channel], at time: Double? = nil) {
        guard libraryAvailable, !item.fromHub || allow(.broadcast) else { return }
        if item.kind == .series { route = .episode(item); return }
        let items: [Channel]
        if let parent = item.details?.parentID { items = library.episodes(for:parent) }
        else if item.kind == .episode {
            items = list.filter { $0.kind == .episode && $0.group == item.group }
        } else { items = list.filter { $0.playable && $0.kind == item.kind } }
        let target = items.contains(where:{ $0.id == item.id }) ? items:[item]
        let waitForDismissal = route != nil
        route = nil
        let oldScope = mediaScope
        Task { @MainActor in
            if waitForDismissal { try? await Task.sleep(for:.milliseconds(430)) }
            guard libraryAvailable, !item.fromHub || active, mediaScope == oldScope, playing == nil else { return }
            catalog = target
            initialPosition = time
            playing = item
        }
    }
}
