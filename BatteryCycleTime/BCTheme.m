#import "BCTheme.h"

#pragma mark - 基础

static UIColor *BCRGB(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    return [UIColor colorWithRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a];
}

// light 四元组在前，dark 四元组在后。
static UIColor *BCDyn(CGFloat r1, CGFloat g1, CGFloat b1, CGFloat a1,
                      CGFloat r2, CGFloat g2, CGFloat b2, CGFloat a2) {
    if (@available(iOS 13.0, *)) {
        return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
            return (tc.userInterfaceStyle == UIUserInterfaceStyleDark)
                ? BCRGB(r2, g2, b2, a2) : BCRGB(r1, g1, b1, a1);
        }];
    }
    return BCRGB(r1, g1, b1, a1);
}

static BOOL BCDark(UITraitCollection *tc) {
    if (@available(iOS 13.0, *)) return tc.userInterfaceStyle == UIUserInterfaceStyleDark;
    return NO;
}

#pragma mark - 颜色

// 3.13 玻璃质感：卡片不再是不透明实色，而是一层很薄的白色薄膜，
// 真正把它变成「玻璃」的是 BCGlassApply 里那层 UIVisualEffectView。
// 表格行没法逐行塞模糊（行与行之间会留拼缝），所以这里给的是略高一点的
// 透明白，靠背景渐变自己透上来，观感和卡片是一套的。
UIColor *BCThemeGlass(void)     { return BCDyn(255, 255, 255, .44,   255, 255, 255, .075); }
UIColor *BCThemeGlassDeep(void) { return BCDyn(255, 255, 255, .34,   255, 255, 255, .10); }

// 玻璃边：亮边压在浅色背景上会「消失」，所以浅色模式给到 .72 的纯白，
// 深色模式降到 .15，避免一圈发灰的硬框。
UIColor *BCThemeBorder(void)    { return BCDyn(255, 255, 255, .72,   255, 255, 255, .15); }
UIColor *BCThemeShadow(void)    { return BCDyn(70, 62, 130, .13,     0, 0, 0, .45); }

// 文字与分隔线直接用系统语义色，深浅色都不用自己再调一套。
UIColor *BCThemeLabel(void)  { return [UIColor labelColor]; }
UIColor *BCThemeLabel2(void) { return [UIColor secondaryLabelColor]; }
UIColor *BCThemeLabel3(void) { return [UIColor tertiaryLabelColor]; }
UIColor *BCThemeSep(void)    { return BCDyn(60, 60, 67, .16,   84, 84, 88, .48); }

// 主数据色。玻璃底片偏亮，浅色模式用更饱和的靛蓝压住；深色模式提亮一档。
UIColor *BCThemeAccent(void) { return BCDyn(88, 70, 220, 1,    165, 155, 255, 1); }
UIColor *BCThemeCyan(void)   { return BCDyn(0, 150, 165, 1,    110, 235, 220, 1); }
UIColor *BCThemeRed(void)    { return BCDyn(228, 52, 72, 1,    255, 128, 140, 1); }
UIColor *BCThemeGreen(void)  { return BCDyn(6, 158, 116, 1,    70, 220, 155, 1); }
UIColor *BCThemeYellow(void) { return BCDyn(206, 150, 0, 1,    255, 210, 110, 1); }
UIColor *BCThemeOrange(void) { return BCDyn(232, 96, 12, 1,    255, 176, 120, 1); }

// 页面兜底色：和渐变最暗处同色，滚动回弹露底时不会闪一块纯白/纯黑。
UIColor *BCThemePage(void)   { return BCDyn(243, 240, 255, 1,  8, 7, 18, 1); }

#pragma mark - 极光背景

// 一层底色 + 三团径向光斑 + 一层斜向高光。
// 光斑边缘全透明，叠在底色上就是参考图里那种「左上紫、右上青、底部粉」的观感；
// 卡片是半透明磨砂的，光斑会从卡片底下透出来，这才是玻璃质感的来源。
@interface BCThemeBackdropView : UIView
@end

