#import "BCVTileView.h"
#import "BCVTheme.h"
#import "BCVAppearance.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <string.h>
#import <ImageIO/ImageIO.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>

// 彗星头部停在右上角（-48°），尾巴从左上方向头部收拢。
static const CGFloat kBCVRestAngle = -0.84;
static const CGFloat kBCVTailSpan = 2.20;          // ≈ 126°
static const NSTimeInterval kBCVIdleOrbitDuration = 18.0;
static const NSTimeInterval kBCVBusyOrbitDuration = 1.05;
static const CGFloat kBCVOrbitRadiusRatio = 0.272;
static const CGFloat kBCVOrbitMinLineWidth = 0.7;
static const CGFloat kBCVOrbitLineWidthRatio = 0.0115;
static const CGFloat kBCVVisibleOrbitDiameterIncrease = 4.0;
static const CGFloat kBCVEffectSizeScale = 1.40;  // 比 3.0 的 1.20 再增约 16.7%；地球/常驻外环不变。

// 为 4pt 失败抖动及约 5% 的按压弹簧回弹留边，不依赖关闭 clipsToBounds。
static CGFloat BCVEffectSafeRadius(CGRect tileBounds) {
    return MAX(0.0, (MIN(tileBounds.size.width, tileBounds.size.height) * 0.5 - 5.0) / 1.05);
}

// “放大 4pt”按常驻外圈的可见外径（含描边）定义，不是 glyph 容器边长。
// D(g) = 2 * 0.272 * g + MAX(0.7, 0.0115 * g)，求 D(new) = D(old) + 4。
// 不对 new 再取整，否则会把精确的 +4pt 变成随尺寸变化的近似值。
static CGFloat BCVGlyphSideForTileSide(CGFloat tileSide) {
    CGFloat original = round(tileSide * 0.72);
    CGFloat diameter = 2.0 * kBCVOrbitRadiusRatio * original
        + MAX(kBCVOrbitMinLineWidth, kBCVOrbitLineWidthRatio * original)
        + kBCVVisibleOrbitDiameterIncrease;
    CGFloat glyphSide = (diameter - kBCVOrbitMinLineWidth) / (2.0 * kBCVOrbitRadiusRatio);
    if (glyphSide * kBCVOrbitLineWidthRatio > kBCVOrbitMinLineWidth) {
        glyphSide = diameter / (2.0 * kBCVOrbitRadiusRatio + kBCVOrbitLineWidthRatio);
    }
    return glyphSide;
}

static id BCVCGColor(CGColorRef color) {
    return (__bridge id)color;
}

// 保留自定义 #RRGGBBAA 的 alpha，再乘组件渐变的相对强度。
static UIColor *BCVColorWithRelativeAlpha(UIColor *color, CGFloat alpha) {
    return [color colorWithAlphaComponent:CGColorGetAlpha(color.CGColor) * alpha];
}

static void BCVSetLayerValue(CALayer *layer, NSString *keyPath, id value,
                             BOOL animated, CFTimeInterval duration) {
    BOOL shouldAnimate = animated && BCVAnimationsAllowed();
    // 即时外观更新必须同时移除旧的显式颜色动画，否则 presentation 会暂时盖住新值。
    if (!shouldAnimate) [layer removeAnimationForKey:keyPath];
    id oldValue = nil;
    @try { oldValue = [layer valueForKeyPath:keyPath]; } @catch (NSException *exception) {}
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    @try { [layer setValue:value forKeyPath:keyPath]; } @catch (NSException *exception) {}
    [CATransaction commit];

    if (!shouldAnimate || !oldValue) return;
    CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:keyPath];
    animation.fromValue = oldValue;
    animation.toValue = value;
    animation.duration = duration;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [layer addAnimation:animation forKey:keyPath];
}

// 只探测用户数据路径，不猜测 /var/jb 或随机 .jbroot 安装根。
static NSArray<NSString *> *BCVExternalGlyphPaths(void) {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSString *relative = @"Preferences/com.brkr1.tweaks.betterccvpn/CustomGlyph.png";
    // 优先提供 Filza 可直接进入的稳定路径；沙盒/映射拒绝时保留宿主 Library 后备。
    NSArray *libraries = @[@"/var/mobile/Library", @"/private/var/mobile/Library",
        NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject ?: @""];
    for (NSString *library in libraries) {
        if (![library isAbsolutePath]) continue;
        NSString *path = [library stringByAppendingPathComponent:relative];
        if (![paths containsObject:path]) [paths addObject:path];
    }
    return paths;
}

static NSArray *BCVGlyphMetadata(NSString *path, BOOL isDirectory) {
    NSError *error = nil;
    NSDictionary *a = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:&error];
    // 目录不记录 mtime/size：生成说明文件不能让我们自己不断触发重载。
    return @[path, a[NSFileType] ?: @"missing", a[NSFileSystemNumber] ?: @0,
        a[NSFileSystemFileNumber] ?: @0, a[NSFilePosixPermissions] ?: @0,
        a[NSFileOwnerAccountID] ?: @0, a[NSFileGroupOwnerAccountID] ?: @0,
        @([[NSFileManager defaultManager] isReadableFileAtPath:path]),
        isDirectory ? @([[NSFileManager defaultManager] isWritableFileAtPath:path]) : @0,
        isDirectory ? @0 : (a[NSFileSize] ?: @0),
        isDirectory ? @0 : (a[NSFileModificationDate] ?: @0),
        error.domain ?: @"", @(error.code)];
}

static NSArray *BCVGlyphSignature(NSArray<NSString *> *paths, NSUInteger externalCount) {
    NSMutableArray *result = [NSMutableArray array];
    for (NSUInteger i = 0; i < paths.count; i++) {
        NSString *path = paths[i];
        [result addObject:BCVGlyphMetadata(path, NO)];
        if (i < externalCount) {
            NSString *directory = path.stringByDeletingLastPathComponent;
            [result addObject:BCVGlyphMetadata(directory, YES)];
            [result addObject:BCVGlyphMetadata(directory.stringByDeletingLastPathComponent, YES)];
        }
    }
    return result;
}

