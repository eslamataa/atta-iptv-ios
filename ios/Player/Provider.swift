import Foundation

typealias JSONObject = [String: Any]

enum MediaHTTP {
    static func session(_ delegate: URLSessionDelegate = DirectRequest()) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 18
        c.timeoutIntervalForResource = 80
        c.httpMaximumConnectionsPerHost = 2
        c.waitsForConnectivity = false
        return URLSession(configuration:c,delegate:delegate,delegateQueue:nil)
    }

    static func read(_ request: URLRequest, limit: Int, using override: URLSession? = nil) async throws -> Data {
        let client = override ?? session()
        defer { if override == nil { client.invalidateAndCancel() } }
        let (bytes,response) = try await client.bytes(for:request)
        guard let r = response as? HTTPURLResponse else { throw Problem("list_network") }
        guard (200..<300).contains(r.statusCode) else {
            switch r.statusCode {
            case 401,403: throw Problem("provider_denied")
            case 429: throw Problem("rate")
            default: throw Problem("list_network")
            }
        }
        guard r.expectedContentLength <= limit else { throw Problem("list_size") }
        var body = Data()
        body.reserveCapacity(min(limit,max(4096,Int(r.expectedContentLength))))
        for try await byte in bytes {
            if body.count >= limit { throw Problem("list_size") }
            if body.count & 32767 == 0 { try Task.checkCancellation() }
            body.append(byte)
        }
        try Task.checkCancellation()
        return body
    }

    static func json(_ request: URLRequest, limit: Int = 2_000_000, using client: URLSession? = nil) async throws -> sending Any {
        let body = try await read(request,limit:limit,using:client)
        guard let parsed = try? JSONSerialization.jsonObject(with:body) else { throw Problem("list_format") }
        return parsed
    }
}

extension Dictionary where Key == String, Value == Any {
    func field(_ key: String, _ cap: Int = 280) -> String {
        let value = self[key] as? String ?? (self[key] as? NSNumber)?.stringValue ?? ""
        return String(value.prefix(cap)).trimmingCharacters(in:.whitespacesAndNewlines)
    }
    func number(_ key: String) -> Int? { Int(field(key,24)) }
    func mapValue(_ key: String) -> JSONObject { self[key] as? JSONObject ?? [:] }
    func list(_ key: String) -> [JSONObject] { self[key] as? [JSONObject] ?? [] }
}

struct ProviderSummary: Codable, Equatable {
    let fetched: Date
    let state: String
    let created: Int?
    let expires: Int?
    let connections: Int?
    let capacity: Int?
    let serverTimeZone: String
    let reportedIP: String
    let trial: Bool
    let formats: [String]

    init(_ raw: JSONObject) throws {
        let info = raw.mapValue("user_info")
        guard info.number("auth") == 1 else { throw Problem("provider_denied") }
        fetched = Date()
        state = String(info.field("status").prefix(40))
        created = info.number("created_at").flatMap { $0 > 0 ? $0:nil }
        expires = info.number("exp_date").flatMap { $0 > 0 ? $0:nil }
        connections = info.number("active_cons").flatMap { $0 >= 0 ? $0:nil }
        capacity = info.number("max_connections").flatMap { $0 >= 0 ? $0:nil }
        serverTimeZone = raw.mapValue("server_info").field("timezone",60)
        let ip = [info.field("current_ip"),info.field("ip"),raw.field("user_ip")].first { !$0.isEmpty } ?? ""
        reportedIP = ip.range(of:#"^[a-fA-F0-9.:]{3,45}$"#,options:.regularExpression) == nil ? "" : ip
        trial = info.number("is_trial") == 1
        formats = Array((info["allowed_output_formats"] as? [String] ?? []).filter { ["ts","m3u8","rtmp","mp4"].contains($0) }.prefix(4))
    }

    var playable: Bool {
        (expires.map { Double($0) > Date().timeIntervalSince1970 } ?? true) && !["expired","banned","disabled"].contains(state.lowercased())
    }
    var busy: Bool {
        guard let capacity, capacity > 0, let connections else { return false }
        return connections >= capacity
    }
}

struct ProgramEntry: Identifiable {
    let id = UUID()
    let name, start, end, synopsis: String
    static func decode(_ raw: String) -> String {
        guard let data = Data(base64Encoded:raw), let text = String(data:data,encoding:.utf8),
              !text.isEmpty, text.rangeOfCharacter(from:.controlCharacters) == nil else { return raw }
        return String(text.prefix(1200))
    }
}

struct ProviderSource: Codable, Equatable {
    let root: URL
    let username: String
    let password: String

