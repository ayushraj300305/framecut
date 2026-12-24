#import "Media.h"
#import "mpv/render_gl.h"
#import <OpenGL/gl3.h>
#import <dlfcn.h>
#import <stdatomic.h>

#define MPV_FUNCTIONS(X) \
    X(mpv_create) X(mpv_initialize) X(mpv_terminate_destroy) \
    X(mpv_set_option_string) X(mpv_set_property_string) X(mpv_get_property) \
    X(mpv_get_property_string) X(mpv_free) X(mpv_free_node_contents) \
    X(mpv_command_async) X(mpv_command_ret) X(mpv_wait_event) X(mpv_set_wakeup_callback) X(mpv_error_string) \
    X(mpv_render_context_create) X(mpv_render_context_set_update_callback) \
    X(mpv_render_context_update) X(mpv_render_context_render) X(mpv_render_context_free)

#define DECLARE(name) static __typeof__(&name) api_##name;
MPV_FUNCTIONS(DECLARE)
#undef DECLARE

static BOOL LoadEngine(void) {
    if (api_mpv_create) return YES;
    NSArray *paths = @[
        @"/Applications/IINA.app/Contents/Frameworks/libmpv.2.dylib",
        @"/opt/homebrew/lib/libmpv.2.dylib",
        @"/usr/local/lib/libmpv.2.dylib"
    ];
    for (NSString *path in paths) {
        void *library = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        if (!library) continue;
        BOOL complete = YES;
#define LOAD(name) api_##name = (__typeof__(api_##name))dlsym(library, #name); complete &= api_##name != NULL;
        MPV_FUNCTIONS(LOAD)
#undef LOAD
        if (complete) return YES;
        dlclose(library);
        api_mpv_create = NULL;
    }
    return NO;
}

static void *GLSymbol(void *unused, const char *name) {
    static void *framework;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        framework = dlopen("/System/Library/Frameworks/OpenGL.framework/OpenGL", RTLD_LAZY | RTLD_LOCAL);
    });
    return framework ? dlsym(framework, name) : NULL;
}

static BOOL DarkLine(const uint8_t *pixels, int width, int height, int line, BOOL horizontal) {
    int length = horizontal ? width : height;
    int bright = 0;
    for (int i = 0; i < 64; i++) {
        int position = length * (8 + i) / 80;
        int x = horizontal ? position : line;
        int y = horizontal ? line : position;
        const uint8_t *pixel = pixels + ((size_t)y * width + x) * 4;
        if (pixel[0] > 15 || pixel[1] > 15 || pixel[2] > 15) bright++;
        if (bright > 1) return NO;
    }
    return YES;
}

static double BorderScale(const uint8_t *pixels, int width, int height, BOOL horizontal) {
    int length = horizontal ? height : width;
    int limit = length / 4;
    int near = 0, far = 0;
    while (near < limit && DarkLine(pixels, width, height, near, horizontal)) near++;
    while (far < limit && DarkLine(pixels, width, height, length - 1 - far, horizontal)) far++;
    if (near >= limit || far >= limit) return 0;
    if (MIN(near, far) < 2 || abs(near - far) > MAX(4, length / 50)) return 1;
    // Include the transition pixels where video scaling blends the border into the image.
    int trim = MIN(limit, MAX(near, far) + MAX(2, length / 100));
    return (double)length / (length - 2 * trim);
}

static double MeasureBorders(GLint framebuffer, const GLint viewport[4]) {
    int width = viewport[2], height = viewport[3];
    if (width < 32 || height < 32) return 0;
    size_t count = (size_t)width * height * 4;
    uint8_t *pixels = calloc(1, count);
    if (!pixels) return 0;

    GLint previousRead;
    glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &previousRead);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, framebuffer);
    glReadPixels(viewport[0], viewport[1], width, height, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, previousRead);

    double vertical = BorderScale(pixels, width, height, YES);
    double horizontal = BorderScale(pixels, width, height, NO);
    free(pixels);
    return vertical > 0 && horizontal > 0 ? fmax(vertical, horizontal) : 0;
}