static uint32_t BCVReadBigEndian32(const unsigned char *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

static UIImage *BCVReadCustomPNG(NSString *path, NSString **reason) {
    const NSUInteger maxBytes = 4 * 1024 * 1024;
    const NSUInteger maxSide = 2048;
    // O_NONBLOCK 防止 FIFO 阻塞 SpringBoard；只允许普通文件，不跟随素材符号链接。
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        *reason = [NSString stringWithFormat:@"无法打开：%s (errno=%d)", strerror(errno), errno];
        return nil;
    }
    struct stat before = {0}, after = {0};
    if (fstat(fd, &before) != 0 || !S_ISREG(before.st_mode) || before.st_size < 33 || before.st_size > (off_t)maxBytes) {
        close(fd);
        *reason = @"不是普通文件、PNG 头不足 33 字节，或文件超过 4 MiB";
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)before.st_size];
    NSUInteger offset = 0;
    while (offset < data.length) {
        ssize_t n = read(fd, (unsigned char *)data.mutableBytes + offset, data.length - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        offset += (NSUInteger)n;
    }
    BOOL stable = fstat(fd, &after) == 0 && before.st_size == after.st_size
        && before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec
        && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
        && before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec
        && before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec;
    close(fd);
    if (offset != data.length || !stable) {
        *reason = @"读取不完整或读取期间文件改变；请用完整文件原子替换后重开控制中心";
        return nil;
    }
    const unsigned char *p = data.bytes;
    static const unsigned char magic[] = {0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a};
    if (memcmp(p, magic, sizeof(magic)) || BCVReadBigEndian32(p + 8) != 13 || memcmp(p + 12, "IHDR", 4)) {
        *reason = @"不是 PNG（扩展名必须对应真实 PNG/IHDR）";
        return nil;
    }
    uint32_t width = BCVReadBigEndian32(p + 16), height = BCVReadBigEndian32(p + 20);
    if (!width || !height || width > maxSide || height > maxSide) {
        *reason = @"PNG 尺寸无效或任一边超过 2048 像素；建议 512×512 / 1024×1024";
        return nil;
    }
    // 在解码前已限文件长度和 IHDR 像素数，避免压缩炸弹；ImageIO 验证类型/完整性。
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data,
        (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache: @NO});
    CGImageRef cgImage = NULL;
    if (source && CGImageSourceGetType(source)
        && CFEqual(CGImageSourceGetType(source), CFSTR("public.png"))
        && CGImageSourceGetCount(source) == 1
        && CGImageSourceGetStatus(source) == kCGImageStatusComplete) {
        cgImage = CGImageSourceCreateImageAtIndex(source, 0,
            (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCacheImmediately: @YES});
    }
    UIImage *image = nil;
    if (cgImage && CGImageGetWidth(cgImage) == width && CGImageGetHeight(cgImage) == height
        && CGImageSourceGetStatusAtIndex(source, 0) == kCGImageStatusComplete) {
        image = [UIImage imageWithCGImage:cgImage];
    }
    if (cgImage) CGImageRelease(cgImage);
    if (source) CFRelease(source);
    *reason = image ? [NSString stringWithFormat:@"有效 PNG：%u×%u，%lu bytes", width, height, (unsigned long)data.length]
                    : @"PNG 不完整、无法解码或包含多个图像；使用静态 PNG";
    return image;
}

// 主线程使用；相同快照不反复写盘，也不向系统日志输出用户路径。
static BOOL BCVWriteGlyphNote(NSString *path, NSString *text, NSError **error) {
    NSFileManager *files = [NSFileManager defaultManager];
    NSDictionary *attributes = [files attributesOfItemAtPath:path error:NULL];
    if (attributes && ![attributes[NSFileType] isEqualToString:NSFileTypeRegular]) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteNoPermissionError
            userInfo:@{NSLocalizedDescriptionKey: @"说明/状态文件不是普通文件，拒绝覆盖"}];
        return NO;
    }
    static NSMutableDictionary<NSString *, NSString *> *lastNotes;
    if (!lastNotes) lastNotes = [NSMutableDictionary dictionary];
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    NSString *key = path.stringByResolvingSymlinksInPath;
    if ([lastNotes[key] isEqualToString:text] && [attributes[NSFileSize] unsignedLongLongValue] == data.length) return YES;
    BOOL written = [data writeToFile:path options:NSDataWritingAtomic error:error];
    if (written) lastNotes[key] = text;
    return written;
}

@interface BCVTileView ()
@property (nonatomic, assign, readwrite) BOOL connected;
@property (nonatomic, assign, readwrite) BOOL busy;
@property (nonatomic, assign) BOOL targetOn;
@property (nonatomic, assign) BOOL motionEnabled;
@end

@implementation BCVTileView {
    UIView *_shakeHost;
    UIView *_pressView;
    UIView *_glyphView;

    CAShapeLayer *_orbitTrack;
    CAShapeLayer *_pulseRing;
    CAShapeLayer *_globeFill;
    CAShapeLayer *_globe;
    CALayer *_customGlobeLayer;
    CALayer *_customGlobeMask;
    NSArray<NSArray *> *_customGlyphSignature;

    // 彗星：整个 layer 绕中心旋转，内部包含拖尾渐变、头部柔光、亮点。
    CALayer *_cometLayer;
    CAGradientLayer *_tailGradient;
    CAShapeLayer *_tailMask;
    CAGradientLayer *_headHalo;
    CALayer *_headDot;
    CALayer *_headCore;

    CGSize _lastGlyphSize;
    CGSize _lastTileSize;
    NSUInteger _animationToken;
    BOOL _failureFeedbackActive;

    // 只在初始化、恢复显示及外观通知中更新；布局和逐帧动画不读偏好。
    NSDictionary<NSString *, id> *_appearanceValues;
    CGFloat _cometSize;
    CGFloat _rippleSize;
    CGFloat _glyphSize;
    CGFloat _vectorSize;
    CGFloat _rippleScale;
    UIColor *_cometColor;  // nil 表示保留 3.0.1 的蓝白渐变。
    UIColor *_rippleColor;
    UIColor *_glyphOnColor;
    UIColor *_glyphOffColor;
    UIColor *_vectorOnColor;
    UIColor *_vectorOffColor;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) [self bcv_commonInit];
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) [self bcv_commonInit];
    return self;
}

