import Foundation
import CryptoKit
import UniformTypeIdentifiers

struct SubtitleCue:Codable,Identifiable,Equatable {
    let start:Double
    let end:Double
    let text:String
    var id:String { "\(start)|\(end)|"+text }
}

enum Dialogue {
    static let types = ["srt","vtt"].compactMap { UTType(filenameExtension:$0) } + [UTType.plainText]
    static func time(_ input:String) -> Double? {
        let parts = input.replacingOccurrences(of:",",with:".").split(separator:":")
        guard (2...3).contains(parts.count),let raw = parts.last,let sec = Double(raw),sec.isFinite,(0..<60).contains(sec),
              let min = Int(parts[parts.count-2]),(0...59).contains(min),let hour = Int(parts.count == 3 ? String(parts[0]):"0"),(0...167).contains(hour) else { return nil }
        return Double(hour*3600+min*60)+sec
    }
    static func parse(_ input:String) throws -> [SubtitleCue] {
        guard input.utf8.count <= 3_000_000 else { throw Problem("subtitle") }
        var cues = [SubtitleCue]()
        var seen = Set<String>()
        var timeline:(Double,Double)?
        var lines = [String]()
        func append() throws {
            defer { timeline = nil;lines.removeAll(keepingCapacity:true) }
            guard let (from,to) = timeline else { return }
            let text = PublicText.plainHTML(lines.joined(separator:" "))
            guard !text.isEmpty else { return }
            let cue = SubtitleCue(start:from,end:to,text:String(text.prefix(440)))
            if seen.insert(cue.id).inserted { cues.append(cue) }
            if cues.count > 20000 { throw Problem("subtitle") }
        }
        for row in input.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n").components(separatedBy:"\n") {
            let line = row.trimmingCharacters(in:.whitespacesAndNewlines)
            if line.isEmpty { try append();continue }
            let values = line.components(separatedBy:"-->")
            if values.count == 2 {
                try append()
                let right = values[1].split(whereSeparator:\.isWhitespace).first
                if let start = time(values[0].trimmingCharacters(in:.whitespaces)),let raw = right,let end = time(String(raw)),end > start,end-start < 450 {
                    timeline = (start,end)
                }
            } else if timeline != nil,lines.count < 6 { lines.append(String(line.prefix(500))) }
        }
        try append()
        guard !cues.isEmpty else { throw Problem("subtitle") }
        return cues.sorted { $0.start < $1.start }
    }
    static func load(_ file:URL) throws -> [SubtitleCue] {
        let granted = file.startAccessingSecurityScopedResource()
        defer { if granted { file.stopAccessingSecurityScopedResource() } }
        let attrs = try file.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard attrs.isRegularFile == true,(attrs.fileSize ?? Int.max) <= 3_000_000 else { throw Problem("subtitle") }
        let bytes = try Data(contentsOf:file)
        guard let raw = String(data:bytes,encoding:.utf8) else { throw Problem("subtitle") }
        return try parse(raw)
    }
    static func at(_ seconds:Double,cues:[SubtitleCue]) -> SubtitleCue? {
        guard seconds.isFinite else { return nil }
        var low = 0,high = cues.count
        while low < high {
            let mid = (low+high)/2
            if cues[mid].start <= seconds { low = mid+1 } else { high = mid }
        }
        guard low > 0,cues[low-1].end >= seconds else { return nil }
        return cues[low-1]
    }
    static func results(_ query:String,cues:[SubtitleCue]) -> [SubtitleCue] {
        let words = MediaSearch.normalize(query).split(separator:" ").prefix(10).map(String.init)
        if words.isEmpty { return Array(cues.prefix(40)) }
        var result = [SubtitleCue]()
        for cue in cues {
            if Task.isCancelled || result.count >= 75 { break }
            let line = MediaSearch.normalize(cue.text)
            if words.allSatisfy(line.contains) { result.append(cue) }
        }
        return result
    }
}

struct AnswerLog:Codable,Identifiable,Equatable {
    var id = UUID()
    var itemID:String
    var title:String
    var question:String
    var answer:String
    var source:String
    var links:[ResearchLink]
    var date = Date()
}

enum PrivateFiles {
    static func keyName(_ scope:String) -> String { "extras-"+fingerprint(scope) }
    static func directory(_ owner:String,_ slot:String? = nil) throws -> URL {
        guard !owner.isEmpty else { throw Problem("storage") }
        let root = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
        var folder = root.appendingPathComponent("Personal-"+fingerprint(owner),isDirectory:true)
        if let slot { folder = folder.appendingPathComponent(fingerprint(slot),isDirectory:true) }
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.complete])
        var policy = URLResourceValues()
        policy.isExcludedFromBackup = true
        try folder.setResourceValues(policy)
        return folder
    }
    static func erase(owner:String,slots:Set<String>) throws {
        for slot in slots {
            for target in ModelRoute.cloud { try target.setKey(nil,scope:slot) }
            try SecureStore.write(nil,keyName(slot))
        }
        let folder = try directory(owner)
        guard folder.lastPathComponent == "Personal-"+fingerprint(owner) else { throw Problem("storage") }
        try FileManager.default.removeItem(at:folder)
    }
}
actor Extras {
    static let shared = Extras()
    struct Scope:Hashable { let owner:String;let slot:String }
    private func read<T:Decodable>(_ scope:Scope,name:String) throws -> T? {
        let file = try PrivateFiles.directory(scope.owner,scope.slot).appendingPathComponent(fingerprint(name))
        if !FileManager.default.fileExists(atPath:file.path) { return nil }
        let box = try AES.GCM.SealedBox(combined:Data(contentsOf:file))
        let clear = try AES.GCM.open(box,using:SecureStore.key(PrivateFiles.keyName(scope.slot),create:false))
        return try JSONDecoder().decode(T.self,from:clear)
    }
    private func write<T:Encodable>(_ value:T,_ scope:Scope,name:String) throws {
        let file = try PrivateFiles.directory(scope.owner,scope.slot).appendingPathComponent(fingerprint(name))
        let box = try AES.GCM.seal(JSONEncoder().encode(value),using:SecureStore.key(PrivateFiles.keyName(scope.slot),create:true))
        guard let bytes = box.combined else { throw Problem("storage") }
        try bytes.write(to:file,options:[.atomic,.completeFileProtection])
    }
    func history(_ scope:Scope) throws -> [AnswerLog] { try read(scope,name:"answers") ?? [] }
    func save(_ answer:AnswerLog,_ scope:Scope) throws {
        let previous = try history(scope)
        try write([answer]+Array(previous.prefix(19)),scope,name:"answers")
    }
    func clear(_ scope:Scope) throws { try write([AnswerLog](),scope,name:"answers") }
    func subtitles(_ item:Channel,_ scope:Scope) throws -> [SubtitleCue] { try read(scope,name:"subs-"+item.id) ?? [] }
    func removeSubtitles(_ item:Channel,_ scope:Scope) throws { try write([SubtitleCue](),scope,name:"subs-"+item.id) }
    func add(_ file:URL,item:Channel,scope:Scope) throws -> [SubtitleCue] {
        let cues = try Dialogue.load(file)
        try Task.checkCancellation()
        try write(cues,scope,name:"subs-"+item.id)
        return cues
    }
}

extension Session {
    var extraScope:Extras.Scope { Extras.Scope(owner:ownerScope ?? "",slot:mediaScope) }
}