@interface VideoLayer : CAOpenGLLayer {
    CGLPixelFormatObj _format;
    CGLContextObj _gl;
    mpv_render_context *_render;
    atomic_bool _pending;
    int _colorDepth;
    void (^_borderMeasurement)(double);
}
- (BOOL)start:(mpv_handle *)player;
- (void)shutdown;
- (void)queueDisplay;
- (void)measureBlackBorders:(void (^)(double))completion;
- (BOOL)supportsHDR;
- (void)useHDRColorSpace:(BOOL)hdr;
@end

static void WakeVideo(void *context) {
    [(__bridge VideoLayer *)context queueDisplay];
}

@implementation VideoLayer
- (BOOL)start:(mpv_handle *)player {
    CGLPixelFormatAttribute highDepth[] = {
        kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,
        kCGLPFAAccelerated, kCGLPFAColorSize, (CGLPixelFormatAttribute)64, kCGLPFAColorFloat, 0
    };
    GLint count = 0;
    if (CGLChoosePixelFormat(highDepth, &_format, &count) == kCGLNoError && _format &&
        CGLCreateContext(_format, NULL, &_gl) == kCGLNoError) {
        _colorDepth = 16;
        self.contentsFormat = kCAContentsFormatRGBA16Float;
    } else {
        if (_format) CGLReleasePixelFormat(_format);
        _format = NULL;
        CGLPixelFormatAttribute standard[] = {
            kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,
            kCGLPFAAccelerated, kCGLPFAColorSize, (CGLPixelFormatAttribute)24, 0
        };
        if (CGLChoosePixelFormat(standard, &_format, &count) != kCGLNoError || !_format ||
            CGLCreateContext(_format, NULL, &_gl) != kCGLNoError) return NO;
        _colorDepth = 8;
    }
    [self useHDRColorSpace:NO];

    CGLContextObj previous = CGLGetCurrentContext();
    CGLSetCurrentContext(_gl);
    mpv_opengl_init_params gl = { .get_proc_address = GLSymbol };
    mpv_render_param parameters[] = {
        {MPV_RENDER_PARAM_API_TYPE, (void *)MPV_RENDER_API_TYPE_OPENGL},
        {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl},
        {0, NULL}
    };
    int result = api_mpv_render_context_create(&_render, player, parameters);
    CGLSetCurrentContext(previous);
    if (result < 0) return NO;

    self.opaque = YES;
    self.asynchronous = NO;
    self.needsDisplayOnBoundsChange = YES;
    self.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
    api_mpv_render_context_set_update_callback(_render, WakeVideo, (__bridge void *)self);
    return YES;
}
- (BOOL)supportsHDR { return _colorDepth == 16; }
- (void)useHDRColorSpace:(BOOL)hdr {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(hdr ? kCGColorSpaceITUR_2100_PQ : kCGColorSpaceSRGB);
    if (!space) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.colorspace = space;
    self.wantsExtendedDynamicRangeContent = hdr;
    [self setNeedsDisplay];
    [CATransaction commit];
    CGColorSpaceRelease(space);
}
- (void)queueDisplay {
    if (atomic_exchange(&_pending, true)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        atomic_store(&self->_pending, false);
        [self setNeedsDisplay];
    });
}
- (void)measureBlackBorders:(void (^)(double))completion {
    CGLLockContext(_gl);
    _borderMeasurement = [completion copy];
    CGLUnlockContext(_gl);
    [self setNeedsDisplay];
}
- (CGLPixelFormatObj)copyCGLPixelFormatForDisplayMask:(uint32_t)mask {
    return CGLRetainPixelFormat(_format);
}
- (CGLContextObj)copyCGLContextForPixelFormat:(CGLPixelFormatObj)format {
    return CGLRetainContext(_gl);
}
- (void)drawInCGLContext:(CGLContextObj)context pixelFormat:(CGLPixelFormatObj)format
          forLayerTime:(CFTimeInterval)time displayTime:(const CVTimeStamp *)stamp {
    CGLLockContext(context);
    CGLSetCurrentContext(context);
    GLint viewport[4], framebuffer;
    glGetIntegerv(GL_VIEWPORT, viewport);
    glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &framebuffer);
    glClearColor(0, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    if (_render && viewport[2] > 0 && viewport[3] > 0) {
        mpv_opengl_fbo target = {framebuffer, viewport[2], viewport[3], 0};
        int flip = 1, block = 0;
        mpv_render_param parameters[] = {
            {MPV_RENDER_PARAM_OPENGL_FBO, &target}, {MPV_RENDER_PARAM_FLIP_Y, &flip},
            {MPV_RENDER_PARAM_DEPTH, &_colorDepth},
            {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {0, NULL}
        };
        api_mpv_render_context_update(_render);
        int status = api_mpv_render_context_render(_render, parameters);
        if (_borderMeasurement) {
            double scale = status >= 0 ? MeasureBorders(framebuffer, viewport) : 0;
            void (^completion)(double) = _borderMeasurement;
            _borderMeasurement = nil;
            dispatch_async(dispatch_get_main_queue(), ^{ completion(scale); });
        }
    }
    [super drawInCGLContext:context pixelFormat:format forLayerTime:time displayTime:stamp];
    CGLUnlockContext(context);
}
- (void)shutdown {
    if (!_render) return;
    CGLLockContext(_gl);
    CGLContextObj previous = CGLGetCurrentContext();
    CGLSetCurrentContext(_gl);
    api_mpv_render_context_set_update_callback(_render, NULL, NULL);
    api_mpv_render_context_free(_render);
    _render = NULL;
    CGLSetCurrentContext(previous);
    CGLUnlockContext(_gl);
}
- (void)dealloc {
    [self shutdown];
    if (_gl) CGLReleaseContext(_gl);
    if (_format) CGLReleasePixelFormat(_format);
}
@end

@interface MediaSurface : NSView
@property (nonatomic, strong) VideoLayer *videoLayer;
@end
@implementation MediaSurface
- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.videoLayer.contentsScale = self.window.backingScaleFactor ?: 1;
    [self.videoLayer setNeedsDisplay];
    [CATransaction commit];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self viewDidChangeBackingProperties];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.videoLayer.frame = self.bounds;
    [CATransaction commit];
}
@end

