#import "AudioBridge.h"
#import <MediaToolbox/MediaToolbox.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

// Fixed-size SPSC ring. Audio callbacks never block, allocate storage or access the network.
enum { Capacity = 40, MaxBuffers = 8, MaxBytes = 131072 };
typedef struct {
    AudioStreamBasicDescription format;
    UInt32 count;
    UInt32 channels[MaxBuffers];
    UInt32 bytes[MaxBuffers];
    CMItemCount frames;
    CMTime time;
    unsigned char data[MaxBytes];
} ATTAFrames;
typedef struct {
    _Atomic(unsigned) references;
    _Atomic(unsigned) next;
    _Atomic(unsigned) read;
    _Atomic(unsigned) lost;
    AudioStreamBasicDescription format;
    ATTAFrames ring[Capacity];
} ATTARing;
static void releaseRing(ATTARing *r) {
    if (r && atomic_fetch_sub(&r->references,1) == 1) { free(r); }
}
static void tapInit(MTAudioProcessingTapRef tap,void *info,void **storage) {
    ATTARing *ring = info;
    atomic_fetch_add(&ring->references,1);
    *storage = info;
}
static void tapFinalize(MTAudioProcessingTapRef tap) { releaseRing(MTAudioProcessingTapGetStorage(tap)); }
static void tapPrepare(MTAudioProcessingTapRef tap,CMItemCount maxFrames,const AudioStreamBasicDescription *format) {
    ATTARing *ring = MTAudioProcessingTapGetStorage(tap);
    ring->format = *format;
}
static void tapUnprepare(MTAudioProcessingTapRef tap) {}
static void tapProcess(MTAudioProcessingTapRef tap,CMItemCount n,MTAudioProcessingTapFlags flags,
                       AudioBufferList *audio,CMItemCount *produced,MTAudioProcessingTapFlags *outputFlags) {
    CMTimeRange range = kCMTimeRangeInvalid;
    if (MTAudioProcessingTapGetSourceAudio(tap,n,audio,outputFlags,&range,produced) != noErr) {
        *produced = 0;
        return;
    }
    if (*produced <= 0 || !audio || !audio->mNumberBuffers || audio->mNumberBuffers > MaxBuffers) return;
    ATTARing *r = MTAudioProcessingTapGetStorage(tap);
    unsigned slot = atomic_load_explicit(&r->next,memory_order_relaxed);
    unsigned next = (slot + 1) % Capacity;
    if (next == atomic_load_explicit(&r->read,memory_order_acquire)) {
        atomic_fetch_add(&r->lost,1);
        return;
    }
    const AudioStreamBasicDescription f = r->format;
    if (f.mFormatID != kAudioFormatLinearPCM || f.mSampleRate < 8000 || f.mSampleRate > 192000 ||
        f.mChannelsPerFrame < 1 || f.mChannelsPerFrame > 8 || !f.mBytesPerFrame || *produced > MaxBytes/f.mBytesPerFrame) return;
    ATTAFrames *packet = &r->ring[slot];
    packet->count = audio->mNumberBuffers;
    packet->format = f;
    packet->time = range.start;
    packet->frames = *produced;
    size_t cursor = 0;
    for (UInt32 i=0;i<packet->count;i++) {
        AudioBuffer b = audio->mBuffers[i];
        size_t length = *produced*f.mBytesPerFrame;
        if (b.mData == NULL || b.mDataByteSize < length || length > MaxBytes-cursor) { atomic_fetch_add(&r->lost,1);return; }
        packet->bytes[i] = (UInt32)length;
        packet->channels[i] = b.mNumberChannels;
        memcpy(packet->data+cursor,b.mData,length);
        cursor += length;
    }
    atomic_store_explicit(&r->next,next,memory_order_release);
}

@implementation ATTAAudioBridge {
    ATTARing *_ring;
    AVAudioMix *_mix;
}
@synthesize mix = _mix;
- (instancetype)initWithTrack:(AVAssetTrack *)track {
    self = [super init];
    if (!self) return nil;
    _ring = calloc(1,sizeof(ATTARing));
    if (!_ring) return nil;
    atomic_init(&_ring->references,1);
    atomic_init(&_ring->next,0);
    atomic_init(&_ring->read,0);
    atomic_init(&_ring->lost,0);
    MTAudioProcessingTapCallbacks callbacks = {
        kMTAudioProcessingTapCallbacksVersion_0, _ring, tapInit, tapFinalize, tapPrepare, tapUnprepare, tapProcess
    };
    MTAudioProcessingTapRef tap = NULL;
    if (MTAudioProcessingTapCreate(kCFAllocatorDefault,&callbacks,kMTAudioProcessingTapCreationFlag_PostEffects,&tap) != noErr || !tap) return nil;
    // A file with a concrete audio track needs its own tap. Reserve the
    // aggregate mix for streaming items without a stable track identifier.
    AVMutableAudioMixInputParameters *params = nil;
    if (track) {
        params = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
    }
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
    else if (@available(iOS 27.0,*)) {
        params = [AVMutableAudioMixInputParameters audioMixInputParameters];
        params.trackID = AVAudioMixInputParametersTrackMixID;
    }
#endif
    if (!params) { CFRelease(tap);return nil; }
    params.audioTapProcessor = tap;
    CFRelease(tap);
    AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
    mix.inputParameters = @[params];
    _mix = mix;
    return self;
}
- (NSUInteger)lostBuffers { return atomic_load(&_ring->lost); }
- (CMSampleBufferRef)dequeueSample {
    unsigned slot = atomic_load_explicit(&_ring->read,memory_order_relaxed);
    if (slot == atomic_load_explicit(&_ring->next,memory_order_acquire)) return nil;
    ATTAFrames *packet = &_ring->ring[slot];
    union { AudioBufferList list; UInt8 bytes[sizeof(AudioBufferList)+(MaxBuffers-1)*sizeof(AudioBuffer)]; } buffers;
    AudioBufferList *abl = &buffers.list;
    abl->mNumberBuffers = packet->count;
    size_t cursor = 0;
    for (UInt32 i=0;i<packet->count;i++) {
        abl->mBuffers[i] = (AudioBuffer){packet->channels[i],packet->bytes[i],packet->data+cursor};
        cursor += packet->bytes[i];
    }
    CMAudioFormatDescriptionRef format = NULL;
    CMSampleBufferRef output = NULL;
    OSStatus status = CMAudioFormatDescriptionCreate(kCFAllocatorDefault,&packet->format,0,NULL,0,NULL,NULL,&format);
    if (status == noErr && format) {
        CMTime time = CMTIME_IS_NUMERIC(packet->time) ? packet->time : kCMTimeZero;
        CMSampleTimingInfo timing = {CMTimeMake(1,(int32_t)packet->format.mSampleRate),time,kCMTimeInvalid};
        status = CMSampleBufferCreate(kCFAllocatorDefault,NULL,false,NULL,NULL,format,packet->frames,1,&timing,0,NULL,&output);
        if (status == noErr && output) {
            status = CMSampleBufferSetDataBufferFromAudioBufferList(output,kCFAllocatorDefault,kCFAllocatorDefault,0,abl);
            if (status == noErr) status = CMSampleBufferSetDataReady(output);
        }
        CFRelease(format);
    }
    atomic_store_explicit(&_ring->read,(slot+1)%Capacity,memory_order_release);
    if (status != noErr && output) { CFRelease(output);output = NULL; }
    return output;
}
- (void)dealloc { releaseRing(_ring); }
@end
