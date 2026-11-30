#import "PGGlowProgressView.h"
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#import <math.h>
#import <string.h>
#import "PerfectGrabberPreferences.h"

extern void PGDebugLog(NSString *format, ...);

static const CGFloat PGGlowTrackHeight = 5.0;
static const CGFloat PGGlowThumbSize = 13.0;

#pragma mark - GPU 流体着色器

/// 运行时编译的 MSL：轨道 + 流体填充 + 光带 + 把手，一次 pass 画完。
/// 这就是 GLSL 那套流体噪声搬到 Metal 上的等价实现（iOS 上 WebGL 不可用，Metal 才是原生 GPU 管线）。
static NSString *const PGFluidShaderSource =
    @"#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "struct PGUniforms { float2 size; float progress; float time; float scale; float pad0; float pad1; float pad2; float4 deepColor; float4 aquaColor; };\n"
    "struct PGVertexOut { float4 position [[position]]; float2 uv; };\n"
    "static float pgHash(float2 p) {\n"
    "    p = fract(p * float2(127.1f, 311.7f));\n"
    "    p += dot(p, p + 34.56f);\n"
    "    return fract(p.x * p.y);\n"
    "}\n"
    "static float pgNoise(float2 p) {\n"
    "    float2 i = floor(p);\n"
    "    float2 f = fract(p);\n"
    "    float2 u = f * f * (3.0f - 2.0f * f);\n"
    "    float a = pgHash(i);\n"
    "    float b = pgHash(i + float2(1.0f, 0.0f));\n"
    "    float c = pgHash(i + float2(0.0f, 1.0f));\n"
    "    float d = pgHash(i + float2(1.0f, 1.0f));\n"
    "    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);\n"
    "}\n"
    "static float pgFbm(float2 p) {\n"
    "    float value = 0.0f;\n"
    "    float amplitude = 0.55f;\n"
    "    for (int i = 0; i < 4; ++i) {\n"
    "        value += amplitude * pgNoise(p);\n"
    "        p = p * 2.03f + float2(9.7f, 5.3f);\n"
    "        amplitude *= 0.5f;\n"
    "    }\n"
    "    return value;\n"
    "}\n"
    "vertex PGVertexOut pgFluidVertex(uint vid [[vertex_id]]) {\n"
    "    float2 corners[3] = { float2(-1.0f, -1.0f), float2(3.0f, -1.0f), float2(-1.0f, 3.0f) };\n"
    "    PGVertexOut out;\n"
    "    float2 p = corners[vid];\n"
    "    out.position = float4(p, 0.0f, 1.0f);\n"
    "    out.uv = p * 0.5f + 0.5f;\n"
    "    return out;\n"
    "}\n"
    "fragment float4 pgFluidFragment(PGVertexOut in [[stage_in]], constant PGUniforms &u [[buffer(0)]]) {\n"
    "    float w = max(u.size.x, 1.0f);\n"
    "    float h = max(u.size.y, 1.0f);\n"
    "    float2 p = float2(in.uv.x * w, (1.0f - in.uv.y) * h);\n"
    "    float trackH = min(h * 0.44f, 7.0f);\n"
    "    float trackY = h * 0.5f;\n"
    "    float radius = trackH * 0.5f;\n"
    "    float2 halfSize = float2(w * 0.5f, trackH * 0.5f);\n"
    "    float2 d = abs(p - float2(w * 0.5f, trackY)) - (halfSize - radius);\n"
    "    float sd = length(max(d, 0.0f)) + min(max(d.x, d.y), 0.0f) - radius;\n"
    "    float trackMask = 1.0f - smoothstep(-0.6f, 0.6f, sd);\n"
    "    // 两层低频噪声做平流：速度慢、方向一致，看起来像液体在慢慢涌，\n"
    "    // 之前的高频 + 大速度会让填充区闪烁、碎裂，不像流体。\n"
    "    float n1 = pgFbm(float2(p.x * 0.020f - u.time * 0.34f, (p.y - trackY) * 0.42f + u.time * 0.07f));\n"
    "    float n2 = pgFbm(float2(p.x * 0.048f - u.time * 0.62f, (p.y - trackY) * 0.85f - u.time * 0.13f));\n"
    "    float flow = smoothstep(0.16f, 0.92f, n1 * 0.66f + n2 * 0.46f);\n"
    "    // 柔和的流动高光：慢速正弦 × 平滑窗口，不再用 pow(...,3) 那种硬带状。\n"
    "    float band = 0.5f + 0.5f * sin(p.x * 0.030f - u.time * 1.55f + flow * 4.2f);\n"
    "    band = smoothstep(0.34f, 1.0f, band);\n"
    "    float3 deep = u.deepColor.rgb;\n"
    "    float3 aqua = u.aquaColor.rgb;\n"
    "    float3 white = float3(1.0f);\n"
    "    float3 fill = mix(deep, aqua, flow);\n"
    "    fill = mix(fill, white, band * 0.20f);\n"
    "    float progress = clamp(u.progress, 0.0f, 1.0f);\n"
    "    float edge = progress * w + (flow - 0.5f) * 1.8f;\n"
    "    float fillMask = (1.0f - smoothstep(edge - 1.6f, edge + 1.6f, p.x)) * step(0.0005f, progress);\n"
    "    float3 color = float3(0.92f) * 0.20f;\n"
    "    float alpha = 0.20f * trackMask;\n"
    "    float fa = fillMask * trackMask;\n"
    "    color = mix(color, fill, fa);\n"
    "    alpha = mix(alpha, 1.0f, fa);\n"
    "    color += white * band * fa * 0.16f;\n"
    "    // 把手：半透明玻璃圆点（不遮住底下的流体），边缘柔和过渡。\n"
    "    float knobR = min(h * 0.40f, trackH * 1.95f);\n"
    "    float2 knobP = float2(clamp(progress * w, knobR, max(knobR, w - knobR)), trackY);\n"
    "    float knobD = length(p - knobP) - knobR;\n"
    "    float knob = (1.0f - smoothstep(-1.7f, 1.5f, knobD)) * step(0.0005f, progress);\n"
    "    color = mix(color, white, knob * 0.66f);\n"
    "    alpha = mix(alpha, 0.58f, knob);\n"
    "    alpha = clamp(alpha, 0.0f, 1.0f);\n"
    "    return float4(clamp(color, 0.0f, 1.0f) * alpha, alpha);\n"
    "}\n";