@interface Media () {
    mpv_handle *_player;
    atomic_bool _pending;
}
@property (nonatomic, strong) MediaSurface *surface;
@property (nonatomic, copy, readwrite) NSString *failure;
@property (nonatomic) BOOL hdrOutput;
- (void)queueEvents;
@end

static void WakeEvents(void *context) {
    [(__bridge Media *)context queueEvents];
}
@implementation Media
- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    _surface = [[MediaSurface alloc] initWithFrame:NSZeroRect];
    _surface.wantsLayer = YES;
    _surface.layer.backgroundColor = NSColor.blackColor.CGColor;
    if (!LoadEngine()) {
        _failure = @"Playback engine unavailable. Framecut uses the libmpv library from IINA in /Applications or a Homebrew installation of mpv.";
        return self;
    }
    _player = api_mpv_create();
    if (!_player) {
        _failure = @"The playback engine could not start.";
        return self;
    }
    api_mpv_set_option_string(_player, "config", "no");
    api_mpv_set_option_string(_player, "vo", "libmpv");
    api_mpv_set_option_string(_player, "hwdec", "videotoolbox-copy");
    api_mpv_set_option_string(_player, "target-trc", "srgb");
    api_mpv_set_option_string(_player, "target-prim", "bt.709");
    api_mpv_set_option_string(_player, "volume-max", "100");
    api_mpv_set_option_string(_player, "keep-open", "yes");
    api_mpv_set_option_string(_player, "osc", "no");
    api_mpv_set_option_string(_player, "load-scripts", "no");
    api_mpv_set_option_string(_player, "tls-verify", "yes");
    api_mpv_set_option_string(_player, "network-timeout", "20");
    for (NSString *path in @[@"/opt/homebrew/bin/yt-dlp", @"/usr/local/bin/yt-dlp",
                             @"/Applications/IINA.app/Contents/MacOS/youtube-dl"]) {
        if ([NSFileManager.defaultManager isExecutableFileAtPath:path]) {
            NSString *option = [@"ytdl_hook-ytdl_path=" stringByAppendingString:path];
            api_mpv_set_option_string(_player, "script-opts", option.UTF8String);
            break;
        }
    }
    if (api_mpv_initialize(_player) < 0) {
        _failure = @"The playback engine could not initialize.";
        [self shutdown];
        return self;
    }
    VideoLayer *video = [[VideoLayer alloc] init];
    if (![video start:_player]) {
        _failure = @"The video renderer could not start on this display.";
        [self shutdown];
        return self;
    }
    _surface.videoLayer = video;
    [_surface.layer addSublayer:video];
    api_mpv_set_wakeup_callback(_player, WakeEvents, (__bridge void *)self);
    return self;
}
- (NSView *)view { return self.surface; }
- (NSString *)updateHDROutput:(BOOL)automatic {
    NSString *gamma = [self string:@"video-params/gamma"];
    BOOL hdrSource = [gamma isEqualToString:@"pq"] || [gamma isEqualToString:@"hlg"];
    BOOL outputHDR = automatic && hdrSource && [self.surface.videoLayer supportsHDR] &&
        self.surface.window.screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.0;
    if (outputHDR != self.hdrOutput) {
        int primaries = [self set:@"target-prim" value:outputHDR ? @"bt.2020" : @"bt.709"];
        int transfer = [self set:@"target-trc" value:outputHDR ? @"pq" : @"srgb"];
        if (outputHDR && (primaries < 0 || transfer < 0)) {
            outputHDR = NO;
            [self set:@"target-prim" value:@"bt.709"];
            [self set:@"target-trc" value:@"srgb"];
        }
        self.hdrOutput = outputHDR;
        [self.surface.videoLayer useHDRColorSpace:outputHDR];
    }
    if (outputHDR) return @"HDR output active";
    return hdrSource ? @"HDR source · tone-mapped to SDR" : @"SDR output";
}
- (void)measureBlackBorders:(void (^)(double))completion {
    if (self.surface.videoLayer) [self.surface.videoLayer measureBlackBorders:completion];
    else completion(0);
}
- (void)queueEvents {
    if (atomic_exchange(&_pending, true)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        atomic_store(&self->_pending, false);
        while (self->_player) {
            mpv_event *event = api_mpv_wait_event(self->_player, 0);
            if (event->event_id == MPV_EVENT_NONE) break;
            if (self.onEvent) self.onEvent(event);
        }
    });
}
- (int)command:(NSArray<NSString *> *)arguments {
    if (!_player) return MPV_ERROR_UNINITIALIZED;
    const char *argv[arguments.count + 1];
    for (NSUInteger i = 0; i < arguments.count; i++) argv[i] = arguments[i].UTF8String;
    argv[arguments.count] = NULL;
    return api_mpv_command_async(_player, 0, argv);
}
- (int)set:(NSString *)name value:(NSString *)value {
    if (!_player) return MPV_ERROR_UNINITIALIZED;
    return api_mpv_set_property_string(_player, name.UTF8String, value.UTF8String);
}
- (double)number:(NSString *)name fallback:(double)fallback {
    double value;
    if (!_player || api_mpv_get_property(_player, name.UTF8String, MPV_FORMAT_DOUBLE, &value) < 0 ||
        !isfinite(value)) return fallback;
    return value;
}
- (NSString *)string:(NSString *)name {
    if (!_player) return nil;
    char *value = api_mpv_get_property_string(_player, name.UTF8String);
    NSString *string = value ? @(value) : nil;
    api_mpv_free(value);
    return string;
}
- (NSArray<NSDictionary *> *)tracks {
    mpv_node node;
    if (!_player || api_mpv_get_property(_player, "track-list", MPV_FORMAT_NODE, &node) < 0) return @[];
    NSMutableArray *tracks = [NSMutableArray array];
    if (node.format == MPV_FORMAT_NODE_ARRAY) {
        mpv_node_list *array = node.u.list;
        for (int i = 0; i < array->num; i++) {
            if (array->values[i].format != MPV_FORMAT_NODE_MAP) continue;
            mpv_node_list *map = array->values[i].u.list;
            NSMutableDictionary *track = [NSMutableDictionary dictionary];
            for (int j = 0; j < map->num; j++) {
                NSString *key = @(map->keys[j]);
                mpv_node value = map->values[j];
                switch (value.format) {
                    case MPV_FORMAT_STRING: track[key] = @(value.u.string); break;
                    case MPV_FORMAT_INT64: track[key] = @(value.u.int64); break;
                    case MPV_FORMAT_FLAG: track[key] = @(value.u.flag != 0); break;
                    default: break;
                }
            }
            [tracks addObject:track];
        }
    }
    api_mpv_free_node_contents(&node);
    return tracks;
}
- (NSString *)errorText:(int)error {
    return api_mpv_error_string ? @(api_mpv_error_string(error)) : @"Playback engine unavailable";
}
- (void)shutdown {
    if (!_player) return;
    api_mpv_set_wakeup_callback(_player, NULL, NULL);
    [self.surface.videoLayer shutdown];
    api_mpv_terminate_destroy(_player);
    _player = NULL;
}
- (void)dealloc { [self shutdown]; }
@end