- (void)bcv_commonInit {
    self.backgroundColor = [UIColor clearColor];
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.accessibilityLabel = @"VPN 切换";
    self.accessibilityHint = @"轻点开关 VPN，长按选择 VPN";
    self.layer.masksToBounds = YES;
    self.layer.borderWidth = 0.0;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    _motionEnabled = YES;  // 图层初始化完成后再读取可选素材，避免过早缓存未应用的图像。

    // 所有状态始终透明；关闭/选中的系统背景均由宿主控制器负责。
    // 不自建材质视图，展开头部复用时也不会叠加第二层背景。

    _shakeHost = [[UIView alloc] initWithFrame:self.bounds];
    _shakeHost.userInteractionEnabled = NO;
    [self addSubview:_shakeHost];

    _pressView = [[UIView alloc] initWithFrame:self.bounds];
    _pressView.userInteractionEnabled = NO;
    [_shakeHost addSubview:_pressView];

    _glyphView = [[UIView alloc] initWithFrame:CGRectZero];
    _glyphView.userInteractionEnabled = NO;
    [_pressView addSubview:_glyphView];

    _orbitTrack = [CAShapeLayer layer];
    _orbitTrack.fillColor = [UIColor clearColor].CGColor;
    _orbitTrack.lineWidth = 1.0;
    _orbitTrack.lineCap = kCALineCapRound;
    [_glyphView.layer addSublayer:_orbitTrack];

    _pulseRing = [CAShapeLayer layer];
    _pulseRing.fillColor = [UIColor clearColor].CGColor;
    _pulseRing.strokeColor = BCVAccentBrightColor().CGColor;
    _pulseRing.lineWidth = 1.1;
    _pulseRing.opacity = 0.0;
    [_glyphView.layer addSublayer:_pulseRing];

    _globeFill = [CAShapeLayer layer];
    _globeFill.strokeColor = [UIColor clearColor].CGColor;
    [_glyphView.layer addSublayer:_globeFill];

    _globe = [CAShapeLayer layer];
    _globe.fillColor = [UIColor clearColor].CGColor;
    _globe.lineWidth = 1.65;
    _globe.lineCap = kCALineCapRound;
    _globe.lineJoin = kCALineJoinRound;
    [_glyphView.layer addSublayer:_globe];

    // PNG 仅提供 alpha 轮廓；独立配色只跟随实际连接态，不跟随目标态。
    // 使用 GPU mask，不在切换 / 动画帧中重读或重新生成染色位图。
    _customGlobeLayer = [CALayer layer];
    _customGlobeLayer.hidden = YES;
    _customGlobeMask = [CALayer layer];
    _customGlobeMask.contentsGravity = kCAGravityResizeAspect;
    _customGlobeLayer.mask = _customGlobeMask;
    [_glyphView.layer addSublayer:_customGlobeLayer];

    _cometLayer = [CALayer layer];
    _cometLayer.anchorPoint = CGPointMake(0.5, 0.5);
    _cometLayer.transform = CATransform3DMakeRotation(kBCVRestAngle, 0, 0, 1);
    _cometLayer.opacity = 0.0;
    [_glyphView.layer addSublayer:_cometLayer];

    _tailGradient = [CAGradientLayer layer];
    _tailGradient.startPoint = CGPointMake(0.30, 0.20);
    _tailGradient.endPoint = CGPointMake(0.95, 0.50);
    _tailGradient.colors = @[(id)[BCVAccentColor() colorWithAlphaComponent:0.0].CGColor,
                             (id)[BCVAccentColor() colorWithAlphaComponent:0.10].CGColor,
                             (id)[BCVAccentColor() colorWithAlphaComponent:0.55].CGColor,
                             (id)[BCVAccentBrightColor() colorWithAlphaComponent:1.0].CGColor];
    _tailGradient.locations = @[@0.0, @0.18, @0.62, @1.0];
    [_cometLayer addSublayer:_tailGradient];

    _tailMask = [CAShapeLayer layer];
    _tailMask.fillColor = [UIColor whiteColor].CGColor;
    _tailMask.strokeColor = [UIColor clearColor].CGColor;
    _tailGradient.mask = _tailMask;

    _headHalo = [CAGradientLayer layer];
    _headHalo.type = kCAGradientLayerRadial;
    _headHalo.startPoint = CGPointMake(0.5, 0.5);
    _headHalo.endPoint = CGPointMake(1.0, 1.0);
    _headHalo.colors = @[(id)[BCVAccentBrightColor() colorWithAlphaComponent:0.86].CGColor,
                         (id)[BCVAccentColor() colorWithAlphaComponent:0.36].CGColor,
                         (id)[BCVAccentColor() colorWithAlphaComponent:0.0].CGColor];
    _headHalo.locations = @[@0.0, @0.40, @1.0];
    _headHalo.opacity = 0.0;
    [_cometLayer addSublayer:_headHalo];

    _headDot = [CALayer layer];
    _headDot.backgroundColor = BCVAccentBrightColor().CGColor;
    _headDot.cornerRadius = 1.75;
    // 头部加一层同色辉光，让彗星看起来在发光，而不是一个实心点。
    _headDot.shadowColor = BCVAccentBrightColor().CGColor;
    _headDot.shadowOpacity = 0.95f;
    _headDot.shadowRadius = 4.0;
    _headDot.shadowOffset = CGSizeZero;
    [_cometLayer addSublayer:_headDot];

    _headCore = [CALayer layer];
    _headCore.backgroundColor = [UIColor whiteColor].CGColor;
    _headCore.cornerRadius = 0.75;
    [_cometLayer addSublayer:_headCore];

    [self bcv_updateCachedAppearance];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(bcv_appearanceDidChange:)
        name:BCVAppearanceDidChangeNotification object:nil];
    [self reloadCustomGlyphIfNeeded];
    [self bcv_applyPaletteAnimated:NO];
    [self setNeedsLayout];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self
        name:BCVAppearanceDidChangeNotification object:nil];
}

#pragma mark - 外观快照（只在主线程接入，不改变 VPN 状态或轨道相位）

- (void)bcv_updateCachedAppearance {
    NSDictionary<NSString *, id> *values = BCVAppearanceValues();
    if ([_appearanceValues isEqualToDictionary:values]) return;
    _appearanceValues = [values copy];
    _cometSize = [_appearanceValues[BCVCometSizeKey] doubleValue];
    _rippleSize = [_appearanceValues[BCVRippleSizeKey] doubleValue];
    _glyphSize = [_appearanceValues[BCVGlyphSizeKey] doubleValue];
    _vectorSize = [_appearanceValues[BCVVectorSizeKey] doubleValue];
    NSString *comet = _appearanceValues[BCVCometColorKey];
    _cometColor = [comet isEqualToString:@"default"] ? nil
        : BCVAppearanceColor(comet, BCVAccentColor());
    _rippleColor = BCVAppearanceColor(_appearanceValues[BCVRippleColorKey], BCVAccentBrightColor());
    _glyphOnColor = BCVAppearanceColor(_appearanceValues[BCVGlyphOnColorKey],
        [UIColor colorWithRed:0.04 green:0.40 blue:0.98 alpha:1.0]);
    _glyphOffColor = BCVAppearanceColor(_appearanceValues[BCVGlyphOffColorKey],
        [UIColor colorWithWhite:1.0 alpha:0.95]);
    _vectorOnColor = BCVAppearanceColor(_appearanceValues[BCVVectorOnColorKey],
        [UIColor colorWithRed:0.04 green:0.40 blue:0.98 alpha:1.0]);
    _vectorOffColor = BCVAppearanceColor(_appearanceValues[BCVVectorOffColorKey],
        [UIColor colorWithWhite:1.0 alpha:0.95]);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self bcv_rebuildPaths];
    [self bcv_applyColorsAnimated:NO];
    [CATransaction commit];
}