typedef struct {
    float sizeX;
    float sizeY;
    float progress;
    float time;
    float scale;
    float pad0;
    float pad1;
    float pad2;
    float deepR;
    float deepG;
    float deepB;
    float deepA;
    float aquaR;
    float aquaG;
    float aquaB;
    float aquaA;
} PGFluidUniforms;

@interface PGFluidRenderer : NSObject
@property (nonatomic, assign) BOOL ready;
@property (nonatomic, assign) BOOL preparing;
@property (nonatomic, strong) id<MTLDevice> device;
@property (nonatomic, strong) id<MTLCommandQueue> queue;
@property (nonatomic, strong) id<MTLRenderPipelineState> pipeline;
+ (instancetype)sharedRenderer;
- (void)prepareInBackground;
- (void)setFluidDeepColor:(UIColor *)deep aquaColor:(UIColor *)aqua;
- (void)renderInLayer:(CAMetalLayer *)layer progress:(float)progress time:(double)time;
@end

@implementation PGFluidRenderer {
    float _deepRGBA[4];
    float _aquaRGBA[4];
}

+ (instancetype)sharedRenderer {
    static PGFluidRenderer *renderer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ renderer = [self new]; });
    return renderer;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        // 默认：深蓝 → 青蓝（和旧版视觉一致）。
        _deepRGBA[0] = 0.05f; _deepRGBA[1] = 0.42f; _deepRGBA[2] = 0.95f; _deepRGBA[3] = 1.0f;
        _aquaRGBA[0] = 0.42f; _aquaRGBA[1] = 0.90f; _aquaRGBA[2] = 1.00f; _aquaRGBA[3] = 1.0f;
    }
    return self;
}