static mpv_node *PreviewMapValue(mpv_node *map, const char *key) {
    if (map->format != MPV_FORMAT_NODE_MAP) return NULL;
    for (int i = 0; i < map->u.list->num; i++) {
        if (strcmp(map->u.list->keys[i], key) == 0) return &map->u.list->values[i];
    }
    return NULL;
}

static CGImageRef CopyPreviewImage(mpv_handle *player) {
    const char *capture[] = {"screenshot-raw", "video", NULL};
    mpv_node result;
    if (api_mpv_command_ret(player, capture, &result) < 0) return NULL;

    mpv_node *w = PreviewMapValue(&result, "w");
    mpv_node *h = PreviewMapValue(&result, "h");
    mpv_node *stride = PreviewMapValue(&result, "stride");
    mpv_node *format = PreviewMapValue(&result, "format");
    mpv_node *data = PreviewMapValue(&result, "data");
    CGImageRef image = NULL;
    if (w && w->format == MPV_FORMAT_INT64 && h && h->format == MPV_FORMAT_INT64 &&
        stride && stride->format == MPV_FORMAT_INT64 && format && format->format == MPV_FORMAT_STRING &&
        strcmp(format->u.string, "bgr0") == 0 && data && data->format == MPV_FORMAT_BYTE_ARRAY) {
        int64_t width = w->u.int64, height = h->u.int64, rowBytes = stride->u.int64;
        if (width > 0 && width <= 2048 && height > 0 && height <= 2048 &&
            rowBytes >= width * 4 && rowBytes <= 32768 && (uint64_t)(rowBytes * height) <= data->u.ba->size) {
            NSData *pixels = [NSData dataWithBytes:data->u.ba->data length:(NSUInteger)(rowBytes * height)];
            CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
            CGColorSpaceRef color = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            if (provider && color) {
                image = CGImageCreate(width, height, 8, 32, rowBytes, color,
                    kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst, provider, NULL, YES, kCGRenderingIntentDefault);
            }
            if (provider) CGDataProviderRelease(provider);
            if (color) CGColorSpaceRelease(color);
        }
    }
    api_mpv_free_node_contents(&result);
    return image;
}

