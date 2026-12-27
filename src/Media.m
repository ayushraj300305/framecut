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

static const CFTimeInterval PlaybackRippleDuration = 0.84;

@interface VideoLayer : CAOpenGLLayer {
    CGLPixelFormatObj _format;
    CGLContextObj _gl;
    mpv_render_context *_render;
    atomic_bool _pending;
    int _colorDepth;
    void (^_borderMeasurement)(double);
    NSInteger _retroFilter;
    double _retroIntensity;
    GLuint _fbo;
    GLuint _fboTex;
    GLint _fboWidth;
    GLint _fboHeight;
    GLuint _vao;
    GLuint _shader;
    GLint _uTex;
    GLint _uResolution;
    GLint _uTime;
    GLint _uMode;
    GLint _uIntensity;
    GLint _uRipplePhase;
    GLint _uRippleOrigin;
    CFTimeInterval _rippleStart;
    CGPoint _rippleOrigin;
    CFTimeInterval _startTime;
    __weak AVSampleBufferDisplayLayer *_pipLayer;
    CVPixelBufferPoolRef _pipPool;
    GLuint _pipFbo;
    GLuint _pipRbo;
    int _pipWidth;
    int _pipHeight;
    uint8_t *_pipScratch;
    size_t _pipScratchSize;
}
- (BOOL)start:(mpv_handle *)player;
- (void)shutdown;
- (void)queueDisplay;
- (void)measureBlackBorders:(void (^)(double))completion;
- (BOOL)supportsHDR;
- (void)useHDRColorSpace:(BOOL)hdr;
- (void)setRetroFilter:(NSInteger)filter;
- (void)setRetroIntensity:(double)intensity;
- (void)setPictureLayer:(AVSampleBufferDisplayLayer *)layer;
- (void)setRippleStart:(CFTimeInterval)start origin:(CGPoint)origin;
@end

static const char *VideoVertexShader =
    "#version 150 core\n"
    "out vec2 vUV;\n"
    "void main() {\n"
    "    vec2 pos = vec2((gl_VertexID == 1) ? 3.0 : -1.0, (gl_VertexID == 2) ? 3.0 : -1.0);\n"
    "    vUV = pos * 0.5 + 0.5;\n"
    "    gl_Position = vec4(pos, 0.0, 1.0);\n"
    "}\n";