- (void)setFluidDeepColor:(UIColor *)deep aquaColor:(UIColor *)aqua {
    CGFloat r = 0.05, g = 0.42, b = 0.95, a = 1.0;
    if (!deep || ![deep getRed:&r green:&g blue:&b alpha:&a]) { r = 0.05; g = 0.42; b = 0.95; a = 1.0; }
    _deepRGBA[0] = (float)r; _deepRGBA[1] = (float)g; _deepRGBA[2] = (float)b; _deepRGBA[3] = 1.0f;
    if (!aqua || ![aqua getRed:&r green:&g blue:&b alpha:&a]) { r = 0.42; g = 0.90; b = 1.0; }
    _aquaRGBA[0] = (float)r; _aquaRGBA[1] = (float)g; _aquaRGBA[2] = (float)b; _aquaRGBA[3] = 1.0f;
}

- (void)prepareInBackground {
    if (self.ready || self.preparing) return;
    self.preparing = YES;
    __weak typeof(self) weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [weak buildPipeline];
    });
}

- (void)buildPipeline {
    @try {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) { PGDebugLog(@"[PG] Metal 不可用，进度条回退 CA 动效"); return; }
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:PGFluidShaderSource options:nil error:&error];
        if (!library) {
            PGDebugLog(@"[PG] 流体着色器编译失败：%@", error.localizedDescription);
            return;
        }
        MTLRenderPipelineDescriptor *descriptor = [MTLRenderPipelineDescriptor new];
        descriptor.vertexFunction = [library newFunctionWithName:@"pgFluidVertex"];
        descriptor.fragmentFunction = [library newFunctionWithName:@"pgFluidFragment"];
        descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        id<MTLRenderPipelineState> pipeline = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
        if (!pipeline) {
            PGDebugLog(@"[PG] 流体管线创建失败：%@", error.localizedDescription);
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.device = device;
            self.queue = [device newCommandQueue];
            self.pipeline = pipeline;
            self.ready = YES;
            self.preparing = NO;
            PGDebugLog(@"[PG] 流体进度条就绪（GPU 着色器）");
        });
    } @catch (__unused NSException *exception) {
        self.preparing = NO;
    }
}

- (void)renderInLayer:(CAMetalLayer *)layer progress:(float)progress time:(double)time {
    if (!self.ready || !self.pipeline || !layer) return;
    @autoreleasepool {
        CGSize drawableSize = layer.drawableSize;
        if (drawableSize.width < 1.0 || drawableSize.height < 1.0) return;
        id<CAMetalDrawable> drawable = [layer nextDrawable];
        if (!drawable) return;

        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = drawable.texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 0.0);

        id<MTLCommandBuffer> buffer = [self.queue commandBuffer];
        id<MTLRenderCommandEncoder> encoder = [buffer renderCommandEncoderWithDescriptor:pass];
        [encoder setRenderPipelineState:self.pipeline];

        PGFluidUniforms uniforms;
        memset(&uniforms, 0, sizeof(uniforms));
        uniforms.sizeX = (float)CGRectGetWidth(layer.bounds);
        uniforms.sizeY = (float)CGRectGetHeight(layer.bounds);
        uniforms.progress = progress;
        uniforms.time = (float)time;
        uniforms.scale = (float)layer.contentsScale;
        uniforms.deepR = _deepRGBA[0]; uniforms.deepG = _deepRGBA[1];
        uniforms.deepB = _deepRGBA[2]; uniforms.deepA = _deepRGBA[3];
        uniforms.aquaR = _aquaRGBA[0]; uniforms.aquaG = _aquaRGBA[1];
        uniforms.aquaB = _aquaRGBA[2]; uniforms.aquaA = _aquaRGBA[3];
        [encoder setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [encoder endEncoding];
        [buffer presentDrawable:drawable];
        [buffer commit];
    }
}

@end

#pragma mark - 进度条

