import SwiftUI
@preconcurrency import AVFoundation
import Photos

enum ClipMode:String,CaseIterable,Identifiable {
    case combined = "clip",silent = "video",audio
    var id:String { rawValue }
    var symbol:String {
        switch self { case .combined:"video.fill";case .silent:"speaker.slash";case .audio:"waveform" }
    }
    func name(_ ar:Bool) -> String {
        switch self { case .combined:ar ? "صوت وصورة":"Video + audio";case .silent:ar ? "صورة فقط":"Video only";case .audio:ar ? "صوت فقط":"Audio only" }
    }
}
struct ClipRange:Equatable {
    static let limit = 3600.0
    let start:Double
    let stop:Double
    var span:CMTimeRange {
        CMTimeRange(start:CMTime(seconds:start,preferredTimescale:600),end:CMTime(seconds:stop,preferredTimescale:600))
    }
    init(start:Double,end:Double,duration:Double) throws {
        guard start.isFinite,end.isFinite,duration.isFinite,duration > 0,start >= 0,end-start >= 0.35,duration-start >= 0.35 else { throw Problem("capture") }
        self.start = start
        stop = min(start+Self.limit,end,duration)
    }
}
enum ClipExport {
    static func frame(_ asset:AVAsset,second:Double) async throws -> Data {
        guard second.isFinite,second >= 0,try await !asset.load(.hasProtectedContent) else { throw Problem("capture") }
        let generator = AVAssetImageGenerator(asset:asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceAfter = CMTime(value:1,timescale:16)
        generator.requestedTimeToleranceBefore = CMTime(value:1,timescale:16)
        generator.maximumSize = CGSize(width:3840,height:3840)
        let (image,_) = try await generator.image(at:CMTime(seconds:second,preferredTimescale:600))
        guard let data = UIImage(cgImage:image).jpegData(compressionQuality:0.96) else { throw Problem("capture") }
        return data
    }
    static func export(_ asset:AVAsset,from start:Double,to end:Double,mode:ClipMode,output:URL) async throws {
        let (duration,protected,exportable) = try await asset.load(.duration,.hasProtectedContent,.isExportable)
        guard !protected,exportable else { throw Problem("capture") }
        let range = try ClipRange(start:start,end:end,duration:duration.seconds)
        let result = AVMutableComposition()
        var types:[AVMediaType] = []
        if mode != .audio { types.append(.video) }
        if mode != .silent { types.append(.audio) }
        for type in types {
            guard let original = try await asset.loadTracks(withMediaType:type).first,
                  let track = result.addMutableTrack(withMediaType:type,preferredTrackID:kCMPersistentTrackID_Invalid) else { throw Problem("capture") }
            let valid = CMTimeRangeGetIntersection(range.span,otherRange:try await original.load(.timeRange))
            guard valid.isValid,!valid.isEmpty,valid.duration.seconds > 0 else { throw Problem("capture") }
            try track.insertTimeRange(valid,of:original,at:valid.start-range.span.start)
            if type == .video { track.preferredTransform = try await original.load(.preferredTransform) }
        }
        let preset = mode == .audio ? AVAssetExportPresetAppleM4A:AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset:result,presetName:preset) else { throw Problem("capture") }
        let format:AVFileType = mode == .audio ? .m4a:.mp4
        guard session.supportedFileTypes.contains(format) else { throw Problem("capture") }
        session.shouldOptimizeForNetworkUse = true
        try Task.checkCancellation()
        if #available(iOS 18.0,*) {
            try await session.export(to:output,as:format)
        } else {
            session.outputURL = output
            session.outputFileType = format
            await withTaskCancellationHandler(operation:{
                await withCheckedContinuation { done in session.exportAsynchronously { done.resume() } }
            },onCancel:{ session.cancelExport() })
            guard session.status == .completed else { throw Problem("capture") }
        }
    }
    static func photos(_ saved:SavedMedia,scope:Extras.Scope) async -> Bool {
        guard saved.kind != "audio",let file = try? saved.url(scope) else { return false }
        let status = await PHPhotoLibrary.requestAuthorization(for:.addOnly)
        guard status == .authorized || status == .limited else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with:saved.kind == "image" ? .photo:.video,fileURL:file,options:nil)
            }
            return true
        } catch { return false }
    }
}