static const char *VideoFragmentShader =
    "#version 150 core\n"
    "in vec2 vUV;\n"
    "out vec4 fragColor;\n"
    "uniform sampler2D uTex;\n"
    "uniform vec2 uResolution;\n"
    "uniform float uTime;\n"
    "uniform int uMode;\n"
    "uniform float uIntensity;\n"
    "uniform float uRipplePhase;\n"
    "uniform vec2 uRippleOrigin;\n"
    "float bell(float distance, float width) {\n"
    "    float x = distance / width;\n"
    "    return exp(-x * x);\n"
    "}\n"
    "vec2 glassRefraction(vec2 uv, out vec2 lighting) {\n"
    "    lighting = vec2(0.0);\n"
    "    if (uRipplePhase < 0.0) return uv;\n"
    "\n"
    "    // Use the short screen dimension as the unit so the wave stays circular.\n"
    "    vec2 aspect = uResolution / min(uResolution.x, uResolution.y);\n"
    "    vec2 offset = (uv - uRippleOrigin) * aspect;\n"
    "    float radius = length(offset);\n"
    "    vec2 direction = offset / max(radius, 0.001);\n"
    "    float span = length(max(uRippleOrigin, 1.0 - uRippleOrigin) * aspect);\n"
    "    float phase = uRipplePhase;\n"
    "    float distance = radius - mix(0.0, span + 0.29, phase);\n"
    "    float strength = smoothstep(0.0, 0.10, phase) * (1.0 - smoothstep(0.68, 1.0, phase));\n"
    "    strength *= smoothstep(0.0, 0.075, radius);\n"
    "\n"
    "    // A rounded leading ridge and a broader trough give the wave a lens profile.\n"
    "    float ridge = bell(distance, mix(0.042, 0.070, phase));\n"
    "    float trough = bell(distance + 0.085, mix(0.072, 0.120, phase));\n"
    "    float echo = bell(distance + 0.195, 0.075);\n"
    "    float bend = (ridge - 0.81 * trough + 0.24 * echo) * 0.083 * strength;\n"
    "    vec2 sampleUV = uv + direction * bend / aspect;\n"
    "\n"
    "    float facing = dot(direction, vec2(-0.45, 0.893));\n"
    "    float rim = bell(distance - 0.026, 0.027);\n"
    "    lighting.x = strength * (rim * (0.065 + 0.060 * max(facing, 0.0)) + 0.034 * ridge);\n"
    "    lighting.y = strength * (0.105 * trough + 0.035 * rim * max(-facing, 0.0));\n"
    "\n"
    "    // Reflect samples at the boundary rather than stretching the last row of pixels.\n"
    "    return 1.0 - abs(1.0 - mod(sampleUV, 2.0));\n"
    "}\n"
    "vec3 glassLighting(vec3 color, vec2 lighting) {\n"
    "    return color * (1.0 - lighting.y) + max(vec3(1.0) - color, vec3(0.0)) * lighting.x;\n"
    "}\n"
    "float hash(vec2 p) {\n"
    "    p = fract(p * vec2(123.34, 456.21));\n"
    "    p += dot(p, p + 45.32);\n"
    "    return fract(p.x * p.y);\n"
    "}\n"
    "vec2 barrel(vec2 uv, float amount) {\n"
    "    vec2 c = uv * 2.0 - 1.0;\n"
    "    float r2 = dot(c, c);\n"
    "    c *= 1.0 + amount * r2;\n"
    "    return c * 0.5 + 0.5;\n"
    "}\n"
    "float cornerMask(vec2 uv, float radius, float feather) {\n"
    "    vec2 q = abs(uv * 2.0 - 1.0) - (1.0 - radius);\n"
    "    float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;\n"
    "    return 1.0 - smoothstep(-feather, feather, d);\n"
    "}\n"
    "vec3 sampleBloom(vec2 uv, vec2 texel, float spread) {\n"
    "    vec3 acc = vec3(0.0);\n"
    "    acc += texture(uTex, uv + vec2(-spread, 0.0) * texel).rgb;\n"
    "    acc += texture(uTex, uv + vec2( spread, 0.0) * texel).rgb;\n"
    "    acc += texture(uTex, uv + vec2(0.0, -spread) * texel).rgb;\n"
    "    acc += texture(uTex, uv + vec2(0.0,  spread) * texel).rgb;\n"
    "    acc += texture(uTex, uv + vec2(-spread, -spread) * texel * 0.7).rgb;\n"
    "    acc += texture(uTex, uv + vec2( spread, -spread) * texel * 0.7).rgb;\n"
    "    acc += texture(uTex, uv + vec2(-spread,  spread) * texel * 0.7).rgb;\n"
    "    acc += texture(uTex, uv + vec2( spread,  spread) * texel * 0.7).rgb;\n"
    "    return acc * 0.125;\n"
    "}\n"
    "void main() {\n"
    "    vec2 lighting;\n"
    "    vec2 sampleUV = glassRefraction(vUV, lighting);\n"
    "    float k = clamp(uIntensity, 0.0, 1.0);\n"
    "    if (uMode == 0 || k <= 0.001) {\n"
    "        fragColor = vec4(glassLighting(texture(uTex, sampleUV).rgb, lighting), 1.0);\n"
    "        return;\n"
    "    }\n"
    "    vec2 texel = 1.0 / max(uResolution, vec2(1.0));\n"
    "    float curve = 0.06, radius = 0.08, ca = 0.0018, scanDensity = 240.0;\n"
    "    float scanStrength = 0.24, maskStrength = 0.14, maskScale = 3.0;\n"
    "    float grainAmt = 0.03, vigStrength = 0.28, bloomAmt = 0.14;\n"
    "    float flickerAmt = 0.012, gain = 1.12;\n"
    "    if (uMode == 1) {\n"
    "        curve = 0.10; radius = 0.11; ca = 0.0024;\n"
    "        scanDensity = 240.0; scanStrength = 0.30; maskStrength = 0.18;\n"
    "        grainAmt = 0.04; vigStrength = 0.38; bloomAmt = 0.18; flickerAmt = 0.018; gain = 1.18;\n"
    "    } else if (uMode == 2) {\n"
    "        curve = 0.05; radius = 0.07; ca = 0.0038;\n"
    "        scanDensity = 220.0; scanStrength = 0.20; maskStrength = 0.08;\n"
    "        grainAmt = 0.055; vigStrength = 0.26; bloomAmt = 0.22; flickerAmt = 0.022; gain = 1.10;\n"
    "    } else if (uMode == 3) {\n"
    "        curve = 0.018; radius = 0.028; ca = 0.0009;\n"
    "        scanDensity = 360.0; scanStrength = 0.16; maskStrength = 0.20; maskScale = 2.0;\n"
    "        grainAmt = 0.012; vigStrength = 0.16; bloomAmt = 0.10; flickerAmt = 0.005; gain = 1.14;\n"
    "    } else if (uMode == 4) {\n"
    "        curve = 0.065; radius = 0.085; ca = 0.0020;\n"
    "        scanDensity = 270.0; scanStrength = 0.24; maskStrength = 0.16; maskScale = 2.5;\n"
    "        grainAmt = 0.024; vigStrength = 0.24; bloomAmt = 0.28; flickerAmt = 0.010; gain = 1.16;\n"
    "    } else if (uMode == 5) {\n"
    "        curve = 0.045; radius = 0.06; ca = 0.0012;\n"
    "        scanDensity = 240.0; scanStrength = 0.42; maskStrength = 0.26; maskScale = 3.0;\n"
    "        grainAmt = 0.010; vigStrength = 0.22; bloomAmt = 0.20; flickerAmt = 0.008; gain = 1.32;\n"
    "    } else if (uMode == 6) {\n"
    "        curve = 0.135; radius = 0.14; ca = 0.0008;\n"
    "        scanDensity = 200.0; scanStrength = 0.34; maskStrength = 0.06;\n"
    "        grainAmt = 0.075; vigStrength = 0.52; bloomAmt = 0.20; flickerAmt = 0.030; gain = 1.15;\n"
    "    } else if (uMode == 7) {\n"
    "        curve = 0.105; radius = 0.11; ca = 0.0016;\n"
    "        scanDensity = 260.0; scanStrength = 0.36; maskStrength = 0.12;\n"
    "        grainAmt = 0.032; vigStrength = 0.42; bloomAmt = 0.30; flickerAmt = 0.020; gain = 1.24;\n"
    "    } else if (uMode == 8) {\n"
    "        curve = 0.048; radius = 0.072; ca = 0.0014;\n"
    "        scanDensity = 290.0; scanStrength = 0.22; maskStrength = 0.11; maskScale = 2.5;\n"
    "        grainAmt = 0.020; vigStrength = 0.30; bloomAmt = 0.34; flickerAmt = 0.008; gain = 1.15;\n"
    "    } else if (uMode == 9) {\n"
    "        curve = 0.0; radius = 0.02; ca = 0.0006;\n"
    "        scanDensity = 0.0; scanStrength = 0.0; maskStrength = 0.0;\n"
    "        grainAmt = 0.046; vigStrength = 0.28; bloomAmt = 0.24; flickerAmt = 0.012; gain = 1.06;\n"
    "    } else if (uMode == 10) {\n"
    "        curve = 0.0; radius = 0.03; ca = 0.0015;\n"
    "        scanDensity = 0.0; scanStrength = 0.0; maskStrength = 0.0;\n"
    "        grainAmt = 0.085; vigStrength = 0.50; bloomAmt = 0.18; flickerAmt = 0.026; gain = 1.08;\n"
    "    } else if (uMode == 11) {\n"
    "        curve = 0.068; radius = 0.085; ca = 0.0028;\n"
    "        scanDensity = 250.0; scanStrength = 0.28; maskStrength = 0.18; maskScale = 2.8;\n"
    "        grainAmt = 0.022; vigStrength = 0.34; bloomAmt = 0.36; flickerAmt = 0.012; gain = 1.18;\n"
    "    } else if (uMode == 12) {\n"
    "        curve = 0.105; radius = 0.11; ca = 0.0014;\n"
    "        scanDensity = 260.0; scanStrength = 0.38; maskStrength = 0.12;\n"
    "        grainAmt = 0.030; vigStrength = 0.42; bloomAmt = 0.30; flickerAmt = 0.020; gain = 1.24;\n"
    "    } else if (uMode == 13) {\n"
    "        curve = 0.022; radius = 0.12; ca = 0.0012;\n"
    "        scanDensity = 0.0; scanStrength = 0.0; maskStrength = 0.0;\n"
    "        grainAmt = 0.068; vigStrength = 0.46; bloomAmt = 0.26; flickerAmt = 0.028; gain = 1.08;\n"
    "    } else if (uMode == 14) {\n"
    "        curve = 0.028; radius = 0.042; ca = 0.0013;\n"
    "        scanDensity = 320.0; scanStrength = 0.19; maskStrength = 0.17; maskScale = 2.0;\n"
    "        grainAmt = 0.018; vigStrength = 0.20; bloomAmt = 0.26; flickerAmt = 0.007; gain = 1.15;\n"
    "    }\n"
    "    vec3 clean = texture(uTex, sampleUV).rgb;\n"
    "    vec2 uv = barrel(sampleUV, curve * k);\n"
    "    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {\n"
    "        fragColor = vec4(0.0, 0.0, 0.0, 1.0); return;\n"
    "    }\n"
    "    float bezel = mix(1.0, cornerMask(uv, radius, 0.010), k);\n"
    "    float tracking = 0.0;\n"
    "    float band = 0.0;\n"
    "    if (uMode == 2) {\n"
    "        float jitter = (hash(vec2(floor(uv.y * 120.0), floor(uTime * 18.0))) - 0.5) * 0.0022 * k;\n"
    "        float rollY = fract(uTime * 0.11);\n"
    "        band = smoothstep(0.055, 0.0, abs(uv.y - rollY));\n"
    "        tracking = jitter + band * 0.007 * sin(uTime * 42.0 + uv.y * 180.0) * k;\n"
    "    } else if (uMode == 10 || uMode == 13) {\n"
    "        tracking = (hash(vec2(floor(uTime * 12.0), 7.3)) - 0.5) * 0.0018 * k;\n"
    "    }\n"
    "    vec2 suv = clamp(vec2(uv.x + tracking, uv.y), 0.0, 1.0);\n"
    "    vec2 fromCenter = suv - 0.5;\n"
    "    vec2 caShift = fromCenter * (ca * 2.4 * k) + vec2(ca * 0.5 * k, 0.0);\n"
    "    vec3 col;\n"
    "    col.r = texture(uTex, clamp(suv + caShift, 0.0, 1.0)).r;\n"
    "    col.g = texture(uTex, suv).g;\n"
    "    col.b = texture(uTex, clamp(suv - caShift, 0.0, 1.0)).b;\n"
    "    if (uMode == 2) {\n"
    "        vec3 smear = texture(uTex, clamp(suv - vec2(0.006 * k, 0.0), 0.0, 1.0)).rgb;\n"
    "        col.r = mix(col.r, max(col.r, smear.r * 0.92), 0.45 * k);\n"
    "        col.b = mix(col.b, smear.b, 0.35 * k);\n"
    "    } else if (uMode == 14) {\n"
    "        vec3 sl = texture(uTex, clamp(suv - vec2(0.0018 * k, 0.0), 0.0, 1.0)).rgb;\n"
    "        vec3 sr = texture(uTex, clamp(suv + vec2(0.0018 * k, 0.0), 0.0, 1.0)).rgb;\n"
    "        col.r = mix(col.r, (sl.r + sr.r) * 0.5, 0.34 * k);\n"
    "        col.b = mix(col.b, (sl.b + sr.b) * 0.5, 0.34 * k);\n"
    "    }\n"
    "    vec3 bloom = sampleBloom(suv, texel, (uMode == 4 || uMode == 7 || uMode == 8 || uMode == 11 || uMode == 12) ? 4.8 : 3.0);\n"
    "    col = mix(col, max(col, bloom * 1.06) + bloom * 0.16, bloomAmt * k);\n"
    "    if (uMode == 1) {\n"
    "        col = col * vec3(1.06, 1.00, 0.88) + vec3(0.020, 0.014, 0.008) * k;\n"
    "    } else if (uMode == 2) {\n"
    "        col = mix(col, vec3(dot(col, vec3(0.299, 0.587, 0.114))), 0.14 * k);\n"
    "        col = col * vec3(1.03, 0.98, 1.02) + vec3(0.028, 0.018, 0.030) * k;\n"
    "    } else if (uMode == 3) {\n"
    "        col = pow(max(col, vec3(0.0)), vec3(1.05));\n"
    "        col = col * vec3(0.97, 1.00, 1.05);\n"
    "    } else if (uMode == 4) {\n"
    "        float lum = dot(col, vec3(0.299, 0.587, 0.114));\n"
    "        col = mix(vec3(lum), col, 1.0 + 0.22 * k);\n"
    "        col = col * vec3(1.08, 0.99, 1.04) + vec3(0.008, 0.012, 0.024) * k;\n"
    "    } else if (uMode == 5) {\n"
    "        float lum = dot(col, vec3(0.299, 0.587, 0.114));\n"
    "        col = mix(vec3(lum), col, 1.0 + 0.30 * k);\n"
    "        col = pow(max(col, vec3(0.0)), vec3(1.08));\n"
    "    } else if (uMode == 6) {\n"
    "        float lum = dot(col, vec3(0.299, 0.587, 0.114));\n"
    "        lum = clamp(pow(max(lum, 0.0), 0.95) * 1.08 + 0.02, 0.0, 1.0);\n"
    "        col = lum * vec3(1.04, 0.99, 0.90);\n"
    "    } else if (uMode == 7) {\n"
    "        float lum = dot(col, vec3(0.299, 0.587, 0.114));\n"
    "        lum = clamp(pow(max(lum, 0.0), 0.90) * 1.15, 0.0, 1.0);\n"
    "        col = vec3(lum * 0.14, lum * 1.05, lum * 0.34);\n"
    "    } else if (uMode == 8) {\n"
    "        float lum = dot(col, vec3(0.299, 0.587, 0.114));\n"
    "        col = mix(vec3(lum), col, 1.0 + 0.18 * k);\n"
    "        col = mix(col + vec3(0.014, 0.012, 0.042) * k, col * vec3(1.04, 0.98, 1.08), lum);\n"
    "    } else if (uMode == 9) {\n"
    "        float lum = dot(col, vec3(0.299, 0.587, 0.114));\n"
    "        col = mix(vec3(lum), col, 0.92);\n"
    "        col = col * vec3(1.07, 1.01, 0.87) + vec3(0.024, 0.016, 0.008) * k;\n"
    "        col = pow(max(col, vec3(0.0)), vec3(1.06));\n"
    "    } else if (uMode == 10) {\n"
    "        float lum = dot(col, vec3(0.299, 0.587, 0.114));\n"
    "        col = mix(vec3(lum), col, 0.86);\n"
    "        col = pow(max(col, vec3(0.0)), vec3(1.18)) * vec3(1.10, 0.96, 0.78) + vec3(0.028, 0.018, 0.004) * k;\n"
    "    } else if (uMode == 11) {\n"
    "        float lum = dot(col, vec3(0.299, 0.587, 0.114));\n"
    "        vec3 shadows = col * vec3(0.76, 1.06, 1.24);\n"
    "        vec3 highs = col * vec3(1.22, 0.86, 1.18);\n"
    "        col = mix(shadows, highs, smoothstep(0.25, 0.78, lum));\n"
    "    } else if (uMode == 12) {\n"
    "        float lum = dot(col, vec3(0.299, 0.587, 0.114));\n"
    "        lum = clamp(pow(max(lum, 0.0), 0.90) * 1.15, 0.0, 1.0);\n"
    "        col = vec3(lum * 1.10, lum * 0.68, lum * 0.14);\n"
    "    } else if (uMode == 13) {\n"
    "        float lum = dot(col, vec3(0.299, 0.587, 0.114));\n"
    "        col = mix(vec3(lum), col, 0.84);\n"
    "        col = col * vec3(1.10, 1.00, 0.80) + vec3(0.042, 0.028, 0.012) * k;\n"
    "    } else if (uMode == 14) {\n"
    "        float lum = dot(col, vec3(0.299, 0.587, 0.114));\n"
    "        col = mix(vec3(lum), col, 1.0 + 0.16 * k);\n"
    "        col = pow(max(col, vec3(0.0)), vec3(1.04)) * vec3(1.03, 1.00, 1.06) + vec3(0.016, 0.014, 0.022) * k;\n"
    "    }\n"
    "    float scan = sin(uv.y * scanDensity * 3.14159265 * 2.0);\n"
    "    col *= 1.0 - (0.5 - 0.5 * scan) * scanStrength * k;\n"
    "    float triad = mod(gl_FragCoord.x / maskScale, 3.0);\n"
    "    vec3 mask = vec3(1.0);\n"
    "    if (triad < 1.0) mask = vec3(1.0 + maskStrength, 1.0 - maskStrength * 0.6, 1.0 - maskStrength * 0.6);\n"
    "    else if (triad < 2.0) mask = vec3(1.0 - maskStrength * 0.6, 1.0 + maskStrength, 1.0 - maskStrength * 0.6);\n"
    "    else mask = vec3(1.0 - maskStrength * 0.6, 1.0 - maskStrength * 0.6, 1.0 + maskStrength);\n"
    "    col *= mix(vec3(1.0), mask, k);\n"
    "    float n = hash(gl_FragCoord.xy + vec2(fract(uTime) * 417.0, fract(uTime * 1.73) * 293.0)) - 0.5;\n"
    "    col += n * (grainAmt + band * 0.09) * k;\n"
    "    col *= (1.0 + sin(uTime * 59.0) * flickerAmt * k) * mix(1.0, gain, k);\n"
    "    vec2 vd = uv - 0.5;\n"
    "    col *= clamp(1.0 - dot(vd, vd) * vigStrength * 2.2 * k, 0.15, 1.0) * bezel;\n"
    "    fragColor = vec4(clamp(glassLighting(col, lighting), 0.0, 1.0), 1.0);\n"
    "}\n";