    init(address: String, username: String, password: String) throws {
        guard let url = Playlist.secureURL(address), url.query == nil, url.fragment == nil, url.path.isEmpty || url.path == "/",
              [username,password].allSatisfy({ !$0.isEmpty && $0.utf8.count <= 192 && ![".",".."].contains($0) &&
                $0.rangeOfCharacter(from:.controlCharacters) == nil }) else { throw Problem("https") }
        self.root = url
        self.username = username
        self.password = password
    }

    func endpoint(_ action: String = "", extra: [URLQueryItem] = []) throws -> URL {
        guard var parts = URLComponents(url:root.appendingPathComponent("player_api.php"),resolvingAgainstBaseURL:false) else { throw Problem("list_format") }
        var q = [URLQueryItem(name:"username",value:username),URLQueryItem(name:"password",value:password)]
        if !action.isEmpty { q.append(URLQueryItem(name:"action",value:action)) }
        q.append(contentsOf:extra)
        parts.queryItems = q
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        guard let endpoint = parts.url else { throw Problem("list_format") }
        return endpoint
    }

    func mediaURL(for details: MediaDetails) throws -> URL {
        guard details.kind != .series, Self.validID(details.locator),
              var c = URLComponents(url:root,resolvingAgainstBaseURL:false) else { throw Problem("list_format") }
        let ext = details.kind == .live ? "m3u8":Self.container(details.container)
        let segments = [details.kind == .episode ? "series":details.kind.rawValue,username,password,details.locator+"."+ext]
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"-._~"))
        let escaped = segments.compactMap { $0.addingPercentEncoding(withAllowedCharacters:safe) }
        guard escaped.count == 4 else { throw Problem("list_format") }
        c.percentEncodedPath = "/" + escaped.joined(separator:"/")
        guard let url = c.url else { throw Problem("list_format") }
        return url
    }
    static func validID(_ value:String) -> Bool {
        value.range(of:#"^[0-9]{1,20}$"#,options:.regularExpression) != nil
    }
    static func container(_ raw:String) -> String {
        raw.range(of:#"^[A-Za-z0-9]{2,8}$"#,options:.regularExpression) == nil ? "mp4":raw.lowercased()
    }
    static func year(_ value: String) -> Int? {
        guard let r = value.range(of:#"(?<![0-9])(?:19|20)[0-9]{2}(?![0-9])"#,options:.regularExpression) else { return nil }
        return Int(value[r])
    }

    // Credentials are resolved per request. A catalogue entry never stores an authenticated stream URL.
    func entry(_ row: JSONObject, source: UUID, kind: MediaKind, group: String, parent: Channel? = nil, season: Int? = nil, index: Int? = nil) -> Channel? {
        let locator = row.field(kind == .series ? "series_id":kind == .episode ? "id":"stream_id")
        guard Self.validID(locator) else { return nil }
        let info = row.mapValue("info")
        let title = row.field(kind == .episode ? "title":"name",180)
        let art = [row.field("cover",1600),row.field("stream_icon",1600),info.field("movie_image",1600)].first { !$0.isEmpty } ?? ""
        let cover = Playlist.secureURL(art).flatMap { candidate in
            candidate.host?.lowercased() == root.host?.lowercased() || ["image.tmdb.org","static.tvmaze.com","upload.wikimedia.org"].contains(candidate.host?.lowercased() ?? "") ? candidate:nil
        }
        let plot = [row.field("plot",1600),info.field("plot",1600),parent?.details?.synopsis ?? ""].first { !$0.isEmpty }
        let year = Self.year([row.field("year"),row.field("releaseDate"),row.field("release_date"),title].joined(separator:" ")) ?? parent?.details?.year
        let number = row.number("episode_num") ?? index
        let ref = row.field("tmdb_id")
        let metadata = MediaDetails(kind:kind,sourceID:source,locator:locator,container:Self.container(row.field("container_extension")),
                                     synopsis:plot,year:year,parentID:parent?.id,parentTitle:parent?.title,season:row.number("season") ?? season,
                                     number:number,reference:Self.validID(ref) ? ref:nil)
        let identity = fingerprint(source.uuidString+"|"+kind.rawValue+"|"+locator)
        return Channel(title:title.isEmpty ? (parent?.title ?? kind.rawValue)+" · "+String(number ?? 0):title,
                       group:group,url:root,logo:cover ?? parent?.logo,details:metadata,stableID:identity)
    }

    func summary(timeout:TimeInterval = 18) async throws -> ProviderSummary {
        let request = URLRequest(url:try endpoint(),cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:timeout)
        let object = try await MediaHTTP.json(request,limit:256_000)
        return try ProviderSummary(object as? JSONObject ?? [:])
    }
    func fetchLibrary(_ old: CollectionItem) async throws -> CollectionItem {
        let state = try await summary()
        guard state.playable else { throw Problem("provider_denied") }
        var items = [Channel](), seen = Set<String>()
        for (kind,action,cat) in [(MediaKind.live,"get_live_streams","get_live_categories"),(.movie,"get_vod_streams","get_vod_categories"),(.series,"get_series","get_series_categories")] {
            try Task.checkCancellation()
            var labels = [String:String]()
            if let rows = try? await MediaHTTP.json(URLRequest(url:endpoint(cat)),limit:2_000_000) as? [JSONObject] {
                for row in rows { labels[row.field("category_id")] = row.field("category_name",100) }
            }
            try Task.checkCancellation()
            let data = try await MediaHTTP.json(URLRequest(url:endpoint(action)),limit:60_000_000)
            guard let rows = data as? [JSONObject] else { throw Problem("list_format") }
            for row in rows {
                let catID = row.field("category_id")
                guard let channel = entry(row,source:old.id,kind:kind,group:labels[catID] ?? catID),seen.insert(channel.id).inserted else { continue }
                guard items.count < 50_000 else { throw Problem("list_size") }
                items.append(channel)
            }
        }
        // Only replace the previous cache after all catalogue responses succeed.
        guard !items.isEmpty else { throw Problem("list_format") }
        for saved in old.items where saved.kind == .episode {
            if let parent = saved.details?.parentID, seen.contains(parent), seen.insert(saved.id).inserted { items.append(saved) }
        }
        var list = CollectionItem(name:old.name,remote:nil,items:items,id:old.id)
        list.provider = self
        list.snapshot = state
        return list
    }
    func episodes(_ parent: Channel) async throws -> [Channel] {
        guard parent.kind == .series, let data = parent.details else { throw Problem("list_format") }
        let api = try endpoint("get_series_info",extra:[URLQueryItem(name:"series_id",value:data.locator)])
        guard let response = try await MediaHTTP.json(URLRequest(url:api),limit:12_000_000) as? JSONObject else { throw Problem("list_format") }
        var seasons = response.mapValue("episodes")
        if seasons.isEmpty, let groups = response["episodes"] as? [[JSONObject]] {
            for (i,rows) in groups.enumerated() { seasons[String(i+1)] = rows }
        }
        var seen = Set<String>(), result = [Channel]()
        for season in seasons.keys.sorted() {
            for (index,row) in seasons.list(season).enumerated() {
                if let item = entry(row,source:data.sourceID,kind:.episode,group:parent.group,parent:parent,season:Int(season) ?? 1,index:index+1),
                   seen.insert(item.id).inserted { result.append(item) }
                guard result.count < 10000 else { throw Problem("list_size") }
            }
        }
        if result.isEmpty { throw Problem("episodes") }
        return result
    }
    func schedule(_ item: Channel) async throws -> [ProgramEntry] {
        guard item.kind == .live,let id = item.details?.locator else { return [] }
        let api = try endpoint("get_short_epg",extra:[URLQueryItem(name:"stream_id",value:id),URLQueryItem(name:"limit",value:"12")])
        guard let response = try await MediaHTTP.json(URLRequest(url:api),limit:1_000_000) as? JSONObject else { throw Problem("list_format") }
        return response.list("epg_listings").prefix(20).map {
            ProgramEntry(name:ProgramEntry.decode($0.field("title")),start:$0.field("start"),end:$0.field("end"),synopsis:ProgramEntry.decode($0.field("description",2048)))
        }
    }
}

@MainActor
extension Session {
    func refreshEpisodes(_ item: Channel) async throws {
        guard var list = library.source(for:item), let provider = list.provider else { throw Problem("episodes") }
        let scope = mediaScope
        let episodes = try await provider.episodes(item)
        try Task.checkCancellation()
        guard mediaScope == scope, library.source(for:item)?.updated == list.updated else { throw Problem("storage") }
        list.items.removeAll { $0.details?.parentID == item.id }
        var seen = Set(list.items.map(\.id))
        list.items += episodes.filter { seen.insert($0.id).inserted }
        list.updated = Date()
        try await add(list)
    }
    func reloadSource(_ list: CollectionItem, summaryOnly: Bool) async throws {
        let scope = mediaScope
        var replacement = list
        if let source = list.provider {
            if summaryOnly { replacement.snapshot = try await source.summary() }
            else { replacement = try await source.fetchLibrary(list) }
        } else if let remote = list.remote {
            replacement.items = try await Playlist.fetch(remote,name:list.name)
            replacement.updated = Date()
        } else { throw Problem("list_network") }
        try Task.checkCancellation()
        guard scope == mediaScope, library.collections.first(where:{ $0.id == list.id })?.updated == list.updated else { throw Problem("storage") }
        try await add(replacement)
    }
}