@implementation PGGlowProgressView {
    CAGradientLayer *_trackLayer;
    CAGradientLayer *_fillLayer;
    CALayer *_fillMask;
    CAGradientLayer *_sheenLayer;
    CAGradientLayer *_sparkLayer;
    CALayer *_sparkMask;
    CALayer *_thumbLayer;
    CALayer *_trackContainer;
    CAMetalLayer *_fluidLayer;
    CADisplayLink *_displayLink;
    UIColor *_fluidColor;
    BOOL _hasCustomColor;
    double _startTime;
    BOOL _sheenRunning;
    BOOL _tracking;
    BOOL _usingFluid;
    float _progress;
}

/// 设置页里存的是 #RRGGBB / #AARRGGBB 字符串，这里自己解析，避免依赖单例缓存。
static UIColor *PGProgressColorFromPreferences(void) {
    CFPropertyListRef value = CFPreferencesCopyAppValue(CFSTR("ProgressColor"),
                                                        CFSTR("com.netskao.perfectgrabber"));
    NSString *hex = CFBridgingRelease(value);
    if (![hex isKindOfClass:NSString.class]) return nil;
    hex = [[hex stringByReplacingOccurrencesOfString:@"#" withString:@""] uppercaseString];
    if (hex.length != 6 && hex.length != 8) return nil;
    unsigned long long rgba = 0;
    NSScanner *scanner = [NSScanner scannerWithString:hex];
    if (![scanner scanHexLongLong:&rgba] || !scanner.isAtEnd) return nil;
    if (hex.length == 8) rgba &= 0xFFFFFFFFull;
    CGFloat red = ((rgba >> 16) & 0xff) / 255.0;
    CGFloat green = ((rgba >> 8) & 0xff) / 255.0;
    CGFloat blue = (rgba & 0xff) / 255.0;
    return [UIColor colorWithRed:red green:green blue:blue alpha:1.0];
}

static UIColor *PGScaleColor(UIColor *color, CGFloat factor) {
    CGFloat r = 0.05, g = 0.42, b = 0.95, a = 1.0;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) { r = 0.05; g = 0.42; b = 0.95; }
    return [UIColor colorWithRed:MIN(1.0, r * factor) green:MIN(1.0, g * factor)
                            blue:MIN(1.0, b * factor) alpha:1.0];
}

static UIColor *PGLightenColor(UIColor *color, CGFloat amount) {
    CGFloat r = 0.05, g = 0.42, b = 0.95, a = 1.0;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) { r = 0.05; g = 0.42; b = 0.95; }
    return [UIColor colorWithRed:r + (1.0 - r) * amount green:g + (1.0 - g) * amount
                            blue:b + (1.0 - b) * amount alpha:1.0];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.userInteractionEnabled = YES;

    // —— CA 版本：Metal 还没就绪（或不可用）时顶上，保证进度条永远有动效。
    _trackContainer = [CALayer layer];
    _trackContainer.masksToBounds = YES;
    [self.layer addSublayer:_trackContainer];

    _trackLayer = [CAGradientLayer layer];
    _trackLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.16].CGColor,
                           (id)[UIColor colorWithWhite:1.0 alpha:0.26].CGColor];
    _trackLayer.startPoint = CGPointMake(0.0, 0.5);
    _trackLayer.endPoint = CGPointMake(1.0, 0.5);
    [_trackContainer addSublayer:_trackLayer];

    _fillLayer = [CAGradientLayer layer];
    _fillLayer.colors = @[(id)[UIColor colorWithRed:0.05 green:0.42 blue:0.95 alpha:0.92].CGColor,
                          (id)[UIColor colorWithRed:0.42 green:0.90 blue:1.0 alpha:1.0].CGColor,
                          (id)[UIColor colorWithWhite:1.0 alpha:0.96].CGColor];
    _fillLayer.locations = @[@0.0, @0.62, @1.0];
    _fillLayer.startPoint = CGPointMake(0.0, 0.5);
    _fillLayer.endPoint = CGPointMake(1.0, 0.5);
    _fillMask = [CALayer layer];
    _fillMask.backgroundColor = UIColor.whiteColor.CGColor;
    _fillLayer.mask = _fillMask;
    [_trackContainer addSublayer:_fillLayer];

    _sheenLayer = [CAGradientLayer layer];
    _sheenLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
                           (id)[UIColor colorWithWhite:1.0 alpha:0.85].CGColor,
                           (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor];
    _sheenLayer.locations = @[@0.0, @0.5, @1.0];
    _sheenLayer.startPoint = CGPointMake(0.0, 0.5);
    _sheenLayer.endPoint = CGPointMake(1.0, 0.5);
    _sheenLayer.compositingFilter = @"plusLighter";
    [_trackContainer addSublayer:_sheenLayer];

    _sparkLayer = [CAGradientLayer layer];
    _sparkLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
                           (id)[UIColor colorWithWhite:1.0 alpha:0.95].CGColor,
                           (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor];
    _sparkLayer.locations = @[@0.0, @0.5, @1.0];
    _sparkLayer.startPoint = CGPointMake(0.0, 0.5);
    _sparkLayer.endPoint = CGPointMake(1.0, 0.5);
    _sparkLayer.compositingFilter = @"plusLighter";
    _sparkMask = [CALayer layer];
    _sparkMask.backgroundColor = UIColor.whiteColor.CGColor;
    _sparkLayer.mask = _sparkMask;
    [_trackContainer addSublayer:_sparkLayer];

    // 把手：半透明白色圆点（能透出底下的流体），不带任何外发光/投影。
    _thumbLayer = [CALayer layer];
    _thumbLayer.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.62].CGColor;
    _thumbLayer.shadowOpacity = 0.0;
    [self.layer addSublayer:_thumbLayer];

    [self reloadFluidColorFromPreferences];
    [[PGFluidRenderer sharedRenderer] prepareInBackground];
    [self setProgress:0.0 animated:NO];
    return self;
}

