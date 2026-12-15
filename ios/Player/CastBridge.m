#import "CastBridge.h"
#import <GoogleCast/GoogleCast.h>

@interface ATTATVRoute () <GCKRequestDelegate>
@property (nonatomic, strong) GCKRequest *loading;
@property (nonatomic, copy) NSString *address;
@property (nonatomic, copy) NSString *sessionID;
@property (nonatomic, readwrite) NSInteger result;
@property (nonatomic, readwrite) BOOL active;
@end

@implementation ATTATVRoute
- (BOOL)enable {
    if (self.active) return YES;
    if (![GCKCastContext isSharedInstanceInitialized]) {
        GCKDiscoveryCriteria *criteria=[[GCKDiscoveryCriteria alloc] initWithApplicationID:kGCKDefaultMediaReceiverApplicationID];
        GCKCastOptions *options=[[GCKCastOptions alloc] initWithDiscoveryCriteria:criteria];
        options.disableAnalyticsLogging=YES;
        options.disableDiscoveryAutostart=YES;
        options.stopReceiverApplicationWhenEndingSession=NO;
        if (![GCKCastContext setSharedInstanceWithOptions:options error:NULL]) return NO;
    }
    self.active=YES;
    return YES;
}
- (GCKCastSession *)session {
    if (!self.active) return nil;
    GCKCastSession *current=[GCKCastContext sharedInstance].sessionManager.currentCastSession;
    return current.connectionState==GCKConnectionStateConnected?current:nil;
}
- (BOOL)connected { return self.session != nil; }
- (NSString *)receiver { return self.session.device.friendlyName ?: @""; }
- (BOOL)pending { return self.loading != nil; }
- (BOOL)ownMedia {
    GCKCastSession *session=self.session;
    if (!session || !self.address.length || ![self.sessionID isEqualToString:session.sessionID]) return NO;
    GCKMediaStatus *status=session.remoteMediaClient.mediaStatus;
    if (!status || status.playerState==GCKMediaPlayerStateIdle) return NO;
    return [self.address isEqualToString:status.mediaInformation.contentURL.absoluteString] ||
        [self.address isEqualToString:status.mediaInformation.contentID];
}
- (BOOL)paused {
    return self.ownMedia && self.session.remoteMediaClient.mediaStatus.playerState==GCKMediaPlayerStatePaused;
}
- (void)choose {
    if (!self.active) return;
    GCKCastContext *context=[GCKCastContext sharedInstance];
    [context.discoveryManager startDiscovery];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:kGCKUICastDialogDidHideNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(chooserClosed:) name:kGCKUICastDialogDidHideNotification object:nil];
    [context presentCastDialog];
}
- (void)chooserClosed:(NSNotification *)notification {
    if (self.active) [[GCKCastContext sharedInstance].discoveryManager stopDiscovery];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:kGCKUICastDialogDidHideNotification object:nil];
}
- (BOOL)sendGuest:(NSURL *)url {
    GCKCastSession *session=self.session;
    GCKRemoteMediaClient *client=session.remoteMediaClient;
    if (!session.sessionID.length || !client || self.loading) return NO;
    // Defense in depth. Swift separately pins the host and port to the one-time invitation.
    if (![url.scheme isEqualToString:@"http"] || !url.port || url.user || url.password || url.query || url.fragment ||
        ![url.lastPathComponent isEqualToString:@"index.m3u8"] || ![url.path hasPrefix:@"/media/"] ||
        [url.path pathComponents].count != 4 || [url.path pathComponents][2].length != 43) return NO;
    GCKMediaMetadata *meta=[[GCKMediaMetadata alloc] initWithMetadataType:GCKMediaMetadataTypeGeneric];
    [meta setString:@"ATTA AI IPTV" forKey:kGCKMetadataKeyTitle];
    GCKMediaInformationBuilder *info=[[GCKMediaInformationBuilder alloc] initWithContentURL:url];
    info.contentID=url.absoluteString;
    info.contentType=@"application/vnd.apple.mpegurl";
    info.metadata=meta;
    info.streamType=GCKMediaStreamTypeLive;
    info.hlsSegmentFormat=GCKHLSSegmentFormatTS;
    info.hlsVideoSegmentFormat=GCKHLSVideoSegmentFormatMPEG2_TS;
    GCKMediaLoadRequestDataBuilder *load=[GCKMediaLoadRequestDataBuilder new];
    load.mediaInformation=[info build];load.autoplay=@YES;
    self.result=0;self.address=url.absoluteString;self.sessionID=session.sessionID;
    self.loading=[client loadMediaWithLoadRequestData:[load build]];
    self.loading.delegate=self;
    __weak ATTATVRoute *route=self;
    __weak GCKRequest *current=self.loading;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 17*NSEC_PER_SEC),dispatch_get_main_queue(),^{
        if(current && route.loading==current){[route cancelRequest];route.result=-1;}
    });
    return self.loading!=nil;
}
- (void)cancelRequest {
    GCKRequest *request=self.loading;
    self.loading=nil;request.delegate=nil;
    [request cancel];
}
- (void)requestDidComplete:(GCKRequest *)request {
    if (self.loading!=request) return;
    self.loading=nil;self.result=1;
    [self.session.remoteMediaClient requestStatus];
}
- (void)request:(GCKRequest *)request didFailWithError:(GCKError *)error {
    if(self.loading==request){self.loading=nil;self.result=-1;}
}
- (void)request:(GCKRequest *)request didAbortWithReason:(GCKRequestAbortReason)abortReason {
    if(self.loading==request){self.loading=nil;self.result=-1;}
}
- (void)toggle {
    if (!self.ownMedia) return;
    if(self.paused) [self.session.remoteMediaClient play];
    else [self.session.remoteMediaClient pause];
}
- (void)stopVideo {
    [self cancelRequest];
    if(self.ownMedia) [self.session.remoteMediaClient stop];
    self.address=nil;self.sessionID=nil;self.result=0;
}
- (void)disconnect {
    if(!self.active) return;
    [self stopVideo];
    GCKCastContext *context=[GCKCastContext sharedInstance];
    [context.discoveryManager stopDiscovery];
    if(self.connected) [context.sessionManager endSessionAndStopCasting:NO];
    self.active=NO;
}
@end
