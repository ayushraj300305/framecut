#import "NativePicture.h"
#import <dlfcn.h>

// Minimal protocol matching macOS private PIP.framework (same mechanism used by IINA & VLC).
@protocol FramecutPIPViewController <NSObject>
@property (nonatomic, weak) id delegate;
@property (nonatomic) NSSize aspectRatio;
@property (nonatomic) BOOL playing;
@property (nonatomic, weak) NSWindow *replacementWindow;
@property (nonatomic) NSRect replacementRect;
@property (nonatomic, copy) NSString *name;
- (void)presentViewControllerAsPictureInPicture:(NSViewController *)viewController;
- (void)dismissViewController:(NSViewController *)viewController;
@optional
@property (nonatomic) BOOL userCanResize;
@end

@interface NativePicture ()
@property (nonatomic, strong, readwrite) AVSampleBufferDisplayLayer *layer;
@property (nonatomic, strong) id<FramecutPIPViewController> pip;
@property (nonatomic, strong) NSViewController *contentVC;
@property (nonatomic, weak) NSView *surface;
@property (nonatomic, weak) NSView *originalSuperview;
@property (nonatomic, weak) NSWindow *hostWindow;
@property (nonatomic, strong) NSView *placeholder;
@property (nonatomic) NSRect originalFrame;
@property (nonatomic) NSAutoresizingMaskOptions originalMask;
@property (nonatomic) CGSize videoSize;
@property (nonatomic) BOOL started, closing, closed, paused;
@end

static Class LoadPIPViewControllerClass(void) {
    static Class pipClass = Nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/PIP.framework/PIP", RTLD_LAZY | RTLD_LOCAL);
        pipClass = NSClassFromString(@"PIPViewController");
    });
    return pipClass;
}

@implementation NativePicture
- (instancetype)initWithSurface:(NSView *)surface videoSize:(CGSize)videoSize {
    self = [super init];
    if (!self) return nil;
    if (!surface || !surface.superview || !surface.window) return nil;
    if (videoSize.width <= 0 || videoSize.height <= 0) return nil;
    Class pipClass = LoadPIPViewControllerClass();
    if (!pipClass) return nil;

    id pip = [[pipClass alloc] init];
    if (!pip || ![pip respondsToSelector:@selector(presentViewControllerAsPictureInPicture:)]) return nil;

    _pip = pip;
    _surface = surface;
    _originalSuperview = surface.superview;
    _hostWindow = surface.window;
    _originalFrame = surface.frame;
    _originalMask = surface.autoresizingMask;
    _videoSize = videoSize;
    _paused = YES;
    _layer = nil; // Live NSView/CAOpenGLLayer moves directly into PIPPanel — zero readback!

    // Subtle placeholder behind Framecut's chrome while the live video view is hosted in PiP.
    NSView *placeholder = [[NSView alloc] initWithFrame:_originalFrame];
    placeholder.wantsLayer = YES;
    placeholder.layer.backgroundColor = NSColor.blackColor.CGColor;
    placeholder.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    NSTextField *note = [NSTextField labelWithString:@"This video is playing in picture in picture."];
    note.textColor = [NSColor colorWithWhite:0.65 alpha:1.0];
    note.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    note.alignment = NSTextAlignmentCenter;
    note.translatesAutoresizingMaskIntoConstraints = NO;
    [placeholder addSubview:note];
    [NSLayoutConstraint activateConstraints:@[
        [note.centerXAnchor constraintEqualToAnchor:placeholder.centerXAnchor],
        [note.centerYAnchor constraintEqualToAnchor:placeholder.centerYAnchor]
    ]];
    _placeholder = placeholder;

    return self;
}

- (void)layoutSource {
    if (!self.started || self.closed || !self.contentVC) return;
    self.surface.frame = self.contentVC.view.bounds;
}

- (BOOL)isActive {
    return self.started && !self.closed;
}