- (void)dealloc {
    [_displayLink invalidate];
    _displayLink = nil;
    [_sheenLayer removeAllAnimations];
}

#pragma mark - 颜色

- (void)setFluidColor:(UIColor *)color {
    _hasCustomColor = (color != nil);
    _fluidColor = color ?: [UIColor colorWithRed:0.05 green:0.42 blue:0.95 alpha:1.0];
    UIColor *deep = PGScaleColor(_fluidColor, 0.82);
    UIColor *aqua = PGLightenColor(_fluidColor, 0.42);
    [[PGFluidRenderer sharedRenderer] setFluidDeepColor:deep aquaColor:aqua];

    // CA 回退版本的填充同样跟着走（GPU 未就绪/不可用时看的也是这个颜色）。
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fillLayer.colors = @[(id)deep.CGColor, (id)aqua.CGColor,
                          (id)[UIColor colorWithWhite:1.0 alpha:0.96].CGColor];
    [CATransaction commit];
    // 用户选的颜色优先，关掉自动变色动画，避免把自定义色洗掉。
    [_fillLayer removeAnimationForKey:@"pg.hueShift"];
}

- (void)reloadFluidColorFromPreferences {
    [self setFluidColor:PGProgressColorFromPreferences()];
}

- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    self.alpha = enabled ? 1.0 : 0.55;
}

- (float)progress { return _progress; }

- (void)setProgress:(float)progress { [self setProgress:progress animated:NO]; }

- (void)setProgress:(float)progress animated:(BOOL)animated {
    progress = (float)MIN(1.0, MAX(0.0, isfinite(progress) ? progress : 0.0));
    if (fabsf(progress - _progress) < 0.0005f && !animated) { [self setNeedsLayout]; return; }
    _progress = progress;
    if (animated) {
        [CATransaction begin];
        [CATransaction setAnimationDuration:0.18];
        [self layoutLayers];
        [CATransaction commit];
    } else {
        [self layoutLayers];
    }
}

#pragma mark - 流体层

