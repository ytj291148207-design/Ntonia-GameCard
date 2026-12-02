#import "PGGlowProgressView.h"
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#import <math.h>
#import <string.h>
#import "PerfectGrabberPreferences.h"

extern void PGDebugLog(NSString *format, ...);

static const CGFloat PGGlowTrackHeight = 5.0;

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
    "    // Thick capsule rail (~5pt) with fully rounded caps.\n"
    "    float trackH = clamp(h * 0.34f, 4.0f, 6.0f);\n"
    "    float r = trackH * 0.5f;\n"
    "    float trackY = h * 0.5f;\n"
    "    float2 nearest = float2(clamp(p.x, r, max(r, w - r)), trackY);\n"
    "    float dist = length(p - nearest) - r;\n"
    "    float trackMask = 1.0f - smoothstep(-0.7f, 0.7f, dist);\n"
    "    float progress = clamp(u.progress, 0.0f, 1.0f);\n"
    "    float visible = step(0.0005f, progress);\n"
    "    // Fill head follows real progress; only the knob is clamped into the rail.\n"
    "    float fillHeadX = progress * w;\n"
    "    float headX = clamp(fillHeadX, r, max(r, w - r));\n"
    "    float fillMask = 1.0f - smoothstep(fillHeadX - 0.8f, fillHeadX + 0.8f, p.x);\n"
    "    fillMask *= visible;\n"
    "    fillMask = max(fillMask, step(0.9995f, progress));\n"
    "    float3 deep = u.deepColor.rgb;\n"
    "    float3 aqua = u.aquaColor.rgb;\n"
    "    // Fluid: slow noise advection plus two light bands at different speeds.\n"
    "    float flow = pgFbm(float2(p.x * 0.010f - u.time * 0.55f, p.y * 0.08f + u.time * 0.30f));\n"
    "    float wave = 0.5f + 0.5f * sin(p.x * 0.030f - u.time * 2.10f + flow * 5.2f);\n"
    "    float sweep = 0.5f + 0.5f * sin(p.x * 0.011f + u.time * 0.90f + flow * 2.4f);\n"
    "    float3 fill = mix(deep, aqua, clamp(0.20f + flow * 0.60f + wave * 0.30f, 0.0f, 1.0f));\n"
    "    // Centerline is brighter: gives the rail a lit-from-inside glass look.\n"
    "    float band = 1.0f - smoothstep(0.0f, r * 1.15f, abs(p.y - trackY));\n"
    "    fill *= (0.88f + 0.46f * band);\n"
    "    fill += float3(1.0f) * (pow(wave, 6.0f) * 0.45f + pow(sweep, 8.0f) * 0.30f) * (0.35f + 0.65f * band);\n"
    "    // Keep the hue saturated after the white highlights.\n"
    "    float luma = dot(fill, float3(0.299f, 0.587f, 0.114f));\n"
    "    fill = clamp(mix(float3(luma), fill, 1.26f), 0.0f, 1.0f);\n"
    "    // Soft outer glow hugging the played section (no detached shadow).\n"
    "    float headFade = smoothstep(0.0f, 0.08f, progress);\n"
    "    float halo = exp(-max(dist, 0.0f) * 2.6f) * fillMask * visible * headFade;\n"
    "    float3 color = float3(0.86f, 0.90f, 0.98f);\n"
    "    float alpha = trackMask * 0.16f;\n"
    "    color = mix(color, mix(deep, aqua, 0.75f) * 1.15f, clamp(halo * 0.62f, 0.0f, 1.0f));\n"
    "    alpha = max(alpha, clamp(halo * 0.46f, 0.0f, 1.0f));\n"
    "    color = mix(color, fill, fillMask * trackMask);\n"
    "    alpha = max(alpha, trackMask * fillMask);\n"
    "    // Head: white-hot core with a same-hue bloom clipped to the rail height.\n"
    "    // Fade the head in over the first 0-8% so it never sits on (and hides) the\n"
    "    // left rounded cap right after playback starts.\n"
    "    float2 hq = p - float2(headX, trackY);\n"
    "    float hd = length(hq);\n"
    "    float core = (1.0f - smoothstep(r * 0.45f, r * 1.15f, hd)) * visible * headFade;\n"
    "    float bloom = exp(-(hd * hd) / max(r * r * 3.4f, 0.001f)) * visible * headFade;\n"
    "    color = mix(color, float3(1.0f), clamp(core * 0.62f + bloom * 0.30f, 0.0f, 1.0f));\n"
    "    alpha = max(alpha, clamp((core * 0.95f + bloom * 0.62f), 0.0f, 1.0f));\n"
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

