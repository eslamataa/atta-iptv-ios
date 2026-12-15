@preconcurrency import AVFoundation
import XCTest
import UIKit
@testable import AttaPlayer

final class MediaPipelineTests:XCTestCase {
    private func movie() throws -> AVURLAsset {
        AVURLAsset(url:try XCTUnwrap(Bundle(for:Self.self).url(forResource:"Reference",withExtension:"mp4")))
    }
    private func temporary(_ ext:String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+"."+ext)
    }
    func testTimelineSeekingAndArabicNumerals() {
        let time = Timeline(start:63,end:192,head:75,cached:119)
        XCTAssertEqual(time.remaining,117)
        XCTAssertEqual(time.time(at:0.5),127.5)
        XCTAssertEqual(time.time(at:1.2),192)
        XCTAssertEqual(time.clamp(.nan),63)
        XCTAssertEqual(time.completion(rate:1.5,now:Date(timeIntervalSince1970:0)).timeIntervalSince1970,78)
        XCTAssertEqual(JumpTime.parse("٠٢:٠٦",within:time),189)
        XCTAssertEqual(JumpTime.parse("00:00:03",within:time),66)
        XCTAssertNil(JumpTime.parse("00:60",within:time))
        XCTAssertNil(JumpTime.parse("01:02:03",within:time))
        XCTAssertNil(JumpTime.parse("-00:02",within:time))
        XCTAssertNil(JumpTime.parse("00:00",within:Timeline()))
        XCTAssertThrowsError(try ClipRange(start:0,end:.infinity,duration:400))
        XCTAssertThrowsError(try ClipRange(start:9.8,end:12,duration:10))
        XCTAssertEqual(try? ClipRange(start:10,end:5000,duration:9000).stop,3610)
    }
    func testChannelShelfDoesNotBlendGroupsOrLoseAlphabet() {
        func row(_ title:String,_ group:String,_ n:Int) -> Channel {
            Channel(title:title,group:group,url:URL(string:"https://example.org/watch/\(n)")!)
        }
        let first = row("أخبار","News",1),second = row("صباح","Live",2),other = row("News","Live",3)
        let all = [first,second,other]
        let progress = [first.id:ResumePoint(seconds:0,duration:0,touched:.distantPast),
                        other.id:ResumePoint(seconds:0,duration:0,touched:.now)]
        XCTAssertEqual(OnAirFilter(mode:"recent",group:"",query:"").apply(all,[],progress),[other,first])
        XCTAssertEqual(OnAirFilter(mode:"favorites",group:"Live",query:"صبا").apply(all,[first.id,second.id],progress),[second])
        XCTAssertEqual(OnAirFilter(mode:"all",group:"News",query:"").apply(all,[],[:]),[first])
    }
    func testExportedFrameAndThreeIndependentTrackSelections() async throws {
        let asset = try movie()
        let frame = try await ClipExport.frame(asset,second:1.5)
        XCTAssertNotNil(UIImage(data:frame))
        for kind in ClipMode.allCases {
            let file = temporary(kind == .audio ? "m4a":"mp4")
            defer { try? FileManager.default.removeItem(at:file) }
            try await ClipExport.export(asset,from:0.65,to:2.35,mode:kind,output:file)
            let result = AVURLAsset(url:file)
            let (duration,tracks) = try await result.load(.duration,.tracks)
            XCTAssertEqual(duration.seconds,1.7,accuracy:0.15)
            XCTAssertEqual(tracks.filter { $0.mediaType == .video }.count,kind == .audio ? 0:1)
            XCTAssertEqual(tracks.filter { $0.mediaType == .audio }.count,kind == .silent ? 0:1)
        }
    }
    @MainActor func testSegmentedBroadcastProducesPlayableAudioAndVideo() async throws {
        let asset = try movie()
        let tracks = try await asset.load(.tracks)
        let picture = try XCTUnwrap(tracks.first { $0.mediaType == .video })
        let sound = try XCTUnwrap(tracks.first { $0.mediaType == .audio })
        let reader = try AVAssetReader(asset:asset)
        let pixels = AVAssetReaderTrackOutput(track:picture,outputSettings:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA
        ])
        let samples = AVAssetReaderTrackOutput(track:sound,outputSettings:[
            AVFormatIDKey:kAudioFormatLinearPCM,AVLinearPCMIsFloatKey:true,AVLinearPCMBitDepthKey:32,
            AVLinearPCMIsNonInterleaved:false
        ])
        reader.add(pixels);reader.add(samples)
        XCTAssertTrue(reader.startReading())
        let stream = try SegmentEncoder(quality:720,withAudio:true)
        let receive = Task {
            var chunks = [Data]()
            for try await bytes in stream.sink.feed { chunks.append(bytes) }
            return chunks
        }
        defer { stream.stop();receive.cancel();reader.cancelReading() }
        var audio = samples.copyNextSampleBuffer()
        while let sample = pixels.copyNextSampleBuffer() {
            let frame = try XCTUnwrap(sample.imageBuffer)
            let time = sample.presentationTimeStamp
            try stream.pushVideo(frame,time:time)
            while let a = audio,a.presentationTimeStamp <= time {
                try stream.pushAudio(a)
                audio = samples.copyNextSampleBuffer()
            }
            try await Task.sleep(for:.milliseconds(38))
        }
        XCTAssertGreaterThan(stream.frames,20)
        XCTAssertGreaterThan(stream.samples,20)
        await stream.finalize()
        let parts = try await receive.value
        XCTAssertGreaterThanOrEqual(parts.count,3)
        XCTAssertNotNil(parts.first?.range(of:Data("ftyp".utf8)))
        XCTAssertNotNil(parts.last?.range(of:Data("moof".utf8)))
        let file = temporary("mp4")
        defer { try? FileManager.default.removeItem(at:file) }
        try parts.reduce(into:Data()) { $0.append($1) }.write(to:file)
        let decoded = AVURLAsset(url:file)
        let (duration,output) = try await decoded.load(.duration,.tracks)
        XCTAssertGreaterThan(duration.seconds,2.5)
        XCTAssertEqual(output.filter { $0.mediaType == .video }.count,1)
        XCTAssertEqual(output.filter { $0.mediaType == .audio }.count,1)
        let jpeg = try await ClipExport.frame(decoded,second:1)
        XCTAssertNotNil(UIImage(data:jpeg))
    }
    @MainActor func testRealPlaybackTapUsesOnlyPlayerSamples() async throws {
        let asset = try movie()
        let audio = try await asset.loadTracks(withMediaType:.audio)
        let track = try XCTUnwrap(audio.first)
        let bridge = try XCTUnwrap(ATTAAudioBridge(track:track))
        let mix = try XCTUnwrap(bridge.mix)
        XCTAssertEqual(mix.inputParameters.count,1)
        XCTAssertEqual(mix.inputParameters.first?.trackID,track.trackID)
        let session = AVAudioSession.sharedInstance()
        let oldCategory = session.category, oldMode = session.mode, oldOptions = session.categoryOptions
        try session.setCategory(.playback,mode:.moviePlayback)
        defer {
            try? session.setActive(false,options:.notifyOthersOnDeactivation)
            try? session.setCategory(oldCategory,mode:oldMode,options:oldOptions)
        }
        try session.setActive(true)
        let item = AVPlayerItem(asset:asset)
        item.audioMix = mix
        let player = AVPlayer(playerItem:item)
        defer { player.pause();player.replaceCurrentItem(with:nil) }
        player.play()
        var total = 0
        for _ in 0..<150 {
            if let buffer = bridge.dequeueSample() { total += buffer.numSamples }
            if total > 4000 { break }
            try await Task.sleep(for:.milliseconds(30))
        }
        XCTAssertGreaterThan(total,4000,"rate \(player.rate), playback time \(player.currentTime().seconds), dropped \(bridge.lostBuffers), audio routes \(session.currentRoute.outputs.count)")
        XCTAssertTrue(item.status == .readyToPlay)
    }
}