- (void)bcv_reloadAppearanceIfNeeded {
    BCVAppearanceReload();
    [self bcv_updateCachedAppearance];
}

- (void)bcv_appearanceDidChange:(NSNotification *)notification {
    (void)notification;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self bcv_updateCachedAppearance]; });
        return;
    }
    [self bcv_updateCachedAppearance];
}

#pragma mark - 可选地球素材

- (void)reloadCustomGlyphIfNeeded {
    NSArray<NSString *> *externalPaths = BCVExternalGlyphPaths();
    NSMutableArray<NSString *> *paths = [externalPaths mutableCopy];
    NSBundle *bundle = [NSBundle bundleForClass:[BCVTileView class]];
    NSString *bundlePath = [bundle.resourcePath stringByAppendingPathComponent:@"CustomGlyph.png"];
    if (bundlePath && ![paths containsObject:bundlePath]) [paths addObject:bundlePath];
    NSArray *signature = BCVGlyphSignature(paths, externalPaths.count);
    if ([_customGlyphSignature isEqualToArray:signature]) return;
    _customGlyphSignature = [signature copy];

    UIImage *image = nil;
    NSString *selectedPath = nil;
    NSMutableString *probes = [NSMutableString string];
    for (NSString *path in paths) {
        NSString *reason = nil;
        // 已找到优先素材后不再解码后备，但仍列出其实际路径和元数据。
        if (!image) {
            image = BCVReadCustomPNG(path, &reason);
            if (image) selectedPath = path;
        } else {
            reason = @"未选用：已有更高优先级的有效 PNG";
        }
        [probes appendFormat:@"\n路径：%@\n解析路径：%@\n元数据：%@\n结果：%@\n",
            path, path.stringByResolvingSymlinksInPath, BCVGlyphMetadata(path, NO), reason];
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _customGlobeMask.contents = (__bridge id)image.CGImage;
    _customGlobeLayer.hidden = (image == nil);
    // PNG 仅替换地球；外环、涟漪、彗星及其动画不变。
    _globe.hidden = (image != nil);
    _globeFill.hidden = (image != nil);
    [CATransaction commit];

    // 首次使用/目录元数据改变才按需创建用户目录；绝不写 bundle、移动素材或生成 PNG。
    NSFileManager *files = [NSFileManager defaultManager];
    NSMutableString *directoryAttempts = [NSMutableString string];
    for (NSString *path in externalPaths) {
        NSString *directory = path.stringByDeletingLastPathComponent;
        NSError *error = nil;
        BOOL directoryReady = [files createDirectoryAtPath:directory withIntermediateDirectories:YES
            attributes:@{NSFilePosixPermissions: @0755} error:&error];
        [directoryAttempts appendFormat:@"%@：%@\n", directory,
            directoryReady ? @"目录存在/创建成功" : (error.localizedDescription ?: @"无法创建")];
        if (!directoryReady) continue;
        NSString *readme = [NSString stringWithFormat:
            @"BetterCCVPN 可选地球 PNG（自动生成，不会自动启用）\n\n"
             "本进程可写说明目录：%@\n解析后的目录：%@\n"
             "将自己的透明底静态 PNG 命名为 CustomGlyph.png 放在：\n%@\n\n"
             "读取顺序：/var/mobile/Library → /private/var/mobile/Library → 宿主 NSUserDomain Library → 模块 bundle。\n"
             "/var 和 /private/var 通常是同一映射；以状态文件的实际探测结果为准。\n"
             "不要在随机 .jbroot 或 /var/jb 目录寻找/创建用户素材。\n"
             "显示规则：PNG 仅取透明轮廓，忽略原 RGB，保留 alpha；设置可独立调整大小/实际 ON 与 OFF 色。\n"
             "默认未连接白色、确认已连接后蓝色；连接中按实际状态而非目标状态选色。\n"
             "限制：普通文件（非符号链接），最多 4 MiB，每边 1–2048 px；建议 512 或 1024 px。\n"
             "不必改权限为 777；需 SpringBoard 用户可读，目录可遍历。\n"
             "完整文件原子替换后，关闭再打开控制中心。缺失/坏图尝试后备，再回退默认矢量。\n"
             "删除外部 PNG 仍可能选用 bundle PNG；所有 PNG 删除/改名后才恢复默认矢量。\n"
             "CustomGlyph-status.txt 记录实际选用路径/失败原因；只在元数据改变时更新，无弹窗。\n",
            directory, directory.stringByResolvingSymlinksInPath, path];
        NSString *status = [NSString stringWithFormat:
            @"BetterCCVPN CustomGlyph 加载快照（不是逐帧日志）\n"
             "实际显示：%@\n选用文件：%@\n可写素材目录：%@\n"
             "目录准备：\n%@\n探测结果（按优先级）：\n%@\n"
             "元数据数组依次为：路径、类型、设备、inode、权限、uid、gid、可读、目录可写、字节数、mtime、错误域、错误码。\n"
             "未改文件时不重新解码/写入；权限或文件内容改变但元数据不变时请 respring。\n",
            image ? @"自定义 PNG（仅地球）" : @"默认 CAShapeLayer 矢量地球",
            selectedPath ?: @"无", directory, directoryAttempts, probes];
        if (BCVWriteGlyphNote([directory stringByAppendingPathComponent:@"README-CustomGlyph.txt"], readme, &error)
            && BCVWriteGlyphNote([directory stringByAppendingPathComponent:@"CustomGlyph-status.txt"], status, &error)) break;
        [directoryAttempts appendFormat:@"写入说明/快照失败：%@\n", error.localizedDescription ?: @"未知错误"];
    }
}

#pragma mark - 布局

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    CGFloat side = MIN(CGRectGetWidth(bounds), CGRectGetHeight(bounds));
    if (side <= 0.0) return;

    CGFloat radius = MIN(18.0, MAX(13.0, side * 0.265));

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.cornerRadius = radius;
    _shakeHost.bounds = CGRectMake(0, 0, bounds.size.width, bounds.size.height);
    _shakeHost.center = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    // 不对正在做按压 transform 的视图设置 frame，避免重布局时中心/比例跳变。
    _pressView.bounds = _shakeHost.bounds;
    _pressView.center = CGPointMake(CGRectGetMidX(_shakeHost.bounds), CGRectGetMidY(_shakeHost.bounds));

    CGFloat glyphSide = BCVGlyphSideForTileSide(side);
    _glyphView.bounds = CGRectMake(0, 0, glyphSide, glyphSide);
    _glyphView.center = CGPointMake(CGRectGetMidX(_pressView.bounds), CGRectGetMidY(_pressView.bounds));

    // glyphSide 含 round；tile 边界可变而 glyph 尺寸不变，安全限幅仍须重算。
    if (!CGSizeEqualToSize(_lastGlyphSize, _glyphView.bounds.size)
        || !CGSizeEqualToSize(_lastTileSize, bounds.size)) {
        _lastGlyphSize = _glyphView.bounds.size;
        _lastTileSize = bounds.size;
        [self bcv_rebuildPaths];
    }
    [CATransaction commit];
}

