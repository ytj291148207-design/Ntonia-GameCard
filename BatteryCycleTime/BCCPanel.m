//
//  BCCPanel.m
//  BatteryCycleTime 控制中心模块
//
//  数据来源有两个，优先级从高到低：
//    1. 同进程的 BatteryCycleTimeBridge（tweak 注入在 SpringBoard 里，拿的是内存里的
//       gState，5 秒采样一次，永远是最新的）；
//    2. state.plist（tweak 被 Choicy 之类挡掉时的兜底，最多落后 30 秒）。
//
//  收起态是 1×1 的一格：只有一个 logo。
//  单击整格（不是长按）就让 CC 把 platter 撑开，展开后是三列（图标 / 时长 / 名称）
//  + 一条「☀ 23% ▰▰▰▰ 77% ☾」通栏渐变条。
//
//  长按必须完整留给系统（进入编辑 / 拖动排序）。4.4 之前 tap 手势不看按压时长，
//  手指按住一秒再抬起，只要没移动照样会被认成单击；这时 CC 已经在编辑态里，
//  再补一条展开/收起命令就会把模块容器卡在动画中间，表现为整个控制中心点不动。
//  现在 0.6 秒以上的按压不当作单击，被系统长按接管过的那一次抬手也作废。
//
//  4.24.8 起不再自己铺任何底色：底板完全交给系统那层 platter 毛玻璃，
//  它会跟着壁纸 / 背景取样，深浅和偏色都是系统在算，模糊透过来的颜色每处都不一样。
//  真机实测这块 platter 连浅色模式下也是深灰玻璃，所以文字固定纯白，
//  不跟系统外观走——动态色在浅色模式下会把字写成近黑，压在深玻璃上直接看不见。
//

#import "BCCPanel.h"
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static NSString * const BCCStateFile = @"/var/mobile/Library/Preferences/BatteryCycleTime/state.plist";
static const CGFloat BCCExpandedHeight = 174.0;

#pragma mark - 颜色

// 控制中心的 platter 不分深浅模式都是一块深灰玻璃（浅色模式实测也是），
// 所以文字一律纯白，靠透明度分层级，浅色模式下也不会变成黑字消失。
static UIColor *BCCPrimaryText(void)   { return [UIColor colorWithWhite:1.00 alpha:1.00]; }
static UIColor *BCCSecondaryText(void) { return [UIColor colorWithWhite:1.00 alpha:0.88]; }
static UIColor *BCCTertiaryText(void)  { return [UIColor colorWithWhite:1.00 alpha:0.70]; }
static UIColor *BCCTrackColor(void)    { return [UIColor colorWithWhite:1.0 alpha:0.18]; }

// 图标与渐变的色标固定在「亮黄→橙」「亮蓝→靛蓝」这一段，
// 两段一暖一冷，在浅色和深色毛玻璃上都分得开。
static UIColor *BCCSunTint(void) {
    return [UIColor colorWithRed:1.00 green:0.72 blue:0.10 alpha:1.0];
}
static UIColor *BCCMoonTint(void) {
    return [UIColor colorWithRed:0.30 green:0.50 blue:1.00 alpha:1.0];
}
static UIColor *BCCOrange(void) { return BCCSunTint(); }
static UIColor *BCCBlue(void)   { return BCCMoonTint(); }
static UIColor *BCCGreen(void) {
    return [UIColor colorWithRed:0.20 green:0.80 blue:0.36 alpha:1.0];
}

// 渐变条的四个端点。CGColor 不会跟着 traitCollection 走，深浅切换时要手动重设。
static void BCCApplyRingColors(CAGradientLayer *sun, CAGradientLayer *night,
                               UITraitCollection *traits) {
    BOOL dark = (traits.userInterfaceStyle == UIUserInterfaceStyleDark);
    UIColor *sunA = dark ? [UIColor colorWithRed:1.00 green:0.84 blue:0.36 alpha:1]
                         : [UIColor colorWithRed:1.00 green:0.80 blue:0.27 alpha:1];
    UIColor *sunB = dark ? [UIColor colorWithRed:1.00 green:0.64 blue:0.10 alpha:1]
                         : [UIColor colorWithRed:0.98 green:0.58 blue:0.02 alpha:1];
    UIColor *nightA = dark ? [UIColor colorWithRed:0.52 green:0.68 blue:1.00 alpha:1]
                           : [UIColor colorWithRed:0.42 green:0.60 blue:1.00 alpha:1];
    UIColor *nightB = dark ? [UIColor colorWithRed:0.24 green:0.42 blue:0.96 alpha:1]
                           : [UIColor colorWithRed:0.15 green:0.30 blue:0.85 alpha:1];
    sun.colors   = @[(id)sunA.CGColor, (id)sunB.CGColor];
    night.colors = @[(id)nightA.CGColor, (id)nightB.CGColor];
}

static void BCCSetText(UILabel *label, NSString *text) {
    if (![label.text isEqualToString:text]) label.text = text;
}

#pragma mark - 数据

// 与设置页同一个口径：只在心跳新鲜、屏幕亮着、距上次采样不到 6 秒时补最近这一小段，
// 让面板上的秒数真的在走，而不是每 5 秒跳一格。
@interface BCCSnapshot : NSObject
@property (nonatomic) double on;
@property (nonatomic) double off;
@property (nonatomic) BOOL active;
@property (nonatomic) BOOL hasStarted;
@property (nonatomic) BOOL screenOn;
@property (nonatomic) BOOL charging;
@property (nonatomic) BOOL lastTickScreenOn;
@property (nonatomic) NSInteger percent;
@property (nonatomic, strong) NSDate *start;
@property (nonatomic, strong) NSDate *end;
@property (nonatomic, strong) NSDate *lastTick;
@property (nonatomic, strong) NSDate *heartbeat;
+ (instancetype)current;
- (double)liveDelta;
@end

