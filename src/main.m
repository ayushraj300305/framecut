#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import "Media.h"
#import "NativePicture.h"

static NSColor *Color(unsigned rgb) {
    return [NSColor colorWithSRGBRed:((rgb >> 16) & 255) / 255.0 green:((rgb >> 8) & 255) / 255.0
                               blue:(rgb & 255) / 255.0 alpha:1];
}
static NSColor *Accent(void) { return Color(0xF7AB68); }
static NSColor *Ink(void) { return Color(0xF3F3F8); }
static NSColor *Muted(void) { return Color(0xA4A5B5); }

static NSTextField *Label(NSString *text, CGFloat size, NSFontWeight weight, NSColor *color) {
    NSTextField *field = [NSTextField labelWithString:text];
    field.font = [NSFont systemFontOfSize:size weight:weight];
    field.textColor = color;
    field.lineBreakMode = NSLineBreakByTruncatingTail;
    return field;
}

static NSImage *Symbol(NSString *name, NSString *label, CGFloat size) {
    NSImage *image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:label];
    return [image imageWithSymbolConfiguration:
            [NSImageSymbolConfiguration configurationWithPointSize:size weight:NSFontWeightMedium]];
}

static void Place(NSView *view, CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    view.frame = NSMakeRect(x, y, fmax(0, w), fmax(0, h));
}

@interface WelcomeBackdrop : NSView
@end

@implementation WelcomeBackdrop {
    NSImage *_photo;
    NSGradient *_shade;
}
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    NSURL *url = [NSBundle.mainBundle URLForResource:@"WelcomeBridge" withExtension:@"jpg"];
    if (url) _photo = [[NSImage alloc] initWithContentsOfURL:url];
    _shade = [[NSGradient alloc] initWithStartingColor:[Color(0x080F19) colorWithAlphaComponent:0.54]
                                           endingColor:[Color(0x080F19) colorWithAlphaComponent:0.06]];
    self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;
    return self;
}
- (void)drawRect:(NSRect)dirtyRect {
    if (_photo) {
        NSSize size = self.bounds.size;
        CGFloat scale = fmax(size.width / _photo.size.width, size.height / _photo.size.height);
        NSSize crop = NSMakeSize(size.width / scale, size.height / scale);
        NSRect source = NSMakeRect((_photo.size.width - crop.width) / 2, (_photo.size.height - crop.height) * 0.44,
                                   crop.width, crop.height);
        [_photo drawInRect:self.bounds fromRect:source operation:NSCompositingOperationSourceOver fraction:1
           respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}];
    }
    [_shade drawInRect:self.bounds angle:32];
}
@end

@interface GlassPanel : NSView
@property (nonatomic, readonly) NSView *contents;
- (instancetype)initWithRadius:(CGFloat)radius tint:(NSColor *)tint interactive:(BOOL)interactive;
@end

@implementation GlassPanel
- (instancetype)initWithRadius:(CGFloat)radius tint:(NSColor *)tint interactive:(BOOL)interactive {
    self = [super initWithFrame:NSZeroRect];
    if (!self) return nil;
    _contents = [[NSView alloc] initWithFrame:self.bounds];
    _contents.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    NSView *material;
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:self.bounds];
        glass.cornerRadius = radius;
        glass.tintColor = tint;
        glass.contentView = _contents;
        if (@available(macOS 27.0, *)) glass.effectIsInteractive = interactive;
        material = glass;
    } else {
        NSVisualEffectView *blur = [[NSVisualEffectView alloc] initWithFrame:self.bounds];
        blur.blendingMode = NSVisualEffectBlendingModeWithinWindow;
        blur.material = NSVisualEffectMaterialHUDWindow;
        blur.state = NSVisualEffectStateActive;
        blur.wantsLayer = YES;
        blur.layer.cornerRadius = radius;
        blur.layer.masksToBounds = YES;
        [blur addSubview:_contents];
        material = blur;
    }
    material.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self addSubview:material];
    return self;
}
@end

@interface PlayerWindow : NSWindow
@end
@implementation PlayerWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
@end

@interface PointerSlider : NSSlider
@property (nonatomic, readonly, getter=isScrubbing) BOOL scrubbing;
@property (nonatomic, readonly) BOOL pointerIsOverTrack;
@property (nonatomic, copy) void (^onHover)(double fraction);
@property (nonatomic, copy) void (^onHoverEnd)(void);
@end

@implementation PointerSlider {
    BOOL _scrubbing;
    BOOL _pointerIsOverTrack;
    NSTrackingArea *_hoverArea;
}
- (BOOL)isScrubbing { return _scrubbing; }
- (BOOL)pointerIsOverTrack { return _pointerIsOverTrack; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (double)fractionForEvent:(NSEvent *)event {
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    NSRect track = NSInsetRect(self.bounds, 8, 0);
    return fmax(0, fmin(1, (point.x - NSMinX(track)) / fmax(1, NSWidth(track))));
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_hoverArea) [self removeTrackingArea:_hoverArea];
    if (!self.onHover) return;
    _hoverArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingInVisibleRect |
        NSTrackingActiveInKeyWindow | NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved owner:self userInfo:nil];
    [self addTrackingArea:_hoverArea];
}
- (void)mouseEntered:(NSEvent *)event { [self mouseMoved:event]; }
- (void)mouseMoved:(NSEvent *)event {
    _pointerIsOverTrack = YES;
    if (!_scrubbing && self.enabled && self.onHover) self.onHover([self fractionForEvent:event]);
}
- (void)mouseExited:(NSEvent *)event {
    _pointerIsOverTrack = NO;
    if (!_scrubbing && self.onHoverEnd) self.onHoverEnd();
}
- (void)updatePositionForEvent:(NSEvent *)event {
    NSPoint pointer = [self convertPoint:event.locationInWindow fromView:nil];
    _pointerIsOverTrack = NSPointInRect(pointer, self.bounds);
    self.doubleValue = self.minValue + [self fractionForEvent:event] * (self.maxValue - self.minValue);
    [self sendAction:self.action to:self.target];
}
- (void)mouseDown:(NSEvent *)event {
    if (!self.enabled) return;
    _scrubbing = YES;
    [self updatePositionForEvent:event];
}
- (void)mouseDragged:(NSEvent *)event {
    if (_scrubbing) [self updatePositionForEvent:event];
}
- (void)mouseUp:(NSEvent *)event {
    if (!_scrubbing) return;
    _scrubbing = NO;
    [self updatePositionForEvent:event];
}
@end

typedef struct {
    __unsafe_unretained NSString *label;
    double ratio;
} CropPreset;

static const CropPreset CropPresets[] = {
    {@"1:1", 1.0}, {@"4:3", 4.0 / 3.0}, {@"3:2", 3.0 / 2.0}, {@"16:10.4", 16.0 / 10.4},
    {@"16:10", 16.0 / 10.0}, {@"16:9", 16.0 / 9.0}, {@"1.85:1", 1.85}, {@"2.35:1", 2.35}, {@"2.39:1", 2.39}
};
static NSString * const PictureProperties[] = {@"brightness", @"contrast", @"saturation"};
static NSString * const PictureLabels[] = {@"Brightness", @"Contrast", @"Saturation"};
static NSString * const RetroFilterNames[] = {
    @"Off", @"80s CRT", @"90s VHS", @"2000s Flat CRT",
    @"Japanese Retro", @"Arcade / PVM", @"1950s B&W TV", @"Green Phosphor",
    @"Late-Night Anime", @"16mm Kodak Film", @"70s Grindhouse",
    @"Neon Synthwave", @"Amber Terminal", @"Super 8 Home Video",
    @"2000s Anime TV"
};
static const NSInteger RetroFilterCount = 15;

typedef NS_ENUM(NSUInteger, PictureReturnMode) {
    PictureReturnWindow,
    PictureReturnStandard,
    PictureReturnEdge,
};

@class Player;
@interface Stage : NSView
@property (nonatomic, weak) Player *player;
@end

@interface Player : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property (nonatomic, strong) PlayerWindow *window;
@property (nonatomic, strong) Stage *stage;
@property (nonatomic, strong) Media *media;
@property (nonatomic, strong) NSView *header, *controls, *welcome;
@property (nonatomic, strong) GlassPanel *titleGlass, *sourceGlass, *timelineGlass,
    *transportGlass, *volumeGlass, *toolsGlass;
@property (nonatomic, strong) GlassPanel *welcomeGlass;
@property (nonatomic, strong) CALayer *playbackFeedback;
@property (nonatomic, strong) NSTextField *brand, *filename, *headline, *welcomeDetail, *clock, *endTime;
@property (nonatomic, strong) NSButton *headerOpen, *headerLink, *welcomeOpen, *welcomeLink;
@property (nonatomic, strong) NSButton *play, *back, *forward, *mute, *video, *audio, *subs, *crop, *speed, *fullscreen;
@property (nonatomic, strong) NSButton *settings, *filterButton;
@property (nonatomic, strong) NSButton *pipButton, *pipReturnButton;
@property (nonatomic, strong) GlassPanel *pipReturnGlass;
@property (nonatomic, strong) PointerSlider *timeline, *volume;
@property (nonatomic, strong) GlassPanel *previewCard;
@property (nonatomic, strong) NSImageView *previewImage;
@property (nonatomic, strong) NSTextField *previewTime;
@property (nonatomic, strong) SeekPreview *previewReader;
@property (nonatomic, strong) NSTimer *previewTimer;
@property (nonatomic, copy) NSString *mediaLocation;
@property (nonatomic, strong) NSNumber *previewWanted, *previewAttempted;
@property (nonatomic) BOOL previewPending, previewPlaying;
@property (nonatomic) NSUInteger previewRevision;
@property (nonatomic) double previewFraction, timelineDuration;
@property (nonatomic) NSTimeInterval nextPreviewSeek;
@property (nonatomic, strong) NSPopover *videoSettings;
@property (nonatomic, strong) NSPopUpButton *decoderSelection, *hdrSelection, *filterSelection;
@property (nonatomic, strong) NSTextField *decoderStatus, *hdrStatus, *filterIntensityValue;
@property (nonatomic, strong) NSSlider *filterIntensitySlider;
@property (nonatomic) NSInteger lastRetroFilter;
@property (nonatomic, strong) NSArray<NSSlider *> *pictureSliders;
@property (nonatomic, strong) NSArray<NSTextField *> *pictureValues;
@property (nonatomic, strong) NSTimer *poll;
@property (nonatomic, strong) id playbackActivity;
@property (nonatomic, strong) NativePicture *nativePicture;
@property (nonatomic, copy) NSString *sourceTitle, *cropValue, *pendingSubFile, *pendingAudioFile;
@property (nonatomic) BOOL loaded, loading, edge, standard, transitioning, pendingEdge, live;
@property (nonatomic) BOOL pictureInPicture, pendingPicture;
@property (nonatomic) BOOL onScreenControlsHidden;
@property (nonatomic) PictureReturnMode pictureReturnMode;
@property (nonatomic) NSRect pictureRestoreFrame, pictureLastFrame;
@property (nonatomic) NSSize pictureRestoreMinSize;
@property (nonatomic) NSWindowStyleMask pictureRestoreStyle;
@property (nonatomic) NSWindowCollectionBehavior pictureRestoreBehavior;
@property (nonatomic) NSWindowLevel pictureRestoreLevel;
@property (nonatomic) NSRect priorFrame;
@property (nonatomic) NSWindowStyleMask priorStyle;
@property (nonatomic) NSWindowCollectionBehavior priorBehavior;
@property (nonatomic) NSApplicationPresentationOptions priorPresentation;
@property (nonatomic) BOOL priorMovable;
@property (nonatomic) BOOL priorShadow;
@property (nonatomic) BOOL pointerAtFullscreenSide, sideCursorHidden;
@property (nonatomic) CGFloat fullscreenSideInset;
@property (nonatomic) BOOL windowFill, edgeFill;
@property (nonatomic, strong) NSNumber *cropFillOverride;
@property (nonatomic) NSInteger cropPreset;
@property (nonatomic) NSUInteger framingRevision;
@property (nonatomic) NSTimeInterval lastMouse, seekDisplayUntil;
@property (nonatomic) double seekTarget;
- (void)layout;
- (void)activity;
- (void)surfaceClick:(NSEvent *)event;
- (void)surfaceRightClick:(NSEvent *)event;
- (void)pointerMovedInWindowAt:(NSPoint)location;
- (void)pointerLeftStage;
- (void)openLocation:(NSString *)location title:(NSString *)title;
- (void)openLocation:(NSString *)location title:(NSString *)title referrer:(NSString *)referrer
              origin:(NSString *)origin subFile:(NSString *)subFile audioFile:(NSString *)audioFile forceHLS:(BOOL)forceHLS;