- (void)bcv_rebuildPaths {
    CGSize size = _glyphView.bounds.size;
    CGFloat side = MIN(size.width, size.height);
    if (side <= 0.0) return;
    CGPoint center = CGPointMake(size.width / 2.0, size.height / 2.0);

    // 3.1 的基准半径/描边专供 PNG、涟漪；矢量大小不影响它们的几何。
    CGFloat globeRadius = side * 0.209;
    CGFloat globeLineWidth = MAX(1.4, side * 0.028);
    CGFloat orbitRadius = side * kBCVOrbitRadiusRatio;   // B：外圈细环，约 1.30×地球半径

    _orbitTrack.lineWidth = MAX(kBCVOrbitMinLineWidth, side * kBCVOrbitLineWidthRatio);  // 细环
    CGFloat safeRadius = BCVEffectSafeRadius(self.bounds);
    // 含半描边的全半径同时受轨道内侧留白及 tile 安全圆限制；描边与主体同比例缩放。
    CGFloat vectorLimit = MIN(MAX(0.0, orbitRadius - _orbitTrack.lineWidth - 0.5), safeRadius);
    CGFloat vectorScale = MIN(_vectorSize, vectorLimit / (globeRadius + globeLineWidth * 0.5));
    CGFloat vectorRadius = globeRadius * vectorScale;
    _globe.lineWidth = globeLineWidth * vectorScale;
    CGFloat cometRoom = MAX(0.0, safeRadius - orbitRadius);
    CGFloat cometScale = kBCVEffectSizeScale * _cometSize;
    CGFloat rippleRadius = MIN(globeRadius + globeLineWidth * 0.75, safeRadius);
    _pulseRing.lineWidth = MIN(MAX(0.7, side * 0.017) * kBCVEffectSizeScale * _rippleSize,
        2.0 * MAX(0.0, safeRadius - rippleRadius));

    CGRect globeRect = CGRectMake(center.x - vectorRadius, center.y - vectorRadius,
                                  vectorRadius * 2.0, vectorRadius * 2.0);
    UIBezierPath *globePath = [UIBezierPath bezierPathWithOvalInRect:globeRect];
    CGRect meridianRect = CGRectMake(center.x - vectorRadius * 0.43, center.y - vectorRadius,
                                     vectorRadius * 0.86, vectorRadius * 2.0);
    [globePath appendPath:[UIBezierPath bezierPathWithOvalInRect:meridianRect]];
    CGRect equatorRect = CGRectMake(center.x - vectorRadius, center.y - vectorRadius * 0.38,
                                    vectorRadius * 2.0, vectorRadius * 0.76);
    [globePath appendPath:[UIBezierPath bezierPathWithOvalInRect:equatorRect]];

    _globe.path = globePath.CGPath;
    _globeFill.path = [UIBezierPath bezierPathWithOvalInRect:globeRect].CGPath;
    // 仅 PNG 围绕原中心缩放。保持默认外接框；固定轨道内侧包围框及
    // tile 安全圆同时限幅，避免大倍率、任意实心方图、抖动/回弹越界。
    CGFloat pngLimit = MIN(MAX(0.0, orbitRadius - _orbitTrack.lineWidth - 0.5),
        safeRadius * M_SQRT1_2);
    CGFloat pngHalfSide = MIN((globeRadius + globeLineWidth * 0.5) * _glyphSize, pngLimit);
    _customGlobeLayer.frame = CGRectMake(center.x - pngHalfSide, center.y - pngHalfSide,
        2.0 * pngHalfSide, 2.0 * pngHalfSide);
    // mask 使用本层局部 bounds，不拿父层 frame；横竖 PNG 均等比居中。
    _customGlobeMask.frame = _customGlobeLayer.bounds;


    CGPathRef orbitPath = [UIBezierPath bezierPathWithOvalInRect:
        CGRectMake(center.x - orbitRadius, center.y - orbitRadius,
                   orbitRadius * 2.0, orbitRadius * 2.0)].CGPath;
    _orbitTrack.path = orbitPath;

    // 涟漪仍从 3.1 基准地球外沿扩散，不跟随独立矢量大小；路径以地球圆心为中心，
    // 同时必须给 layer 一个覆盖整个 glyph 的 bounds，
    // 否则 transform.scale 会绕 (0,0) 放大，光波会整体往右下漂。
    UIBezierPath *ripplePath = [UIBezierPath bezierPathWithOvalInRect:
        CGRectMake(center.x - rippleRadius, center.y - rippleRadius,
                   rippleRadius * 2.0, rippleRadius * 2.0)];
    _pulseRing.bounds = CGRectMake(0, 0, size.width, size.height);
    _pulseRing.position = center;
    _pulseRing.path = ripplePath.CGPath;

    // 尾巴：从 -tailSpan 到 0（头部在 3 点钟方向），由 cometLayer 整体旋转。
    // 做一个“头粗尾尖”的水滴形，而不是等宽圆弧——等宽弧看起来像进度环。
    CGFloat tailThickness = MIN(MAX(1.3, side * 0.038) * cometScale, 2.0 * cometRoom);
    UIBezierPath *tailPath = [UIBezierPath bezierPath];
    const NSInteger tailSteps = 64;
    for (NSInteger i = 0; i <= tailSteps; i++) {
        CGFloat f = (CGFloat)i / (CGFloat)tailSteps;
        CGFloat angle = -kBCVTailSpan + kBCVTailSpan * f;
        CGFloat thickness = tailThickness * pow(f, 0.95);
        CGFloat radius = orbitRadius + thickness * 0.5;
        CGPoint point = CGPointMake(center.x + radius * cos(angle),
                                    center.y + radius * sin(angle));
        if (i == 0) [tailPath moveToPoint:point];
        else [tailPath addLineToPoint:point];
    }
    for (NSInteger i = tailSteps; i >= 0; i--) {
        CGFloat f = (CGFloat)i / (CGFloat)tailSteps;
        CGFloat angle = -kBCVTailSpan + kBCVTailSpan * f;
        CGFloat thickness = tailThickness * pow(f, 0.95);
        CGFloat radius = orbitRadius - thickness * 0.5;
        CGPoint point = CGPointMake(center.x + radius * cos(angle),
                                    center.y + radius * sin(angle));
        [tailPath addLineToPoint:point];
    }
    [tailPath closePath];
    _tailMask.frame = CGRectMake(0, 0, size.width, size.height);
    _tailMask.path = tailPath.CGPath;

    _tailGradient.frame = CGRectMake(0, 0, size.width, size.height);
    CGFloat tailAngle = -kBCVTailSpan;
    _tailGradient.startPoint = CGPointMake((center.x + orbitRadius * cos(tailAngle)) / size.width,
                                           (center.y + orbitRadius * sin(tailAngle)) / size.height);
    _tailGradient.endPoint = CGPointMake((center.x + orbitRadius) / size.width,
                                         center.y / size.height);

    CGPoint head = CGPointMake(center.x + orbitRadius, center.y);
    // 柔光是方形图层，按最远角而非仅半边估算，并计入成功时 1.28× 弹跳。
    // 3.6 放大光晕并提高亮度，让彗星有明显的发光感。
    CGFloat haloSize = MIN(side * 0.22 * cometScale, cometRoom * M_SQRT2 / 1.28);
    _headHalo.bounds = CGRectMake(0, 0, haloSize, haloSize);
    _headHalo.position = head;

    CGFloat dotDiameter = MIN(MAX(2.3, side * 0.049) * cometScale, 2.0 * cometRoom);
    _headDot.bounds = CGRectMake(0, 0, dotDiameter, dotDiameter);
    _headDot.position = head;
    _headDot.cornerRadius = dotDiameter / 2.0;
    _headDot.shadowPath = [UIBezierPath bezierPathWithOvalInRect:_headDot.bounds].CGPath;

    CGFloat coreDiameter = dotDiameter * 0.44;
    _headCore.bounds = CGRectMake(0, 0, coreDiameter, coreDiameter);
    _headCore.position = head;
    _headCore.cornerRadius = coreDiameter / 2.0;

    _cometLayer.bounds = CGRectMake(0, 0, size.width, size.height);
    _cometLayer.position = center;

    CGFloat rippleExtent = rippleRadius + _pulseRing.lineWidth * 0.5;
    _rippleScale = rippleExtent > 0.0 ? MAX(1.0, MIN(1.72 * kBCVEffectSizeScale * _rippleSize,
        safeRadius / rippleExtent)) : 1.0;
    // 正在播放时只改终值，保留原 beginTime/duration；不重启成功反馈。
    CAAnimationGroup *pulse = (CAAnimationGroup *)[_pulseRing animationForKey:@"pulse"];
    if ([pulse isKindOfClass:[CAAnimationGroup class]]) {
        CAAnimationGroup *updated = [pulse copy];
        NSMutableArray<CAAnimation *> *animations = [NSMutableArray array];
        for (CAAnimation *animation in pulse.animations) {
            CAAnimation *child = [animation copy];
            if ([child isKindOfClass:[CABasicAnimation class]]
                && [((CABasicAnimation *)child).keyPath isEqualToString:@"transform.scale"]) {
                ((CABasicAnimation *)child).toValue = @(_rippleScale);
            }
            [animations addObject:child];
        }
        updated.animations = animations;
        [_pulseRing addAnimation:updated forKey:@"pulse"];
    }

    // 只更新几何，不重设彗星角度/重启动画。大小切换时继承现有 spin/settle 相位。
}