static double BCCDouble(id value) {
    return [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : 0;
}
static BOOL BCCBool(id value) {
    return [value respondsToSelector:@selector(boolValue)] ? [value boolValue] : NO;
}
static NSDate *BCCDate(id value) {
    return [value isKindOfClass:[NSDate class]] ? value : nil;
}

@implementation BCCSnapshot

+ (instancetype)current {
    NSDictionary *raw = nil;

    Class bridge = NSClassFromString(@"BatteryCycleTimeBridge");
    if (bridge && [bridge respondsToSelector:@selector(summary)]) {
        id summary = ((id (*)(id, SEL))objc_msgSend)(bridge, @selector(summary));
        if ([summary isKindOfClass:[NSDictionary class]]) raw = summary;
    }
    if (!raw) {
        NSData *data = [NSData dataWithContentsOfFile:BCCStateFile];
        if (data) {
            id plist = [NSPropertyListSerialization propertyListWithData:data
                                                                options:NSPropertyListImmutable
                                                                 format:NULL
                                                                  error:NULL];
            if ([plist isKindOfClass:[NSDictionary class]]) raw = plist;
        }
    }

    BCCSnapshot *s = [BCCSnapshot new];
    if (!raw) return s;

    // tweak 侧的桥用短键，state.plist 用长键，两边都认。
    s.on       = BCCDouble(raw[@"on"] ?: raw[@"screenOnSeconds"]);
    s.off      = BCCDouble(raw[@"off"] ?: raw[@"screenOffSeconds"]);
    s.active   = BCCBool(raw[@"active"]);
    s.hasStarted = BCCBool(raw[@"hasStarted"]);
    s.screenOn = BCCBool(raw[@"screenOn"] ?: raw[@"screenOnNow"]);
    s.charging = BCCBool(raw[@"charging"]);
    s.lastTickScreenOn = BCCBool(raw[@"lastTickScreenOn"]);
    s.percent  = (NSInteger)BCCDouble(raw[@"percent"] ?: raw[@"lastBatteryPercent"]);
    s.start    = BCCDate(raw[@"start"] ?: raw[@"cycleStart"]);
    s.end      = BCCDate(raw[@"end"] ?: raw[@"cycleEnd"]);
    s.lastTick = BCCDate(raw[@"lastTick"]);
    s.heartbeat = BCCDate(raw[@"heartbeat"] ?: raw[@"lastHeartbeat"]);
    return s;
}

- (double)liveDelta {
    if (!self.active || !self.lastTick || !self.heartbeat) return 0;
    NSTimeInterval age = [[NSDate date] timeIntervalSinceDate:self.heartbeat];
    if (age < 0 || age >= 120) return 0;
    NSTimeInterval delta = [[NSDate date] timeIntervalSinceDate:self.lastTick];
    if (delta <= 0 || delta >= 6.0) return 0;
    if (!self.lastTickScreenOn) return 0;
    return delta;
}

@end

#pragma mark - 排版小工具

static NSString *BCCTimeLong(double value) {
    NSInteger seconds = MAX(0, (NSInteger)value);
    return [NSString stringWithFormat:@"%ld:%02ld:%02ld",
            (long)(seconds / 3600), (long)((seconds % 3600) / 60), (long)(seconds % 60)];
}

static NSString *BCCPercentText(double part, double total) {
    if (total <= 0) return @"—";
    return [NSString stringWithFormat:@"%.0f%%", part / total * 100.0];
}

#pragma mark - 面板

@interface BCCPanelView : UIView
@property (nonatomic, strong) BCCSnapshot *snapshot;
@property (nonatomic) BOOL expanded;
// 进/出窗口时回调，控制器据此开关秒表（CC 容器不一定会走 viewWillAppear）。
@property (nonatomic, copy) void (^windowChanged)(BOOL inWindow);
// 单击整格时回调控制器，由它去请求 CC 展开/收起。
@property (nonatomic, copy) void (^tapHandler)(void);
- (void)refresh;
@end

@interface BCCPanelView ()
// 按下反馈：touchesBegan / Cancelled 先于方法定义调用，这里补个声明避免「找不到方法」。
- (void)pressIcon:(BOOL)pressed;
@end

@implementation BCCPanelView {
    // 展开态的所有内容都放在这一层里：布局按整卡尺寸算，最后整体缩到 90%。
    UIView *_contentView;

    // 收起态（1×1）：只有一枚 logo，没有时间、没有进度条。
    UIImageView *_compactIcon;

    // 展开态：标题行 + 三列（图标 / 时长 / 名称）+ 渐变比例条 + 脚注。
    UILabel *_headerLabel;
    UILabel *_stateLabel;
    UIView *_stateDot;
    NSMutableArray<UIView *> *_statBoxes;
    NSMutableArray<UIImageView *> *_statIcons;
    NSMutableArray<UILabel *> *_statValues;
    NSMutableArray<UILabel *> *_statCaptions;

    // 比例条两端：☀ 23% ▰▰▰▰▰ 77% ☾
    UIImageView *_sunIcon;
    UIImageView *_moonIcon;
    UILabel *_onPercentLabel;
    UILabel *_offPercentLabel;
    UIView *_barTrack;
    UIView *_barOn;
    UIView *_barOff;
    CAGradientLayer *_barOnGrad;
    CAGradientLayer *_barOffGrad;
    UILabel *_footerLabel;

    // refresh 算好比例先存着，等 layoutSubviews 拿到真实宽度再画条。
    double _pendingOn, _pendingOff, _pendingTotal;

    // 上一次给 SF Symbol 出图的尺寸；变了才重建，避免每帧新建 image。
    CGFloat _iconPointSize;

    // 本次触摸按下的时刻 / 上一次被系统接管（长按、拖动）的时刻。
    // UITapGestureRecognizer 没有「最长按压时间」，长按抬手仍会走 tap 回调，
    // 所以要自己按时间区分单击和长按。取消时间必须带时效，
    // 不能像上一版那样留一个常驻 bool——那会把下一次正常点击一起吞掉。
    CFTimeInterval _touchDownTime;
    CFTimeInterval _touchCancelTime;
}

- (UILabel *)makeLabel:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight mono:(BOOL)mono {
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = mono ? [UIFont monospacedDigitSystemFontOfSize:size weight:weight]
                      : [UIFont systemFontOfSize:size weight:weight];
    label.textAlignment = NSTextAlignmentCenter;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.55;
    label.lineBreakMode = NSLineBreakByClipping;
    return label;
}

- (UIImageView *)makeSymbol:(NSString *)name tint:(UIColor *)tint size:(CGFloat)size {
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightSemibold];
    UIImage *image = [UIImage systemImageNamed:name withConfiguration:config];
    UIImageView *view = [[UIImageView alloc] initWithImage:image];
    view.tintColor = tint;
    view.contentMode = UIViewContentModeScaleAspectFit;
    return view;
}