- (void)beginIfNeeded {
    if (self.started || self.closed || !self.pip || !self.surface || !self.originalSuperview) return;
    self.started = YES;

    NSRect replaceRect = [self.surface convertRect:self.surface.bounds toView:nil];
    NSRect hostBounds = self.surface.bounds;
    if (NSIsEmptyRect(hostBounds)) hostBounds = NSMakeRect(0, 0, self.videoSize.width, self.videoSize.height);

    // Put placeholder where the live video surface sat.
    self.placeholder.frame = self.originalFrame;
    [self.originalSuperview addSubview:self.placeholder positioned:NSWindowBelow relativeTo:self.surface];

    // Wrap the live CAOpenGLLayer surface in a clean NSViewController for PIPViewController.
    NSViewController *vc = [[NSViewController alloc] init];
    NSView *container = [[NSView alloc] initWithFrame:hostBounds];
    container.wantsLayer = YES;
    container.layer.backgroundColor = NSColor.blackColor.CGColor;
    container.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    vc.view = container;
    self.contentVC = vc;

    [self.surface removeFromSuperview];
    self.surface.translatesAutoresizingMaskIntoConstraints = YES;
    self.surface.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.surface.frame = container.bounds;
    [container addSubview:self.surface];

    self.pip.delegate = self;
    self.pip.aspectRatio = self.videoSize;
    self.pip.playing = !self.paused;
    self.pip.replacementWindow = self.hostWindow;
    self.pip.replacementRect = replaceRect;
    if ([self.pip respondsToSelector:@selector(setName:)]) {
        self.pip.name = self.hostWindow.title ?: @"Framecut";
    }
    if ([self.pip respondsToSelector:@selector(setUserCanResize:)]) {
        self.pip.userCanResize = YES;
    }

    [self.pip presentViewControllerAsPictureInPicture:vc];
}

- (void)updatePosition:(double)position duration:(double)duration paused:(BOOL)paused rate:(double)rate {
    if (self.closed || !self.pip) return;
    if (self.paused != paused) {
        self.paused = paused;
        if (self.started) {
            self.pip.playing = !paused;
        }
    }
    if (!self.started) {
        [self beginIfNeeded];
    }
}

- (void)restoreSurfaceIfNeeded {
    if (self.closed) return;
    self.closed = YES;
    if (self.surface && self.originalSuperview && self.surface.superview != self.originalSuperview) {
        [self.surface removeFromSuperview];
        self.surface.translatesAutoresizingMaskIntoConstraints = YES;
        self.surface.autoresizingMask = self.originalMask;
        NSRect target = NSIsEmptyRect(self.originalSuperview.bounds) ? self.originalFrame : self.originalSuperview.bounds;
        self.surface.frame = target;
        if (self.placeholder && self.placeholder.superview == self.originalSuperview) {
            [self.originalSuperview addSubview:self.surface positioned:NSWindowBelow relativeTo:self.placeholder];
        } else {
            [self.originalSuperview addSubview:self.surface positioned:NSWindowBelow relativeTo:self.originalSuperview.subviews.firstObject];
        }
    }
    [self.placeholder removeFromSuperview];
    self.placeholder = nil;
    self.contentVC = nil;
    if (self.pip) {
        self.pip.delegate = nil;
        self.pip = nil;
    }
}

- (void)stop {
    if (self.closing || self.closed) return;
    self.closing = YES;
    if (self.pip && self.contentVC) {
        [self.pip dismissViewController:self.contentVC];
    } else {
        [self finishWithError:nil];
    }
}

- (void)discard {
    if (self.closed) return;
    if (self.pip && self.contentVC) {
        self.pip.delegate = nil;
        [self.pip dismissViewController:self.contentVC];
    }
    [self restoreSurfaceIfNeeded];
}

- (void)finishWithError:(NSString *)error {
    void (^finished)(NSString *) = self.onFinished;
    self.onFinished = nil;
    [self restoreSurfaceIfNeeded];
    if (finished) finished(error);
}

#pragma mark - PIPViewControllerDelegate

- (BOOL)pipShouldClose:(id)pip {
    return YES;
}

- (void)pipWillClose:(id)pip {
    self.closing = YES;
    if (self.hostWindow && self.pip) {
        self.pip.replacementWindow = self.hostWindow;
        if (self.placeholder && self.placeholder.superview) {
            self.pip.replacementRect = [self.placeholder convertRect:self.placeholder.bounds toView:nil];
        }
    }
}

- (void)pipDidClose:(id)pip {
    [self finishWithError:nil];
}

- (void)pipActionPlay:(id)pip {
    self.paused = NO;
    if (self.onSetPlaying) self.onSetPlaying(YES);
}

- (void)pipActionPause:(id)pip {
    self.paused = YES;
    if (self.onSetPlaying) self.onSetPlaying(NO);
}

- (void)pipActionStop:(id)pip {
    [self stop];
}

- (void)pipActionReturn:(id)pip {
    if (self.onRestore) self.onRestore();
    [self stop];
}

@end