static GLuint CompileShader(GLenum type, const char *source) {
    GLuint shader = glCreateShader(type);
    glShaderSource(shader, 1, &source, NULL);
    glCompileShader(shader);
    GLint ok = 0;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    if (!ok) { glDeleteShader(shader); return 0; }
    return shader;
}

static void WakeVideo(void *context) {
    [(__bridge VideoLayer *)context queueDisplay];
}

@implementation VideoLayer
- (void)setupShader {
    if (_shader) return;
    GLuint vs = CompileShader(GL_VERTEX_SHADER, VideoVertexShader);
    GLuint fs = CompileShader(GL_FRAGMENT_SHADER, VideoFragmentShader);
    if (!vs || !fs) {
        if (vs) glDeleteShader(vs);
        if (fs) glDeleteShader(fs);
        return;
    }
    GLuint program = glCreateProgram();
    glAttachShader(program, vs);
    glAttachShader(program, fs);
    glLinkProgram(program);
    glDeleteShader(vs);
    glDeleteShader(fs);
    GLint ok = 0;
    glGetProgramiv(program, GL_LINK_STATUS, &ok);
    if (!ok) { glDeleteProgram(program); return; }
    _shader = program;
    _uTex = glGetUniformLocation(_shader, "uTex");
    _uResolution = glGetUniformLocation(_shader, "uResolution");
    _uTime = glGetUniformLocation(_shader, "uTime");
    _uMode = glGetUniformLocation(_shader, "uMode");
    _uIntensity = glGetUniformLocation(_shader, "uIntensity");
    _uRipplePhase = glGetUniformLocation(_shader, "uRipplePhase");
    _uRippleOrigin = glGetUniformLocation(_shader, "uRippleOrigin");
    glGenVertexArrays(1, &_vao);
}
- (BOOL)ensureFBOForWidth:(GLint)width height:(GLint)height {
    if (_fbo && _fboWidth == width && _fboHeight == height) return YES;
    if (_fbo) { glDeleteFramebuffers(1, &_fbo); _fbo = 0; }
    if (_fboTex) { glDeleteTextures(1, &_fboTex); _fboTex = 0; }
    glGenTextures(1, &_fboTex);
    glBindTexture(GL_TEXTURE_2D, _fboTex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    GLint internalFormat = (_colorDepth == 16) ? GL_RGBA16F : GL_RGBA8;
    glTexImage2D(GL_TEXTURE_2D, 0, internalFormat, width, height, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    glGenFramebuffers(1, &_fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, _fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, _fboTex, 0);
    GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    glBindTexture(GL_TEXTURE_2D, 0);
    if (status != GL_FRAMEBUFFER_COMPLETE) {
        glDeleteFramebuffers(1, &_fbo); _fbo = 0;
        glDeleteTextures(1, &_fboTex); _fboTex = 0;
        return NO;
    }
    _fboWidth = width;
    _fboHeight = height;
    return YES;
}
- (void)setRetroFilter:(NSInteger)filter {
    _retroFilter = filter;
    [self setNeedsDisplay];
}
- (void)setRetroIntensity:(double)intensity {
    _retroIntensity = fmax(0.0, fmin(1.0, intensity));
    [self setNeedsDisplay];
}
- (void)setRippleStart:(CFTimeInterval)start origin:(CGPoint)origin {
    CGLLockContext(_gl);
    _rippleStart = start;
    _rippleOrigin = origin;
    CGLUnlockContext(_gl);
    [self setNeedsDisplay];
}
- (void)setPictureLayer:(AVSampleBufferDisplayLayer *)layer {
    _pipLayer = layer;
    if (layer) [self setNeedsDisplay];
}
- (void)pushFrameToPiPFromFramebuffer:(GLint)framebuffer viewport:(const GLint[4])viewport {
    AVSampleBufferDisplayLayer *layer = _pipLayer;
    if (!layer) return;
    int srcW = viewport[2], srcH = viewport[3];
    if (srcW < 16 || srcH < 16) return;

    // Cap PiP readback size while preserving exact aspect ratio (even dimensions).
    int pipW = srcW, pipH = srcH;
    const int maxW = 960;
    if (pipW > maxW) {
        pipH = MAX(16, (int)lround((double)srcH * maxW / srcW));
        pipW = maxW;
    }
    pipW &= ~1;
    pipH &= ~1;
    if (pipW < 16 || pipH < 16) return;

    if (!_pipFbo || !_pipRbo || !_pipPool || _pipWidth != pipW || _pipHeight != pipH) {
        if (_pipFbo) { glDeleteFramebuffers(1, &_pipFbo); _pipFbo = 0; }
        if (_pipRbo) { glDeleteRenderbuffers(1, &_pipRbo); _pipRbo = 0; }
        if (_pipPool) { CVPixelBufferPoolRelease(_pipPool); _pipPool = NULL; }

        glGenFramebuffers(1, &_pipFbo);
        glGenRenderbuffers(1, &_pipRbo);
        glBindRenderbuffer(GL_RENDERBUFFER, _pipRbo);
        glRenderbufferStorage(GL_RENDERBUFFER, GL_RGBA8, pipW, pipH);
        GLint prevDraw = 0;
        glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &prevDraw);
        glBindFramebuffer(GL_DRAW_FRAMEBUFFER, _pipFbo);
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, _pipRbo);
        GLenum fbStatus = glCheckFramebufferStatus(GL_FRAMEBUFFER);
        glBindFramebuffer(GL_DRAW_FRAMEBUFFER, prevDraw);
        glBindRenderbuffer(GL_RENDERBUFFER, 0);
        if (fbStatus != GL_FRAMEBUFFER_COMPLETE) {
            glDeleteFramebuffers(1, &_pipFbo); _pipFbo = 0;
            glDeleteRenderbuffers(1, &_pipRbo); _pipRbo = 0;
            return;
        }

        NSDictionary *poolAttrs = @{
            (id)kCVPixelBufferPoolMinimumBufferCountKey: @3
        };
        NSDictionary *bufAttrs = @{
            (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            (id)kCVPixelBufferWidthKey: @(pipW),
            (id)kCVPixelBufferHeightKey: @(pipH),
            (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
            (id)kCVPixelBufferMetalCompatibilityKey: @YES,
            (id)kCVPixelBufferCGImageCompatibilityKey: @YES,
            (id)kCVPixelBufferCGBitmapContextCompatibilityKey: @YES
        };
        if (CVPixelBufferPoolCreate(kCFAllocatorDefault,
                                    (__bridge CFDictionaryRef)poolAttrs,
                                    (__bridge CFDictionaryRef)bufAttrs,
                                    &_pipPool) != kCVReturnSuccess) {
            _pipPool = NULL;
            return;
        }
        _pipWidth = pipW;
        _pipHeight = pipH;
    }

    size_t rowBytes = (size_t)pipW * 4;
    size_t total = rowBytes * (size_t)pipH;
    if (_pipScratchSize < total) {
        free(_pipScratch);
        _pipScratch = malloc(total);
        _pipScratchSize = _pipScratch ? total : 0;
    }
    if (!_pipScratch) return;

    GLint prevRead = 0, prevDraw = 0, prevPackBuf = 0;
    GLint prevAlign = 4, prevRowLen = 0, prevSkipPix = 0, prevSkipRows = 0, prevSwap = 0;
    glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &prevRead);
    glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &prevDraw);
    glGetIntegerv(GL_PIXEL_PACK_BUFFER_BINDING, &prevPackBuf);
    glGetIntegerv(GL_PACK_ALIGNMENT, &prevAlign);
    glGetIntegerv(GL_PACK_ROW_LENGTH, &prevRowLen);
    glGetIntegerv(GL_PACK_SKIP_PIXELS, &prevSkipPix);
    glGetIntegerv(GL_PACK_SKIP_ROWS, &prevSkipRows);
    glGetIntegerv(GL_PACK_SWAP_BYTES, &prevSwap);

    GLboolean prevScissor = glIsEnabled(GL_SCISSOR_TEST);
    GLboolean prevColorMask[4] = {GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE};
    glGetBooleanv(GL_COLOR_WRITEMASK, prevColorMask);
    glDisable(GL_SCISSOR_TEST);
    glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);

    // Blit into our dedicated RGBA8 renderbuffer (converts 16F -> 8-bit cleanly on GPU).
    glBindFramebuffer(GL_READ_FRAMEBUFFER, framebuffer);
    glReadBuffer(framebuffer == 0 ? GL_BACK : GL_COLOR_ATTACHMENT0);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, _pipFbo);
    glDrawBuffer(GL_COLOR_ATTACHMENT0);
    glBlitFramebuffer(viewport[0], viewport[1], viewport[0] + srcW, viewport[1] + srcH,
                      0, 0, pipW, pipH, GL_COLOR_BUFFER_BIT, GL_LINEAR);

    glColorMask(prevColorMask[0], prevColorMask[1], prevColorMask[2], prevColorMask[3]);
    if (prevScissor) glEnable(GL_SCISSOR_TEST);

    // Reset all pixel-pack state before glReadPixels so mpv state never shifts rows/columns.
    glBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
    glPixelStorei(GL_PACK_ALIGNMENT, 1);
    glPixelStorei(GL_PACK_ROW_LENGTH, 0);
    glPixelStorei(GL_PACK_SKIP_PIXELS, 0);
    glPixelStorei(GL_PACK_SKIP_ROWS, 0);
    glPixelStorei(GL_PACK_SWAP_BYTES, 0);

    glBindFramebuffer(GL_READ_FRAMEBUFFER, _pipFbo);
    glReadBuffer(GL_COLOR_ATTACHMENT0);
    glReadPixels(0, 0, pipW, pipH, GL_BGRA, GL_UNSIGNED_BYTE, _pipScratch);

    glPixelStorei(GL_PACK_ALIGNMENT, prevAlign);
    glPixelStorei(GL_PACK_ROW_LENGTH, prevRowLen);
    glPixelStorei(GL_PACK_SKIP_PIXELS, prevSkipPix);
    glPixelStorei(GL_PACK_SKIP_ROWS, prevSkipRows);
    glPixelStorei(GL_PACK_SWAP_BYTES, prevSwap);
    glBindBuffer(GL_PIXEL_PACK_BUFFER, prevPackBuf);
    glBindFramebuffer(GL_READ_FRAMEBUFFER, prevRead);
    glBindFramebuffer(GL_DRAW_FRAMEBUFFER, prevDraw);

    CVPixelBufferRef pixelBuffer = NULL;
    if (CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, _pipPool, &pixelBuffer) != kCVReturnSuccess || !pixelBuffer) return;
    if (CVPixelBufferLockBaseAddress(pixelBuffer, 0) != kCVReturnSuccess) {
        CVPixelBufferRelease(pixelBuffer);
        return;
    }
    uint8_t *dst = CVPixelBufferGetBaseAddress(pixelBuffer);
    size_t dstStride = CVPixelBufferGetBytesPerRow(pixelBuffer);
    for (int y = 0; y < pipH; y++) {
        const uint8_t *srcRow = _pipScratch + (size_t)(pipH - 1 - y) * rowBytes;
        memcpy(dst + (size_t)y * dstStride, srcRow, rowBytes);
    }
    CVPixelBufferUnlockBaseAddress(pixelBuffer, 0);

    CMVideoFormatDescriptionRef format = NULL;
    if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pixelBuffer, &format) != noErr || !format) {
        CVPixelBufferRelease(pixelBuffer);
        return;
    }
    CMTime pts = layer.controlTimebase ? CMTimebaseGetTime(layer.controlTimebase) : CMClockGetTime(CMClockGetHostTimeClock());
    if (!CMTIME_IS_VALID(pts)) pts = CMClockGetTime(CMClockGetHostTimeClock());
    CMSampleTimingInfo timing = { kCMTimeInvalid, pts, kCMTimeInvalid };
    CMSampleBufferRef sample = NULL;
    OSStatus status = CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, pixelBuffer, format, &timing, &sample);
    CFRelease(format);
    CVPixelBufferRelease(pixelBuffer);
    if (status != noErr || !sample) return;
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, true);
    if (attachments && CFArrayGetCount(attachments) > 0) {
        CFMutableDictionaryRef dict = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
        CFDictionarySetValue(dict, kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
    }
    if (layer.status == AVQueuedSampleBufferRenderingStatusFailed) [layer flush];
    [layer enqueueSampleBuffer:sample];
    CFRelease(sample);
}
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
    _retroIntensity = 0.85;
    _startTime = CACurrentMediaTime();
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
        CFTimeInterval now = CACurrentMediaTime();
        double phase = (now - _rippleStart) / PlaybackRippleDuration;
        BOOL rippling = _rippleStart > 0 && phase < 1;
        BOOL filtered = _retroFilter > 0 && _retroIntensity > 0.001;
        BOOL postProcess = rippling || filtered;
        if (postProcess) [self setupShader];
        postProcess = postProcess && _shader != 0 && [self ensureFBOForWidth:viewport[2] height:viewport[3]];
        GLint renderTarget = postProcess ? (GLint)_fbo : framebuffer;
        if (postProcess) {
            glBindFramebuffer(GL_FRAMEBUFFER, _fbo);
            glViewport(0, 0, viewport[2], viewport[3]);
            glClearColor(0, 0, 0, 1);
            glClear(GL_COLOR_BUFFER_BIT);
        }
        mpv_opengl_fbo target = {renderTarget, viewport[2], viewport[3], 0};
        int flip = 1, block = 0;
        mpv_render_param parameters[] = {
            {MPV_RENDER_PARAM_OPENGL_FBO, &target}, {MPV_RENDER_PARAM_FLIP_Y, &flip},
            {MPV_RENDER_PARAM_DEPTH, &_colorDepth},
            {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {0, NULL}
        };
        api_mpv_render_context_update(_render);
        int status = api_mpv_render_context_render(_render, parameters);
        if (_borderMeasurement) {
            GLint renderViewport[] = {0, 0, viewport[2], viewport[3]};
            double scale = status >= 0 ? MeasureBorders(renderTarget, postProcess ? renderViewport : viewport) : 0;
            void (^completion)(double) = _borderMeasurement;
            _borderMeasurement = nil;
            dispatch_async(dispatch_get_main_queue(), ^{ completion(scale); });
        }
        if (postProcess) {
            glBindFramebuffer(GL_FRAMEBUFFER, framebuffer);
            glViewport(viewport[0], viewport[1], viewport[2], viewport[3]);
            glClearColor(0, 0, 0, 1);
            glClear(GL_COLOR_BUFFER_BIT);
            glDisable(GL_DEPTH_TEST);
            glDisable(GL_BLEND);
            glUseProgram(_shader);
            glActiveTexture(GL_TEXTURE0);
            glBindTexture(GL_TEXTURE_2D, _fboTex);
            glUniform1i(_uTex, 0);
            glUniform2f(_uResolution, (GLfloat)viewport[2], (GLfloat)viewport[3]);
            glUniform1f(_uTime, (GLfloat)(now - _startTime));
            glUniform1i(_uMode, (GLint)_retroFilter);
            glUniform1f(_uIntensity, (GLfloat)_retroIntensity);
            glUniform1f(_uRipplePhase, rippling ? (GLfloat)phase : -1.0f);
            glUniform2f(_uRippleOrigin, (GLfloat)_rippleOrigin.x, (GLfloat)_rippleOrigin.y);
            glBindVertexArray(_vao);
            glDrawArrays(GL_TRIANGLES, 0, 3);
            glBindVertexArray(0);
            glBindTexture(GL_TEXTURE_2D, 0);
            glUseProgram(0);
        }
    }
    if (_pipLayer && viewport[2] > 0 && viewport[3] > 0) {
        [self pushFrameToPiPFromFramebuffer:framebuffer viewport:viewport];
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
    if (_fbo) { glDeleteFramebuffers(1, &_fbo); _fbo = 0; }
    if (_fboTex) { glDeleteTextures(1, &_fboTex); _fboTex = 0; }
    if (_vao) { glDeleteVertexArrays(1, &_vao); _vao = 0; }
    if (_shader) { glDeleteProgram(_shader); _shader = 0; }
    if (_pipFbo) { glDeleteFramebuffers(1, &_pipFbo); _pipFbo = 0; }
    if (_pipRbo) { glDeleteRenderbuffers(1, &_pipRbo); _pipRbo = 0; }
    if (_pipPool) { CVPixelBufferPoolRelease(_pipPool); _pipPool = NULL; }
    if (_pipScratch) { free(_pipScratch); _pipScratch = NULL; _pipScratchSize = 0; }
    _pipLayer = nil;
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
    CFTimeInterval _rippleStartedAt;
    CADisplayLink *_rippleDisplayLink API_AVAILABLE(macos(14.0));
    NSTimer *_rippleTimer;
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
    _retroIntensity = 0.85;
    api_mpv_set_wakeup_callback(_player, WakeEvents, (__bridge void *)self);
    return self;
}
- (void)setRetroFilter:(NSInteger)retroFilter {
    _retroFilter = retroFilter;
    [self.surface.videoLayer setRetroFilter:retroFilter];
}
- (void)setRetroIntensity:(double)retroIntensity {
    _retroIntensity = fmax(0.0, fmin(1.0, retroIntensity));
    [self.surface.videoLayer setRetroIntensity:_retroIntensity];
}
- (void)redrawPlaybackRipple:(id)sender {
    [self.surface.videoLayer setNeedsDisplay];
}
- (void)beginPlaybackRippleAt:(CGPoint)origin {
    if (!self.surface.videoLayer) return;
    CFTimeInterval start = CACurrentMediaTime();
    _rippleStartedAt = start;
    origin.x = fmin(1, fmax(0, origin.x));
    origin.y = fmin(1, fmax(0, origin.y));
    [self.surface.videoLayer setRippleStart:start origin:origin];
    if (@available(macOS 14.0, *)) {
        if (!_rippleDisplayLink) {
            _rippleDisplayLink = [self.view displayLinkWithTarget:self selector:@selector(redrawPlaybackRipple:)];
            [_rippleDisplayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        }
    } else if (!_rippleTimer) {
        _rippleTimer = [NSTimer timerWithTimeInterval:1.0 / 60.0 target:self
                                             selector:@selector(redrawPlaybackRipple:) userInfo:nil repeats:YES];
        [NSRunLoop.mainRunLoop addTimer:_rippleTimer forMode:NSRunLoopCommonModes];
    }

    // End the effect even if the window becomes hidden and the display link stops firing.
    __weak Media *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, PlaybackRippleDuration * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        Media *media = weakSelf;
        if (media && media->_rippleStartedAt == start) [media stopPlaybackRipple];
    });
}
- (void)stopPlaybackRipple {
    if (_rippleStartedAt == 0) return;
    _rippleStartedAt = 0;
    if (@available(macOS 14.0, *)) {
        [_rippleDisplayLink invalidate];
        _rippleDisplayLink = nil;
    }
    [_rippleTimer invalidate];
    _rippleTimer = nil;
    [self.surface.videoLayer setRippleStart:0 origin:CGPointZero];
}
- (void)attachPictureLayer:(AVSampleBufferDisplayLayer *)layer {
    [self.surface.videoLayer setPictureLayer:layer];
}
- (void)detachPictureLayer {
    [self.surface.videoLayer setPictureLayer:nil];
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
    [self stopPlaybackRipple];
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