// 模块图标用的是 bundle 里的 Icon.png（和「添加控件」列表里显示的是同一张）。
// 文件名按大小写精确匹配：iOS 的 APFS 区分大小写，写 "icon" 找不到 "Icon.png"。
- (UIImage *)moduleIcon {
    static UIImage *icon = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *bundle = [NSBundle bundleForClass:[BCCPanelView class]];
        icon = [UIImage imageNamed:@"Icon" inBundle:bundle compatibleWithTraitCollection:nil];
        if (!icon) {
            NSString *path = [bundle pathForResource:@"Icon" ofType:@"png"];
            if (path) icon = [UIImage imageWithContentsOfFile:path];
        }
    });
    return icon;
}

#pragma mark 黑白磁贴图标

// 把彩色 Logo 重新上色，并按 alpha 裁掉透明边。
//
// 为什么要裁：Logo.png 四周有约 12% 的空边，42pt 的图框里实体只占 35pt，
// 看起来又小又偏左上；裁完实体正好占满 42pt，位置也回到格子正中。
//
// 为什么要自己扫像素：太阳和月牙是两个色相，用 template rendering 会把它们
// 压成同一块白，失去「日 / 月」两个图形；这里按 R-B 的差值把两者分开，
// 再分别上色，黑白方案才能做出「太阳纯白、月牙灰」这种层次。
static UIImage *BCCTintedLogo(UIImage *source, UIColor *sunColor, UIColor *moonColor) {
    CGImageRef cg = source.CGImage;
    if (!cg) return source;

    size_t width = CGImageGetWidth(cg);
    size_t height = CGImageGetHeight(cg);
    if (width == 0 || height == 0) return source;

    size_t bytesPerRow = width * 4;
    uint8_t *buffer = calloc(height, bytesPerRow);
    if (!buffer) return source;

    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buffer, width, height, 8, bytesPerRow, space,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) {
        free(buffer);
        return source;
    }
    CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), cg);

    CGFloat sr = 1, sg = 1, sb = 1, sa = 1;
    CGFloat mr = 1, mg = 1, mb = 1, ma = 1;
    [sunColor getRed:&sr green:&sg blue:&sb alpha:&sa];
    [moonColor getRed:&mr green:&mg blue:&mb alpha:&ma];

    size_t minX = width, minY = height, maxX = 0, maxY = 0;
    BOOL found = NO;

    for (size_t y = 0; y < height; y++) {
        uint8_t *row = buffer + y * bytesPerRow;
        for (size_t x = 0; x < width; x++) {
            uint8_t *p = row + x * 4;
            uint8_t a = p[3];
            if (a < 8) {
                p[0] = p[1] = p[2] = p[3] = 0;
                continue;
            }
            // 原图太阳是 (240,176,64)，月牙是 (80,112,240)：R-B 差值是稳定的分界线。
            BOOL isSun = (p[0] > 150 && (int)p[0] - (int)p[2] > 40);
            CGFloat r = isSun ? sr : mr;
            CGFloat g = isSun ? sg : mg;
            CGFloat b = isSun ? sb : mb;
            CGFloat k = (CGFloat)a / 255.0 * (isSun ? sa : ma);
            p[0] = (uint8_t)lround(r * 255.0 * k);
            p[1] = (uint8_t)lround(g * 255.0 * k);
            p[2] = (uint8_t)lround(b * 255.0 * k);

            if (x < minX) minX = x;
            if (x > maxX) maxX = x;
            if (y < minY) minY = y;
            if (y > maxY) maxY = y;
            found = YES;
        }
    }

    if (!found) {
        CGContextRelease(ctx);
        free(buffer);
        return source;
    }

    CGImageRef full = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    free(buffer);
    if (!full) return source;

    // CGBitmapContext 的原点在左下，裁剪用的是图像坐标（左上原点），y 要翻一次。
    CGRect crop = CGRectMake((CGFloat)minX,
                             (CGFloat)(height - maxY - 1),
                             (CGFloat)(maxX - minX + 1),
                             (CGFloat)(maxY - minY + 1));
    CGImageRef sub = CGImageCreateWithImageInRect(full, crop);
    CGImageRelease(full);
    if (!sub) return source;

    UIImage *result = [UIImage imageWithCGImage:sub
                                          scale:source.scale
                                    orientation:source.imageOrientation];
    CGImageRelease(sub);
    return result;
}