@interface PGGlowProgressView ()
- (void)pgApplyFillAppearance;
- (void)pgApplyStyle;
@end

@implementation PGGlowProgressView {
    CAGradientLayer *_trackLayer;
    CAGradientLayer *_fillLayer;
    CALayer *_fillMask;
    CAGradientLayer *_sheenLayer;
    CAGradientLayer *_sparkLayer;
    CALayer *_sparkMask;
    CALayer *_thumbLayer;
    CALayer *_neonCapLayer;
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
    PGProgressStyle _style;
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

/// 把手/灯条的淡入曲线：0 → 8% 之间 smoothstep。
/// 起播瞬间把手圆心正好在左端圆头上，直接显示会把圆头啃掉一块；
/// 淡入之后进度 0 时看不到任何多余光斑，拉起来也不会越出轨道。
static CGFloat PGProgressHeadFade(float progress) {
    CGFloat t = (CGFloat)progress / 0.08;
    t = MIN(1.0, MAX(0.0, t));
    return t * t * (3.0 - 2.0 * t);
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.userInteractionEnabled = YES;

    // —— CA 版本：Metal 还没就绪（或不可用）时顶上，保证进度条永远有动效。
    _trackContainer = [CALayer layer];
    _trackContainer.masksToBounds = NO;
    [self.layer addSublayer:_trackContainer];

    _trackLayer = [CAGradientLayer layer];
    _trackLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.06].CGColor,
                           (id)[UIColor colorWithWhite:1.0 alpha:0.10].CGColor];
    _trackLayer.startPoint = CGPointMake(0.0, 0.5);
    _trackLayer.endPoint = CGPointMake(1.0, 0.5);
    [_trackContainer addSublayer:_trackLayer];

    _fillLayer = [CAGradientLayer layer];
    _fillLayer.colors = @[(id)[UIColor colorWithRed:0.08 green:0.32 blue:0.36 alpha:0.18].CGColor,
                          (id)[UIColor colorWithRed:0.15 green:0.58 blue:0.60 alpha:0.62].CGColor,
                          (id)[UIColor colorWithRed:1.0 green:0.40 blue:0.23 alpha:0.95].CGColor];
    _fillLayer.locations = @[@0.0, @0.70, @1.0];
    _fillLayer.startPoint = CGPointMake(0.0, 0.5);
    _fillLayer.endPoint = CGPointMake(1.0, 0.5);
    _fillMask = [CALayer layer];
    _fillMask.backgroundColor = UIColor.whiteColor.CGColor;
    _fillLayer.mask = _fillMask;
    // 流体发光：填充段自身带一圈同色辉光（垂直方向扩散，视觉上像"灯管"）。
    _fillLayer.shadowColor = [UIColor colorWithRed:0.20 green:0.72 blue:0.95 alpha:1.0].CGColor;
    _fillLayer.shadowRadius = 5.0;
    _fillLayer.shadowOpacity = 0.0;
    _fillLayer.shadowOffset = CGSizeZero;
    _fillLayer.masksToBounds = NO;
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

    // Four-point white sparkle at the timeline head, backed by a warm soft glow.
    _thumbLayer = [CALayer layer];
    _thumbLayer.backgroundColor = UIColor.clearColor.CGColor;
    _thumbLayer.shadowColor = [UIColor colorWithRed:1.0 green:0.34 blue:0.19 alpha:1.0].CGColor;
    _thumbLayer.shadowRadius = 5.0;
    _thumbLayer.shadowOpacity = 0.9;
    CAShapeLayer *star = [CAShapeLayer layer];
    UIBezierPath *starPath = [UIBezierPath bezierPath];
    [starPath moveToPoint:CGPointMake(6.5, 0.0)];
    [starPath addCurveToPoint:CGPointMake(9.0, 6.5) controlPoint1:CGPointMake(7.6, 3.0) controlPoint2:CGPointMake(8.2, 5.2)];
    [starPath addCurveToPoint:CGPointMake(6.5, 13.0) controlPoint1:CGPointMake(8.2, 7.8) controlPoint2:CGPointMake(7.6, 10.0)];
    [starPath addCurveToPoint:CGPointMake(4.0, 6.5) controlPoint1:CGPointMake(5.4, 10.0) controlPoint2:CGPointMake(4.8, 7.8)];
    [starPath addCurveToPoint:CGPointMake(6.5, 0.0) controlPoint1:CGPointMake(4.8, 5.2) controlPoint2:CGPointMake(5.4, 3.0)];
    star.path = starPath.CGPath;
    star.fillColor = UIColor.whiteColor.CGColor;
    star.shadowColor = [UIColor colorWithRed:1.0 green:0.36 blue:0.20 alpha:1.0].CGColor;
    star.shadowRadius = 3.5;
    star.shadowOpacity = 1.0;
    star.shadowOffset = CGSizeZero;
    [_thumbLayer addSublayer:star];
    [self.layer addSublayer:_thumbLayer];

    // 霓虹灯管的末端灯条：一根竖立的白色圆角线，靠自身 shadow 发光。
    _neonCapLayer = [CALayer layer];
    _neonCapLayer.backgroundColor = UIColor.whiteColor.CGColor;
    _neonCapLayer.cornerRadius = 2.0;
    _neonCapLayer.shadowColor = [UIColor colorWithWhite:1.0 alpha:1.0].CGColor;
    _neonCapLayer.shadowRadius = 6.0;
    _neonCapLayer.shadowOpacity = 0.95;
    _neonCapLayer.shadowOffset = CGSizeZero;
    _neonCapLayer.hidden = YES;
    [self.layer addSublayer:_neonCapLayer];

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
    // 深→亮两档都留在用户选定的色相上，只拉高明度，避免"已播放段被洗回原色"。
    UIColor *deep = PGScaleColor(_fluidColor, 0.78);
    UIColor *aqua = PGLightenColor(_fluidColor, 0.30);
    [[PGFluidRenderer sharedRenderer] setFluidDeepColor:deep aquaColor:aqua];

    // CA 回退版本的填充同样跟着走（GPU 未就绪/不可用时看的也是这个颜色）。
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self pgApplyFillAppearance];
    [CATransaction commit];
    // 用户选的颜色优先，关掉自动变色动画，避免把自定义色洗掉。
    [_fillLayer removeAnimationForKey:@"pg.hueShift"];
}