- (void)togglePlay:(id)sender;
- (void)stepBack:(id)sender;
- (void)stepForward:(id)sender;
- (void)toggleMute:(id)sender;
- (void)toggleEdge:(id)sender;
- (void)toggleStandard:(id)sender;
- (BOOL)leaveFullscreen;
- (void)togglePictureInPicture:(id)sender;
@end

@implementation Stage
- (void)resizeSubviewsWithOldSize:(NSSize)oldSize { [self.player layout]; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *area in self.trackingAreas.copy) [self removeTrackingArea:area];
    NSTrackingAreaOptions activation = self.player.pictureInPicture ? NSTrackingActiveAlways : NSTrackingActiveInKeyWindow;
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingInVisibleRect | NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                activation owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)event { [self mouseMoved:event]; }
- (void)mouseMoved:(NSEvent *)event { [self.player pointerMovedInWindowAt:event.locationInWindow]; }
- (void)mouseExited:(NSEvent *)event { [self.player pointerLeftStage]; }
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    if ([hit isKindOfClass:NSControl.class] && ![hit isKindOfClass:NSTextField.class]) return hit;
    return hit ? self : nil;
}
- (void)mouseDown:(NSEvent *)event { [self.player surfaceClick:event]; }
- (void)rightMouseDown:(NSEvent *)event { [self.player surfaceRightClick:event]; }
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return [sender.draggingPasteboard canReadObjectForClasses:@[NSURL.class] options:@{}] ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray<NSURL *> *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{}];
    NSURL *url = urls.firstObject;
    if (!url) return NO;
    if (url.isFileURL) {
        NSNumber *directory;
        [url getResourceValue:&directory forKey:NSURLIsDirectoryKey error:nil];
        if (directory.boolValue) return NO;
        [self.player openLocation:url.path title:url.lastPathComponent];
        return YES;
    }
    if (!url.host.length || ![@[@"http", @"https"] containsObject:url.scheme.lowercaseString]) return NO;
    [self.player openLocation:url.absoluteString title:url.host];
    return YES;
}
@end