// 格子里显示的是 Logo.png：透明底，只有太阳和月牙，不带那块深色圆角板。
// 取不到就退回列表用的 Icon.png，至少不会空着。
//
// 4.4.2 起磁贴图标走黑白：日月同为纯白（方案 A），
// 彩色留给展开卡里的渐变比例条，磁贴这格只做「看得清」这一件事。
- (UIImage *)moduleLogo {
    static UIImage *logo = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *bundle = [NSBundle bundleForClass:[BCCPanelView class]];
        UIImage *raw = [UIImage imageNamed:@"Logo" inBundle:bundle compatibleWithTraitCollection:nil];
        if (!raw) raw = [self moduleIcon];
        logo = BCCTintedLogo(raw, [UIColor colorWithWhite:1.0 alpha:1.0],
                                  [UIColor colorWithWhite:1.0 alpha:1.0]);
        if (!logo) logo = raw;
    });
    return logo;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return self;
    self.backgroundColor = [UIColor clearColor];
    // 整格自己接单击：不同系统版本把 tap 手势挂在 platter / 容器上的位置不一样，
    // 靠「不吃触摸、让给底板」并不可靠。这里由自己调 requestExpandModule 展开。
    // cancelsTouchesInView 必须是 NO：否则 CC 自己的长按手势收不到完整触摸，
    // 编辑模式会更难进；单击的时长判断在 handleTap: 里做。
    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    tap.cancelsTouchesInView = NO;
    tap.delaysTouchesEnded = NO;
    [self addGestureRecognizer:tap];

    // ---- 暗化层已去掉 ----
    // 4.24.8：展开卡不再铺 52% 黑底。系统 platter 自己会按身后的壁纸做毛玻璃，
    // 颜色、模糊、圆角都由系统算，深浅模式下自动跟着变，不再需要自己压暗。

    // ---- 展开内容容器 ----
    // 卡片内容整体缩到 90%：容器尺寸仍按整卡算，transform 等比缩小，
    // 字号 / 图标 / 进度条一起变小，四周自然留出 5% 的边。
    _contentView = [UIView new];
    _contentView.backgroundColor = [UIColor clearColor];
    _contentView.userInteractionEnabled = NO;
    _contentView.clipsToBounds = NO;
    _contentView.transform = CGAffineTransformMakeScale(0.9, 0.9);
    [self addSubview:_contentView];

    // ---- 收起态（1×1）----
    _compactIcon = [[UIImageView alloc] initWithImage:[self moduleLogo]];
    _compactIcon.contentMode = UIViewContentModeScaleAspectFit;
    _compactIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:_compactIcon];
    // 磁贴里的 logo 从 36pt 放到 42pt。Logo.png 自带约 12% 透明边，
    // 42 正好让太阳/月牙的实体部分比原来大一圈，又不至于顶满格子。
    [NSLayoutConstraint activateConstraints:@[
        [_compactIcon.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [_compactIcon.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_compactIcon.widthAnchor constraintEqualToConstant:42],
        [_compactIcon.heightAnchor constraintEqualToConstant:42],
    ]];

    // ---- 展开态 ----
    _headerLabel = [self makeLabel:@"本轮续航" size:13.5 weight:UIFontWeightSemibold mono:NO];
    _headerLabel.textColor = BCCPrimaryText();
    _headerLabel.textAlignment = NSTextAlignmentLeft;
    [_contentView addSubview:_headerLabel];

    _stateDot = [UIView new];
    _stateDot.layer.cornerRadius = 3.5;
    _stateDot.backgroundColor = BCCGreen();
    [_contentView addSubview:_stateDot];

    _stateLabel = [self makeLabel:@"进行中" size:11.5 weight:UIFontWeightMedium mono:NO];
    _stateLabel.textColor = BCCSecondaryText();
    _stateLabel.textAlignment = NSTextAlignmentRight;
    [_contentView addSubview:_stateLabel];

    _statBoxes = [NSMutableArray array];
    _statIcons = [NSMutableArray array];
    _statValues = [NSMutableArray array];
    _statCaptions = [NSMutableArray array];
    // 三列用太阳 / 月牙 / 时钟三个符号，下面各配一行中文名。
    NSArray *symbols = @[@"sun.max.fill", @"moon.fill", @"clock.fill"];
    NSArray *tints = @[BCCOrange(), BCCBlue(), BCCSecondaryText()];
    NSArray *captions = @[@"亮屏", @"息屏", @"合计"];
    for (NSUInteger index = 0; index < symbols.count; index++) {
        UIView *box = [UIView new];
        // 图标按 26pt 出图，layout 时再按实际可用高度重建一次，避免放大糊掉。
        UIImageView *icon = [self makeSymbol:symbols[index] tint:tints[index] size:26];
        UILabel *val = [self makeLabel:@"0:00:00" size:20 weight:UIFontWeightSemibold mono:YES];
        val.textColor = BCCPrimaryText();
        UILabel *cap = [self makeLabel:captions[index] size:10.5 weight:UIFontWeightMedium mono:NO];
        cap.textColor = BCCTertiaryText();
        [box addSubview:icon];
        [box addSubview:val];
        [box addSubview:cap];
        [_contentView addSubview:box];
        [_statBoxes addObject:box];
        [_statIcons addObject:icon];
        [_statValues addObject:val];
        [_statCaptions addObject:cap];
    }

    // 比例条：☀ 23% ▰▰▰▰▰ 77% ☾
    // 两段各自横向渐变（亮黄→琥珀、亮蓝→靛蓝），中间留 2pt 缝，
    // 图标与百分比贴在两端，和设置页顶部那条是同一套语言。
    _sunIcon = [self makeSymbol:@"sun.max.fill" tint:BCCSunTint() size:17];
    [_contentView addSubview:_sunIcon];

    _moonIcon = [self makeSymbol:@"moon.fill" tint:BCCMoonTint() size:17];
    [_contentView addSubview:_moonIcon];

    _onPercentLabel = [self makeLabel:@"—" size:12 weight:UIFontWeightSemibold mono:YES];
    _onPercentLabel.textColor = BCCSecondaryText();
    _onPercentLabel.textAlignment = NSTextAlignmentLeft;
    [_contentView addSubview:_onPercentLabel];

    _offPercentLabel = [self makeLabel:@"—" size:12 weight:UIFontWeightSemibold mono:YES];
    _offPercentLabel.textColor = BCCSecondaryText();
    _offPercentLabel.textAlignment = NSTextAlignmentRight;
    [_contentView addSubview:_offPercentLabel];

    _barTrack = [UIView new];
    _barTrack.backgroundColor = [UIColor clearColor];
    _barTrack.userInteractionEnabled = NO;

    _barOn = [UIView new];
    _barOn.backgroundColor = BCCOrange();
    _barOn.clipsToBounds = YES;
    _barOn.layer.cornerCurve = kCACornerCurveContinuous;
    _barOnGrad = [CAGradientLayer layer];
    _barOnGrad.startPoint = CGPointMake(0, 0.5);
    _barOnGrad.endPoint   = CGPointMake(1, 0.5);
    [_barOn.layer insertSublayer:_barOnGrad atIndex:0];

    _barOff = [UIView new];
    _barOff.backgroundColor = BCCBlue();
    _barOff.clipsToBounds = YES;
    _barOff.layer.cornerCurve = kCACornerCurveContinuous;
    _barOffGrad = [CAGradientLayer layer];
    _barOffGrad.startPoint = CGPointMake(0, 0.5);
    _barOffGrad.endPoint   = CGPointMake(1, 0.5);
    [_barOff.layer insertSublayer:_barOffGrad atIndex:0];

    [_barTrack addSubview:_barOn];
    [_barTrack addSubview:_barOff];
    [_contentView addSubview:_barTrack];

    BCCApplyRingColors(_barOnGrad, _barOffGrad, self.traitCollection);

    _footerLabel = [self makeLabel:@"" size:10.5 weight:UIFontWeightRegular mono:NO];
    _footerLabel.textColor = BCCTertiaryText();
    _footerLabel.textAlignment = NSTextAlignmentLeft;
    [_contentView addSubview:_footerLabel];

    [self setExpanded:NO];
    return self;
}

