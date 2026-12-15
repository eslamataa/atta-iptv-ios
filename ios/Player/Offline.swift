import Foundation
import SwiftUI
import AVFoundation
import Photos
import UIKit
import UniformTypeIdentifiers
import CryptoKit

enum AssetRights {
    static let samples:Set<String> = Set(["orbit","match","dune","neon","ocean"].map { "https://attaiptv.com/samples/"+$0+".mp4" } + ["https://attaiptv.com/assets/demo.mp4"])
    static func download(_ item:Channel) -> Bool {
        item.details == nil && samples.contains(item.url.absoluteString)
    }
    static func capture(_ item:Channel,scope:Extras.Scope) -> Bool {
        if download(item) { return true }
        guard item.isLocalCopy,item.details == nil,!scope.owner.isEmpty,let root = try? PrivateFiles.directory(scope.owner,scope.slot) else { return false }
        let actual = item.url.resolvingSymlinksInPath().standardizedFileURL
        return actual.deletingLastPathComponent().path == root.resolvingSymlinksInPath().standardizedFileURL.path &&
            UUID(uuidString:actual.deletingPathExtension().lastPathComponent) != nil && MediaShelf.formats.contains(actual.pathExtension.lowercased())
    }
}

struct SavedMedia:Identifiable,Equatable,Codable {
    var id = UUID()
    var label:String
    var kind:String
    var ext:String
    var bytes:Int64
    var created = Date()
    var originalID:String?
    var duration:Double?
    func url(_ scope:Extras.Scope) throws -> URL {
        guard MediaShelf.formats.contains(ext) else { throw Problem("destination") }
        return try PrivateFiles.directory(scope.owner,scope.slot).appendingPathComponent(id.uuidString+"."+ext)
    }
    func channel(_ scope:Extras.Scope) throws -> Channel {
        try Channel(title:label,group:"ATTA",url:url(scope),stableID:originalID ?? id.uuidString)
    }
    var icon:String {
        switch kind {
        case "image":return "photo"
        case "audio":return "waveform"
        case "saved":return "arrow.down.circle"
        case "video":return "video.fill"
        default:return "film.stack"
        }
    }
}