#pragma mark - 状态

- (void)setConnected:(BOOL)connected animated:(BOOL)animated {
    if (_connected == connected) {
        [self bcv_updateAccessibility];
        if (connected && !_busy && self.motionEnabled) [self bcv_startIdleOrbit];
        return;
    }
    _connected = connected;
    if (_busy) {
        // 连接过程中也只按真实状态选择矢量/PNG ON/OFF 颜色，不等 targetOn 或 finish。
        [self bcv_applyColorsAnimated:animated];
        return;
    }

    [self bcv_applyPaletteAnimated:animated];
    if (connected) {
        [self bcv_setCometAngle:kBCVRestAngle immediately:YES];
        if (self.motionEnabled) [self bcv_startIdleOrbit];
    } else {
        [self bcv_stopOrbitAnimations];
    }
    [self bcv_updateAccessibility];
}

- (void)setBusy:(BOOL)busy targetingOn:(BOOL)targetOn {
    if (busy) {
        _failureFeedbackActive = NO;
        _busy = YES;
        _targetOn = targetOn;
        [self bcv_stopSettle];
        [self bcv_applyPaletteAnimated:YES];
        [self bcv_animateCometOpacity:1.0];
        if (self.motionEnabled) [self bcv_startSpinWithDuration:kBCVBusyOrbitDuration];
    } else if (_busy) {
        _busy = NO;
        [self bcv_stopOrbitAnimations];
        [self bcv_applyPaletteAnimated:YES];
    }
    [self bcv_updateAccessibility];
}

- (void)finishBusyWithConnected:(BOOL)connected success:(BOOL)success {
    _failureFeedbackActive = NO;
    _busy = NO;
    _connected = connected;
    NSUInteger token = ++_animationToken;

    if (!success) {
        [self bcv_stopOrbitAnimations];
        [self bcv_applyPaletteAnimated:YES];
        [self playFailure];
        [self bcv_updateAccessibility];
        return;
    }

    if (connected) {
        [self bcv_applyPaletteAnimated:YES];
        [self bcv_settleToRestWithCompletion:^{
            if (token != self->_animationToken) return;
            if (self.connected && self.motionEnabled) [self bcv_startIdleOrbit];
        }];
        [self bcv_playSuccessPulse];
    } else {
        [self bcv_stopOrbitAnimations];
        [self bcv_applyPaletteAnimated:YES];
    }
    [self bcv_updateAccessibility];
}