// 深浅切换时 CGColor 不会自己跟着 UIColor 变，得手动重设一次渐变。
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    BCCApplyRingColors(_barOnGrad, _barOffGrad, self.traitCollection);
}

// 记录触摸起点：UITapGestureRecognizer 只判断「有没有移动」，不判断按了多久。
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    _touchDownTime = CACurrentMediaTime();
    _touchCancelTime = 0;
    [self pressIcon:YES];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    [self pressIcon:NO];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    // 只记「刚刚被系统接管」，带 0.25 秒时效；触点在编辑态里被取消是常态，
    // 留常驻标记会让下一次单击无故失效。
    _touchCancelTime = CACurrentMediaTime();
    _touchDownTime = 0;
    [self pressIcon:NO];
}

// 按下时给一点缩放反馈：不用等转场动画开始就已经有回应，点击才「跟手」。
- (void)pressIcon:(BOOL)pressed {
    if (self.expanded) return;
    CGFloat scale = pressed ? 0.92 : 1.0;
    [UIView animateWithDuration:(pressed ? 0.10 : 0.16)
                          delay:0.0
                        options:(UIViewAnimationOptionBeginFromCurrentState |
                                 UIViewAnimationOptionAllowUserInteraction)
                     animations:^{
        self->_compactIcon.transform = CGAffineTransformMakeScale(scale, scale);
        self->_compactIcon.alpha = pressed ? 0.86 : 1.0;
    } completion:nil];
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) return;

    CFTimeInterval cancelAt = _touchCancelTime;
    CFTimeInterval downAt = _touchDownTime;
    _touchCancelTime = 0;
    _touchDownTime = 0;

    // 刚被系统长按 / 拖动接管过：这次抬手不作数。
    if (cancelAt > 0 && CACurrentMediaTime() - cancelAt < 0.25) return;

    // 没收到 touchesBegan 时 downAt 为 0（触摸被上层手势拦了），
    // 这种情况下不做时长判断——宁可放行，也不要无故吞掉点击。
    if (downAt > 0 && CACurrentMediaTime() - downAt > 0.6) return;

    if (self.tapHandler) self.tapHandler();
}

- (void)setExpanded:(BOOL)expanded {
    _expanded = expanded;
    _compactIcon.hidden = expanded;
    if (!expanded) {
        // 收起时把按下反馈复位，否则下次显示会停在缩小 / 半透明的状态。
        _compactIcon.transform = CGAffineTransformIdentity;
        _compactIcon.alpha = 1.0;
    }
    NSArray *expandedViews = @[_headerLabel, _stateLabel, _stateDot,
                               _sunIcon, _moonIcon, _onPercentLabel, _offPercentLabel,
                               _barTrack, _footerLabel];
    for (UIView *view in expandedViews) view.hidden = !expanded;
    for (UIView *box in _statBoxes) box.hidden = !expanded;
    [self setNeedsLayout];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.windowChanged) self.windowChanged(self.window != nil);
}

#pragma mark 数据刷新

- (void)refresh {
    BCCSnapshot *s = [BCCSnapshot current];
    self.snapshot = s;

    double delta = [s liveDelta];
    double on = s.on + delta;
    double off = s.off;
    double total = on + off;
    BOOL hasData = s.hasStarted && total > 0.001;

    // ---- 展开态 ----
    BCCSetText(_statValues[0], hasData ? BCCTimeLong(on) : @"--:--");
    BCCSetText(_statValues[1], hasData ? BCCTimeLong(off) : @"--:--");
    BCCSetText(_statValues[2], hasData ? BCCTimeLong(total) : @"--:--");

    BCCSetText(_onPercentLabel, hasData ? BCCPercentText(on, total) : @"—");
    BCCSetText(_offPercentLabel, hasData ? BCCPercentText(off, total) : @"—");

    if (s.active) {
        _stateDot.backgroundColor = BCCGreen();
        BCCSetText(_stateLabel, @"进行中");
    } else if (s.hasStarted) {
        _stateDot.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.45];
        BCCSetText(_stateLabel, @"已结束");
    } else {
        _stateDot.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.45];
        BCCSetText(_stateLabel, @"未开始");
    }

    static NSDateFormatter *formatter = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
        formatter.dateFormat = @"M月d日 HH:mm";
    });
    // 脚注：电量并进这一行，给上面的三列腾出空间。
    NSString *period = nil;
    if (s.start && s.active) {
        period = [NSString stringWithFormat:@"开始于 %@", [formatter stringFromDate:s.start]];
    } else if (s.start && s.end) {
        period = [NSString stringWithFormat:@"%@ – %@",
                  [formatter stringFromDate:s.start], [formatter stringFromDate:s.end]];
    } else if (s.hasStarted) {
        period = @"本轮已结束";
    } else {
        period = @"充满拔线后开始记录";
    }
    NSString *battery = s.percent > 0
        ? [NSString stringWithFormat:@"电量 %ld%%", (long)s.percent]
        : nil;
    BCCSetText(_footerLabel, battery ? [NSString stringWithFormat:@"%@ · %@", battery, period] : period);

    _pendingOn = on;
    _pendingOff = off;
    _pendingTotal = total;

    // 无障碍：把整块面板读成一句话。
    self.accessibilityLabel = hasData
        ? [NSString stringWithFormat:@"本轮续航，亮屏 %@，息屏 %@，合计 %@",
           BCCTimeLong(on), BCCTimeLong(off), BCCTimeLong(total)]
        : @"本轮续航还没有记录";

    [self setNeedsLayout];
}

