#import "Media.h"
#import "mpv/render_gl.h"
#import <OpenGL/gl3.h>
#import <dlfcn.h>
#import <stdatomic.h>

#define MPV_FUNCTIONS(X) \
    X(mpv_create) X(mpv_initialize) X(mpv_terminate_destroy) \
    X(mpv_set_option_string) X(mpv_set_property_string) X(mpv_get_property) \
    X(mpv_get_property_string) X(mpv_free) X(mpv_free_node_contents) \
    X(mpv_command_async) X(mpv_wait_event) X(mpv_set_wakeup_callback) X(mpv_error_string) \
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
    void (^_borderMeasurement)(double);
}
- (BOOL)start:(mpv_handle *)player;
- (void)shutdown;
- (void)queueDisplay;
- (void)measureBlackBorders:(void (^)(double))completion;
@end

static void WakeVideo(void *context) {
    [(__bridge VideoLayer *)context queueDisplay];
}

@implementation VideoLayer
- (BOOL)start:(mpv_handle *)player {
    CGLPixelFormatAttribute attributes[] = {
        kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core,
        kCGLPFAAccelerated, kCGLPFAColorSize, (CGLPixelFormatAttribute)24, 0
    };
    GLint count = 0;
    if (CGLChoosePixelFormat(attributes, &_format, &count) != kCGLNoError || !_format ||
        CGLCreateContext(_format, NULL, &_gl) != kCGLNoError) return NO;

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