- (void)pgActivateFluidIfReady {
    if (_usingFluid) return;
    if (!PGFluidRenderer.sharedRenderer.ready) return;
    _usingFluid = YES;

    if (!_fluidLayer) {
        CAMetalLayer *layer = [CAMetalLayer layer];
        layer.device = PGFluidRenderer.sharedRenderer.device;
        layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        layer.framebufferOnly = YES;
        // 拿不到 drawable 时不要等（默认会阻塞到超时），宁可少画一帧。
        layer.allowsNextDrawableTimeout = NO;
        layer.maximumDrawableCount = 3;
        layer.opaque = NO;
        layer.backgroundColor = UIColor.clearColor.CGColor;
        _fluidLayer = layer;
        [self.layer addSublayer:layer];
    }
    _fluidLayer.hidden = NO;

    // GPU 接管后关掉 CA 版本的所有动画，省电也避免两套动效叠加。
    _trackContainer.hidden = YES;
    _thumbLayer.hidden = YES;
    [_sheenLayer removeAllAnimations];
    [_sparkLayer removeAllAnimations];
    [_fillLayer removeAllAnimations];
    _sheenRunning = NO;

    _startTime = CACurrentMediaTime();
    [self pgStartDisplayLink];
}

- (void)pgStartDisplayLink {
    if (_displayLink) return;
    if (!self.window) return;
    _displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(pgTick:)];
    _displayLink.preferredFramesPerSecond = 30;
    [_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)pgStopDisplayLink {
    [_displayLink invalidate];
    _displayLink = nil;
}

- (void)pgTick:(CADisplayLink *)link {
    if (!_usingFluid || !_fluidLayer || !self.window) return;
    CGFloat scale = MAX(1.0, UIScreen.mainScreen.scale);
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    if (width < 2.0 || height < 2.0) return;
    CGSize pixelSize = CGSizeMake(floor(width * scale), floor(height * scale));
    if (!CGSizeEqualToSize(_fluidLayer.drawableSize, pixelSize)) {
        _fluidLayer.drawableSize = pixelSize;
    }
    [[PGFluidRenderer sharedRenderer] renderInLayer:_fluidLayer
                                          progress:_progress
                                              time:CACurrentMediaTime() - _startTime];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) {
        [self pgStopDisplayLink];
        [_sheenLayer removeAllAnimations];
        [_sparkLayer removeAllAnimations];
            [_fillLayer removeAllAnimations];
        _sheenRunning = NO;
        return;
    }
    if (PGFluidRenderer.sharedRenderer.ready) [self pgActivateFluidIfReady];
    // 卡片被回收过再呼出时，displayLink 早已停止；这里必须重新开起来。
    if (_usingFluid) [self pgStartDisplayLink];
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self layoutLayers];
}

- (void)layoutLayers {
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    if (width <= 1.0 || height <= 1.0) return;

    if (!_usingFluid && PGFluidRenderer.sharedRenderer.ready) [self pgActivateFluidIfReady];
    if (_fluidLayer) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _fluidLayer.frame = self.bounds;
        _fluidLayer.contentsScale = MAX(1.0, UIScreen.mainScreen.scale);
        [CATransaction commit];
    }
    if (_usingFluid) {
        // GPU 版本自己画轨道/填充/把手，CA 层全部让位；顺手保证动效在跑。
        [self pgStartDisplayLink];
        return;
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    CGFloat trackY = floor((height - PGGlowTrackHeight) * 0.5);
    _trackContainer.frame = CGRectMake(0.0, trackY, width, PGGlowTrackHeight);
    _trackContainer.cornerRadius = PGGlowTrackHeight * 0.5;

    _trackLayer.frame = _trackContainer.bounds;
    _trackLayer.cornerRadius = PGGlowTrackHeight * 0.5;

    _fillLayer.frame = _trackContainer.bounds;
    CGFloat filled = MAX(0.0, width * _progress);
    _fillMask.frame = CGRectMake(0.0, 0.0, filled, PGGlowTrackHeight);

    const CGFloat sheenWidth = MAX(44.0, width * 0.34);
    _sheenLayer.frame = CGRectMake(0.0, -2.0, sheenWidth, PGGlowTrackHeight + 4.0);

    const CGFloat sparkWidth = MAX(18.0, width * 0.10);
    _sparkLayer.frame = CGRectMake(0.0, 0.0, sparkWidth, PGGlowTrackHeight);
    _sparkMask.frame = CGRectMake(0.0, 0.0, filled, PGGlowTrackHeight);

    CGFloat thumbY = (height - PGGlowThumbSize) * 0.5;
    CGFloat thumbX = MIN(MAX(0.0, filled - PGGlowThumbSize * 0.5), width - PGGlowThumbSize);
    _thumbLayer.frame = CGRectMake(thumbX, thumbY, PGGlowThumbSize, PGGlowThumbSize);
    _thumbLayer.cornerRadius = PGGlowThumbSize * 0.5;
    _thumbLayer.hidden = _progress <= 0.0001;

    [CATransaction commit];

    [self updateSheenAnimationWithWidth:width sheenWidth:sheenWidth];
}