// 展开态：两段渐变胶囊，中间留 2pt 缝；渐变层跟着各自的 bounds 铺满。
- (void)layoutExpandedBar {
    CGSize size = _barTrack.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;

    CGFloat radius = size.height / 2.0;
    _barOn.layer.cornerRadius = radius;
    _barOff.layer.cornerRadius = radius;

    const CGFloat gap = 2.0;

    if (_pendingTotal <= 0.001) {
        // 没有数据就只画一条空轨道，别让两段色条凭空出现。
        _barTrack.backgroundColor = BCCTrackColor();
        _barTrack.layer.cornerRadius = radius;
        _barOn.frame = CGRectZero;
        _barOff.frame = CGRectZero;
    } else {
        _barTrack.backgroundColor = [UIColor clearColor];
        _barTrack.layer.cornerRadius = 0;

        CGFloat onWidth = size.width * (_pendingOn / _pendingTotal);
        CGFloat offWidth = size.width - onWidth;

        if (onWidth < 0.5) {
            _barOn.frame = CGRectZero;
            _barOff.frame = CGRectMake(0, 0, size.width, size.height);
        } else if (offWidth < 0.5) {
            _barOn.frame = CGRectMake(0, 0, size.width, size.height);
            _barOff.frame = CGRectZero;
        } else {
            _barOn.frame = CGRectMake(0, 0, MAX(0, onWidth - gap / 2.0), size.height);
            _barOff.frame = CGRectMake(onWidth + gap / 2.0, 0,
                                       MAX(0, size.width - onWidth - gap / 2.0), size.height);
        }
    }

    // 渐变层不会自动跟着父视图改尺寸；关掉隐式动画，逐帧刷新才不会抖。
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _barOnGrad.frame = _barOn.bounds;
    _barOffGrad.frame = _barOff.bounds;
    [CATransaction commit];
}

#pragma mark 布局

- (void)layoutSubviews {
    [super layoutSubviews];

    CGFloat width = self.bounds.size.width;
    CGFloat height = self.bounds.size.height;
    if (width <= 1 || height <= 1) return;

    if (!self.expanded) {
        // 收起态只有一枚 logo，位置交给约束，这里不用管。
        return;
    }

    // 展开内容容器：bounds 仍按整卡尺寸，transform 负责缩到 90%。
    _contentView.bounds = CGRectMake(0, 0, width, height);
    _contentView.center = CGPointMake(width / 2.0, height / 2.0);

    // 展开高度由 CC 给，可能比 preferredExpandedContentHeight 小（实测约 163pt）。
    // 所以全部按 bounds 的实际高度排：底部先定，三列在中间剩余空间里居中。
    BOOL narrow = width < 300.0;
    CGFloat pad = narrow ? 12.0 : 15.0;

    // 底部：脚注
    CGFloat footerHeight = 12.0;
    CGFloat footerBottom = 11.0;
    CGFloat footerY = height - footerBottom - footerHeight;
    _footerLabel.frame = CGRectMake(pad, footerY, width - pad * 2, footerHeight);

    // 比例条整行：☀ 23% ▰▰▰▰ 77% ☾
    CGFloat ringHeight = 24.0;
    CGFloat ringY = footerY - 9.0 - ringHeight;
    CGFloat barHeight = narrow ? 10.0 : 12.0;
    CGFloat iconSide = narrow ? 15.0 : 17.0;
    CGFloat percentWidth = narrow ? 32.0 : 36.0;
    const CGFloat iconGap = 5.0;   // 图标 → 百分比
    const CGFloat barGap = 6.0;    // 百分比 → 条

    _sunIcon.frame = CGRectMake(pad, ringY + (ringHeight - iconSide) / 2.0, iconSide, iconSide);
    _moonIcon.frame = CGRectMake(width - pad - iconSide,
                                 ringY + (ringHeight - iconSide) / 2.0, iconSide, iconSide);

    _onPercentLabel.frame = CGRectMake(CGRectGetMaxX(_sunIcon.frame) + iconGap,
                                       ringY, percentWidth, ringHeight);
    _offPercentLabel.frame = CGRectMake(CGRectGetMinX(_moonIcon.frame) - iconGap - percentWidth,
                                        ringY, percentWidth, ringHeight);

    CGFloat barX = CGRectGetMaxX(_onPercentLabel.frame) + barGap;
    CGFloat barRight = CGRectGetMinX(_offPercentLabel.frame) - barGap;
    _barTrack.frame = CGRectMake(barX, ringY + (ringHeight - barHeight) / 2.0,
                                 MAX(0, barRight - barX), barHeight);

    // 顶部：标题行
    CGFloat titleY = narrow ? 10.0 : 12.0;
    CGFloat titleHeight = 17.0;
    _headerLabel.frame = CGRectMake(pad, titleY, width - pad * 2 - 72, titleHeight);
    _stateLabel.frame = CGRectMake(width - pad - 60, titleY, 60, titleHeight);
    _stateDot.frame = CGRectMake(CGRectGetMinX(_stateLabel.frame) - 11,
                                 titleY + (titleHeight - 6.0) / 2.0, 6.0, 6.0);

    // 中间三列：在标题和比例条之间居中；空间不够就先压图标，文字不缩。
    CGFloat regionTop = titleY + titleHeight + 4.0;
    CGFloat regionBottom = ringY - 5.0;
    CGFloat regionHeight = MAX(regionBottom - regionTop, 40.0);

    CGFloat columnGap = narrow ? 4.0 : 8.0;
    CGFloat columnWidth = (width - pad * 2 - columnGap * 2) / 3.0;

    // 字号固定在 init 里：改成 attributedText 之后 layout 里再改 font 不会生效，
    // 窄屏交给 adjustsFontSizeToFitWidth 自动缩。
    CGFloat valueSize = 20.0;
    CGFloat captionSize = 10.5;
    CGFloat valueHeight = valueSize + 7.0;
    CGFloat captionHeight = captionSize + 3.0;

    CGFloat iconMax = narrow ? 18.0 : 21.0;
    CGFloat iconSideValue = MAX(12.0, MIN(iconMax, regionHeight - valueHeight - captionHeight - 2.0));
    CGFloat stackHeight = iconSideValue + 2.0 + valueHeight + captionHeight;
    CGFloat stackY = regionTop + MAX((regionHeight - stackHeight) / 2.0, 0.0);

    // 图标尺寸稳定时不要反复重建 symbol（每次 layout 都建图会掉帧）。
    if (fabs(_iconPointSize - iconSideValue) > 0.5) {
        _iconPointSize = iconSideValue;
        UIImageSymbolConfiguration *config =
            [UIImageSymbolConfiguration configurationWithPointSize:iconSideValue
                                                           weight:UIImageSymbolWeightSemibold];
        for (UIImageView *icon in _statIcons) icon.preferredSymbolConfiguration = config;
    }

    for (NSUInteger index = 0; index < _statBoxes.count; index++) {
        UIView *box = _statBoxes[index];
        box.frame = CGRectMake(pad + index * (columnWidth + columnGap), stackY,
                               columnWidth, stackHeight);

        UIImageView *icon = _statIcons[index];
        UILabel *value = _statValues[index];
        UILabel *caption = _statCaptions[index];

        icon.frame = CGRectMake((columnWidth - iconSideValue) / 2.0, 0, iconSideValue, iconSideValue);
        value.frame = CGRectMake(0, iconSideValue + 2.0, columnWidth, valueHeight);
        caption.frame = CGRectMake(0, iconSideValue + 2.0 + valueHeight, columnWidth, captionHeight);
    }

    [self layoutExpandedBar];
}