@implementation BCThemeBackdropView {
    CAGradientLayer *_base;
    CAGradientLayer *_violet;
    CAGradientLayer *_cyan;
    CAGradientLayer *_pink;
    CAGradientLayer *_sheen;
    BOOL _dark;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.userInteractionEnabled = NO;
    self.backgroundColor = [UIColor clearColor];
    self.opaque = NO;

    _base = [CAGradientLayer layer];
    _base.startPoint = CGPointMake(0.10, 0.0);
    _base.endPoint = CGPointMake(0.90, 1.0);

    _violet = [self blob];
    _cyan = [self blob];
    _pink = [self blob];

    // 高光：左上角一层很淡的白色斜向渐变，给背景一点「被光照到」的起伏，
    // 只加 0.5 的白，深色模式下几乎看不见，不会脏。
    _sheen = [CAGradientLayer layer];
    _sheen.startPoint = CGPointMake(0.0, 0.0);
    _sheen.endPoint = CGPointMake(0.75, 0.55);

    [self.layer addSublayer:_base];
    [self.layer addSublayer:_violet];
    [self.layer addSublayer:_cyan];
    [self.layer addSublayer:_pink];
    [self.layer addSublayer:_sheen];

    _dark = BCDark(self.traitCollection);
    [self applyColors];
    return self;
}

- (CAGradientLayer *)blob {
    CAGradientLayer *l = [CAGradientLayer layer];
    l.type = kCAGradientLayerRadial;
    l.startPoint = CGPointMake(0.5, 0.5);
    l.endPoint = CGPointMake(1.0, 1.0);
    l.colors = @[(id)[UIColor clearColor].CGColor, (id)[UIColor clearColor].CGColor];
    return l;
}

- (void)applyColors {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (_dark) {
        // 深色：底色压到近黑，光斑提饱和，玻璃卡片才透得出颜色。
        _base.colors = @[(id)BCRGB(0x14, 0x10, 0x2C, 1).CGColor,
                         (id)BCRGB(0x08, 0x11, 0x24, 1).CGColor,
                         (id)BCRGB(0x0B, 0x08, 0x18, 1).CGColor];
        _violet.colors = @[(id)BCRGB(124, 92, 255, .62).CGColor, (id)[UIColor clearColor].CGColor];
        _cyan.colors   = @[(id)BCRGB(34, 211, 238, .34).CGColor, (id)[UIColor clearColor].CGColor];
        _pink.colors   = @[(id)BCRGB(244, 114, 182, .38).CGColor, (id)[UIColor clearColor].CGColor];
        _sheen.colors  = @[(id)BCRGB(255, 255, 255, .07).CGColor, (id)[UIColor clearColor].CGColor];
    } else {
        // 浅色：底色是带紫的冷白，不是纯白——纯白上叠白色薄膜会彻底没层次。
        _base.colors = @[(id)BCRGB(0xEC, 0xE6, 0xFF, 1).CGColor,
                         (id)BCRGB(0xE6, 0xF4, 0xFF, 1).CGColor,
                         (id)BCRGB(0xFC, 0xE9, 0xF6, 1).CGColor];
        _violet.colors = @[(id)BCRGB(120, 86, 255, .46).CGColor, (id)[UIColor clearColor].CGColor];
        _cyan.colors   = @[(id)BCRGB(48, 190, 255, .34).CGColor, (id)[UIColor clearColor].CGColor];
        _pink.colors   = @[(id)BCRGB(255, 106, 178, .32).CGColor, (id)[UIColor clearColor].CGColor];
        _sheen.colors  = @[(id)BCRGB(255, 255, 255, .55).CGColor, (id)[UIColor clearColor].CGColor];
    }
    [CATransaction commit];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize s = self.bounds.size;
    if (s.width < 1 || s.height < 1) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _base.frame = self.bounds;

    // 三团光斑各自覆盖一块，彼此重叠，拼出连续的冷暖过渡。
    // 半径比之前放大一圈：光斑越大越糊，隔着磨砂看才不会出现明显圆边。
    _violet.frame = CGRectMake(-s.width * 0.46, -s.height * 0.18, s.width * 1.34, s.height * 0.74);
    _cyan.frame   = CGRectMake(s.width * 0.30, s.height * 0.00, s.width * 1.20, s.height * 0.70);
    _pink.frame   = CGRectMake(-s.width * 0.16, s.height * 0.52, s.width * 1.40, s.height * 0.76);
    _sheen.frame  = CGRectMake(0, 0, s.width, s.height * 0.62);
    [CATransaction commit];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    BOOL dark = BCDark(self.traitCollection);
    if (dark == _dark) return;
    _dark = dark;
    [self applyColors];
}

@end

// 幂等标记：页面每次 viewWillAppear 都会调一次 install，
// 已经铺过就不要再叠一层。
#define BC_BACKDROP_TAG 0xBC7E

UIView *BCThemeBackdrop(void) {
    BCThemeBackdropView *v = [[BCThemeBackdropView alloc] initWithFrame:CGRectZero];
    v.tag = BC_BACKDROP_TAG;
    v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    return v;
}

