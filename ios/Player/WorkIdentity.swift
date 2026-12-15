import Foundation

enum PublicText {
    static func clean(_ text:String,limit:Int = 1500) -> String {
        var value = String(text.prefix(max(limit*2,1500)))
        // Remove links (including playlist credentials), access tokens, email addresses and long numeric IDs.
        for pattern in [#"(?i)\b(?:[a-z]{2,12}://|www\.)\S+"#,
                        #"(?i)\b(?:api[-_ ]?key|user(?:name)?|password|passwd|auth|token|secret|pass|pin)\s*[=:]\s*\S+"#,
                        #"\b[\w.%+-]+@[\w.-]+\.\w+\b"#,
                        #"(?i)\b(?:sk-|rk_|gsk_|AIza)[\w-]{8,}"#,
                        #"\b(?:[0-9]{7,}|[\da-zA-Z_-]{36,})\b"#,
                        #"[\u0000-\u001F\u007F\u202A-\u202E\u2066-\u2069]"#] {
            value = value.replacingOccurrences(of:pattern,with:" ",options:.regularExpression)
        }
        return String(value.split(whereSeparator:\.isWhitespace).joined(separator:" ").prefix(limit))
    }
    static func plainHTML(_ value:String) -> String {
        clean(value.replacingOccurrences(of:#"<[^>]{1,500}>"#,with:" ",options:.regularExpression)
            .replacingOccurrences(of:"&amp;",with:"&").replacingOccurrences(of:"&quot;",with:"\"")
            .replacingOccurrences(of:"&#39;",with:"'").replacingOccurrences(of:"&nbsp;",with:" "))
    }
    static func year(_ text:String) -> Int? {
        guard let range = text.range(of:#"(?<![0-9])(?:18[89][0-9]|19[0-9]{2}|20[0-9]{2})(?![0-9])"#,options:.regularExpression),
              let year = Int(text[range]),(1888...(Calendar.current.component(.year,from:Date())+4)).contains(year) else { return nil }
        return year
    }
    static func title(_ raw:String) -> String {
        var name = clean(raw,limit:180)
        let suffix = #"(?i)\s*(?:[\[\(/|·•:\-]\s*|\s+)(?:(?:HD|UHD|FHD|SD|4K|8K|CAM|HEVC|x26[45]|web[- .]?dl|bluray|[0-9]{3,4}p|HDR10?|AAC|H\.26[45]|مدبلج|مترجم)|(?:19|20)[0-9]{2}|S[0-9]{1,2}\s*E[0-9]{1,3})(?:\]|\))?\s*$"#
        let ts = #"(?i)\s*(?:[/|·•:\-\[\(]\s*)TS[\]\)]?\s*$"#
        for _ in 0..<10 {
            let next = name.replacingOccurrences(of:suffix,with:"",options:.regularExpression)
                .replacingOccurrences(of:ts,with:"",options:.regularExpression).trimmingCharacters(in:.whitespaces)
            if next == name || next.isEmpty { break }
            name = next
        }
        return name
    }
    static func terms(_ text:String) -> Set<String> {
        let stop:Set<String> = ["about","their","there","which","after","before","young","story","film","movie","series","television","تدور","احداث","الفيلم","المسلسل","الذي","التي","عندما","خلال","يحاول","قصه"]
        return Set(MediaSearch.normalize(text).split(separator:" ").map(String.init).filter { $0.count >= 4 && !stop.contains($0) && !$0.allSatisfy(\.isNumber) }.prefix(26))
    }
    static func userTitle(_ raw:String) -> String {
        let value = MediaSearch.normalize(raw)
        return value.replacingOccurrences(of:#"^(?:(?:انا|عايز|عاوزه|عاوز|عايزه|بدور|ابحث|عن|لي|علي|شغل|شوف|فيلم|مسلسل|قناه|البرنامج|find|the|show|me|play|movie|series|channel) )+"#,with:"",options:.regularExpression)
    }
}

struct WorkQuery: Equatable {
    let title:String
    let year:Int?
    let kind:MediaKind
    let summary:String
    let arabicEdition:Bool
    let turkish:Bool
    init(_ item:Channel,arabic:Bool = false) {
        let raw = item.details?.parentTitle ?? item.title
        title = PublicText.title(raw)
        kind = item.kind == .episode ? .series:item.kind
        summary = PublicText.clean(PreviewFacts.summary(item,ar:arabic) ?? item.details?.synopsis ?? "",limit:1250)
        year = item.details?.year ?? PublicText.year(raw)
        let group = MediaSearch.normalize(item.group), desc = MediaSearch.normalize(summary)
        turkish = group.contains("turk") || group.contains("تركي") || desc.contains("اويكو") || desc.contains("oyku")
        let label = MediaSearch.normalize(title)
        let nameMatches = ["قوه الحب","quwet el hob","the power of love","power of love arabic"].contains(label)
        let signs = ["power of love","الجائزه الاسبوعيه","المتسابقين"].allSatisfy { desc.contains($0) }
        arabicEdition = nameMatches && kind == .series && !turkish && (year == nil || year == 2026) &&
            signs && (desc.contains("يغادرون المنزل") || desc.contains("الحب والمنزل"))
    }
}

struct ResearchLink: Hashable,Identifiable,Codable {
    let label:String
    let url:URL
    var id:String { url.absoluteString }
    static func checked(_ label:String,_ target:String) -> ResearchLink? {
        guard let c = URLComponents(string:target),c.scheme == "https",c.user == nil,c.password == nil,c.port == nil,
              c.query == nil,c.fragment == nil,let host = c.host,let url = c.url,target.count < 650,!target.contains("\\") else { return nil }
        let path = c.path
        let valid:Bool
        switch host {
        case "en.wikipedia.org","ar.wikipedia.org":valid = path.hasPrefix("/wiki/") && !path.contains(":")
        case "www.wikidata.org":valid = path.range(of:#"^/wiki/Q[0-9]+$"#,options:.regularExpression) != nil
        case "www.tvmaze.com":valid = path.range(of:#"^/shows/[0-9]+(?:/[a-z0-9-]+)?$"#,options:.regularExpression) != nil
        case "www.imdb.com":valid = path.range(of:#"^/title/tt[0-9]{5,12}/(?:reviews/)?$"#,options:.regularExpression) != nil
        case "www.rottentomatoes.com":valid = path.range(of:#"^/(?:m|tv)/[a-zA-Z0-9_-]+$"#,options:.regularExpression) != nil
        case "www.metacritic.com":valid = path.range(of:#"^/(?:movie|tv)/[a-zA-Z0-9_-]+/$"#,options:.regularExpression) != nil
        case "www.primevideo.com":valid = path == "/-/ar/detail/0HIGC57THGTG4NCV4FU2SO5I2Q"
        case "quwetelhob.com":valid = path == "/en/"
        case "www.foochia.com":valid = path == "/entertainment/tzrvga4"
        default:valid = false
        }
        guard valid else { return nil }
        return ResearchLink(label:label,url:url)
    }
}

struct WorkChoice: Identifiable,Equatable {
    let id:String
    let kind:MediaKind
    var title:String
    var nativeTitle = ""
    var arabicTitle = ""
    var year:Int?
    var summary = ""
    var arabicSummary = ""
    var poster:URL?
    var aliases:[String] = []
    var imdb = ""
    var maze = ""
    var englishWiki = ""
    var arabicWiki = ""
    var criticLinks:[ResearchLink] = []
    var sources:[ResearchLink] = []
    var rating:Double?
    var reception = ""
    var titleVariants:[String] { ([title,nativeTitle,arabicTitle]+aliases).filter { !$0.isEmpty } }
    var effectiveTitle:String { nativeTitle.isEmpty ? title:nativeTitle }
    func display(_ ar:Bool) -> String { ar && !arabicTitle.isEmpty ? arabicTitle:title }
    func snippet(_ ar:Bool) -> String {
        if !ar { return summary.isEmpty ? arabicSummary:summary }
        if !arabicSummary.isEmpty { return arabicSummary }
        let name = kind == .movie ? "فيلم":"عمل تلفزيوني"
        return name + (year.map { " من إنتاج "+String($0) } ?? "") + " · " + effectiveTitle
    }
    func score(_ request:WorkQuery) -> Int {
        guard kind == request.kind else { return -1 }
        if let wanted = request.year,let year,year != wanted { return -1 }
        if request.arabicEdition { return id == "atta:quwet-ar-2026" ? 150:-1 }
        if id == "atta:quwet-ar-2026" { return -1 }
        let query = MediaSearch.normalize(request.title)
        guard !query.isEmpty else { return -1 }
        let titles = titleVariants.map { MediaSearch.normalize(PublicText.title($0)) }
        let exact = titles.contains(query)
        let overlap = PublicText.terms(request.summary).intersection(PublicText.terms(arabicSummary+" "+summary)).count
        guard exact || overlap >= 2 || (query.count >= 4 && titles.contains { $0.hasPrefix(query+" ") }) else { return -1 }
        return (exact ? 45:0)+(year != nil && year == request.year ? 20:0)+min(overlap,8)*4
    }
    static func rank(_ rows:[WorkChoice],for request:WorkQuery) -> [WorkChoice] {
        var list = [WorkChoice]()
        for item in rows where item.score(request) >= 0 {
            if let idx = list.firstIndex(where:{
                guard $0.kind == item.kind, $0.year == nil || item.year == nil || $0.year == item.year,
                      $0.imdb.isEmpty || item.imdb.isEmpty || $0.imdb == item.imdb,
                      $0.maze.isEmpty || item.maze.isEmpty || $0.maze == item.maze else { return false }
                return $0.id == item.id || (!item.imdb.isEmpty && $0.imdb == item.imdb) || (!item.maze.isEmpty && $0.maze == item.maze)
            }) {
                if list[idx].poster == nil { list[idx].poster = item.poster }
                if list[idx].summary.isEmpty { list[idx].summary = item.summary }
                if list[idx].maze.isEmpty { list[idx].maze = item.maze }
                if list[idx].rating == nil { list[idx].rating = item.rating }
                if list[idx].year == nil { list[idx].year = item.year }
                for source in item.sources where !list[idx].sources.contains(source) { list[idx].sources.append(source) }
            } else { list.append(item) }
        }
        return Array(list.sorted { $0.score(request) > $1.score(request) }.prefix(8))
    }
}