@implementation Player
- (NSButton *)button:(NSString *)text symbol:(NSString *)symbol action:(SEL)action {
    NSButton *button = [NSButton buttonWithTitle:text ?: @"" target:self action:action];
    button.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    button.bezelStyle = NSBezelStyleRecessed;
    button.showsBorderOnlyWhileMouseInside = YES;
    button.contentTintColor = Ink();
    button.focusRingType = NSFocusRingTypeDefault;
    if (symbol) {
        button.image = Symbol(symbol, text, 14);
        button.imagePosition = text.length ? NSImageLeft : NSImageOnly;
        button.imageHugsTitle = YES;
    }
    return button;
}
- (NSButton *)icon:(NSString *)symbol label:(NSString *)label action:(SEL)action {
    NSButton *button = [self button:@"" symbol:symbol action:action];
    button.toolTip = label;
    [button setAccessibilityLabel:label];
    return button;
}
- (NSButton *)welcomeButton:(NSString *)title symbol:(NSString *)symbol action:(SEL)action primary:(BOOL)primary {
    NSButton *button = [self button:title symbol:symbol action:action];
    button.showsBorderOnlyWhileMouseInside = NO;
    button.controlSize = NSControlSizeLarge;
    button.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    if (@available(macOS 26.0, *)) {
        button.bezelStyle = NSBezelStyleGlass;
        if (primary) {
            button.bezelColor = Color(0xFFD86B);
            button.tintProminence = NSTintProminenceSecondary;
        }
    } else {
        button.bezelStyle = NSBezelStyleRounded;
        if (primary) button.bezelColor = Color(0xFFD86B);
    }
    return button;
}
- (PointerSlider *)pointerSlider:(SEL)action {
    PointerSlider *slider = [[PointerSlider alloc] init];
    slider.minValue = 0;
    slider.maxValue = 100;
    slider.target = self;
    slider.action = action;
    slider.controlSize = NSControlSizeSmall;
    slider.trackFillColor = Accent();
    return slider;
}
- (void)applicationWillFinishLaunching:(NSNotification *)notification {
    [self buildMenus];
    self.media = [[Media alloc] init];
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"UseSoftwareDecoding"]) {
        [self.media set:@"hwdec" value:@"no"];
    }
    __weak Player *weakSelf = self;
    self.media.onEvent = ^(mpv_event *event) { [weakSelf consumeEvent:event]; };

    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
        NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView;
    self.window = [[PlayerWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1024, 632)
                                                styleMask:style backing:NSBackingStoreBuffered defer:NO];
    self.window.delegate = self;
    self.window.title = @"Framecut";
    self.window.titleVisibility = NSWindowTitleHidden;
    self.window.titlebarAppearsTransparent = YES;
    self.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.window.backgroundColor = NSColor.blackColor;
    self.window.minSize = NSMakeSize(680, 420);
    self.window.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
    self.window.acceptsMouseMovedEvents = YES;
    self.window.releasedWhenClosed = NO;

    self.stage = [[Stage alloc] initWithFrame:self.window.contentView.bounds];
    self.stage.player = self;
    self.stage.wantsLayer = YES;
    self.stage.layer.backgroundColor = NSColor.blackColor.CGColor;
    self.stage.appearance = self.window.appearance;
    [self.stage registerForDraggedTypes:@[NSPasteboardTypeFileURL, NSPasteboardTypeURL]];
    [self.stage addSubview:self.media.view];
    self.window.contentView = self.stage;

    self.edgeFill = YES;
    self.cropPreset = -1;
    self.lastRetroFilter = 1;
    [self buildWelcome];
    [self buildChrome];
    [self layout];
    [self updateState];
    self.poll = [NSTimer timerWithTimeInterval:0.15 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.poll forMode:NSRunLoopCommonModes];
    [self installKeys];
}
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    NSString *cliURL = nil, *cliTitle = nil, *cliReferrer = nil, *cliSub = nil, *cliOrigin = nil, *cliAudio = nil;
    BOOL cliForceHLS = NO;
    for (NSUInteger i = 1; i < args.count; i++) {
        NSString *arg = args[i];
        if ([arg hasPrefix:@"--referrer="]) { cliReferrer = [arg substringFromIndex:11]; }
        else if ([arg isEqualToString:@"--referrer"] && i + 1 < args.count) { cliReferrer = args[++i]; }
        else if ([arg hasPrefix:@"--origin="]) { cliOrigin = [arg substringFromIndex:9]; }
        else if ([arg hasPrefix:@"--audio-file="]) { cliAudio = [arg substringFromIndex:13]; }
        else if ([arg isEqualToString:@"--force-hls"]) { cliForceHLS = YES; }
        else if ([arg hasPrefix:@"--sub-file="]) { cliSub = [arg substringFromIndex:11]; }
        else if ([arg isEqualToString:@"--sub-file"] && i + 1 < args.count) { cliSub = args[++i]; }
        else if ([arg hasPrefix:@"--title="]) { cliTitle = [arg substringFromIndex:8]; }
        else if ([arg isEqualToString:@"--title"] && i + 1 < args.count) { cliTitle = args[++i]; }
        else if (![arg hasPrefix:@"-"] && !cliURL) { cliURL = arg; }
    }
    if (cliURL.length) {
        NSURL *url = [NSURL URLWithString:cliURL];
        NSString *fallback = (url.host.length && [@[@"http", @"https"] containsObject:url.scheme.lowercaseString])
            ? url.host : cliURL.lastPathComponent;
        [self openLocation:cliURL title:cliTitle.length ? cliTitle : fallback referrer:cliReferrer
                      origin:cliOrigin subFile:cliSub audioFile:cliAudio forceHLS:cliForceHLS];
    }
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible {
    [self.window makeKeyAndOrderFront:nil];
    return YES;
}
- (void)applicationWillTerminate:(NSNotification *)notification {
    [self.poll invalidate];
    [self setSideCursorHidden:NO];
    [self resetSeekPreview];
    [self.media detachPictureLayer];
    [self.nativePicture discard];
    self.nativePicture = nil;
    [self setPlaybackKeepsAwake:NO];
    [self.media shutdown];
}
- (void)windowWillClose:(NSNotification *)notification {
    [self.media stopPlaybackRipple];
    [self resetSeekPreview];
    if (self.edge) [self setEdgeFullscreen:NO];
    [self pointerLeftStage];
    if (self.loaded || self.loading) [self.media set:@"pause" value:@"yes"];
    [self setPlaybackKeepsAwake:NO];
}
- (BOOL)windowShouldClose:(NSWindow *)sender {
    if (!self.pictureInPicture) return YES;
    [self togglePictureInPicture:nil];
    return NO;
}
- (void)application:(NSApplication *)application openFiles:(NSArray<NSString *> *)filenames {
    NSString *path = filenames.firstObject;
    if (path) [self openLocation:path title:path.lastPathComponent];
    [application replyToOpenOrPrint:path ? NSApplicationDelegateReplySuccess : NSApplicationDelegateReplyFailure];
}
- (void)buildWelcome {
    self.welcome = [[WelcomeBackdrop alloc] initWithFrame:NSZeroRect];
    self.welcome.wantsLayer = YES;
    self.welcome.layer.backgroundColor = Color(0x152637).CGColor;
    [self.stage addSubview:self.welcome];

    self.welcomeGlass = [[GlassPanel alloc] initWithRadius:34
                                                     tint:[Color(0x16263C) colorWithAlphaComponent:0.58]
                                              interactive:YES];
    [self.welcome addSubview:self.welcomeGlass];

    self.headline = Label(@"Framecut", 64, NSFontWeightSemibold, NSColor.whiteColor);
    self.welcomeDetail = Label(@"Drop a video here to start watching.", 15, NSFontWeightMedium, Color(0xEDF3FA));
    self.welcomeDetail.maximumNumberOfLines = 2;
    self.welcomeDetail.lineBreakMode = NSLineBreakByWordWrapping;

    self.welcomeOpen = [self welcomeButton:@"Open File" symbol:@"folder" action:@selector(openFile:) primary:YES];
    self.welcomeOpen.toolTip = @"Open File (⌘O)";
    self.welcomeLink = [self welcomeButton:@"Open Link" symbol:@"link" action:@selector(openLink:) primary:NO];
    self.welcomeLink.toolTip = @"Open Link (⌘L)";
    for (NSView *view in @[self.headline, self.welcomeDetail, self.welcomeOpen, self.welcomeLink]) {
        [self.welcomeGlass.contents addSubview:view];
    }
}
- (void)layoutWelcomeWithWidth:(CGFloat)width height:(CGFloat)height {
    Place(self.welcome, 0, 0, width, height);
    CGFloat margin = round(fmin(72, fmax(30, width * 0.057)));
    CGFloat bottom = round(fmin(94, fmax(34, height * 0.105)));
    Place(self.welcomeGlass, margin, bottom, 398, 224);
    Place(self.headline, 25, 124, 346, 78);
    Place(self.welcomeDetail, 28, 77, 342, 42);
    Place(self.welcomeOpen, 26, 25, 139, 40);
    Place(self.welcomeLink, 175, 25, 139, 40);
}
- (void)buildChrome {
    NSColor *glassTint = [Color(0x181B24) colorWithAlphaComponent:0.32];
    self.header = [[NSView alloc] init];
    self.titleGlass = [[GlassPanel alloc] initWithRadius:18 tint:glassTint interactive:NO];
    self.sourceGlass = [[GlassPanel alloc] initWithRadius:18 tint:glassTint interactive:YES];
    self.brand = Label(@"Framecut", 15, NSFontWeightSemibold, Ink());
    self.filename = Label(@"", 12, NSFontWeightMedium, Muted());
    self.headerOpen = [self icon:@"folder" label:@"Open File" action:@selector(openFile:)];
    self.headerLink = [self icon:@"link" label:@"Open Link" action:@selector(openLink:)];
    for (NSView *view in @[self.brand, self.filename]) [self.titleGlass.contents addSubview:view];
    for (NSView *view in @[self.headerOpen, self.headerLink]) [self.sourceGlass.contents addSubview:view];
    [self.header addSubview:self.titleGlass];
    [self.header addSubview:self.sourceGlass];
    [self.stage addSubview:self.header];

    self.controls = [[NSView alloc] init];
    self.timelineGlass = [[GlassPanel alloc] initWithRadius:19 tint:glassTint interactive:YES];
    self.transportGlass = [[GlassPanel alloc] initWithRadius:20 tint:glassTint interactive:YES];
    self.volumeGlass = [[GlassPanel alloc] initWithRadius:20 tint:glassTint interactive:YES];
    self.toolsGlass = [[GlassPanel alloc] initWithRadius:20 tint:glassTint interactive:YES];
    self.clock = Label(@"0:00", 11, NSFontWeightMedium, Ink());
    self.endTime = Label(@"0:00", 11, NSFontWeightMedium, Ink());
    self.clock.font = self.endTime.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    self.endTime.alignment = NSTextAlignmentRight;
    self.timeline = [self pointerSlider:@selector(seek:)];
    __weak Player *weakSelf = self;
    self.timeline.onHover = ^(double fraction) { [weakSelf showSeekPreviewAt:fraction]; };
    self.timeline.onHoverEnd = ^{ [weakSelf hideSeekPreview]; };
    [self.timeline setAccessibilityLabel:@"Playback position"];
    self.play = [self icon:@"play.fill" label:@"Play" action:@selector(togglePlay:)];
    self.play.contentTintColor = Accent();
    self.back = [self icon:@"gobackward.10" label:@"Back 10 seconds" action:@selector(stepBack:)];
    self.forward = [self icon:@"goforward.10" label:@"Forward 10 seconds" action:@selector(stepForward:)];
    self.mute = [self icon:@"speaker.wave.2" label:@"Mute" action:@selector(toggleMute:)];
    self.volume = [self pointerSlider:@selector(changeVolume:)];
    [self.volume setAccessibilityLabel:@"Volume"];
    self.video = [self icon:@"film" label:@"Video Tracks" action:@selector(videoMenu:)];
    self.audio = [self icon:@"waveform" label:@"Audio Tracks" action:@selector(audioMenu:)];
    self.subs = [self icon:@"captions.bubble" label:@"Subtitles" action:@selector(subMenu:)];
    self.crop = [self icon:@"crop" label:@"Crop and Framing" action:@selector(cropMenu:)];
    self.speed = [self button:@"1×" symbol:nil action:@selector(speedMenu:)];
    self.speed.toolTip = @"Playback Speed";
    [self.speed setAccessibilityLabel:@"Playback Speed"];
    self.filterButton = [self icon:@"tv" label:@"Retro TV Filter" action:@selector(retroFilterMenu:)];
    self.settings = [self icon:@"slider.horizontal.3" label:@"Picture and Playback Settings" action:@selector(showVideoSettings:)];
    self.pipButton = [self icon:@"pip.enter" label:@"Picture in Picture" action:@selector(togglePictureInPicture:)];
    self.fullscreen = [self icon:@"arrow.up.left.and.arrow.down.right" label:@"Fullscreen Options" action:@selector(fullscreenMenu:)];
    for (NSView *view in @[self.clock, self.endTime, self.timeline]) [self.timelineGlass.contents addSubview:view];
    for (NSView *view in @[self.back, self.play, self.forward]) [self.transportGlass.contents addSubview:view];
    for (NSView *view in @[self.mute, self.volume]) [self.volumeGlass.contents addSubview:view];
    for (NSView *view in @[self.video, self.audio, self.subs, self.crop, self.speed, self.filterButton, self.settings, self.pipButton, self.fullscreen])
        [self.toolsGlass.contents addSubview:view];
    for (NSView *view in @[self.timelineGlass, self.transportGlass, self.volumeGlass, self.toolsGlass])
        [self.controls addSubview:view];
    [self.stage addSubview:self.controls];
    self.pipReturnGlass = [[GlassPanel alloc] initWithRadius:20 tint:glassTint interactive:YES];
    self.pipReturnButton = [self icon:@"pip.exit" label:@"Return to Framecut" action:@selector(togglePictureInPicture:)];
    [self.pipReturnGlass.contents addSubview:self.pipReturnButton];
    [self.controls addSubview:self.pipReturnGlass];
    self.previewCard = [[GlassPanel alloc] initWithRadius:15 tint:glassTint interactive:NO];
    self.previewCard.hidden = YES;
    self.previewImage = [[NSImageView alloc] init];
    self.previewImage.imageScaling = NSImageScaleProportionallyUpOrDown;
    self.previewImage.wantsLayer = YES;
    self.previewImage.layer.cornerRadius = 8;
    self.previewImage.layer.masksToBounds = YES;
    [self.previewImage setAccessibilityLabel:@"Seek preview"];
    [self.previewCard.contents addSubview:self.previewImage];
    self.previewTime = Label(@"", 12, NSFontWeightSemibold, Ink());
    self.previewTime.alignment = NSTextAlignmentCenter;
    self.previewTime.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightSemibold];
    [self.previewCard.contents addSubview:self.previewTime];
    [self.stage addSubview:self.previewCard];
}
- (void)layout {
    NSSize size = self.stage.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;
    CGFloat width = size.width, height = size.height;
    Place(self.media.view, 0, 0, width, height);
    [self.nativePicture layoutSource];
    self.pipReturnGlass.hidden = !self.pictureInPicture;
    self.timelineGlass.hidden = self.volumeGlass.hidden = self.toolsGlass.hidden = self.pictureInPicture;
    if (self.pictureInPicture) {
        CGFloat panel = fmin(width - 20, 305);
        Place(self.controls, floor((width - panel) / 2), 10, panel, 40);
        Place(self.transportGlass, 0, 0, 130, 40);
        Place(self.pipReturnGlass, panel - 42, 0, 42, 40);
        Place(self.pipReturnButton, 3, 3, 36, 34);
        return;
    }
    [self layoutWelcomeWithWidth:width height:height];

    BOOL fullscreen = self.edge || self.standard;
    Place(self.header, 0, height - 52, width, 52);
    CGFloat titleX = fullscreen ? 16 : 92;
    CGFloat titleWidth = self.loaded ? fmin(width - titleX - 112,
        104 + self.filename.intrinsicContentSize.width) : 98;
    Place(self.titleGlass, titleX, 8, titleWidth, 36);
    Place(self.brand, 14, 7, 74, 22);
    Place(self.filename, 88, 8, titleWidth - 102, 20);
    Place(self.sourceGlass, width - 96, 8, 80, 36);
    Place(self.headerOpen, 4, 2, 36, 32);
    Place(self.headerLink, 40, 2, 36, 32);

    CGFloat panel = fmin(width - 40, 840);
    Place(self.controls, floor((width - panel) / 2), fullscreen ? 24 : 18, panel, 86);
    Place(self.timelineGlass, 0, 48, panel, 38);
    Place(self.clock, 16, 10, 62, 18);
    Place(self.timeline, 82, 9, panel - 164, 20);
    Place(self.endTime, panel - 78, 10, 62, 18);
    Place(self.transportGlass, 0, 0, 130, 40);
    Place(self.back, 6, 3, 36, 34);
    Place(self.play, 46, 3, 38, 34);
    Place(self.forward, 88, 3, 36, 34);
    Place(self.volumeGlass, 140, 0, 133, 40);
    Place(self.mute, 6, 3, 34, 34);
    Place(self.volume, 40, 9, 80, 22);
    Place(self.toolsGlass, panel - 363, 0, 363, 40);
    Place(self.video, 6, 3, 36, 34);
    Place(self.audio, 45, 3, 36, 34);
    Place(self.subs, 84, 3, 36, 34);
    Place(self.crop, 123, 3, 36, 34);
    Place(self.speed, 162, 3, 38, 34);
    Place(self.filterButton, 204, 3, 36, 34);
    Place(self.settings, 243, 3, 36, 34);
    Place(self.pipButton, 282, 3, 36, 34);
    Place(self.fullscreen, 321, 3, 36, 34);
    [self layoutSeekPreview];
}
- (void)presentAlert:(NSAlert *)alert {
    if (self.window.visible) [alert beginSheetModalForWindow:self.window completionHandler:nil];
    else [alert runModal];
}
- (void)showError:(NSString *)message detail:(NSString *)detail {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = message;
    alert.informativeText = detail;
    [self presentAlert:alert];
}
- (void)openFile:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.message = @"Choose a movie or episode.";
    panel.canChooseDirectories = NO;
    panel.allowsMultipleSelection = NO;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK) [self openLocation:panel.URL.path title:panel.URL.lastPathComponent];
    }];
}
- (void)openLink:(id)sender {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Open a video link";
    alert.informativeText = @"Paste an HTTP or HTTPS media link or stream URL.";
    [alert addButtonWithTitle:@"Play"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField *entry = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 370, 25)];
    entry.placeholderString = @"https://example.com/video.m3u8";
    alert.accessoryView = entry;
    alert.window.initialFirstResponder = entry;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result != NSAlertFirstButtonReturn) return;
        NSString *text = [entry.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSURL *url = [NSURL URLWithString:text];
        if (!url.host.length || ![@[@"http", @"https"] containsObject:url.scheme.lowercaseString]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self showError:@"That link isn’t valid" detail:@"Enter a complete HTTP or HTTPS URL."];
            });
            return;
        }
        [self openLocation:url.absoluteString title:url.host];
    }];
}
- (void)openLocation:(NSString *)location title:(NSString *)title {
    [self openLocation:location title:title referrer:nil origin:nil subFile:nil audioFile:nil forceHLS:NO];
}
- (void)openLocation:(NSString *)location title:(NSString *)title referrer:(NSString *)referrer
              origin:(NSString *)origin subFile:(NSString *)subFile audioFile:(NSString *)audioFile forceHLS:(BOOL)forceHLS {
    [self.window makeKeyAndOrderFront:nil];
    if (self.media.failure) {
        [self showError:@"Can’t start playback" detail:self.media.failure];
        return;
    }
    [self resetSeekPreview];
    [self.playbackFeedback removeFromSuperlayer];
    [self.media stopPlaybackRipple];
    self.mediaLocation = location;
    self.sourceTitle = title;
    self.pendingSubFile = subFile.length ? subFile : nil;
    self.pendingAudioFile = audioFile.length ? audioFile : nil;
    self.loading = YES;
    self.loaded = NO;
    self.seekDisplayUntil = 0;
    [self resetCrop:nil];
    [self.media set:@"audio-delay" value:@"0"];
    [self.media set:@"sub-delay" value:@"0"];
    [self.media set:@"referrer" value:referrer ?: @""];
    NSCharacterSet *headerSeparators = [NSCharacterSet characterSetWithCharactersInString:@",\r\n"];
    BOOL hasOrigin = origin.length && [origin rangeOfCharacterFromSet:headerSeparators].location == NSNotFound;
    [self.media set:@"http-header-fields" value:hasOrigin ? [@"Origin: " stringByAppendingString:origin] : @""];
    [self.media set:@"demuxer-lavf-format" value:forceHLS ? @"hls" : @""];
    [self.media set:@"force-media-title" value:title.length ? title : @""];
    [self.media set:@"pause" value:@"no"];
    [self.media set:@"vid" value:@"auto"];
    [self.media set:@"aid" value:@"auto"];
    [self.media set:@"sid" value:@"auto"];
    int result = [self.media command:@[@"loadfile", location, @"replace"]];
    if (result < 0) [self playbackFailed:result];
    [self updateState];
}
- (void)consumeEvent:(mpv_event *)event {
    switch (event->event_id) {
        case MPV_EVENT_FILE_LOADED:
            self.loaded = YES;
            self.loading = NO;
            [self.media set:@"demuxer-lavf-format" value:@""];
            if (self.pendingAudioFile.length) {
                NSString *audio = self.pendingAudioFile;
                self.pendingAudioFile = nil;
                [self.media command:@[@"audio-add", audio, @"select"]];
            }
            if (self.pendingSubFile.length) {
                NSString *sub = self.pendingSubFile;
                self.pendingSubFile = nil;
                [self.media command:@[@"sub-add", sub, @"select"]];
            }
            [self applyFraming];
            [self refreshVideoOutput];
            [self activity];
            [self updateState];
            break;
        case MPV_EVENT_VIDEO_RECONFIG:
            if (self.loaded && self.cropPreset >= 0) [self applyCropPreset:self.cropPreset reportError:NO];
            [self refreshVideoOutput];
            break;
        case MPV_EVENT_PLAYBACK_RESTART:
            [self refreshVideoOutput];
            break;
        case MPV_EVENT_END_FILE: {
            mpv_event_end_file *end = event->data;
            if (end && end->reason == MPV_END_FILE_REASON_ERROR) [self playbackFailed:end->error];
            break;
        }
        default: break;
    }
}
- (void)playbackFailed:(int)error {
    [self.media stopPlaybackRipple];
    [self resetSeekPreview];
    if (self.nativePicture) [self.nativePicture stop];
    if (self.pictureInPicture) [self endPictureInPicture];
    self.loaded = self.loading = NO;
    [self updateState];
    self.welcomeDetail.stringValue = [NSString stringWithFormat:@"Couldn’t play this video. %@.",
                                      [self.media errorText:error].capitalizedString];
}
- (void)updateState {
    self.welcome.hidden = self.loaded || self.pictureInPicture;
    self.welcomeDetail.stringValue = self.loading ? [NSString stringWithFormat:@"Opening %@…", self.sourceTitle ?: @"video"] :
        @"Drop a video here to start watching.";
    self.welcomeOpen.hidden = self.welcomeLink.hidden = self.loading;
    self.filename.stringValue = self.loaded ? ([self.media string:@"media-title"] ?: self.sourceTitle ?: @"") : @"";
    self.sourceGlass.hidden = !self.loaded;
    self.window.title = self.loaded ? self.filename.stringValue : @"Framecut";
    [self layout];
    [self refreshVisibility];
    [self tick:nil];
}
- (void)refreshVisibility {
    BOOL fullscreen = self.edge || self.standard;
    BOOL paused = [[self.media string:@"pause"] isEqualToString:@"yes"];
    BOOL expired = NSProcessInfo.processInfo.systemUptime - self.lastMouse > 3.2;
    NSPoint mouse = self.window.mouseLocationOutsideOfEventStream;
    BOOL nearControls = NSPointInRect([self.stage convertPoint:mouse fromView:nil],
                                      NSInsetRect(self.controls.frame, -8, -10));
    BOOL canHide = fullscreen && self.loaded && !self.window.attachedSheet && !self.videoSettings.shown;
    BOOL atSide = canHide && self.window.isKeyWindow && self.pointerAtFullscreenSide;
    BOOL autoHide = (canHide || (self.pictureInPicture && self.loaded)) && !paused && expired && !nearControls;
    [self setSideCursorHidden:atSide];
    BOOL hide = self.onScreenControlsHidden || atSide || autoHide;
    if (!self.controls.hidden && autoHide && !atSide && fullscreen && self.window.isKeyWindow)
        [NSCursor setHiddenUntilMouseMoves:YES];
    self.controls.hidden = !self.loaded || hide;
    if (self.controls.hidden) [self hideSeekPreview];
    self.header.hidden = !self.loaded || self.edge || self.pictureInPicture || hide;
}
- (void)toggleOnScreenControls:(id)sender {
    self.onScreenControlsHidden = !self.onScreenControlsHidden;
    if (self.onScreenControlsHidden) [self.videoSettings close];
    [self activity];
}
- (void)activity {
    self.lastMouse = NSProcessInfo.processInfo.systemUptime;
    [self refreshVisibility];
}
- (void)setSideCursorHidden:(BOOL)hidden {
    if (_sideCursorHidden == hidden) return;
    if (hidden) {
        [NSCursor setHiddenUntilMouseMoves:NO];
        [NSCursor hide];
    } else {
        [NSCursor unhide];
    }
    _sideCursorHidden = hidden;
}
- (void)updateFullscreenSideInset {
    NSScreen *screen = self.window.screen;
    NSNumber *display = screen.deviceDescription[@"NSScreenNumber"];
    CGFloat millimeters = display ? CGDisplayScreenSize(display.unsignedIntValue).width : 0;
    self.fullscreenSideInset = millimeters > 0 ? 10 * NSWidth(screen.frame) / millimeters : 28.35;
}
- (void)pointerMovedInWindowAt:(NSPoint)location {
    NSPoint pointer = [self.stage convertPoint:location fromView:nil];
    NSRect bounds = self.stage.bounds;
    self.pointerAtFullscreenSide = NSPointInRect(pointer, bounds) &&
        (pointer.x - NSMinX(bounds) <= self.fullscreenSideInset ||
         NSMaxX(bounds) - pointer.x <= self.fullscreenSideInset);
    [self activity];
}
- (void)pointerLeftStage {
    if (!self.pointerAtFullscreenSide && !self.sideCursorHidden) return;
    self.pointerAtFullscreenSide = NO;
    [self activity];
}
- (void)windowDidResignKey:(NSNotification *)notification {
    [self pointerLeftStage];
}
static NSString *TimeString(double seconds) {
    NSInteger time = fmax(0, floor(seconds));
    if (time >= 3600) return [NSString stringWithFormat:@"%ld:%02ld:%02ld", time / 3600, time / 60 % 60, time % 60];
    return [NSString stringWithFormat:@"%ld:%02ld", time / 60, time % 60];
}
- (void)setPlaybackKeepsAwake:(BOOL)keepAwake {
    NSProcessInfo *process = NSProcessInfo.processInfo;
    if (keepAwake && !self.playbackActivity) {
        self.playbackActivity = [process beginActivityWithOptions:
            NSActivityIdleDisplaySleepDisabled | NSActivityIdleSystemSleepDisabled
            reason:@"Playing video in Framecut"];
    } else if (!keepAwake && self.playbackActivity) {
        [process endActivity:self.playbackActivity];
        self.playbackActivity = nil;
    }
}
- (void)tick:(NSTimer *)timer {
    BOOL stopped = !self.loaded || [[self.media string:@"pause"] isEqualToString:@"yes"] ||
                   [[self.media string:@"eof-reached"] isEqualToString:@"yes"];
    BOOL hasVideo = !stopped && [self.media number:@"video-out-params/w" fallback:0] > 0;
    [self setPlaybackKeepsAwake:hasVideo];
    if (!self.loaded || !self.window.visible) return;
    double duration = [self.media number:@"duration" fallback:0];
    self.timelineDuration = duration;
    double position = [self.media number:@"time-pos" fallback:0];
    BOOL seekable = [[self.media string:@"seekable"] isEqualToString:@"yes"];
    self.live = duration <= 0;
    self.timeline.enabled = seekable && !self.live;
    if (!self.timeline.enabled) [self hideSeekPreview];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (fabs(position - self.seekTarget) < 0.5) self.seekDisplayUntil = 0;
    BOOL showingSeek = self.timeline.scrubbing || now < self.seekDisplayUntil;
    if (!showingSeek) self.timeline.doubleValue = duration > 0 ? 100 * position / duration : 0;
    self.clock.stringValue = TimeString(showingSeek ? duration * self.timeline.doubleValue / 100 : position);
    self.endTime.stringValue = self.live ? @"LIVE" : TimeString(duration);
    NSString *playLabel = stopped ? @"Play" : @"Pause";
    if (![self.play.toolTip isEqualToString:playLabel]) {
        self.play.image = Symbol(stopped ? @"play.fill" : @"pause.fill", playLabel, 16);
        self.play.toolTip = playLabel;
        [self.play setAccessibilityLabel:playLabel];
    }
    BOOL muted = [[self.media string:@"mute"] isEqualToString:@"yes"];
    NSString *muteLabel = muted ? @"Unmute" : @"Mute";
    if (![self.mute.toolTip isEqualToString:muteLabel]) {
        self.mute.image = Symbol(muted ? @"speaker.slash" : @"speaker.wave.2", muteLabel, 14);
        self.mute.toolTip = muteLabel;
        [self.mute setAccessibilityLabel:muteLabel];
    }
    if (!self.volume.scrubbing) {
        double volume = [self.media number:@"volume" fallback:100];
        if (self.volume.doubleValue != volume) self.volume.doubleValue = volume;
    }
    double speed = [self.media number:@"speed" fallback:1];
    self.speed.title = [NSString stringWithFormat:@"%g×", speed];
    if (self.nativePicture) {
        [self.nativePicture updatePosition:position duration:duration paused:stopped rate:speed];
    }
    [self refreshVisibility];
}
- (void)showReducedMotionPlaybackFeedbackPaused:(BOOL)paused {
    [self.playbackFeedback removeFromSuperlayer];
    CALayer *ripple = [CALayer layer];
    ripple.bounds = NSMakeRect(0, 0, 60, 60);
    ripple.position = NSMakePoint(NSMidX(self.stage.bounds), NSMidY(self.stage.bounds));
    ripple.zPosition = 10;
    ripple.opacity = 0;

    CALayer *disc = [CALayer layer];
    disc.frame = ripple.bounds;
    disc.cornerRadius = 30;
    disc.backgroundColor = [Color(0x141618) colorWithAlphaComponent:0.72].CGColor;
    [ripple addSublayer:disc];

    CAShapeLayer *glyph = [CAShapeLayer layer];
    glyph.frame = disc.bounds;
    glyph.fillColor = NSColor.whiteColor.CGColor;
    CGMutablePathRef path = CGPathCreateMutable();
    if (paused) {
        CGPathAddRoundedRect(path, NULL, NSMakeRect(21, 19, 6, 22), 1.6, 1.6);
        CGPathAddRoundedRect(path, NULL, NSMakeRect(33, 19, 6, 22), 1.6, 1.6);
    } else {
        CGPathMoveToPoint(path, NULL, 23, 18);
        CGPathAddLineToPoint(path, NULL, 42, 30);
        CGPathAddLineToPoint(path, NULL, 23, 42);
        CGPathCloseSubpath(path);
    }
    glyph.path = path;
    CGPathRelease(path);
    [disc addSublayer:glyph];

    CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    fade.values = @[@1, @1, @0];
    fade.keyTimes = @[@0, @0.25, @1];
    fade.duration = 0.5;
    fade.timingFunctions = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
                             [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{ [ripple removeFromSuperlayer]; }];
    self.playbackFeedback = ripple;
    [self.stage.layer addSublayer:ripple];
    [ripple addAnimation:fade forKey:@"fade"];
    [CATransaction commit];
}
- (void)togglePlay:(id)sender {
    [self togglePlaybackAt:CGPointMake(0.5, 0.5)];
}
- (void)togglePlaybackAt:(CGPoint)origin {
    if (!self.loaded) return;
    BOOL atEnd = [[self.media string:@"eof-reached"] isEqualToString:@"yes"];
    BOOL pause = !atEnd && ![[self.media string:@"pause"] isEqualToString:@"yes"];
    if (atEnd) [self.media command:@[@"seek", @"0", @"absolute+exact"]];
    if ([self.media set:@"pause" value:pause ? @"yes" : @"no"] >= 0) {
        if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
            [self.media stopPlaybackRipple];
            [self showReducedMotionPlaybackFeedbackPaused:pause];
        } else {
            [self.playbackFeedback removeFromSuperlayer];
            [self.media beginPlaybackRippleAt:origin];
        }
    }
    [self activity];
}
- (void)stepBack:(id)sender {
    if (self.loaded) [self.media command:@[@"seek", @"-10", @"relative+exact"]];
    [self activity];
}
- (void)stepForward:(id)sender {
    if (self.loaded) [self.media command:@[@"seek", @"10", @"relative+exact"]];
    [self activity];
}
- (void)layoutSeekPreview {
    if (self.previewCard.hidden) return;
    BOOL hasThumbnail = self.previewImage.image != nil;
    CGFloat width = hasThumbnail ? 192 : 82;
    NSRect track = NSInsetRect(self.timeline.bounds, 8, 0);
    NSPoint marker = [self.timeline convertPoint:NSMakePoint(NSMinX(track) +
        NSWidth(track) * self.previewFraction, NSMaxY(track)) toView:self.stage];
    CGFloat left = fmax(8, fmin(marker.x - width / 2, NSWidth(self.stage.bounds) - width - 8));
    Place(self.previewCard, left, NSMaxY(self.controls.frame) + 8, width, hasThumbnail ? 131 : 31);
    Place(self.previewImage, 8, 27, 176, 99);
    Place(self.previewTime, 0, 5, width, 21);
    self.previewImage.hidden = !hasThumbnail;
}
- (void)showSeekPreviewAt:(double)fraction {
    if (!self.loaded || !self.timeline.enabled || self.timelineDuration <= 0) return;
    self.previewFraction = fraction;
    double position = fraction * self.timelineDuration;
    self.previewTime.stringValue = TimeString(position);
    double previewPosition = fmin(position, fmax(0, self.timelineDuration - 0.1));
    self.previewWanted = @(floor(previewPosition * 5) / 5);
    self.previewCard.hidden = NO;
    [self layoutSeekPreview];
    [self activity];
    if (!self.previewTimer) {
        __weak Player *weakSelf = self;
        self.previewTimer = [NSTimer timerWithTimeInterval:1.0 / 30 repeats:YES block:^(NSTimer *timer) {
            [weakSelf requestSeekPreview];
        }];
        [[NSRunLoop mainRunLoop] addTimer:self.previewTimer forMode:NSRunLoopCommonModes];
    }
    [self requestSeekPreview];
}
- (void)requestSeekPreview {
    if (self.previewCard.hidden || self.previewPending || !self.previewWanted ||
        !self.mediaLocation.length || self.timelineDuration <= 0) return;
    BOOL needsSeek = ![self.previewWanted isEqual:self.previewAttempted];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if ((needsSeek && now < self.nextPreviewSeek) || (!needsSeek && !self.previewPlaying)) return;
    if (!self.previewReader) {
        NSString *track = [self.media string:@"vid"];
        if (!track.length || [track isEqualToString:@"no"]) return;
        self.previewReader = [[SeekPreview alloc] initWithLocation:self.mediaLocation videoTrack:track];
    }
    self.previewPending = YES;
    NSUInteger revision = self.previewRevision;
    NSNumber *target = self.previewWanted;
    if (needsSeek) {
        self.previewAttempted = target;
        self.nextPreviewSeek = now + 0.10;
    }
    NSNumber *attempt = self.previewAttempted;
    __weak Player *weakSelf = self;
    void (^display)(NSImage *) = ^(NSImage *image) {
        Player *current = weakSelf;
        if (!current || revision != current.previewRevision) return;
        current.previewPending = NO;
        if (current.previewCard.hidden || ![attempt isEqual:current.previewAttempted]) return;
        current.previewPlaying = image != nil;
        if (!image) return;
        BOOL firstFrame = current.previewImage.image == nil;
        current.previewImage.image = image;
        if (firstFrame) [current layoutSeekPreview];
    };
    if (needsSeek) {
        double percent = target.doubleValue * 100 / self.timelineDuration;
        [self.previewReader requestPercent:percent completion:display];
    } else {
        [self.previewReader requestCurrentFrame:display];
    }
}
- (void)hideSeekPreview {
    if (self.previewCard.hidden) return;
    self.previewCard.hidden = YES;
    self.previewWanted = nil;
    self.previewImage.image = nil;
    self.previewAttempted = nil;
    self.previewPlaying = NO;
    self.nextPreviewSeek = 0;
    [self.previewTimer invalidate];
    self.previewTimer = nil;
    [self.previewReader pause];
    NSUInteger revision = self.previewRevision;
    __weak Player *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        Player *player = weakSelf;
        if (player && revision == player.previewRevision && player.previewCard.hidden) {
            [player closePreviewReader];
        }
    });
}
- (void)closePreviewReader {
    self.previewRevision++;
    [self.previewReader close];
    self.previewReader = nil;
    self.previewAttempted = nil;
    self.previewPending = NO;
    self.previewPlaying = NO;
}
- (void)resetSeekPreview {
    [self hideSeekPreview];
    [self closePreviewReader];
}
- (void)seek:(PointerSlider *)sender {
    if (!self.loaded || !self.timeline.enabled) return;
    double duration = [self.media number:@"duration" fallback:0];
    self.seekTarget = duration * sender.doubleValue / 100.0;
    self.clock.stringValue = TimeString(self.seekTarget);
    if (sender.scrubbing || sender.pointerIsOverTrack) {
        [self showSeekPreviewAt:sender.doubleValue / 100.0];
    } else {
        [self hideSeekPreview];
    }
    if (!sender.scrubbing) {
        self.seekDisplayUntil = NSProcessInfo.processInfo.systemUptime + 3;
        int result = [self.media command:@[@"seek", @(sender.doubleValue).stringValue, @"absolute-percent+exact"]];
        if (result < 0) self.seekDisplayUntil = 0;
    }
    [self activity];
}
- (void)toggleMute:(id)sender {
    if (self.loaded) [self.media command:@[@"cycle", @"mute"]];
    [self activity];
}
- (void)changeVolume:(NSSlider *)sender {
    [self applyVolume:sender.doubleValue];
}
- (void)applyVolume:(double)volume {
    double level = fmin(100, fmax(0, volume));
    [self.media set:@"volume" value:@(level).stringValue];
    if (level > 0 && [[self.media string:@"mute"] isEqualToString:@"yes"]) [self.media set:@"mute" value:@"no"];
    [self activity];
}
- (void)surfaceClick:(NSEvent *)event {
    [self hideSeekPreview];
    [self activity];
    if (self.pictureInPicture) {
        if (event.clickCount == 2) [self togglePictureInPicture:nil];
        else [self.window performWindowDragWithEvent:event];
        return;
    }
    if (event.clickCount == 2) [self toggleEdge:nil];
}
- (void)surfaceRightClick:(NSEvent *)event {
    if (!self.loaded) return;
    [self hideSeekPreview];
    NSPoint point = [self.stage convertPoint:event.locationInWindow fromView:nil];
    NSSize size = self.stage.bounds.size;
    [self togglePlaybackAt:CGPointMake(point.x / fmax(1, size.width), point.y / fmax(1, size.height))];
}
- (void)installKeys {
    __weak Player *weakSelf = self;
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        Player *player = weakSelf;
        if (event.window != player.window || player.window.attachedSheet) return event;
        NSEventModifierFlags modifiers = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl |
                                                               NSEventModifierFlagOption | NSEventModifierFlagShift);
        NSString *key = event.charactersIgnoringModifiers.lowercaseString;
        if (modifiers == (NSEventModifierFlagCommand | NSEventModifierFlagShift) && [key isEqualToString:@"h"]) {
            if (!event.isARepeat) [player toggleOnScreenControls:nil];
            return nil;
        }
        if (modifiers & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption)) return event;
        if (event.keyCode == 53 && [player leaveFullscreen]) return nil;
        if (!(modifiers & NSEventModifierFlagShift) && [key isEqualToString:@"f"] &&
            ![player.window.firstResponder isKindOfClass:NSTextView.class]) {
            if (!event.isARepeat && !player.transitioning) {
                if (player.pictureInPicture || ![player leaveFullscreen]) [player toggleEdge:nil];
            }
            return nil;
        }
        if (!player.loaded) return event;
        if ([player.window.firstResponder isKindOfClass:NSControl.class] && event.keyCode == 49) return event;
        switch (event.keyCode) {
            case 49: [player togglePlay:nil]; return nil;
            case 123: [player stepBack:nil]; return nil;
            case 124: [player stepForward:nil]; return nil;
            case 125: case 126: {
                double delta = event.keyCode == 125 ? -5 : 5;
                [player applyVolume:[player.media number:@"volume" fallback:100] + delta];
                return nil;
            }
            default: return event;
        }
    }];
}