/// 按当前样式把已播放段的配色/发光重新铺一遍。
/// 三种样式都只换"长相"，主色始终是设置页选的进度条颜色。
- (void)pgApplyFillAppearance {
    UIColor *deep = PGScaleColor(_fluidColor, 0.78);
    UIColor *aqua = PGLightenColor(_fluidColor, 0.30);
    switch (_style) {
        case PGProgressStyleHairline:
            // 极简：一整条纯色，不要渐变也不要辉光。
            _fillLayer.colors = @[(id)_fluidColor.CGColor, (id)_fluidColor.CGColor];
            _fillLayer.locations = @[@0.0, @1.0];
            _fillLayer.shadowColor = _fluidColor.CGColor;
            _fillLayer.shadowRadius = 0.0;
            _fillLayer.shadowOpacity = 0.0;
            break;
        case PGProgressStyleNeon:
            // 霓虹：深→亮两档 + 较宽的灯管辉光。
            _fillLayer.colors = @[(id)deep.CGColor, (id)aqua.CGColor];
            _fillLayer.locations = @[@0.0, @1.0];
            _fillLayer.shadowColor = PGLightenColor(_fluidColor, 0.18).CGColor;
            _fillLayer.shadowRadius = 7.0;
            _fillLayer.shadowOpacity = 0.90;
            break;
        default:
            _fillLayer.colors = @[(id)deep.CGColor, (id)aqua.CGColor,
                                  (id)PGLightenColor(aqua, 0.42).CGColor];
            _fillLayer.locations = @[@0.0, @0.62, @1.0];
            _fillLayer.shadowColor = PGLightenColor(_fluidColor, 0.24).CGColor;
            _fillLayer.shadowRadius = 5.0;
            _fillLayer.shadowOpacity = 0.85;
            break;
    }
    _fillLayer.startPoint = CGPointMake(0.0, 0.5);
    _fillLayer.endPoint = CGPointMake(1.0, 0.5);
}

#pragma mark - 样式

- (PGProgressStyle)style { return _style; }

- (void)setStyle:(PGProgressStyle)style {
    NSInteger value = MAX((NSInteger)PGProgressStyleFluid, MIN((NSInteger)PGProgressStyleNeon, (NSInteger)style));
    if ((NSInteger)_style == value) return;
    _style = (PGProgressStyle)value;
    [self pgApplyStyle];
}