- (void)playFailure {
    NSUInteger token = ++_animationToken;
    _failureFeedbackActive = YES;
    UIColor *danger = BCVDangerColor();
    [self bcv_stopOrbitAnimations];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _cometLayer.opacity = 1.0;
    [CATransaction commit];

    [self bcv_applyCometColorsAnimated:YES];
    BCVSetLayerValue(self.layer, @"borderColor",
                     BCVCGColor([danger colorWithAlphaComponent:0.32].CGColor), YES, 0.12);

    CAKeyframeAnimation *shake = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
    shake.values = @[@0.0, @-4.0, @4.0, @-3.0, @3.0, @-1.0, @0.0];
    shake.duration = 0.38;
    shake.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_shakeHost.layer addAnimation:shake forKey:@"tile.shake"];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.55 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (token != self->_animationToken) return;
        self->_failureFeedbackActive = NO;
        [self bcv_applyPaletteAnimated:YES];
        [self bcv_updateAccessibility];
    });
}

#pragma mark - 配色

- (void)bcv_applyPaletteAnimated:(BOOL)animated {
    [self bcv_applyColorsAnimated:animated];
    [self bcv_animateCometOpacity:_busy ? 1.0 : 0.0];
    BCVSetLayerValue(_headHalo, @"opacity", @(_busy ? 0.95 : 0.0), animated, 0.32);
}

// 独立于显隐/转动状态；实时外观通知只调用这里，不触发 spin、settle 或 opacity。
- (void)bcv_applyColorsAnimated:(BOOL)animated {
    BOOL on = _connected;
    BOOL busy = _busy;

    // 状态仅改变图形配色，不改变透明背景或叠加连接态 overlay。

    // 轨道始终使用原始状态色；矢量/PNG 自定义色及 alpha 不得污染常驻外圈。
    UIColor *stateInk = on
        ? [UIColor colorWithRed:0.04 green:0.40 blue:0.98 alpha:1.0]
        : [UIColor colorWithWhite:1.0 alpha:0.95];
    UIColor *vectorInk = on ? _vectorOnColor : _vectorOffColor;
    UIColor *pngInk = on ? _glyphOnColor : _glyphOffColor;

    BCVSetLayerValue(_globe, @"strokeColor", BCVCGColor(vectorInk.CGColor), animated, 0.32);
    BCVSetLayerValue(_customGlobeLayer, @"backgroundColor", BCVCGColor(pngInk.CGColor), animated, 0.32);
    BCVSetLayerValue(_globeFill, @"fillColor",
                     BCVCGColor((on ? BCVColorWithRelativeAlpha(vectorInk, 0.10) : [UIColor clearColor]).CGColor),
                     animated, 0.32);
    // B 方案：外圈细环常驻。未连接白色淡环，连上后跟随地球变蓝并稍微提亮；
    // 连接中再亮一档，作为彗星轨道的底环。
    UIColor *ringColor = on
        ? [stateInk colorWithAlphaComponent:busy ? 0.85 : 0.52]
        : [[UIColor whiteColor] colorWithAlphaComponent:busy ? 0.62 : 0.36];
    BCVSetLayerValue(_orbitTrack, @"strokeColor", BCVCGColor(ringColor.CGColor), animated, 0.28);
    BCVSetLayerValue(_orbitTrack, @"opacity", @1.0, animated, 0.20);

    [self bcv_applyCometColorsAnimated:animated];
    BCVSetLayerValue(_pulseRing, @"strokeColor", BCVCGColor(_rippleColor.CGColor), animated, 0.32);
}

- (void)bcv_applyCometColorsAnimated:(BOOL)animated {
    UIColor *accent = _cometColor ?: BCVAccentColor();
    UIColor *bright = _cometColor ?: [UIColor colorWithRed:0.38 green:0.70 blue:1.0 alpha:1.0];
    UIColor *tip = _cometColor ?: [UIColor whiteColor];
    if (_failureFeedbackActive) {
        // 失败红色优先于自定义色；期间刷新外观不会提前恢复蓝/自定义色。
        UIColor *danger = BCVDangerColor();
        BCVSetLayerValue(_tailGradient, @"colors", @[
            (id)[danger colorWithAlphaComponent:0.0].CGColor,
            (id)[danger colorWithAlphaComponent:0.10].CGColor,
            (id)[danger colorWithAlphaComponent:0.70].CGColor,
            (id)danger.CGColor,
        ], animated, 0.12);
        BCVSetLayerValue(_headHalo, @"colors", @[
            (id)[danger colorWithAlphaComponent:0.82].CGColor,
            (id)[danger colorWithAlphaComponent:0.32].CGColor,
            (id)[danger colorWithAlphaComponent:0.0].CGColor,
        ], animated, 0.12);
        BCVSetLayerValue(_headDot, @"backgroundColor", BCVCGColor(danger.CGColor), animated, 0.12);
        BCVSetLayerValue(_headDot, @"shadowColor", BCVCGColor(danger.CGColor), animated, 0.12);
        BCVSetLayerValue(_headCore, @"backgroundColor", BCVCGColor([UIColor whiteColor].CGColor), animated, 0.12);
        return;
    }
    BCVSetLayerValue(_tailGradient, @"colors", @[
        (id)BCVColorWithRelativeAlpha(accent, 0.0).CGColor,
        (id)BCVColorWithRelativeAlpha(bright, 0.46).CGColor,
        (id)BCVColorWithRelativeAlpha(bright, 1.0).CGColor,
        (id)tip.CGColor,
    ], animated, 0.32);
    BCVSetLayerValue(_headHalo, @"colors", @[
        (id)BCVColorWithRelativeAlpha(bright, 0.86).CGColor,
        (id)BCVColorWithRelativeAlpha(accent, 0.38).CGColor,
        (id)BCVColorWithRelativeAlpha(accent, 0.0).CGColor,
    ], animated, 0.32);
    BCVSetLayerValue(_headDot, @"backgroundColor", BCVCGColor(bright.CGColor), animated, 0.32);
    BCVSetLayerValue(_headDot, @"shadowColor", BCVCGColor(bright.CGColor), animated, 0.32);
    BCVSetLayerValue(_headCore, @"backgroundColor", BCVCGColor(tip.CGColor), animated, 0.32);
}

- (void)bcv_animateCometOpacity:(CGFloat)opacity {
    if (!BCVAnimationsAllowed()) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _cometLayer.opacity = (float)opacity;
        [CATransaction commit];
        return;
    }
    CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:@"opacity"];
    animation.fromValue = @(_cometLayer.opacity);
    animation.toValue = @(opacity);
    animation.duration = 0.32;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [_cometLayer addAnimation:animation forKey:@"comet.opacity"];
    _cometLayer.opacity = (float)opacity;
}

- (void)bcv_updateAccessibility {
    if (_busy) {
        self.accessibilityValue = _targetOn ? @"正在连接" : @"正在断开";
    } else {
        self.accessibilityValue = _connected ? @"已连接" : @"未连接";
    }
}