actor MediaShelf {
    static let shared = MediaShelf()
    static let formats:Set<String> = ["mp4","mov","m4v","m4a","mp3","wav","aac","jpg"]
    private static let cap:Int64 = 8*1024*1024*1024
    private func index(_ scope:Extras.Scope) throws -> URL {
        try PrivateFiles.directory(scope.owner,scope.slot).appendingPathComponent("media.bin")
    }
    func entries(_ scope:Extras.Scope) throws -> [SavedMedia] {
        let file = try index(scope)
        guard FileManager.default.fileExists(atPath:file.path) else { return [] }
        let box = try AES.GCM.SealedBox(combined:Data(contentsOf:file))
        let raw = try AES.GCM.open(box,using:SecureStore.key(PrivateFiles.keyName(scope.slot),create:false))
        return try JSONDecoder().decode([SavedMedia].self,from:raw)
    }
    private func write(_ list:[SavedMedia],_ scope:Extras.Scope) throws {
        guard list.count <= 2000 else { throw Problem("destination") }
        let data = try JSONEncoder().encode(list)
        let key = try SecureStore.key(PrivateFiles.keyName(scope.slot),create:true)
        guard let body = try AES.GCM.seal(data,using:key).combined else { throw Problem("storage") }
        try body.write(to:index(scope),options:[.atomic,.completeFileProtection])
    }
    private func reserve(_ bytes:Int64,at folder:URL) throws {
        guard bytes > 0,bytes <= Self.cap else { throw Problem("destination") }
        if let available = try folder.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           available < bytes+125_000_000 { throw Problem("destination") }
    }
    func store(_ source:URL,label:String,kind:String,scope:Extras.Scope,original:String? = nil,move:Bool = false) async throws -> SavedMedia {
        let type = source.pathExtension.lowercased()
        guard Self.formats.contains(type),source.isFileURL,(type == "jpg") == (kind == "image") else { throw Problem("destination") }
        let meta = try source.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        let bytes = Int64(meta.fileSize ?? 0)
        guard meta.isRegularFile == true,meta.isSymbolicLink != true,bytes > 0,bytes <= Self.cap else { throw Problem("destination") }
        var entry = SavedMedia(label:String(label.prefix(155)),kind:kind,ext:type,bytes:bytes,originalID:original)
        let destination = try entry.url(scope)
        if !move { try reserve(bytes,at:destination.deletingLastPathComponent()) }
        let manager = FileManager.default
        let output = try manager.createFileExclusiveCopy(from:source,to:destination,moving:move)
        var committed = false
        defer { if !committed { try? manager.removeItem(at:output) } }
        try manager.setAttributes([.protectionKey:FileProtectionType.complete],ofItemAtPath:output.path)
        if kind != "image" {
            let asset = AVURLAsset(url:output)
            let (playable,protected,duration) = try await asset.load(.isPlayable,.hasProtectedContent,.duration)
            guard playable,!protected,duration.seconds.isFinite,duration.seconds > 0 else { throw Problem("destination") }
            entry.duration = duration.seconds
        }
        try Task.checkCancellation()
        var list = try entries(scope)
        if let original,let existing = list.first(where:{ $0.originalID == original }) { return existing }
        list.insert(entry,at:0)
        try write(list,scope)
        committed = true
        return entry
    }
    func importFile(_ source:URL,_ scope:Extras.Scope) async throws -> SavedMedia {
        let got = source.startAccessingSecurityScopedResource()
        defer { if got { source.stopAccessingSecurityScopedResource() } }
        let ext = source.pathExtension.lowercased()
        let audio = ["mp3","m4a","wav","aac"].contains(ext)
        return try await store(source,label:source.deletingPathExtension().lastPathComponent,kind:audio ? "audio":"import",scope:scope)
    }
    func remove(_ item:SavedMedia,_ scope:Extras.Scope) throws {
        var list = try entries(scope)
        guard list.contains(item) else { throw Problem("storage") }
        let file = try item.url(scope)
        if FileManager.default.fileExists(atPath:file.path) { try FileManager.default.removeItem(at:file) }
        list.removeAll { $0.id == item.id }
        try write(list,scope)
    }
    func download(_ item:Channel,scope:Extras.Scope,wifi:Bool) async throws -> SavedMedia {
        guard AssetRights.download(item) else { throw Problem("capture") }
        if let old = try entries(scope).first(where:{ $0.originalID == item.id }), FileManager.default.fileExists(atPath:try old.url(scope).path) { return old }
        let folder = try PrivateFiles.directory(scope.owner,scope.slot)
        try reserve(8_000_000,at:folder)
        var req = URLRequest(url:item.url,timeoutInterval:30)
        req.allowsCellularAccess = !wifi
        req.allowsExpensiveNetworkAccess = !wifi
        let body = try await MediaHTTP.read(req,limit:16_000_000)
        try Task.checkCancellation()
        let tmp = folder.appendingPathComponent(UUID().uuidString+".mp4")
        defer { try? FileManager.default.removeItem(at:tmp) }
        try body.write(to:tmp,options:[.atomic,.completeFileProtection])
        return try await store(tmp,label:item.title,kind:"saved",scope:scope,original:item.id,move:true)
    }
    func thumbnail(_ item:SavedMedia,scope:Extras.Scope,maxSize:CGFloat = 420) async throws -> Data? {
        let file = try item.url(scope)
        if item.kind == "image" {
            guard item.bytes < 30_000_000,let image = UIImage(contentsOfFile:file.path) else { return nil }
            return image.preparingThumbnail(of:CGSize(width:maxSize,height:maxSize))?.jpegData(compressionQuality:0.78)
        }
        guard item.kind != "audio" else { return nil }
        let generator = AVAssetImageGenerator(asset:AVURLAsset(url:file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width:maxSize,height:maxSize)
        let at = CMTime(seconds:min(1,(item.duration ?? 0)/3),preferredTimescale:600)
        let image = try await generator.image(at:at).image
        return UIImage(cgImage:image).jpegData(compressionQuality:0.8)
    }
}

private extension FileManager {
    func createFileExclusiveCopy(from source:URL,to destination:URL,moving:Bool) throws -> URL {
        if moving { try moveItem(at:source,to:destination) }
        else { try copyItem(at:source,to:destination) }
        return destination
    }
}

@MainActor
final class SaveQueue:ObservableObject {
    @Published private(set) var current = ""
    @Published private(set) var count = 0
    @Published private(set) var total = 0
    @Published private(set) var failures = 0
    @Published private(set) var running = false
    @Published private(set) var changes = 0
    private var job:Task<Void,Never>?
    private var generation = UUID()
    func add(_ list:[Channel],app:Session) {
        let allowed = list.filter(AssetRights.download)
        guard app.allow(.download) else {return}
        guard app.active,!running,!allowed.isEmpty else { app.notice = running ? "busy":"capture";return }
        let scope = app.extraScope,wifi = app.library.settings.wifiOnly
        let token = UUID()
        generation = token
        count = 0;failures = 0;total = allowed.count;running = true
        job = Task { [weak self,weak app] in
            guard let self,let app else { return }
            defer {
                if token == generation { running = false;current = "";job = nil }
            }
            for item in allowed {
                guard !Task.isCancelled,token == generation,app.active,app.extraScope == scope else { return }
                current = item.title
                do { _ = try await MediaShelf.shared.download(item,scope:scope,wifi:wifi) }
                catch {
                    if Task.isCancelled || token != generation { return }
                    failures += 1;app.show(error)
                }
                guard token == generation else { return }
                count += 1;changes += 1
            }
        }
    }
    func cancel() {
        generation = UUID()
        job?.cancel();job = nil;running = false;current = ""
        count = 0;total = 0;failures = 0;changes += 1
    }
}