@implementation SeekPreview {
    dispatch_queue_t _queue;
    mpv_handle *_preview;
    NSString *_location;
    NSString *_videoTrack;
    atomic_bool _closed;
    BOOL _failedToOpen;
}

- (instancetype)initWithLocation:(NSString *)location videoTrack:(NSString *)videoTrack {
    self = [super init];
    if (!self) return nil;
    _location = [location copy];
    _videoTrack = [videoTrack copy];
    dispatch_queue_attr_t attributes = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,
        QOS_CLASS_UTILITY, 0);
    _queue = dispatch_queue_create("local.framecut.seek-preview", attributes);
    return self;
}

- (BOOL)waitForFrameAfterSeek:(BOOL)seeking {
    BOOL sawSeek = !seeking;
    NSTimeInterval limit = NSProcessInfo.processInfo.systemUptime + (seeking ? 2.5 : 6);
    while (!atomic_load(&_closed) && NSProcessInfo.processInfo.systemUptime < limit) {
        mpv_event *event = api_mpv_wait_event(_preview, 0.10);
        if (event->event_id == MPV_EVENT_SEEK) sawSeek = YES;
        if (sawSeek && event->event_id == MPV_EVENT_PLAYBACK_RESTART) return YES;
        if (event->event_id == MPV_EVENT_END_FILE || event->event_id == MPV_EVENT_SHUTDOWN ||
            (event->event_id == MPV_EVENT_COMMAND_REPLY && event->error < 0)) return NO;
    }
    return NO;
}

