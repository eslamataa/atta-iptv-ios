#import <AVFoundation/AVFoundation.h>
#import "CastBridge.h"

NS_ASSUME_NONNULL_BEGIN

// Audio from this player's audio mix only. No microphone or system capture.
@interface ATTAAudioBridge : NSObject
@property (nonatomic, readonly, nullable) AVAudioMix *mix;
@property (nonatomic, readonly) NSUInteger lostBuffers;
- (nullable instancetype)initWithTrack:(nullable AVAssetTrack *)track;
- (CMSampleBufferRef _Nullable)dequeueSample CF_RETURNS_RETAINED;
@end

NS_ASSUME_NONNULL_END
