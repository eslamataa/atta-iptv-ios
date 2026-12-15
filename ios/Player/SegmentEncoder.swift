import AVFoundation
import CoreImage
import UniformTypeIdentifiers

// One fragmented MP4 stream, never a screen recording. The serial consumer must acknowledge
// each sequence number. If it cannot keep up, close the stream before dropping any segment.
final class FragmentSink:NSObject,AVAssetWriterDelegate,@unchecked Sendable {
    let feed:AsyncThrowingStream<Data,Error>
    private let output:AsyncThrowingStream<Data,Error>.Continuation
    override init() {
        let pair = AsyncThrowingStream<Data,Error>.makeStream(bufferingPolicy:.bufferingOldest(5))
        feed = pair.stream
        output = pair.continuation
        super.init()
    }
    func assetWriter(_ writer:AVAssetWriter,didOutputSegmentData data:Data,segmentType:AVAssetSegmentType) {
        guard !data.isEmpty,data.count <= 8*1024*1024 else { fail();return }
        if case .dropped = output.yield(data) { fail() }
    }
    func finish() { output.finish() }
    func fail() { output.finish(throwing:Problem("broadcast")) }
}

@MainActor
final class SegmentEncoder {
    let sink = FragmentSink()
    private let writer:AVAssetWriter
    private let video:AVAssetWriterInput
    private let audio:AVAssetWriterInput?
    private let input:AVAssetWriterInputPixelBufferAdaptor
    private let render = CIContext(options:[.cacheIntermediates:false])
    private let size:CGSize
    private var lastFrame = CMTime.invalid
    private var lastAudio = CMTime.invalid
    private var lastWrittenAudio = CMTime.zero
    private var anchor = CMTime.invalid
    private var audioOrigin = CMTime.invalid
    private(set) var samples = 0
    private(set) var frames = 0
    private var finished = false
    private let orientation:CGAffineTransform

    init(quality:Int,withAudio:Bool,orientation:CGAffineTransform = .identity) throws {
        let width = quality == 1080 ? 1920:1280, height = quality == 1080 ? 1080:720
        self.orientation = orientation
        size = CGSize(width:width,height:height)
        writer = AVAssetWriter(contentType:.mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(seconds:1,preferredTimescale:600)
        writer.initialSegmentStartTime = .zero
        let compression:[String:Any] = [
            AVVideoAverageBitRateKey:height == 1080 ? 4_800_000:2_600_000,
            AVVideoMaxKeyFrameIntervalKey:30,AVVideoMaxKeyFrameIntervalDurationKey:1,
            AVVideoExpectedSourceFrameRateKey:30,AVVideoAllowFrameReorderingKey:false,
            AVVideoProfileLevelKey:AVVideoProfileLevelH264MainAutoLevel
        ]
        video = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:width,AVVideoHeightKey:height,
            AVVideoCompressionPropertiesKey:compression
        ])
        video.expectsMediaDataInRealTime = true
        input = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:video,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:width,kCVPixelBufferHeightKey as String:height,
            kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any]
        ])
        if withAudio {
            let sound = AVAssetWriterInput(mediaType:.audio,outputSettings:[
                AVFormatIDKey:kAudioFormatMPEG4AAC,AVNumberOfChannelsKey:2,AVSampleRateKey:48000,AVEncoderBitRateKey:128000
            ])
            sound.expectsMediaDataInRealTime = true
            audio = sound
        } else { audio = nil }
        guard writer.canAdd(video) else { throw Problem("broadcast") }
        writer.add(video)
        if let audio {
            guard writer.canAdd(audio) else { throw Problem("broadcast") }
            writer.add(audio)
        }
        writer.delegate = sink
        guard writer.startWriting() else { throw Problem("broadcast") }
        writer.startSession(atSourceTime:.zero)
    }
    func pushVideo(_ frame:CVPixelBuffer,time:CMTime) throws {
        guard !finished,writer.status == .writing else { throw Problem("broadcast") }
        guard time.isNumeric,video.isReadyForMoreMediaData,let pool = input.pixelBufferPool else { return }
        if !anchor.isNumeric { anchor = time }
        let stamp = time-anchor
        guard stamp.isNumeric,stamp >= .zero,!lastFrame.isNumeric || stamp > lastFrame else { return }
        if lastFrame.isNumeric && stamp.seconds-lastFrame.seconds > 5 { throw Problem("broadcast") }
        var dest:CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&dest) == kCVReturnSuccess,let target = dest else { return }
        let raw = CIImage(cvPixelBuffer:frame).transformed(by:orientation)
        let box = raw.extent
        guard box.width > 0,box.height > 0,box.width.isFinite,box.height.isFinite else { throw Problem("broadcast") }
        let factor = min(size.width/box.width,size.height/box.height)
        let scale = CGAffineTransform(a:factor,b:0,c:0,d:factor,tx:(size.width-box.width*factor)/2-box.minX*factor,ty:(size.height-box.height*factor)/2-box.minY*factor)
        let bounds = CGRect(origin:.zero,size:size)
        let result = raw.transformed(by:scale).composited(over:CIImage(color:.black).cropped(to:bounds))
        render.render(result,to:target,bounds:bounds,colorSpace:CGColorSpaceCreateDeviceRGB())
        guard input.append(target,withPresentationTime:stamp) else { throw Problem("broadcast") }
        lastFrame = stamp
        frames += 1
    }
    func pushAudio(_ sound:CMSampleBuffer) throws {
        guard !finished,let audio,writer.status == .writing else { throw Problem("broadcast") }
        guard anchor.isNumeric,audio.isReadyForMoreMediaData else { return }
        let raw = sound.presentationTimeStamp
        let n = sound.numSamples
        guard n > 0,let desc = sound.formatDescription,let fields = CMAudioFormatDescriptionGetStreamBasicDescription(desc),fields.pointee.mSampleRate.isFinite,
              (8000...192000).contains(fields.pointee.mSampleRate) else { throw Problem("broadcast") }
        let duration = CMTime(value:1,timescale:Int32(fields.pointee.mSampleRate))
        if !audioOrigin.isNumeric {
            // Some assets provide a zero-based audio time range, others use presentation time.
            audioOrigin = raw.isNumeric && abs(raw.seconds-anchor.seconds) < 1.5 ? anchor:raw
        }
        var timestamp = raw.isNumeric && audioOrigin.isNumeric ? raw-audioOrigin:lastWrittenAudio
        if timestamp < .zero { return }
        if lastAudio.isNumeric && timestamp <= lastAudio { timestamp = lastWrittenAudio }
        if timestamp.seconds-lastFrame.seconds > 4 { throw Problem("broadcast") }
        var timing = CMSampleTimingInfo(duration:duration,presentationTimeStamp:timestamp,decodeTimeStamp:.invalid)
        var copy:CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator:kCFAllocatorDefault,sampleBuffer:sound,sampleTimingEntryCount:1,
                                                     sampleTimingArray:&timing,sampleBufferOut:&copy) == noErr,let buffer = copy,audio.append(buffer)
        else { throw Problem("broadcast") }
        lastAudio = timestamp
        lastWrittenAudio = timestamp + CMTime(value:Int64(n),timescale:duration.timescale)
        samples += 1
    }
    func stop() {
        guard !finished else { return }
        finished = true
        if writer.status == .writing { writer.cancelWriting() }
        sink.finish()
    }
    func finalize() async {
        guard !finished else { return }
        finished = true
        if writer.status == .writing {
            video.markAsFinished()
            audio?.markAsFinished()
            await writer.finishWriting()
        }
        sink.finish()
    }
}