@end

#pragma mark - 控制器

@interface BCCPanelViewController ()
@property (nonatomic, strong) BCCPanelView *panel;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic) BOOL expanded;
- (void)toggleExpansion;
- (void)expandOnce;
- (void)collapseOnce;
- (BOOL)commandContainerExpanded:(BOOL)want;
- (BOOL)containerAlreadyInState:(BOOL)want;
- (NSArray<UIViewController *> *)candidateContainers;
@end

@implementation BCCPanelViewController {
    // 展开 / 收起命令的状态机。
    // 这里只做两件事：0.12 秒内防连点、用 token 让过期的兜底块失效。
    // 上一版还有一个 0.9 秒的 in-flight 锁 + 0.5 秒节流，结果是「点一下没反应，
    // 再点一下被吃掉」，这正是用户说的「有时候展不开、不跟手」。
    NSTimeInterval _lastCommandTime;
    BOOL _pendingExpand;
    NSUInteger _commandToken;
}

- (void)loadView {
    self.panel = [[BCCPanelView alloc] initWithFrame:CGRectMake(0, 0, 160, 160)];
    __weak typeof(self) weakSelf = self;
    self.panel.windowChanged = ^(BOOL inWindow) {
        if (inWindow) {
            [weakSelf.panel refresh];
            // 收起态只显示一枚 logo，不需要秒表；只在展开时开定时器，
            // 免得 CC 停在编辑模式时后台还在每秒刷新布局。
            if (weakSelf.expanded) [weakSelf startTimerIfNeeded];
        } else {
            [weakSelf stopTimer];
        }
    };
    // 单击整格 = 展开；已经是展开态就收起。长按仍然交给系统（编辑控制中心）。
    self.panel.tapHandler = ^{
        [weakSelf toggleExpansion];
    };
    self.view = self.panel;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    [self.panel refresh];
}

- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    self.panel.frame = self.view.bounds;
}

#pragma mark CCUIContentModuleContentViewController

- (CGFloat)preferredExpandedContentHeight {
    return BCCExpandedHeight;
}

- (CGFloat)preferredExpandedContentWidth {
    // iOS 15–17.3.1：优先用当前窗口宽度（横屏 / 分屏时 UIScreen 不一定准），
    // 拿不到再退回 UIScreen。左右各留 22pt，窄屏最少 320，最宽 430。
    CGFloat width = CGRectGetWidth(self.view.window.bounds);
    if (width <= 0) width = CGRectGetWidth([UIScreen mainScreen].bounds);
    return MIN(MAX(320.0, width - 44.0), 430.0);
}

- (BOOL)providesOwnPlatter {
    // 用系统底板：圆角、毛玻璃、深浅色都跟着控制中心走，比自己画稳。
    return NO;
}

- (BOOL)shouldBeginTransitionToExpandedContentModule {
    return YES;
}

#pragma mark 单击展开

// 轻点就要展开，但 CC 原生只把「长按」当展开，第三方模块的轻点默认不做事。
// 所以自己把这条链路走通：先问 CCUIContentModuleContext，不灵再命令模块容器。
- (void)toggleExpansion {
    // 编辑态判断下沉到 commandContainerExpanded:（那里看的就是容器自己的 isEditing）。
    // 上一版在这里先拦一道，isEditing 一旦被系统多挂一会儿，所有单击都会被吞掉；
    // 短按本来就进不了编辑态，没必要在这层过滤。
    if (self.expanded) {
        [self collapseOnce];
    } else {
        [self expandOnce];
    }
}