void BCThemeInstall(UIViewController *vc) {
    if (!vc) return;
    vc.view.backgroundColor = BCThemePage();
    if ([vc.view viewWithTag:BC_BACKDROP_TAG]) return;
    UIView *bg = BCThemeBackdrop();
    bg.frame = vc.view.bounds;
    [vc.view insertSubview:bg atIndex:0];
}

void BCThemeInstallTable(UITableView *table) {
    if (!table) return;
    table.backgroundColor = [UIColor clearColor];
    if (table.backgroundView.tag == BC_BACKDROP_TAG) return;
    UIView *bg = BCThemeBackdrop();
    bg.frame = table.bounds;
    table.backgroundView = bg;
}

#pragma mark - 玻璃卡片

#define BC_GLASS_TAG 0xBC9A

static CGFloat BCPixel(void) {
    static CGFloat p = 0;
    if (p <= 0) p = 1.0 / MAX(2.0, [UIScreen mainScreen].scale);
    return p;
}

void BCGlassRefresh(UIView *card, CGFloat radius) {
    if (!card) return;
    card.layer.cornerRadius = radius;
    if (@available(iOS 13.0, *)) card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.borderWidth = BCPixel();
    card.layer.borderColor = BCThemeBorder().CGColor;
    card.layer.shadowColor = BCThemeShadow().CGColor;
    // 模糊层自己会裁圆角，卡片本身不能 clipsToBounds，否则投影一起被裁掉。
    card.layer.masksToBounds = NO;
}

void BCGlassApply(UIView *card, CGFloat radius) {
    if (!card) return;

    // 卡片底色透明：颜色全部来自背后的模糊层，自己再压一层就会发灰。
    card.backgroundColor = [UIColor clearColor];
    BCGlassRefresh(card, radius);

    UIVisualEffectView *blur = (UIVisualEffectView *)[card viewWithTag:BC_GLASS_TAG];
    if (blur) {
        blur.layer.cornerRadius = radius;
        return;
    }

    // SystemUltraThinMaterial：比 UltraThinMaterial 更薄，背景的光斑能明显透上来，
    // 是 iOS 上最接近「磨砂玻璃」的一档，而且会自动跟随深浅色。
    UIVisualEffectView *effect =
        [[UIVisualEffectView alloc] initWithEffect:
            [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial]];
    effect.tag = BC_GLASS_TAG;
    effect.userInteractionEnabled = NO;
    effect.clipsToBounds = YES;
    effect.layer.cornerRadius = radius;
    if (@available(iOS 13.0, *)) effect.layer.cornerCurve = kCACornerCurveContinuous;
    effect.translatesAutoresizingMaskIntoConstraints = NO;

    // 最薄的一层薄膜：模糊已经把背景糊掉了，这里只补一点点白，
    // 让正文黑字在花背景上还能读，又不至于把背后的光斑糊死。
    // 比表格行的 BCThemeGlass 更淡——模糊本身已经提亮了一档。
    UIView *film = [UIView new];
    film.userInteractionEnabled = NO;
    film.backgroundColor = BCDyn(255, 255, 255, .26, 255, 255, 255, .035);
    film.translatesAutoresizingMaskIntoConstraints = NO;
    [effect.contentView addSubview:film];

    [card insertSubview:effect atIndex:0];
    [NSLayoutConstraint activateConstraints:@[
        [effect.leadingAnchor  constraintEqualToAnchor:card.leadingAnchor],
        [effect.trailingAnchor constraintEqualToAnchor:card.trailingAnchor],
        [effect.topAnchor      constraintEqualToAnchor:card.topAnchor],
        [effect.bottomAnchor   constraintEqualToAnchor:card.bottomAnchor],
        [film.leadingAnchor    constraintEqualToAnchor:effect.contentView.leadingAnchor],
        [film.trailingAnchor   constraintEqualToAnchor:effect.contentView.trailingAnchor],
        [film.topAnchor        constraintEqualToAnchor:effect.contentView.topAnchor],
        [film.bottomAnchor     constraintEqualToAnchor:effect.contentView.bottomAnchor],
    ]];

    // 投影单独画：卡片圆角处要有柔和落影，玻璃才有「浮起来」的厚度。
    // shadowPath 在 layoutSubviews 里由各卡片自己补（尺寸是动态的）。
    card.layer.shadowOpacity = 1.0;
    card.layer.shadowRadius = 16;
    card.layer.shadowOffset = CGSizeMake(0, 6);
}

void BCGlassShadowPath(UIView *card) {
    if (!card) return;
    if (card.bounds.size.width < 1 || card.bounds.size.height < 1) return;
    card.layer.shadowPath =
        [UIBezierPath bezierPathWithRoundedRect:card.bounds
                                        cornerRadius:card.layer.cornerRadius].CGPath;
}
