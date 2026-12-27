#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFoundation/AVFoundation.h>
#import "mpv/client.h"

@interface Media : NSObject
@property (nonatomic, readonly) NSView *view;
@property (nonatomic, readonly) NSString *failure;
@property (nonatomic, copy) void (^onEvent)(mpv_event *);
@property (nonatomic) NSInteger retroFilter;
@property (nonatomic) double retroIntensity;
- (void)beginPlaybackRippleAt:(CGPoint)origin;
- (void)stopPlaybackRipple;
- (void)attachPictureLayer:(AVSampleBufferDisplayLayer *)layer;
- (void)detachPictureLayer;
- (int)command:(NSArray<NSString *> *)arguments;
- (int)set:(NSString *)name value:(NSString *)value;
- (double)number:(NSString *)name fallback:(double)fallback;
- (NSString *)string:(NSString *)name;
- (NSArray<NSDictionary *> *)tracks;
- (NSString *)updateHDROutput:(BOOL)automatic;
- (void)measureBlackBorders:(void (^)(double scale))completion;
- (NSString *)errorText:(int)error;
- (void)shutdown;
@end

@interface SeekPreview : NSObject
- (instancetype)initWithLocation:(NSString *)location videoTrack:(NSString *)videoTrack;
- (void)requestPercent:(double)percent completion:(void (^)(NSImage *image))completion;
- (void)requestCurrentFrame:(void (^)(NSImage *image))completion;
- (void)pause;
- (void)close;
@end