- (NSMenuItem *)item:(NSString *)title action:(SEL)action payload:(id)payload on:(BOOL)on {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    item.representedObject = payload;
    item.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    return item;
}
- (void)popup:(NSMenu *)menu sender:(NSButton *)sender {
    [self activity];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(sender.bounds) + 4) inView:sender];
    [self activity];
}
- (NSMenuItem *)adjustmentMenu:(NSString *)title property:(NSString *)property
                      decrease:(NSString *)decrease increase:(NSString *)increase
                          step:(double)step reset:(double)reset minimum:(double)minimum
                       maximum:(double)maximum unit:(NSString *)unit {
    double value = [self.media number:property fallback:reset];
    NSString *summary = [NSString stringWithFormat:@"%@ (%g%@)", title, round(value * 100) / 100, unit];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    [menu addItem:[self item:decrease action:@selector(setAdjustment:)
                      payload:@[property, @(fmax(minimum, value - step))] on:NO]];
    [menu addItem:[self item:increase action:@selector(setAdjustment:)
                      payload:@[property, @(fmin(maximum, value + step))] on:NO]];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItem:[self item:@"Reset" action:@selector(setAdjustment:) payload:@[property, @(reset)] on:NO]];
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:summary action:nil keyEquivalent:@""];
    item.submenu = menu;
    return item;
}
- (void)setAdjustment:(NSMenuItem *)item {
    NSArray *selection = item.representedObject;
    double value = round([selection[1] doubleValue] * 100) / 100;
    int result = [self.media set:selection[0] value:@(value).stringValue];
    if (result < 0) [self showError:@"Can’t apply adjustment" detail:[self.media errorText:result]];
}
- (void)tracksFor:(NSString *)type property:(NSString *)property sender:(NSButton *)sender {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:sender.toolTip];
    NSString *selected = [self.media string:property];
    [menu addItem:[self item:@"Off" action:@selector(selectTrack:) payload:@[property, @"no"]
                          on:!selected || [selected isEqualToString:@"no"]]];
    for (NSDictionary *track in [self.media tracks]) {
        if (![track[@"type"] isEqualToString:type]) continue;
        NSString *identifier = [track[@"id"] stringValue];
        if (!identifier) continue;
        NSMutableArray *info = [NSMutableArray array];
        if ([track[@"title"] length]) [info addObject:track[@"title"]];
        if ([track[@"lang"] length]) [info addObject:[track[@"lang"] uppercaseString]];
        if ([track[@"codec"] length]) [info addObject:[track[@"codec"] uppercaseString]];
        NSString *name = info.count ? [info componentsJoinedByString:@" · "] :
            [NSString stringWithFormat:@"Track %@", identifier];
        [menu addItem:[self item:name action:@selector(selectTrack:) payload:@[property, identifier]
                              on:[track[@"selected"] boolValue]]];
    }
    if ([type isEqualToString:@"audio"]) {
        [menu addItem:NSMenuItem.separatorItem];
        [menu addItem:[self adjustmentMenu:@"Audio Delay" property:@"audio-delay"
                                   decrease:@"−0.1 s (Earlier)" increase:@"+0.1 s (Later)"
                                       step:0.1 reset:0 minimum:-100 maximum:100 unit:@" s"]];
    } else if ([type isEqualToString:@"sub"]) {
        [menu addItem:NSMenuItem.separatorItem];
        [menu addItem:[self item:@"Add Subtitle File…" action:@selector(addSubtitle:) payload:nil on:NO]];
        [menu addItem:[self adjustmentMenu:@"Subtitle Delay" property:@"sub-delay"
                                   decrease:@"−0.1 s (Earlier)" increase:@"+0.1 s (Later)"
                                       step:0.1 reset:0 minimum:-100 maximum:100 unit:@" s"]];
        [menu addItem:[self adjustmentMenu:@"Subtitle Size" property:@"sub-scale"
                                   decrease:@"Smaller" increase:@"Larger"
                                       step:0.1 reset:1 minimum:0.25 maximum:4 unit:@"×"]];
        [menu addItem:[self adjustmentMenu:@"Subtitle Position" property:@"sub-pos"
                                   decrease:@"Move Up" increase:@"Move Down"
                                       step:5 reset:100 minimum:0 maximum:100 unit:@"%"]];
    }
    [self popup:menu sender:sender];
}
- (void)videoMenu:(NSButton *)sender { [self tracksFor:@"video" property:@"vid" sender:sender]; }
- (void)audioMenu:(NSButton *)sender { [self tracksFor:@"audio" property:@"aid" sender:sender]; }
- (void)subMenu:(NSButton *)sender { [self tracksFor:@"sub" property:@"sid" sender:sender]; }
- (void)selectTrack:(NSMenuItem *)item {
    NSArray *choice = item.representedObject;
    int result = [self.media set:choice[0] value:choice[1]];
    if (result < 0) [self showError:@"Can’t select that track" detail:[self.media errorText:result]];
    else if ([choice[0] isEqualToString:@"vid"]) [self resetSeekPreview];
}
- (void)addSubtitle:(id)sender {
    if (!self.loaded) return;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.message = @"Choose a subtitle file, such as SRT, ASS, or VTT.";
    panel.canChooseDirectories = NO;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK) [self.media command:@[@"sub-add", panel.URL.path, @"select"]];
    }];
}
- (void)speedMenu:(NSButton *)sender {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Playback Speed"];
    double selected = [self.media number:@"speed" fallback:1];
    for (NSNumber *speed in @[@0.5, @0.75, @1, @1.25, @1.5, @2]) {
        [menu addItem:[self item:[speed.stringValue stringByAppendingString:@"×"] action:@selector(selectSpeed:)
                         payload:speed on:speed.doubleValue == selected]];
    }
    [self popup:menu sender:sender];
}
- (void)selectSpeed:(NSMenuItem *)item { [self.media set:@"speed" value:[item.representedObject stringValue]]; }