- (void)expandOnce {
    if (self.expanded) return;

    // 0.12 秒只防连点双击。上一版是 0.5 秒节流，用户点第二下时正卡在窗口里，
    // 表现就是「有时候点了没反应」。
    NSTimeInterval now = CACurrentMediaTime();
    if (now - _lastCommandTime < 0.12) return;
    _lastCommandTime = now;

    NSUInteger token = ++_commandToken;
    _pendingExpand = YES;

    id context = self.moduleContext;
    if (context && [context respondsToSelector:@selector(requestExpandModule)]) {
        ((void (*)(id, SEL))objc_msgSend)(context, @selector(requestExpandModule));
    } else {
        [self commandContainerExpanded:YES];
        _pendingExpand = NO;
        return;
    }

    // 官方入口是异步的。0.12 秒（约 7 帧）还没收到 willTransition，
    // 说明这条链在这个系统版本上不生效，直接补一条容器命令。
    // 上一版等的是 0.55 秒，那半秒空窗就是「不跟手」的来源。
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_commandToken != token) return;
        if (!strongSelf->_pendingExpand) return;
        strongSelf->_pendingExpand = NO;
        if (strongSelf.expanded) return;
        [strongSelf commandContainerExpanded:YES];
    });
}

- (void)collapseOnce {
    if (!self.expanded) return;

    NSTimeInterval now = CACurrentMediaTime();
    if (now - _lastCommandTime < 0.10) return;
    _lastCommandTime = now;

    NSUInteger token = ++_commandToken;
    _pendingExpand = NO;

    id context = self.moduleContext;
    if (context && [context respondsToSelector:@selector(requestCollapseModule)]) {
        ((void (*)(id, SEL))objc_msgSend)(context, @selector(requestCollapseModule));
    } else {
        [self commandContainerExpanded:NO];
        return;
    }

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_commandToken != token) return;
        if (!strongSelf.expanded) return;
        [strongSelf commandContainerExpanded:NO];
    });
}

// 容器已经处在目标状态就直接算成功：兜底块和官方转场撞在一起时，
// 不会再发第二条命令，避免 4.4 之前那种「重复 expandModule 卡在半路」。
- (BOOL)containerAlreadyInState:(BOOL)want {
    for (UIViewController *vc in [self candidateContainers]) {
        if ([NSStringFromClass([vc class]) rangeOfString:@"ModuleContainer"].location == NSNotFound) continue;
        SEL sel = NSSelectorFromString(@"isExpanded");
        if (![vc respondsToSelector:sel]) continue;
        BOOL value = ((BOOL (*)(id, SEL))objc_msgSend)(vc, sel);
        if (value == want) return YES;
    }
    return NO;
}

// 所有可能是「模块容器」的 VC：parent 链 + nextResponder 链（有些版本不设 parent）。
- (NSArray<UIViewController *> *)candidateContainers {
    NSMutableArray<UIViewController *> *list = [NSMutableArray array];
    for (UIViewController *vc = self.parentViewController; vc; vc = vc.parentViewController) {
        [list addObject:vc];
    }
    for (UIResponder *responder = self.view.nextResponder; responder; responder = responder.nextResponder) {
        if ([responder isKindOfClass:[UIViewController class]] && ![list containsObject:(id)responder]) {
            [list addObject:(UIViewController *)responder];
        }
    }
    return list;
}

- (BOOL)commandContainerExpanded:(BOOL)want {
    SEL single = want ? NSSelectorFromString(@"expandModule") : NSSelectorFromString(@"collapseModule");
    SEL animated = NSSelectorFromString(@"setExpanded:animated:");
    SEL privateAnimated = NSSelectorFromString(@"_setExpanded:animated:");
    SEL plain = NSSelectorFromString(@"setExpanded:");

    // 已经到位就别再发：重复命令是上一版卡屏的主因。
    if ([self containerAlreadyInState:want]) return YES;

    // 只认类名里带 ModuleContainer 的容器。
    // 4.4 之前的第二轮会沿 nextResponder 链把 setExpanded:animated: 发给任何
    // 「碰巧实现」这个选择器的 VC（控制中心主控制器也可能实现），一旦命中的对象
    // 不该展开，整个 CC 就卡在动画中间。找不到模块容器就老老实实放弃。
    for (UIViewController *vc in [self candidateContainers]) {
        if ([NSStringFromClass([vc class]) rangeOfString:@"ModuleContainer"].location == NSNotFound) continue;
        if (vc.isEditing) return NO;

        if ([vc respondsToSelector:single]) {
            ((void (*)(id, SEL))objc_msgSend)(vc, single);
            return YES;
        }
        if ([vc respondsToSelector:animated]) {
            ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(vc, animated, want, YES);
            return YES;
        }
        if ([vc respondsToSelector:privateAnimated]) {
            ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(vc, privateAnimated, want, YES);
            return YES;
        }
        // 兜底的兜底：容器一定有 setExpanded:，不带动画也比什么都不做强。
        if ([vc respondsToSelector:plain]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(vc, plain, want);
            return YES;
        }
    }
    return NO;
}

- (void)willTransitionToExpandedContentMode:(BOOL)willTransition {
    // 转场一开始就作废还在路上的兜底块，免得它在 CC 已经展开后又补一条命令。
    _commandToken++;
    _pendingExpand = NO;

    self.expanded = willTransition;
    [self.panel setExpanded:willTransition];
    [self.panel refresh];
    if (willTransition) [self startTimerIfNeeded]; else [self stopTimer];
}

- (void)didTransitionToExpandedContentMode:(BOOL)didTransition {
    [self.panel refresh];
    [self.panel setNeedsLayout];
    if (didTransition && self.expanded) [self startTimerIfNeeded];
}

#pragma mark 计时

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.panel refresh];
    if (self.expanded) [self startTimerIfNeeded];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.expanded) [self startTimerIfNeeded];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopTimer];
    // 离开屏幕就把状态复位：下次打开 CC 还记着「展开中」的话，
    // 第一次单击会先走收起，看起来像点了没反应。
    _commandToken++;
    _pendingExpand = NO;
    self.expanded = NO;
    [self.panel setExpanded:NO];
}

- (void)dealloc {
    [_timer invalidate];
}

- (void)startTimerIfNeeded {
    // 收起态没有秒表可看，不空转定时器。
    if (!self.expanded) return;
    if (self.timer) return;
    __weak typeof(self) weakSelf = self;
    self.timer = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        [weakSelf.panel refresh];
    }];
    // 控制中心上下滑动时 run loop 会切模式，common modes 才不会把刷新卡住。
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
}

- (void)stopTimer {
    [self.timer invalidate];
    self.timer = nil;
}

@end
