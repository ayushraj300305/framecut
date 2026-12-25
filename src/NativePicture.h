#import <AVKit/AVKit.h>
#import <AVFoundation/AVFoundation.h>

@interface NativePicture : NSObject
@property (nonatomic, strong, readonly) AVSampleBufferDisplayLayer *layer;
@property (nonatomic, readonly, getter=isActive) BOOL active;
@property (nonatomic, copy) void (^onRestore)(void);
@property (nonatomic, copy) void (^onFinished)(NSString *error);
@property (nonatomic, copy) void (^onSetPlaying)(BOOL playing);
@property (nonatomic, copy) void (^onSkip)(double seconds, void (^completion)(void));
- (instancetype)initWithSurface:(NSView *)surface videoSize:(CGSize)videoSize;
- (void)layoutSource;
- (void)updatePosition:(double)position duration:(double)duration paused:(BOOL)paused rate:(double)rate;
- (void)stop;
- (void)discard;
@end