- (void)updateSheenAnimationWithWidth:(CGFloat)width sheenWidth:(CGFloat)sheenWidth {
    if (_usingFluid) return;
    if (_sheenRunning && [_sheenLayer animationForKey:@"pg.sheen"]) return;
    if (width <= 1.0) return;
    CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"position.x"];
    slide.fromValue = @(-sheenWidth * 0.5);
    slide.toValue = @(width + sheenWidth * 0.5);
    slide.duration = 2.6;
    slide.repeatCount = HUGE_VALF;
    slide.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    [_sheenLayer addAnimation:slide forKey:@"pg.sheen"];

    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @0.55;
    pulse.toValue = @1.0;
    pulse.duration = 1.3;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_sheenLayer addAnimation:pulse forKey:@"pg.pulse"];

    CABasicAnimation *spark = [CABasicAnimation animationWithKeyPath:@"position.x"];
    spark.fromValue = @(-sheenWidth * 0.3);
    spark.toValue = @(width + sheenWidth * 0.3);
    spark.duration = 1.55;
    spark.repeatCount = HUGE_VALF;
    spark.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_sparkLayer addAnimation:spark forKey:@"pg.spark"];

    if (!_hasCustomColor && ![_fillLayer animationForKey:@"pg.hueShift"]) {
        NSArray *paletteA = @[(id)[UIColor colorWithWhite:1.0 alpha:0.92].CGColor,
                              (id)[UIColor colorWithRed:0.62 green:0.93 blue:1.0 alpha:1.0].CGColor,
                              (id)[UIColor colorWithWhite:1.0 alpha:0.96].CGColor];
        NSArray *paletteB = @[(id)[UIColor colorWithRed:0.70 green:0.86 blue:1.0 alpha:0.95].CGColor,
                              (id)[UIColor colorWithRed:0.86 green:0.72 blue:1.0 alpha:1.0].CGColor,
                              (id)[UIColor colorWithRed:0.62 green:0.96 blue:0.95 alpha:0.98].CGColor];
        CAKeyframeAnimation *shift = [CAKeyframeAnimation animationWithKeyPath:@"colors"];
        shift.values = @[paletteA, paletteB, paletteA];
        shift.duration = 5.6;
        shift.repeatCount = HUGE_VALF;
        shift.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [_fillLayer addAnimation:shift forKey:@"pg.hueShift"];
    }
    _sheenRunning = YES;
}

#pragma mark - Touches

- (float)progressForPoint:(CGPoint)point {
    CGFloat width = CGRectGetWidth(self.bounds);
    if (width <= 1.0) return 0.0f;
    return (float)MIN(1.0, MAX(0.0, point.x / width));
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!self.isEnabled) return;
    _tracking = YES;
    float value = [self progressForPoint:[touches.anyObject locationInView:self]];
    [self setProgress:value animated:NO];
    if (self.onSeekBegan) self.onSeekBegan(value);
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!_tracking || !self.isEnabled) return;
    float value = [self progressForPoint:[touches.anyObject locationInView:self]];
    [self setProgress:value animated:NO];
    if (self.onSeekChanged) self.onSeekChanged(value);
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!_tracking) return;
    _tracking = NO;
    if (!self.isEnabled) return;
    float value = [self progressForPoint:[touches.anyObject locationInView:self]];
    [self setProgress:value animated:NO];
    if (self.onSeekEnded) self.onSeekEnded(value);
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!_tracking) return;
    _tracking = NO;
    if (self.onSeekEnded) self.onSeekEnded(self.progress);
}

@end