@MainActor
final class ClipController:ObservableObject {
    @Published private(set) var recording = false
    @Published private(set) var exporting = false
    @Published private(set) var start = 0.0
    @Published var mode:ClipMode = .combined
    @Published var savePhotos = true
    private var item:Channel?
    private var asset:AVAsset?
    private var target:Extras.Scope?
    private var task:Task<Void,Never>?
    func begin(_ channel:Channel,asset:AVAsset,at second:Double,scope:Extras.Scope,mode:ClipMode) throws {
        guard !recording,!exporting,AssetRights.capture(channel,scope:scope),second.isFinite,second >= 0 else { throw Problem("capture") }
        self.mode = mode;item = channel;self.asset = asset;target = scope;start = second
        recording = true
    }
    func exceededLimit(at head:Double) -> Bool { recording && head-start >= ClipRange.limit }
    func cancel() { task?.cancel();recording = false;asset = nil;item = nil;target = nil }
    func finish(at second:Double,app:Session,notify:@escaping (String)->Void) {
        guard recording,let item,let asset,let scope = target,scope == app.extraScope,app.active else { cancel();return }
        recording = false;self.item = nil;self.asset = nil;target = nil
        let mode = mode,begin = start
        export(channel:item,scope:scope,kind:mode.rawValue,ext:mode == .audio ? "m4a":"mp4",app:app,notify:notify) { temp in
            try await ClipExport.export(asset,from:begin,to:second,mode:mode,output:temp)
        }
    }
    func snapshot(_ channel:Channel,asset:AVAsset,at second:Double,app:Session,notify:@escaping (String)->Void) {
        let scope = app.extraScope
        export(channel:channel,scope:scope,kind:"image",ext:"jpg",app:app,notify:notify) { temp in
            let jpg = try await ClipExport.frame(asset,second:second)
            try jpg.write(to:temp,options:[.atomic,.completeFileProtection])
        }
    }
    private func export(channel:Channel,scope:Extras.Scope,kind:String,ext:String,app:Session,notify:@escaping (String)->Void,
                        build:@escaping (URL) async throws -> Void) {
        guard !exporting,app.active,AssetRights.capture(channel,scope:scope) else { return }
        exporting = true;app.relay.mediaBusy = true
        let photos = savePhotos && kind != "audio"
        task = Task {
            defer { exporting = false;task = nil;if app.extraScope == scope { app.relay.mediaBusy = false } }
            do {
                let temp = try PrivateFiles.directory(scope.owner,scope.slot).appendingPathComponent(UUID().uuidString+"."+ext)
                defer { try? FileManager.default.removeItem(at:temp) }
                try await build(temp)
                try Task.checkCancellation()
                guard scope == app.extraScope,app.active else { throw Problem("storage") }
                let saved = try await MediaShelf.shared.store(temp,label:channel.title,kind:kind,scope:scope,move:true)
                let stored = photos ? await ClipExport.photos(saved,scope:scope):false
                if stored { notify(app.t("Saved in Photos and Watch center","اتحفظ في الصور ومركز المشاهدة")) }
                else if photos { notify(app.t("Saved in Watch center. Check Photos access.","اتحفظ في مركز المشاهدة. راجع إذن الصور.")) }
                else { notify(app.t("Saved in Watch center","اتحفظ في مركز المشاهدة")) }
            } catch { if !Task.isCancelled { app.notice = "capture" } }
        }
    }
}

extension Playback {
    func captureFrame() {
        guard let app,let asset = player.currentItem?.asset,personal,app.allow(.snapshot),mayMove,!live else { return }
        clips.snapshot(channel,asset:asset,at:timeline.head,app:app) { [weak self] value in self?.show(value) }
    }
    func startClip(_ mode:ClipMode) {
        guard let app,let asset = player.currentItem?.asset,personal,app.allow(.record),mayMove,!done,!live else { return }
        do {
            try clips.begin(channel,asset:asset,at:timeline.head,scope:app.extraScope,mode:mode)
            app.relay.mediaBusy = true;panel = nil
            if !running { resume() }
            resetOverlay()
        } catch { app.show(error) }
    }
    func finishClip() {
        guard let app else { clips.cancel();return }
        clips.finish(at:timeline.head,app:app) { [weak self] value in self?.show(value) }
    }
}