- (void)pgApplyStyle {
    // 灯条只属于霓虹样式：一切换走就先收掉，等霓虹重新布局时再放出来。
    if (_style != PGProgressStyleNeon) {
        _neonCapLayer.hidden = YES;
        _neonCapLayer.opacity = 0.0f;
    }
    if (_style != PGProgressStyleFluid) {
        // 让 GPU 图层彻底退场，改由 CA 图层绘制（否则 _usingFluid 会一直 return）。
        if (_usingFluid) {
            _usingFluid = NO;
            [self pgStopDisplayLink];
            [_fluidLayer removeFromSuperlayer];
            _fluidLayer = nil;
        }
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _trackContainer.hidden = NO;
        [CATransaction commit];
    }
    [self setNeedsLayout];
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
    if (_style != PGProgressStyleFluid) return;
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
    // 霓虹灯管的末端灯条是独立加在 self.layer 上的，不在 _trackContainer 里。
    // 之前只藏了轨道和圆点，从霓虹切到流体后 GPU 图层接管、layoutLayers 提前 return，
    // 这根白色灯条没人再收，就一直留在进度条里（截图里那截白条）。
    _neonCapLayer.hidden = YES;
    _neonCapLayer.opacity = 0.0f;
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
    if (_style == PGProgressStyleFluid && PGFluidRenderer.sharedRenderer.ready) {
        [self pgActivateFluidIfReady];
    }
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

    if (_style == PGProgressStyleFluid && !_usingFluid && PGFluidRenderer.sharedRenderer.ready) {
        [self pgActivateFluidIfReady];
    }
    if (_fluidLayer) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _fluidLayer.frame = self.bounds;
        _fluidLayer.contentsScale = MAX(1.0, UIScreen.mainScreen.scale);
        [CATransaction commit];
    }
    if (_usingFluid) {
        // GPU 版本自己画轨道/填充/把手，CA 层全部让位；顺手保证动效在跑。
        // 这里再兜一次：任何样式切换导致残留的 CA 元素都在这一帧收掉。
        _trackContainer.hidden = YES;
        _thumbLayer.hidden = YES;
        _neonCapLayer.hidden = YES;
        _neonCapLayer.opacity = 0.0f;
        _sparkLayer.hidden = YES;
        _sparkLayer.frame = CGRectZero;
        _sheenLayer.frame = CGRectZero;
        [self pgStartDisplayLink];
        return;
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    CGFloat trackHeight;
    CGFloat glowPad;
    switch (_style) {
        case PGProgressStyleHairline:
            trackHeight = 3.0;
            glowPad = 4.0;
            break;
        case PGProgressStyleNeon:
            trackHeight = MIN(9.0, MAX(6.0, height * 0.42));
            glowPad = 9.0;
            break;
        default:
            trackHeight = MIN(6.0, MAX(4.0, height * 0.34));
            glowPad = 5.0;
            break;
    }
    CGFloat trackY = floor((height - trackHeight) * 0.5);
    _trackContainer.frame = CGRectMake(0.0, trackY - glowPad, width, trackHeight + glowPad * 2.0);
    _trackContainer.cornerRadius = 0.0;
    _trackLayer.frame = CGRectMake(0.0, glowPad, width, trackHeight);
    _trackLayer.cornerRadius = trackHeight * 0.5;
    if (_style == PGProgressStyleHairline) {
        _trackLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.13].CGColor,
                               (id)[UIColor colorWithWhite:1.0 alpha:0.16].CGColor];
    } else if (_style == PGProgressStyleNeon) {
        _trackLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.055].CGColor,
                               (id)[UIColor colorWithWhite:1.0 alpha:0.085].CGColor];
    } else {
        _trackLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.06].CGColor,
                               (id)[UIColor colorWithWhite:1.0 alpha:0.10].CGColor];
    }

    [self pgApplyFillAppearance];

    // 已播放段从起点整段上色，不再只画一小截尾巴。
    CGFloat filled = MAX(0.0, width * _progress);
    CGFloat radius = trackHeight * 0.5;
    CGFloat headFade = PGProgressHeadFade(_progress);
    // 把手圆心夹在轨道左右圆角半径之内：进度再小也不会压在左端圆头上。
    CGFloat headCenter = MIN(MAX(filled, radius), MAX(radius, width - radius));

    _fillLayer.frame = CGRectMake(0.0, glowPad, filled, trackHeight);
    _fillLayer.cornerRadius = trackHeight * 0.5;
    _fillMask.frame = CGRectMake(0.0, 0.0, filled, trackHeight);

    // Keep the old shimmer layers inert; the comet head follows actual playback progress.
    _sheenLayer.frame = CGRectZero;
    _sparkLayer.frame = CGRectZero;
    _sparkMask.frame = CGRectZero;

    // 末端把手：0 → 8% 淡入。起播瞬间它正好落在轨道左端的圆头上，
    // 直接显示会把圆头盖掉一块（真机上表现为「进度条左边被啃掉」）。
    if (_style == PGProgressStyleNeon) {
        CGFloat capW = 4.0;
        CGFloat capH = trackHeight + 12.0;
        _neonCapLayer.frame = CGRectMake(headCenter - capW * 0.5, (height - capH) * 0.5, capW, capH);
        _neonCapLayer.cornerRadius = capW * 0.5;
        _neonCapLayer.opacity = (float)headFade;
        _neonCapLayer.hidden = headFade <= 0.01;
        _thumbLayer.hidden = YES;
    } else if (_style == PGProgressStyleHairline) {
        _neonCapLayer.hidden = YES;
        _thumbLayer.hidden = YES;
    } else {
        CGFloat headSize = 16.0;
        _thumbLayer.frame = CGRectMake(headCenter - headSize * 0.5, (height - headSize) * 0.5, headSize, headSize);
        _thumbLayer.opacity = (float)headFade;
        _thumbLayer.shadowOpacity = (float)(0.9 * headFade);
        _thumbLayer.hidden = headFade <= 0.01;
        CAShapeLayer *star = (CAShapeLayer *)_thumbLayer.sublayers.firstObject;
        star.frame = CGRectMake((headSize - 13.0) * 0.5, (headSize - 13.0) * 0.5, 13.0, 13.0);
        _neonCapLayer.hidden = YES;
    }
    // 起点那段辉光同样淡入，进度 0 时轨道左端不会多出一圈亮斑。
    if (_style == PGProgressStyleHairline) {
        _fillLayer.shadowOpacity = 0.0;
    } else {
        _fillLayer.shadowOpacity = (float)(_fillLayer.shadowOpacity * headFade);
    }

    [CATransaction commit];

    [self updateSheenAnimationWithWidth:width sheenWidth:0.0];
}

