import Foundation

// The only queries leaving the device are a cleaned title, edition name, or public catalogue IDs.
// No arbitrary URLs from a playlist, subtitle, provider or model can be opened here.
enum TitleResearch {
    static func get(_ host:String,_ path:String,args:[String:String] = [:],limit:Int = 2_000_000) async throws -> Data {
        let allowed = ["www.wikidata.org","ar.wikipedia.org","en.wikipedia.org","api.tvmaze.com","www.primevideo.com","www.foochia.com","quwetelhob.com"]
        guard allowed.contains(host),path.hasPrefix("/"),!path.contains(".."),!path.contains("\\") else { throw Problem("ai") }
        var c = URLComponents()
        c.scheme = "https"; c.host = host; c.path = path
        if !args.isEmpty { c.queryItems = args.sorted { $0.key < $1.key }.map { URLQueryItem(name:$0.key,value:$0.value) } }
        guard let url = c.url, url.host == host else { throw Problem("ai") }
        var r = URLRequest(url:url,timeoutInterval:12)
        r.setValue("ATTA-AI-IPTV/1.0 (https://attaiptv.com; admin@attaproductlabs.com)",forHTTPHeaderField:"User-Agent")
        return try await MediaHTTP.read(r,limit:limit)
    }
    static func wiki(_ args:[String:String],host:String = "www.wikidata.org") async throws -> JSONObject {
        var query = args
        query["format"] = "json"
        let data = try await get(host,"/w/api.php",args:query,limit:6_000_000)
        guard let value = try JSONSerialization.jsonObject(with:data) as? JSONObject else { throw Problem("ai") }
        return value
    }
    static func validID(_ id:String) -> Bool { id.range(of:#"^Q[1-9][0-9]{0,11}$"#,options:.regularExpression) != nil }
    static func candidates(_ title:String,_ lang:String) async -> [String] {
        let data = try? await wiki(["action":"wbsearchentities","language":lang,"uselang":lang,"limit":"10","type":"item","search":String(title.prefix(115))])
        return (data?.list("search") ?? []).map { $0.field("id") }.filter(validID)
    }
    static func claims(_ value:JSONObject,_ key:String) -> [Any] {
        value.mapValue("claims").list(key).filter { $0.field("rank") != "deprecated" }.compactMap { $0.mapValue("mainsnak").mapValue("datavalue")["value"] }
    }
    static func single(_ value:JSONObject,_ key:String) -> String {
        let candidates = Set(claims(value,key).compactMap { $0 as? String })
        return candidates.count == 1 ? (candidates.first ?? ""):""
    }
    static func decodeEntity(_ entity:JSONObject,kind:MediaKind) -> WorkChoice? {
        let id = entity.field("id")
        let types = Set(claims(entity,"P31").compactMap{ ($0 as? JSONObject)?.field("id") })
        let films:Set<String> = ["Q11424","Q2066717","Q93204","Q24862","Q202866","Q506240","Q1361932","Q29168811","Q18011172"]
        let series:Set<String> = ["Q5398426","Q1259759","Q15416","Q3464665","Q581714","Q117467246","Q21191270","Q526877","Q21664088"]
        let en = entity.mapValue("labels").mapValue("en").field("value")
        let ar = entity.mapValue("labels").mapValue("ar").field("value")
        let description = entity.mapValue("descriptions").mapValue("en").field("value")
        let arDescription = entity.mapValue("descriptions").mapValue("ar").field("value")
        let lower = " "+description.lowercased()+" "
        let isShow = !types.isDisjoint(with:series) || lower.contains("television series") || lower.contains("tv series") || arDescription.contains("مسلسل")
        let isFilm = !types.isDisjoint(with:films) || lower.contains(" film ") || arDescription.contains("فيلم ")
        guard validID(id), !en.isEmpty || !ar.isEmpty, kind == .movie ? (isFilm && !isShow):kind == .series && isShow else { return nil }
        var choice = WorkChoice(id:id,kind:kind,title:en.isEmpty ? ar:en)
        choice.arabicTitle = ar
        choice.nativeTitle = (claims(entity,"P1476").first as? JSONObject)?.field("text") ?? ""
        choice.aliases = ["ar","en"].flatMap { lang in entity.mapValue("aliases").list(lang).map { $0.field("value") } }
        choice.year = claims(entity,"P577").compactMap { ($0 as? JSONObject)?.field("time") }.compactMap(PublicText.year).min() ?? PublicText.year(description)
        choice.summary = description
        choice.arabicSummary = arDescription
        choice.arabicWiki = entity.mapValue("sitelinks").mapValue("arwiki").field("title")
        choice.englishWiki = entity.mapValue("sitelinks").mapValue("enwiki").field("title")
        let imdb = single(entity,"P345")
        if let page = ResearchLink.checked("IMDb","https://www.imdb.com/title/"+imdb+"/reviews/") { choice.imdb = imdb;choice.criticLinks.append(page) }
        let maze = single(entity,"P8600")
        if maze.range(of:#"^[1-9][0-9]{0,8}$"#,options:.regularExpression) != nil { choice.maze = maze }
        if let source = ResearchLink.checked("Wikidata","https://www.wikidata.org/wiki/"+id) { choice.sources.append(source) }
        let path = single(entity,"P1258")
        if let rt = ResearchLink.checked("Rotten Tomatoes","https://www.rottentomatoes.com/"+path), path.hasPrefix(kind == .series ? "tv/":"m/") { choice.criticLinks.append(rt) }
        let mc = single(entity,"P1712").trimmingCharacters(in:CharacterSet(charactersIn:"/"))
        if let link = ResearchLink.checked("Metacritic","https://www.metacritic.com/"+mc+"/"), mc.hasPrefix(kind == .series ? "tv/":"movie/") { choice.criticLinks.append(link) }
        return choice
    }
    static func wikidata(_ q:WorkQuery) async -> [WorkChoice] {
        let lang = q.title.range(of:#"[\u0600-\u06ff]"#,options:.regularExpression) == nil ? "en":"ar"
        async let a = candidates(q.title,lang)
        async let b = candidates(q.title,lang == "ar" ? "en":"ar")
        let ids = await Set(a+b)
        guard !ids.isEmpty,!Task.isCancelled else { return [] }
        let values = try? await wiki(["action":"wbgetentities","ids":ids.sorted().joined(separator:"|"),"props":"claims|labels|descriptions|aliases|sitelinks","sitefilter":"arwiki|enwiki","languages":"en|ar"])
        return (values?.mapValue("entities") ?? [:]).values.compactMap { value in
            guard let item = value as? JSONObject else { return nil }
            return decodeEntity(item,kind:q.kind)
        }
    }
    static func mazeChoice(_ show:JSONObject) -> WorkChoice? {
        guard let id = show.number("id"),id > 0,let source = ResearchLink.checked("TVmaze",show.field("url")),source.url.path.hasPrefix("/shows/\(id)/") else { return nil }
        var row = WorkChoice(id:"tvmaze:\(id)",kind:.series,title:show.field("name"))
        row.maze = String(id)
        row.year = PublicText.year(show.field("premiered"))
        let imdb = show.mapValue("externals").field("imdb")
        if let link = ResearchLink.checked("IMDb","https://www.imdb.com/title/"+imdb+"/reviews/") { row.imdb = imdb;row.criticLinks = [link] }
        row.summary = PublicText.plainHTML(show.field("summary",1900))
        if let poster = URL(string:show.mapValue("image").field("medium")),poster.scheme == "https",poster.host == "static.tvmaze.com",poster.user == nil,poster.password == nil,poster.port == nil,poster.query == nil { row.poster = poster }
        row.sources = [source]
        if let score = Double(show.mapValue("rating").field("average")),score.isFinite,(0...10).contains(score) { row.rating = score }
        return row
    }
    static func mazeSearch(_ q:WorkQuery) async -> [WorkChoice] {
        guard q.kind == .series, let raw = try? await get("api.tvmaze.com","/search/shows",args:["q":q.title]),
              let result = try? JSONSerialization.jsonObject(with:raw) as? [JSONObject] else { return [] }
        return result.prefix(10).compactMap { mazeChoice($0.mapValue("show")) }
    }
    static func reception(_ text:String) -> String {
        let pattern = #"(?im)^={2,4}\s*(?:critical\s+(?:response|reception)|reception|reviews|audience\s+response|الاستقبال|النقد|آراء النقاد|ردود الفعل)\s*={2,4}\s*$"#
        guard let start = text.range(of:pattern,options:.regularExpression) else { return "" }
        let rest = String(text[start.upperBound...].prefix(2200))
        let piece = rest.components(separatedBy:"\n==").first ?? ""
        return PublicText.clean(piece,limit:1050)
    }
    static func wikiDetails(_ input:WorkChoice,language:String,full:Bool) async -> WorkChoice {
        let title = language == "ar" ? input.arabicWiki:input.englishWiki
        let host = language+".wikipedia.org"
        guard validID(input.id),!title.isEmpty,!title.contains("|"),!title.contains(":"),!Task.isCancelled else { return input }
        var args = ["action":"query","titles":title,"prop":"extracts|pageimages|pageprops","explaintext":"1","exsectionformat":"wiki","piprop":"thumbnail","pithumbsize":"340","pilicense":"free","formatversion":"2"]
        if !full { args["exintro"] = "1" }
        guard let data = try? await wiki(args,host:host),
              let page = data.mapValue("query").list("pages").first,page.mapValue("pageprops").field("wikibase_item") == input.id,
              let source = ResearchLink.checked("Wikipedia · "+language.uppercased(),"https://"+host+"/wiki/"+title.replacingOccurrences(of:" ",with:"_")) else { return input }
        var value = input
        if !value.sources.contains(source) { value.sources.append(source) }
        if let thumb = URL(string:page.mapValue("thumbnail").field("source",1000)),thumb.host == "upload.wikimedia.org",thumb.scheme == "https",thumb.port == nil,thumb.user == nil,thumb.password == nil { value.poster = thumb }
        let extract = page.field("extract",240000)
        let intro = PublicText.clean(extract.components(separatedBy:"\n==").first ?? "",limit:1100)
        if !intro.isEmpty {
            if language == "ar" { value.arabicSummary = intro }
            else { value.summary = intro }
        }
        if full {
            let text = reception(extract)
            if !text.isEmpty { value.reception = text }
        }
        return value
    }
    static func programme(_ q:WorkQuery) async -> [WorkChoice] {
        guard q.arabicEdition, let page = ResearchLink.checked("Prime Video","https://www.primevideo.com/-/ar/detail/0HIGC57THGTG4NCV4FU2SO5I2Q") else { return [] }
        var value = WorkChoice(id:"atta:quwet-ar-2026",kind:.series,title:"Quwet El Hob")
        value.nativeTitle = "Quwet El Hob"
        value.arabicTitle = "قوة الحب"
        value.year = 2026
        value.sources = [page]
        value.arabicSummary = "نسخة عربية من برنامج واقع تقدمه إليان خوند، يتنافس فيه المشاركون على إيجاد شريك والفوز بجوائز أسبوعية."
        value.summary = "The Arabic reality edition hosted by Eliane Khawand follows contestants as they form couples and compete for a weekly prize."
        return [value]
    }
    static func find(_ request:WorkQuery,ar:Bool) async -> [WorkChoice] {
        guard [.movie,.series].contains(request.kind),request.title.count >= 2 else { return [] }
        if request.arabicEdition { return await programme(request) }
        async let entities = wikidata(request)
        async let maze = mazeSearch(request)
        let ranked = await WorkChoice.rank(entities+maze,for:request)
        return await withTaskGroup(of:(Int,WorkChoice).self) { group in
            for (idx,row) in ranked.prefix(6).enumerated() {
                group.addTask {
                    let preferred = ar && !row.arabicWiki.isEmpty ? "ar":"en"
                    let enriched = await wikiDetails(row,language:preferred,full:false)
                    return (idx,enriched)
                }
            }
            var rows = [(Int,WorkChoice)]()
            for await pair in group { rows.append(pair) }
            return rows.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
    static func reviews(_ selected:WorkChoice,ar:Bool) async -> WorkChoice {
        var value = selected
        if selected.id == "atta:quwet-ar-2026" {
            if let article = ResearchLink.checked(ar ? "فوشيا":"Foochia","https://www.foochia.com/entertainment/tzrvga4"),
               let data = try? await get("www.foochia.com",article.url.path,limit:2_500_000),let html = String(data:data,encoding:.utf8),
               html.contains("قوة الحب"),html.contains("خالد جمال"),html.contains("9 شباب و9 فتيات"),html.contains("Prime Video") {
                value.sources.append(article)
                value.reception = ar ? "رصدت فوشيا اهتمامًا وجدلًا حول فكرة البرنامج ومدى ملاءمتها لعادات بعض المجتمعات العربية. هذه تغطية صحفية وليست استطلاعًا أو تقييمًا رقميًا.":"Foochia reported both interest in the show and debate around local dating norms. This is editorial coverage, not a viewer poll."
            }
            return value
        }
        if !selected.englishWiki.isEmpty { value = await wikiDetails(value,language:"en",full:true) }
        if ar || value.summary.isEmpty { value = await wikiDetails(value,language:"ar",full:true) }
        if value.kind == .series, value.rating == nil,!value.maze.isEmpty,
           let raw = try? await get("api.tvmaze.com","/shows/"+value.maze),let show = try? JSONSerialization.jsonObject(with:raw) as? JSONObject,
           let maze = mazeChoice(show),maze.maze == value.maze,maze.year == nil || value.year == nil || maze.year == value.year,
           maze.imdb.isEmpty || value.imdb.isEmpty || maze.imdb == value.imdb {
            value.rating = maze.rating
            if value.poster == nil { value.poster = maze.poster }
            for link in maze.sources where !value.sources.contains(link) { value.sources.append(link) }
        }
        return value
    }
}