- (void)applyRetroFilter:(NSInteger)filter {
    if (filter < 0 || filter >= RetroFilterCount) return;
    if (filter > 0) self.lastRetroFilter = filter;
    self.media.retroFilter = filter;
    self.filterButton.contentTintColor = filter > 0 ? Accent() : Ink();
    if (self.filterSelection) [self.filterSelection selectItemAtIndex:filter];
}
- (void)applyRetroIntensity:(double)intensity {
    double clamped = fmax(0.0, fmin(1.0, intensity));
    self.media.retroIntensity = clamped;
    int percent = (int)lround(clamped * 100.0);
    if (self.filterIntensitySlider) self.filterIntensitySlider.intValue = percent;
    if (self.filterIntensityValue) self.filterIntensityValue.stringValue = [NSString stringWithFormat:@"%d%%", percent];
}
- (void)selectRetroFilter:(NSMenuItem *)item { [self applyRetroFilter:[item.representedObject integerValue]]; }
- (void)selectRetroIntensity:(NSMenuItem *)item { [self applyRetroIntensity:[item.representedObject doubleValue]]; }
- (void)toggleRetroFilter:(id)sender {
    if (self.media.retroFilter > 0) [self applyRetroFilter:0];
    else [self applyRetroFilter:self.lastRetroFilter > 0 ? self.lastRetroFilter : 1];
}
- (void)retroFilterMenu:(NSButton *)sender {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Retro TV Filter"];
    for (NSInteger i = 0; i < RetroFilterCount; i++) {
        [menu addItem:[self item:RetroFilterNames[i] action:@selector(selectRetroFilter:)
                         payload:@(i) on:self.media.retroFilter == i]];
    }
    [menu addItem:NSMenuItem.separatorItem];
    NSMenu *strength = [[NSMenu alloc] initWithTitle:@"Filter Intensity"];
    int current = (int)lround(self.media.retroIntensity * 100.0);
    for (NSNumber *level in @[@25, @50, @75, @85, @100]) {
        [strength addItem:[self item:[NSString stringWithFormat:@"%@%%", level] action:@selector(selectRetroIntensity:)
                             payload:@(level.doubleValue / 100.0) on:abs(current - level.intValue) <= 2]];
    }
    NSMenuItem *strengthItem = [[NSMenuItem alloc] initWithTitle:@"Intensity" action:nil keyEquivalent:@""];
    strengthItem.submenu = strength;
    [menu addItem:strengthItem];
    [self popup:menu sender:sender];
}
- (void)changeRetroFilterPopup:(NSPopUpButton *)sender { [self applyRetroFilter:sender.indexOfSelectedItem]; }
- (void)changeRetroIntensitySlider:(NSSlider *)sender { [self applyRetroIntensity:sender.doubleValue / 100.0]; }

