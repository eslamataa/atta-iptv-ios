#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
// All calls are made on the main queue, and only after user opt-in.
@interface ATTATVRoute : NSObject
@property (nonatomic, readonly) BOOL active;
@property (nonatomic, readonly) BOOL connected;
@property (nonatomic, readonly) BOOL ownMedia;
@property (nonatomic, readonly) BOOL paused;
@property (nonatomic, readonly) BOOL pending;
@property (nonatomic, readonly) NSInteger result;
@property (nonatomic, readonly, copy) NSString *receiver;
- (BOOL)enable;
- (void)choose;
- (BOOL)sendGuest:(NSURL *)url NS_SWIFT_NAME(sendGuest(_:));
- (void)toggle;
- (void)stopVideo;
- (void)disconnect;
@end
NS_ASSUME_NONNULL_END