#pragma mark - 轨道动画

- (CGFloat)bcv_currentCometAngle {
    CALayer *layer = _cometLayer.presentationLayer ?: _cometLayer;
    CATransform3D transform = layer.transform;
    return atan2(transform.m12, transform.m11);
}

- (void)bcv_setCometAngle:(CGFloat)angle immediately:(BOOL)immediately {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _cometLayer.transform = CATransform3DMakeRotation(angle, 0, 0, 1);
    [CATransaction commit];
}

- (void)bcv_startSpinWithDuration:(NSTimeInterval)duration {
    if (!self.motionEnabled || !BCVAnimationsAllowed()) return;
    CGFloat angle = [self bcv_currentCometAngle];
    [self bcv_setCometAngle:angle immediately:YES];
    [_cometLayer removeAnimationForKey:@"comet.spin"];

    CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    spin.byValue = @(M_PI * 2.0);
    spin.duration = duration;
    spin.repeatCount = HUGE_VALF;
    spin.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    [_cometLayer addAnimation:spin forKey:@"comet.spin"];
}

- (void)bcv_startIdleOrbit {
    if (!self.connected || self.busy || !self.motionEnabled || !BCVAnimationsAllowed()) return;
    [self bcv_animateCometOpacity:1.0];
    BCVSetLayerValue(_headHalo, @"opacity", @0.95, YES, 0.25);
    [self bcv_startSpinWithDuration:kBCVIdleOrbitDuration];
}

- (void)bcv_stopSettle {
    [_cometLayer removeAnimationForKey:@"comet.settle"];
    [_pulseRing removeAnimationForKey:@"pulse"];
    [_headHalo removeAnimationForKey:@"head.pop"];
}

- (void)bcv_stopOrbitAnimations {
    [_cometLayer removeAnimationForKey:@"comet.spin"];
    [_cometLayer removeAnimationForKey:@"comet.settle"];
    [_pulseRing removeAnimationForKey:@"pulse"];
    [_headHalo removeAnimationForKey:@"head.pop"];
}

- (void)bcv_settleToRestWithCompletion:(void (^)(void))completion {
    CGFloat current = [self bcv_currentCometAngle];
    [_cometLayer removeAnimationForKey:@"comet.spin"];
    [_cometLayer removeAnimationForKey:@"comet.settle"];

    CGFloat rest = kBCVRestAngle;
    CGFloat delta = rest - current;
    while (delta < 0.15) delta += M_PI * 2.0;

    CGFloat target = current + delta;
    CGFloat progress = delta / (M_PI * 2.0);
    NSTimeInterval duration = 0.52 + 0.24 * MIN(1.0, progress);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _cometLayer.transform = CATransform3DMakeRotation(target, 0, 0, 1);
    [CATransaction commit];

    CABasicAnimation *settle = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    settle.fromValue = @(current);
    settle.toValue = @(target);
    settle.duration = duration;
    settle.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];

    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self->_cometLayer.transform = CATransform3DMakeRotation(kBCVRestAngle, 0, 0, 1);
        [CATransaction commit];
        if (completion) completion();
    }];
    [_cometLayer addAnimation:settle forKey:@"comet.settle"];
    [CATransaction commit];
}

- (void)bcv_playSuccessPulse {
    // 保留 3.0.1 Reduce Motion 行为：不播放涟漪；自定义外观不会绕过此开关。
    if (!BCVAnimationsAllowed() || !self.motionEnabled) return;
    BCVSetLayerValue(_pulseRing, @"strokeColor", BCVCGColor(_rippleColor.CGColor), NO, 0.0);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _pulseRing.opacity = 0.0;
    _pulseRing.transform = CATransform3DIdentity;
    [CATransaction commit];

    CABasicAnimation *scale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    scale.fromValue = @1.0;
    // 目标倍率由几何重建缓存；逐次事件不读偏好，也不覆盖自定义涟漪颜色。
    scale.toValue = @(_rippleScale);
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @0.52;
    fade.toValue = @0.0;
    CAAnimationGroup *pulse = [CAAnimationGroup animation];
    pulse.animations = @[scale, fade];
    pulse.duration = 0.62;
    pulse.beginTime = [_pulseRing convertTime:CACurrentMediaTime() fromLayer:nil];
    pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [_pulseRing addAnimation:pulse forKey:@"pulse"];

    // 头部只做一个很轻的亮点呼吸，不做整块背景泛光。
    CAKeyframeAnimation *pop = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    pop.values = @[@1.0, @1.28, @1.0];
    pop.keyTimes = @[@0.0, @0.35, @1.0];
    pop.duration = 0.55;
    pop.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [_headHalo addAnimation:pop forKey:@"head.pop"];
}

#pragma mark - 持续动画开关

- (void)setMotionEnabled:(BOOL)enabled {
    if (enabled) {
        [self bcv_reloadAppearanceIfNeeded];
        [self reloadCustomGlyphIfNeeded];
    }
    if (_motionEnabled == enabled) return;
    _motionEnabled = enabled;
    if (!enabled) {
        [self bcv_stopOrbitAnimations];
        [self bcv_setCometAngle:kBCVRestAngle immediately:YES];
    } else if (self.connected && !self.busy) {
        [self bcv_startIdleOrbit];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (self.traitCollection.userInterfaceStyle != previousTraitCollection.userInterfaceStyle) {
        [self bcv_applyPaletteAnimated:NO];
    }
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        [self bcv_reloadAppearanceIfNeeded];
        [self reloadCustomGlyphIfNeeded];
    }
    if (!self.window) {
        [self bcv_stopOrbitAnimations];
    } else if (self.connected && !self.busy && self.motionEnabled) {
        [self bcv_startIdleOrbit];
    }
}

#pragma mark - 按压反馈

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    [self setPressed:YES];
}

- (void)setPressed:(BOOL)pressed {
    if (!BCVAnimationsAllowed()) {
        _pressView.transform = CGAffineTransformIdentity;
        return;
    }
    if (!pressed) {
        [self bcv_releasePress];
        return;
    }
    [UIView animateWithDuration:0.14 delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self->_pressView.transform = CGAffineTransformMakeScale(0.90, 0.90);
    } completion:nil];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    [self bcv_releasePress];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    [self bcv_releasePress];
}

- (void)bcv_releasePress {
    [UIView animateWithDuration:0.42 delay:0
         usingSpringWithDamping:0.62 initialSpringVelocity:0.5
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self->_pressView.transform = CGAffineTransformIdentity;
    } completion:nil];
}

@end