- (void)buildVideoSettings {
    NSViewController *controller = [[NSViewController alloc] init];
    NSView *content = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 350, 354)];
    controller.view = content;
    controller.preferredContentSize = content.frame.size;

    NSMutableArray *sliders = [NSMutableArray array];
    NSMutableArray *values = [NSMutableArray array];
    for (NSInteger index = 0; index < 3; index++) {
        CGFloat bottom = 312 - index * 36;
        NSTextField *label = Label(PictureLabels[index], 13, NSFontWeightMedium, NSColor.labelColor);
        Place(label, 18, bottom, 85, 21);
        [content addSubview:label];
        NSSlider *slider = [NSSlider sliderWithValue:0 minValue:-100 maxValue:100
                                            target:self action:@selector(changePicture:)];
        slider.tag = index;
        slider.continuous = YES;
        [slider setAccessibilityLabel:PictureLabels[index]];
        Place(slider, 105, bottom, 185, 22);
        [content addSubview:slider];
        [sliders addObject:slider];
        NSTextField *value = Label(@"0", 12, NSFontWeightMedium, NSColor.secondaryLabelColor);
        value.alignment = NSTextAlignmentRight;
        Place(value, 297, bottom, 35, 21);
        [content addSubview:value];
        [values addObject:value];
    }
    self.pictureSliders = sliders;
    self.pictureValues = values;
    NSButton *reset = [NSButton buttonWithTitle:@"Reset Picture" target:self action:@selector(resetPicture:)];
    Place(reset, 223, 204, 112, 26);
    [content addSubview:reset];

    NSTextField *filterLabel = Label(@"CRT Filter", 13, NSFontWeightMedium, NSColor.labelColor);
    Place(filterLabel, 18, 169, 95, 22);
    [content addSubview:filterLabel];
    self.filterSelection = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for (NSInteger i = 0; i < RetroFilterCount; i++) [self.filterSelection addItemWithTitle:RetroFilterNames[i]];
    self.filterSelection.target = self;
    self.filterSelection.action = @selector(changeRetroFilterPopup:);
    [self.filterSelection setAccessibilityLabel:@"CRT Filter"];
    Place(self.filterSelection, 118, 166, 217, 29);
    [content addSubview:self.filterSelection];
    NSTextField *intensityLabel = Label(@"Intensity", 13, NSFontWeightMedium, NSColor.labelColor);
    Place(intensityLabel, 18, 134, 85, 21);
    [content addSubview:intensityLabel];
    self.filterIntensitySlider = [NSSlider sliderWithValue:85 minValue:0 maxValue:100
                                                    target:self action:@selector(changeRetroIntensitySlider:)];
    self.filterIntensitySlider.continuous = YES;
    [self.filterIntensitySlider setAccessibilityLabel:@"CRT Filter Intensity"];
    Place(self.filterIntensitySlider, 105, 134, 185, 22);
    [content addSubview:self.filterIntensitySlider];
    self.filterIntensityValue = Label(@"85%", 12, NSFontWeightMedium, NSColor.secondaryLabelColor);
    self.filterIntensityValue.alignment = NSTextAlignmentRight;
    Place(self.filterIntensityValue, 292, 134, 40, 21);
    [content addSubview:self.filterIntensityValue];

    NSTextField *decoderLabel = Label(@"Decoding", 13, NSFontWeightMedium, NSColor.labelColor);
    NSTextField *hdrLabel = Label(@"HDR Output", 13, NSFontWeightMedium, NSColor.labelColor);
    Place(decoderLabel, 18, 95, 100, 22);
    Place(hdrLabel, 18, 40, 100, 22);
    [content addSubview:decoderLabel];
    [content addSubview:hdrLabel];
    self.decoderSelection = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.decoderSelection addItemsWithTitles:@[@"Automatic (VideoToolbox)", @"Software Only"]];
    self.decoderSelection.target = self;
    self.decoderSelection.action = @selector(changeDecoder:);
    [self.decoderSelection setAccessibilityLabel:@"Decoding"];
    Place(self.decoderSelection, 118, 92, 217, 29);
    [content addSubview:self.decoderSelection];
    self.hdrSelection = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [self.hdrSelection addItemsWithTitles:@[@"Automatic", @"SDR (Tone Map HDR)"]];
    self.hdrSelection.target = self;
    self.hdrSelection.action = @selector(changeHDR:);
    [self.hdrSelection setAccessibilityLabel:@"HDR Output"];
    Place(self.hdrSelection, 118, 37, 217, 29);
    [content addSubview:self.hdrSelection];
    self.decoderStatus = Label(@"", 11, NSFontWeightRegular, NSColor.secondaryLabelColor);
    self.hdrStatus = Label(@"", 11, NSFontWeightRegular, NSColor.secondaryLabelColor);
    Place(self.decoderStatus, 121, 72, 210, 18);
    Place(self.hdrStatus, 121, 17, 210, 18);
    [content addSubview:self.decoderStatus];
    [content addSubview:self.hdrStatus];

    self.videoSettings = [[NSPopover alloc] init];
    self.videoSettings.behavior = NSPopoverBehaviorTransient;
    self.videoSettings.contentViewController = controller;
}
- (void)showVideoSettings:(NSButton *)sender {
    [self activity];
    if (self.videoSettings.shown) {
        [self.videoSettings close];
        return;
    }
    if (!self.videoSettings) [self buildVideoSettings];
    [self syncPictureControls];
    [self refreshVideoOutput];
    [self.videoSettings showRelativeToRect:sender.bounds ofView:sender preferredEdge:NSRectEdgeMaxY];
}
- (void)syncPictureControls {
    for (NSUInteger index = 0; index < self.pictureSliders.count; index++) {
        int value = [self.media number:PictureProperties[index] fallback:0];
        self.pictureSliders[index].intValue = value;
        self.pictureValues[index].stringValue = @(value).stringValue;
    }
    if (self.filterSelection) [self.filterSelection selectItemAtIndex:self.media.retroFilter];
    int percent = (int)lround(self.media.retroIntensity * 100.0);
    if (self.filterIntensitySlider) self.filterIntensitySlider.intValue = percent;
    if (self.filterIntensityValue) self.filterIntensityValue.stringValue = [NSString stringWithFormat:@"%d%%", percent];
}
- (void)changePicture:(NSSlider *)sender {
    int value = sender.intValue;
    [self.media set:PictureProperties[sender.tag] value:@(value).stringValue];
    self.pictureValues[sender.tag].stringValue = @(value).stringValue;
}
- (void)resetPicture:(id)sender {
    for (NSUInteger index = 0; index < self.pictureSliders.count; index++) {
        [self.media set:PictureProperties[index] value:@"0"];
    }
    [self syncPictureControls];
}
- (void)refreshVideoOutput {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    BOOL software = [defaults boolForKey:@"UseSoftwareDecoding"];
    BOOL preferSDR = [defaults boolForKey:@"UseSDROutput"];
    NSString *output = [self.media updateHDROutput:!preferSDR];
    if (!self.videoSettings) return;
    [self.decoderSelection selectItemAtIndex:software ? 1 : 0];
    [self.hdrSelection selectItemAtIndex:preferSDR ? 1 : 0];
    NSString *decoder = [self.media string:@"hwdec-current"];
    self.decoderStatus.stringValue = !decoder.length ? @"Waiting for video" :
        ([decoder isEqualToString:@"no"] ? @"Software decoding active" : @"Hardware decoding active");
    self.hdrStatus.stringValue = output;
}
- (void)changeDecoder:(NSPopUpButton *)sender {
    BOOL software = sender.indexOfSelectedItem == 1;
    int result = [self.media set:@"hwdec" value:software ? @"no" : @"videotoolbox-copy"];
    if (result >= 0) [NSUserDefaults.standardUserDefaults setBool:software forKey:@"UseSoftwareDecoding"];
    [self refreshVideoOutput];
}
- (void)changeHDR:(NSPopUpButton *)sender {
    [NSUserDefaults.standardUserDefaults setBool:sender.indexOfSelectedItem == 1 forKey:@"UseSDROutput"];
    [self refreshVideoOutput];
}
- (void)windowDidChangeScreen:(NSNotification *)notification {
    [self updateFullscreenSideInset];
    [self refreshVideoOutput];
}