- (BOOL)openPreview {
    if (!LoadEngine()) return NO;
    _preview = api_mpv_create();
    if (!_preview) return NO;
    const char *options[][2] = {
        {"config", "no"}, {"vo", "null"}, {"aid", "no"}, {"sid", "no"}, {"pause", "yes"},
        {"keep-open", "yes"}, {"load-scripts", "no"}, {"ytdl", "no"}, {"tls-verify", "yes"},
        {"network-timeout", "4"}, {"cache", "no"}, {"vd-lavc-threads", "2"},
        {"hwdec", "videotoolbox-copy"}, {"vf", "lavfi=[scale=320:180:force_original_aspect_ratio=decrease]"}
    };
    for (NSUInteger i = 0; i < sizeof(options) / sizeof(options[0]); i++) {
        api_mpv_set_option_string(_preview, options[i][0], options[i][1]);
    }
    if (_videoTrack.length) api_mpv_set_option_string(_preview, "vid", _videoTrack.UTF8String);
    if (api_mpv_initialize(_preview) < 0) return NO;
    const char *load[] = {"loadfile", _location.UTF8String, NULL};
    return api_mpv_command_async(_preview, 0, load) >= 0 && [self waitForFrameAfterSeek:NO];
}

- (CGImageRef)copyFrameAtPercent:(double)percent {
    if (atomic_load(&_closed) || _failedToOpen) return NULL;
    if (!_preview && ![self openPreview]) {
        _failedToOpen = YES;
        [self destroyPlayer];
        return NULL;
    }
    api_mpv_set_property_string(_preview, "pause", "yes");
    double position;
    if (api_mpv_get_property(_preview, "percent-pos", MPV_FORMAT_DOUBLE, &position) >= 0 &&
        fabs(position - percent) < 0.001) return CopyPreviewImage(_preview);

    // Drain delayed events from a previous request before waiting for this seek.
    while (api_mpv_wait_event(_preview, 0)->event_id != MPV_EVENT_NONE) {}
    NSString *target = @(fmin(99.9, fmax(0, percent))).stringValue;
    const char *seek[] = {"seek", target.UTF8String, "absolute-percent+exact", NULL};
    if (api_mpv_command_async(_preview, 0, seek) < 0 || ![self waitForFrameAfterSeek:YES]) {
        [self destroyPlayer];
        return NULL;
    }
    return CopyPreviewImage(_preview);
}

- (void)deliverFrame:(CGImageRef)frame completion:(void (^)(NSImage *))completion {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSImage *image = frame ? [[NSImage alloc] initWithCGImage:frame size:NSZeroSize] : nil;
        if (frame) CGImageRelease(frame);
        completion(image);
    });
}
- (void)requestPercent:(double)percent completion:(void (^)(NSImage *))completion {
    dispatch_async(_queue, ^{
        CGImageRef frame = [self copyFrameAtPercent:percent];
        if (frame && !atomic_load(&self->_closed)) {
            api_mpv_set_property_string(self->_preview, "pause", "no");
        }
        [self deliverFrame:frame completion:completion];
    });
}

- (void)requestCurrentFrame:(void (^)(NSImage *))completion {
    dispatch_async(_queue, ^{
        CGImageRef frame = NULL;
        if (self->_preview && !atomic_load(&self->_closed)) {
            int ended = 0;
            api_mpv_get_property(self->_preview, "eof-reached", MPV_FORMAT_FLAG, &ended);
            if (!ended) frame = CopyPreviewImage(self->_preview);
        }
        [self deliverFrame:frame completion:completion];
    });
}

- (void)pause {
    dispatch_async(_queue, ^{
        if (self->_preview) api_mpv_set_property_string(self->_preview, "pause", "yes");
    });
}

- (void)destroyPlayer {
    if (!_preview) return;
    api_mpv_terminate_destroy(_preview);
    _preview = NULL;
}
- (void)close {
    if (atomic_exchange(&_closed, true)) return;
    dispatch_async(_queue, ^{ [self destroyPlayer]; });
}
- (void)dealloc { [self destroyPlayer]; }
@end