- (void)updateSheenAnimationWithWidth:(CGFloat)width sheenWidth:(CGFloat)sheenWidth {
    (void)sheenWidth;
    if (_usingFluid || width <= 1.0) return;
    if (_style != PGProgressStyleFluid) {
        _sparkLayer.hidden = YES;
        _sparkLayer.frame = CGRectZero;
        _sparkLayer.shadowOpacity = 0.0;
        return;
    }
    // CPU fallback keeps the same progress-locked comet rather than sweeping
    // an unrelated sparkle across the entire track.
    // 起播时这团高光是一段 30–52pt 宽的白光带，中心贴在 width*progress 上，
    // 刚开始播放时相当于把轨道左端整个糊住——所以和把手一样，过 2% 再亮。
    BOOL showSpark = _progress > 0.02f;
    CGFloat centerX = width * _progress;
    CGFloat glowWidth = MIN(52.0, MAX(30.0, width * 0.09));
    UIColor *sparkColor = PGLightenColor(_fluidColor, 0.46);
    _sparkLayer.colors = @[(id)[sparkColor colorWithAlphaComponent:0.0].CGColor,
                           (id)[sparkColor colorWithAlphaComponent:0.85].CGColor,
                           (id)[UIColor colorWithWhite:1.0 alpha:0.98].CGColor,
                           (id)[sparkColor colorWithAlphaComponent:0.0].CGColor];
    _sparkLayer.locations = @[@0.0, @0.44, @0.52, @1.0];
    _sparkLayer.frame = CGRectMake(centerX - glowWidth * 0.5, 5.0, glowWidth, PGGlowTrackHeight);
    _sparkLayer.mask = nil;
    _sparkLayer.shadowColor = [PGLightenColor(_fluidColor, 0.30) CGColor];
    _sparkLayer.shadowRadius = 4.0;
    _sparkLayer.shadowOpacity = showSpark ? 0.9 : 0.0;
    _sparkLayer.hidden = !showSpark;
    [_sparkLayer removeAllAnimations];
    [_sheenLayer removeAllAnimations];
    [_fillLayer removeAnimationForKey:@"pg.hueShift"];
    _sheenRunning = NO;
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
    // 取消不是"用户拖到位了"：不要据此跳转，只把 UI 恢复回去。
    if (self.onSeekCancelled) self.onSeekCancelled();
    else if (self.onSeekEnded) self.onSeekEnded(self.progress);
}

@end