- (BOOL)fillsViewport {
    if (self.cropValue.length) {
        if (self.cropFillOverride) return self.cropFillOverride.boolValue;
        if (!self.edge || !self.edgeFill || self.cropPreset < 0) return NO;
        NSSize size = self.stage.bounds.size;
        double displayRatio = size.width / fmax(size.height, 1);
        return fabs(CropPresets[self.cropPreset].ratio / displayRatio - 1) < 0.01;
    }
    return self.edge ? self.edgeFill : self.windowFill;
}
- (void)measureFillForRevision:(NSUInteger)revision attempt:(NSUInteger)attempt {
    double delay = attempt == 0 ? 0.25 : 0.65;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (revision != self.framingRevision || !self.loaded || !self.window.isVisible) return;
        [self.media measureBlackBorders:^(double scale) {
            if (revision != self.framingRevision || !self.loaded) return;
            if (scale > 1) {
                [self.media set:@"video-zoom" value:@(log2(scale)).stringValue];
            } else if (scale == 0 && attempt < 3) {
                [self measureFillForRevision:revision attempt:attempt + 1];
            }
        }];
    });
}
- (void)applyFraming {
    BOOL fill = [self fillsViewport];
    NSUInteger revision = ++self.framingRevision;
    [self.media set:@"video-zoom" value:@"0"];
    [self.media set:@"panscan" value:fill ? @"1.0" : @"0.0"];
    if (fill && self.loaded) [self measureFillForRevision:revision attempt:0];
}
- (void)selectFraming:(NSMenuItem *)item {
    BOOL fill = [item.representedObject boolValue];
    if (self.cropValue.length) self.cropFillOverride = @(fill);
    else if (self.edge) self.edgeFill = fill;
    else self.windowFill = fill;
    [self applyFraming];
}
- (void)cropMenu:(NSButton *)sender {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Crop and Framing"];
    BOOL fill = [self fillsViewport];
    [menu addItem:[self item:@"Fit to Window" action:@selector(selectFraming:) payload:@NO on:!fill]];
    [menu addItem:[self item:@"Fill Window" action:@selector(selectFraming:) payload:@YES on:fill]];
    [menu addItem:NSMenuItem.separatorItem];
    NSMenu *ratios = [[NSMenu alloc] initWithTitle:@"Crop to Aspect Ratio"];
    for (NSInteger index = 0; index < (NSInteger)(sizeof(CropPresets) / sizeof(CropPresets[0])); index++) {
        [ratios addItem:[self item:CropPresets[index].label action:@selector(selectCropPreset:)
                            payload:@(index) on:self.cropPreset == index]];
    }
    NSMenuItem *ratioMenu = [[NSMenuItem alloc] initWithTitle:ratios.title action:nil keyEquivalent:@""];
    ratioMenu.submenu = ratios;
    [menu addItem:ratioMenu];
    [menu addItem:[self item:@"Custom Crop…" action:@selector(customCrop:) payload:nil
                          on:self.cropValue.length && self.cropPreset < 0]];
    [menu addItem:[self item:@"Remove Crop" action:@selector(resetCrop:) payload:nil on:!self.cropValue.length]];
    [self popup:menu sender:sender];
}
- (void)resetCrop:(id)sender {
    [self.media set:@"video-crop" value:@""];
    self.cropValue = nil;
    self.cropPreset = -1;
    self.cropFillOverride = nil;
    [self applyFraming];
}
- (void)setCropRectangle:(NSString *)rectangle preset:(NSInteger)preset reportError:(BOOL)reportError {
    BOOL changedPreset = reportError || self.cropPreset != preset;
    if (!changedPreset && [self.cropValue isEqualToString:rectangle]) return;
    int status = [self.media set:@"video-crop" value:rectangle];
    if (status < 0) {
        if (reportError) dispatch_async(dispatch_get_main_queue(), ^{
            [self showError:@"Can’t apply crop" detail:[self.media errorText:status]];
        });
        return;
    }
    self.cropValue = rectangle;
    self.cropPreset = preset;
    if (changedPreset) self.cropFillOverride = nil;
    [self applyFraming];
}
- (void)selectCropPreset:(NSMenuItem *)item {
    [self applyCropPreset:[item.representedObject integerValue] reportError:YES];
}
- (void)applyCropPreset:(NSInteger)preset reportError:(BOOL)reportError {
    NSInteger width = [self.media number:@"video-params/w" fallback:0];
    NSInteger height = [self.media number:@"video-params/h" fallback:0];
    if (width <= 0 || height <= 0) {
        if (reportError) [self showError:@"Choose a video track first" detail:@"Aspect-ratio crop requires an active video image."];
        return;
    }
    double pixelAspect = [self.media number:@"video-params/par" fallback:1];
    NSInteger rotation = [self.media number:@"video-params/rotate" fallback:0];
    double ratio = CropPresets[preset].ratio;
    if (rotation % 180 == 90) ratio = 1 / ratio;
    double storageRatio = ratio / (pixelAspect > 0 ? pixelAspect : 1);
    NSInteger w = width, h = height;
    if ((double)width / height > storageRatio) w = MAX(1, (NSInteger)lround(height * storageRatio));
    else h = MAX(1, (NSInteger)lround(width / storageRatio));

    NSString *rectangle = [NSString stringWithFormat:@"%ldx%ld+%ld+%ld", w, h, (width - w) / 2, (height - h) / 2];
    [self setCropRectangle:rectangle preset:preset reportError:reportError];
}
- (void)customCrop:(id)sender {
    NSInteger width = [self.media number:@"width" fallback:0], height = [self.media number:@"height" fallback:0];
    if (width <= 0 || height <= 0) {
        [self showError:@"Choose a video track first" detail:@"Custom crop requires an active video image."];
        return;
    }
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Custom crop";
    alert.informativeText = [NSString stringWithFormat:@"Source is %ld × %ld pixels. X and Y are measured from the top-left.", width, height];
    [alert addButtonWithTitle:@"Apply Crop"];
    [alert addButtonWithTitle:@"Cancel"];
    NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 310, 55)];
    NSArray *labels = @[@"Width", @"Height", @"X", @"Y"];
    NSMutableArray<NSTextField *> *fields = [NSMutableArray array];
    NSArray *values = self.cropValue ? [self.cropValue componentsSeparatedByCharactersInSet:
                                        [NSCharacterSet characterSetWithCharactersInString:@"x+"]]
                                     : @[@(width).stringValue, @(height).stringValue, @"0", @"0"];
    for (NSUInteger i = 0; i < labels.count; i++) {
        NSTextField *label = [NSTextField labelWithString:labels[i]];
        Place(label, i * 78, 32, 68, 17);
        [accessory addSubview:label];
        NSTextField *field = [[NSTextField alloc] init];
        field.stringValue = values[i];
        [field setAccessibilityLabel:labels[i]];
        Place(field, i * 78, 4, 68, 24);
        [accessory addSubview:field];
        [fields addObject:field];
    }
    alert.accessoryView = accessory;
    alert.window.initialFirstResponder = fields.firstObject;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result != NSAlertFirstButtonReturn) return;
        NSInteger dimensions[4] = {0};
        BOOL valid = YES;
        for (NSUInteger i = 0; i < fields.count; i++) {
            NSScanner *scanner = [NSScanner scannerWithString:fields[i].stringValue];
            valid &= [scanner scanInteger:&dimensions[i]] && scanner.isAtEnd && dimensions[i] >= 0;
        }
        NSInteger w = dimensions[0], h = dimensions[1], x = dimensions[2], y = dimensions[3];
        valid &= w > 0 && h > 0 && w <= width && h <= height && x <= width - w && y <= height - h;
        if (!valid) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self showError:@"Crop must fit inside the source frame" detail:@"Use positive whole numbers for width and height, and zero or positive values for X and Y."];
            });
            return;
        }
        NSString *crop = [NSString stringWithFormat:@"%ldx%ld+%ld+%ld", w, h, x, y];
        [self setCropRectangle:crop preset:-1 reportError:YES];
    }];
}
- (void)fullscreenMenu:(NSButton *)sender {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Fullscreen"];
    [menu addItem:[self item:self.standard ? @"Exit Standard Fullscreen" : @"Standard Fullscreen"
                      action:@selector(toggleStandard:) payload:nil on:self.standard]];
    [menu addItem:[self item:self.edge ? @"Exit Edge-to-Edge Fullscreen" : @"Edge-to-Edge Fullscreen"
                      action:@selector(toggleEdge:) payload:nil on:self.edge]];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItem:[self item:@"Picture in Picture" action:@selector(togglePictureInPicture:) payload:nil on:NO]];
    [self popup:menu sender:sender];
}
- (BOOL)leaveFullscreen {
    if (self.pictureInPicture) {
        [self togglePictureInPicture:nil];
        return YES;
    }
    if (self.edge) {
        [self setEdgeFullscreen:NO];
        return YES;
    }
    if (self.standard && !self.transitioning) {
        [self.window toggleFullScreen:nil];
        return YES;
    }
    return NO;
}
- (void)toggleStandard:(id)sender {
    if (self.transitioning) return;
    if (self.pictureInPicture) [self endPictureInPicture];
    if (self.edge) [self setEdgeFullscreen:NO];
    [self.window toggleFullScreen:nil];
}
- (void)toggleEdge:(id)sender {
    if (self.transitioning) return;
    if (self.pictureInPicture) [self endPictureInPicture];
    if (self.standard) {
        self.pendingEdge = YES;
        [self.window toggleFullScreen:nil];
        return;
    }
    [self setEdgeFullscreen:!self.edge];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(toggleOnScreenControls:)) {
        item.title = self.onScreenControlsHidden ? @"Show On-Screen Controls" : @"Hide On-Screen Controls";
    }
    if (item.action == @selector(togglePictureInPicture:))
        return !self.transitioning && (self.loaded || self.pictureInPicture || self.nativePicture != nil);
    if (item.action == @selector(selectRetroFilter:) && item.representedObject)
        item.state = ([item.representedObject integerValue] == self.media.retroFilter) ? NSControlStateValueOn : NSControlStateValueOff;
    return YES;
}
- (void)togglePictureInPicture:(id)sender {
    if (self.transitioning) return;
    if (self.nativePicture) {
        [self.nativePicture stop];
        return;
    }
    if (self.pictureInPicture) {
        PictureReturnMode returnMode = self.pictureReturnMode;
        [self endPictureInPicture];
        if (returnMode == PictureReturnEdge) [self setEdgeFullscreen:YES];
        else if (returnMode == PictureReturnStandard) [self.window toggleFullScreen:nil];
        return;
    }
    if (!self.loaded) return;
    if ([AVPictureInPictureController isPictureInPictureSupported]) {
        double vw = [self.media number:@"dwidth" fallback:0];
        double vh = [self.media number:@"dheight" fallback:0];
        if (vw > 0 && vh > 0) {
            [self hideSeekPreview];
            [self.videoSettings close];
            NativePicture *native = [[NativePicture alloc] initWithSurface:self.media.view videoSize:CGSizeMake(vw, vh)];
            if (native) {
                self.nativePicture = native;
                __weak Player *weakSelf = self;
                native.onRestore = ^{
                    Player *strong = weakSelf;
                    if (!strong) return;
                    [strong.window makeKeyAndOrderFront:nil];
                    [NSApp activateIgnoringOtherApps:YES];
                };
                native.onFinished = ^(NSString *error) {
                    Player *strong = weakSelf;
                    if (!strong) return;
                    [strong.media detachPictureLayer];
                    strong.nativePicture = nil;
                    if (error.length) {
                        [strong showError:@"Picture in Picture stopped" detail:error];
                    }
                    [strong activity];
                };
                native.onSetPlaying = ^(BOOL playing) {
                    Player *strong = weakSelf;
                    if (!strong) return;
                    [strong.media set:@"pause" value:playing ? @"no" : @"yes"];
                    [strong tick:nil];
                };
                native.onSkip = ^(double seconds, void (^completion)(void)) {
                    Player *strong = weakSelf;
                    if (!strong) {
                        if (completion) completion();
                        return;
                    }
                    [strong.media command:@[@"seek", @(seconds).stringValue, @"relative+exact"]];
                    if (completion) completion();
                };
                [self.media attachPictureLayer:native.layer];
                double pos = [self.media number:@"time-pos" fallback:0];
                double dur = [self.media number:@"duration" fallback:0];
                BOOL paused = [[self.media string:@"pause"] isEqualToString:@"yes"] ||
                              [[self.media string:@"eof-reached"] isEqualToString:@"yes"];
                double rate = [self.media number:@"speed" fallback:1];
                [native updatePosition:pos duration:dur paused:paused rate:rate];
                return;
            }
        }
    }
    self.pictureReturnMode = PictureReturnWindow;
    if (self.standard) {
        self.pictureReturnMode = PictureReturnStandard;
        self.pendingPicture = YES;
        [self.window toggleFullScreen:nil];
        return;
    }
    if (self.edge) {
        self.pictureReturnMode = PictureReturnEdge;
        [self setEdgeFullscreen:NO];
    }
    [self beginPictureInPicture];
}
- (NSRect)pictureFrameOnScreen:(NSScreen *)screen {
    NSRect visible = screen.visibleFrame;
    if (!NSIsEmptyRect(self.pictureLastFrame) && NSContainsRect(visible, self.pictureLastFrame))
        return self.pictureLastFrame;
    double sourceWidth = [self.media number:@"dwidth" fallback:16];
    double sourceHeight = [self.media number:@"dheight" fallback:9];
    double aspect = fmin(3, fmax(0.5, sourceWidth / fmax(1, sourceHeight)));
    CGFloat width = fmax(200, fmin(420, 320 * aspect));
    CGFloat height = fmax(120, fmin(320, width / aspect));
    return NSMakeRect(NSMaxX(visible) - width - 20, NSMinY(visible) + 20, width, height);
}
- (void)beginPictureInPicture {
    NSScreen *screen = self.window.screen ?: NSScreen.mainScreen;
    if (!screen || !self.loaded || self.pictureInPicture) return;
    [self hideSeekPreview];
    [self.videoSettings close];
    [self pointerLeftStage];
    self.pictureRestoreFrame = self.window.frame;
    self.pictureRestoreStyle = self.window.styleMask;
    self.pictureRestoreBehavior = self.window.collectionBehavior;
    self.pictureRestoreMinSize = self.window.minSize;
    self.pictureRestoreLevel = self.window.level;
    self.pictureInPicture = YES;
    self.window.styleMask = NSWindowStyleMaskBorderless | NSWindowStyleMaskResizable;
    self.window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
        NSWindowCollectionBehaviorCanJoinAllApplications | NSWindowCollectionBehaviorFullScreenAuxiliary;
    self.window.level = NSFloatingWindowLevel;
    self.window.minSize = NSMakeSize(200, 120);
    [self.window setFrame:[self pictureFrameOnScreen:screen] display:YES];
    [self.stage updateTrackingAreas];
    [self layout];
    [self activity];
}
- (void)endPictureInPicture {
    self.pictureLastFrame = self.window.frame;
    self.pictureInPicture = NO;
    self.window.styleMask = self.pictureRestoreStyle;
    self.window.collectionBehavior = self.pictureRestoreBehavior;
    self.window.level = self.pictureRestoreLevel;
    self.window.minSize = self.pictureRestoreMinSize;
    self.window.titleVisibility = NSWindowTitleHidden;
    self.window.titlebarAppearsTransparent = YES;
    [self.window setFrame:self.pictureRestoreFrame display:YES];
    [self.stage updateTrackingAreas];
    [self layout];
    [self activity];
}
- (void)setEdgeFullscreen:(BOOL)edge {
    if (self.edge == edge) return;
    if (edge) {
        NSScreen *screen = self.window.screen ?: NSScreen.mainScreen;
        if (!screen) return;
        self.priorFrame = self.window.frame;
        self.priorStyle = self.window.styleMask;
        self.priorBehavior = self.window.collectionBehavior;
        self.priorPresentation = NSApp.presentationOptions;
        self.priorMovable = self.window.isMovable;
        self.priorShadow = self.window.hasShadow;
        self.edge = YES;
        self.window.collectionBehavior = NSWindowCollectionBehaviorFullScreenNone;
        self.window.styleMask = NSWindowStyleMaskBorderless;
        self.window.hasShadow = NO;
        self.window.movable = NO;
        NSApp.presentationOptions = self.priorPresentation | NSApplicationPresentationHideMenuBar | NSApplicationPresentationHideDock;
        [self.window setFrame:screen.frame display:YES];
    } else {
        self.edge = NO;
        NSApp.presentationOptions = self.priorPresentation;
        self.window.styleMask = self.priorStyle;
        self.window.hasShadow = self.priorShadow;
        self.window.collectionBehavior = self.priorBehavior;
        self.window.movable = self.priorMovable;
        self.window.titleVisibility = NSWindowTitleHidden;
        self.window.titlebarAppearsTransparent = YES;
        [self.window setFrame:self.priorFrame display:YES];
    }
    [self layout];
    [self applyFraming];
    [self updateFullscreenSideInset];
    [self pointerMovedInWindowAt:self.window.mouseLocationOutsideOfEventStream];
}
- (void)applicationDidChangeScreenParameters:(NSNotification *)notification {
    [self updateFullscreenSideInset];
    [self refreshVideoOutput];
    if (self.edge) {
        NSScreen *screen = self.window.screen ?: NSScreen.mainScreen;
        if (screen) [self.window setFrame:screen.frame display:YES];
        [self applyFraming];
    }
}
- (void)windowWillEnterFullScreen:(NSNotification *)notification {
    self.transitioning = YES;
    self.priorShadow = self.window.hasShadow;
    self.window.hasShadow = NO;
}
- (void)windowDidEnterFullScreen:(NSNotification *)notification {
    self.transitioning = NO;
    self.standard = YES;
    self.window.hasShadow = NO;
    [self layout];
    [self updateFullscreenSideInset];
    [self pointerMovedInWindowAt:self.window.mouseLocationOutsideOfEventStream];
}
- (void)windowWillExitFullScreen:(NSNotification *)notification {
    self.transitioning = YES;
    [self pointerLeftStage];
}
- (void)windowDidExitFullScreen:(NSNotification *)notification {
    self.transitioning = NO;
    self.standard = NO;
    self.window.hasShadow = self.priorShadow;
    [self layout];
    [self activity];
    if (self.pendingPicture) {
        self.pendingPicture = NO;
        dispatch_async(dispatch_get_main_queue(), ^{ [self beginPictureInPicture]; });
    } else if (self.pendingEdge) {
        self.pendingEdge = NO;
        dispatch_async(dispatch_get_main_queue(), ^{ [self setEdgeFullscreen:YES]; });
    }
}
- (void)windowDidFailToEnterFullScreen:(NSWindow *)window {
    self.transitioning = NO;
    self.standard = NO;
    self.window.hasShadow = self.priorShadow;
    [self layout];
}
- (void)windowDidFailToExitFullScreen:(NSWindow *)window {
    self.transitioning = NO;
    self.pendingEdge = NO;
    self.pendingPicture = NO;
}
- (void)append:(NSMenu *)menu title:(NSString *)title action:(SEL)action key:(NSString *)key
       mods:(NSEventModifierFlags)modifiers target:(id)target {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:key];
    if (key.length) item.keyEquivalentModifierMask = modifiers;
    item.target = target;
    [menu addItem:item];
}
- (NSMenu *)menu:(NSString *)title parent:(NSMenu *)bar {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    [bar addItem:item];
    item.submenu = menu;
    return menu;
}
- (void)buildMenus {
    NSMenu *bar = [[NSMenu alloc] init];
    NSMenu *app = [self menu:@"Framecut" parent:bar];
    NSEventModifierFlags cmd = NSEventModifierFlagCommand;
    [self append:app title:@"About Framecut" action:@selector(orderFrontStandardAboutPanel:) key:@"" mods:0 target:NSApp];
    [app addItem:NSMenuItem.separatorItem];
    [self append:app title:@"Hide Framecut" action:@selector(hide:) key:@"h" mods:cmd target:NSApp];
    [self append:app title:@"Quit Framecut" action:@selector(terminate:) key:@"q" mods:cmd target:NSApp];
    NSMenu *file = [self menu:@"File" parent:bar];
    [self append:file title:@"Open File…" action:@selector(openFile:) key:@"o" mods:cmd target:self];
    [self append:file title:@"Open Link…" action:@selector(openLink:) key:@"l" mods:cmd target:self];
    [file addItem:NSMenuItem.separatorItem];
    [self append:file title:@"Close Window" action:@selector(performClose:) key:@"w" mods:cmd target:nil];
    NSMenu *edit = [self menu:@"Edit" parent:bar];
    [self append:edit title:@"Cut" action:@selector(cut:) key:@"x" mods:cmd target:nil];
    [self append:edit title:@"Copy" action:@selector(copy:) key:@"c" mods:cmd target:nil];
    [self append:edit title:@"Paste" action:@selector(paste:) key:@"v" mods:cmd target:nil];
    [self append:edit title:@"Select All" action:@selector(selectAll:) key:@"a" mods:cmd target:nil];
    NSMenu *playback = [self menu:@"Playback" parent:bar];
    [self append:playback title:@"Play / Pause" action:@selector(togglePlay:) key:@"" mods:0 target:self];
    [self append:playback title:@"Back 10 Seconds" action:@selector(stepBack:) key:@"" mods:0 target:self];
    [self append:playback title:@"Forward 10 Seconds" action:@selector(stepForward:) key:@"" mods:0 target:self];
    [self append:playback title:@"Mute / Unmute" action:@selector(toggleMute:) key:@"m" mods:cmd | NSEventModifierFlagShift target:self];
    [playback addItem:NSMenuItem.separatorItem];
    [self append:playback title:@"Add Subtitle File…" action:@selector(addSubtitle:) key:@"s" mods:cmd | NSEventModifierFlagShift target:self];
    NSMenu *view = [self menu:@"View" parent:bar];
    [self append:view title:@"Hide On-Screen Controls" action:@selector(toggleOnScreenControls:) key:@"h"
              mods:cmd | NSEventModifierFlagShift target:self];
    [self append:view title:@"Picture in Picture" action:@selector(togglePictureInPicture:) key:@"p"
              mods:cmd | NSEventModifierFlagShift target:self];
    [self append:view title:@"Standard Fullscreen" action:@selector(toggleStandard:) key:@"f" mods:cmd | NSEventModifierFlagControl target:self];
    [self append:view title:@"Edge-to-Edge Fullscreen" action:@selector(toggleEdge:) key:@"f" mods:cmd | NSEventModifierFlagShift target:self];
    [view addItem:NSMenuItem.separatorItem];
    [self append:view title:@"Toggle Retro TV Filter" action:@selector(toggleRetroFilter:) key:@"t" mods:cmd | NSEventModifierFlagShift target:self];
    NSMenu *retroMenu = [[NSMenu alloc] initWithTitle:@"Retro TV Filter"];
    for (NSInteger i = 0; i < RetroFilterCount; i++) {
        [retroMenu addItem:[self item:RetroFilterNames[i] action:@selector(selectRetroFilter:) payload:@(i) on:NO]];
    }
    NSMenuItem *retroItem = [[NSMenuItem alloc] initWithTitle:@"Retro TV Filter" action:nil keyEquivalent:@""];
    retroItem.submenu = retroMenu;
    [view addItem:retroItem];
    NSApp.mainMenu = bar;
}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        Player *delegate = [[Player alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
