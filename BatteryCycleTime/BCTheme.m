#import "BCTheme.h"

#pragma mark - 设计变量

// 尺寸档位：同类图标 / 头像只用这五个数，别再写 28、29、30、31。
const CGFloat BCSize16 = 16.0;
const CGFloat BCSize24 = 24.0;
const CGFloat BCSize32 = 32.0;
const CGFloat BCSize40 = 40.0;
const CGFloat BCSize64 = 64.0;

// 间距：4 / 8 的倍数，同级元素等距。
const CGFloat BCSpace4  = 4.0;
const CGFloat BCSpace8  = 8.0;
const CGFloat BCSpace12 = 12.0;
const CGFloat BCSpace16 = 16.0;
const CGFloat BCSpace24 = 24.0;
const CGFloat BCSpace32 = 32.0;

// 同心圆角：外卡 20，内卡 12（= 20 - 8 的内边距），胶囊 8。
const CGFloat BCRadiusCard  = 20.0;
const CGFloat BCRadiusInner = 12.0;
const CGFloat BCRadiusChip  = 8.0;

CGFloat BCInnerRadius(CGFloat outerRadius, CGFloat padding) {
    return MAX((CGFloat)0.0, outerRadius - padding);
}

// 对齐：卡片左右留白 16，文字左对齐线 = 16 + 24 + 8 = 48。
const CGFloat BCInset     = 16.0;
const CGFloat BCTextLeft  = 48.0;
const CGFloat BCRowHeight = 40.0;
const CGFloat BCHeroIcon  = 64.0;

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

// 玻璃卡：半透明底 + 实时模糊（模糊层由各卡片自己插），高光边 + 柔和投影。
// 浅色比 3.13 厚一些，参考图里卡片是「奶白玻璃」而不是全透明。
UIColor *BCThemeGlass(void)     { return BCDyn(255, 255, 255, .72,   36, 44, 74, .58); }
UIColor *BCThemeGlassDeep(void) { return BCDyn(120, 130, 170, .14,   255, 255, 255, .09); }
UIColor *BCThemeBorder(void)    { return BCDyn(255, 255, 255, .92,   255, 255, 255, .15); }
UIColor *BCThemeShadow(void)    { return BCDyn(70, 82, 140, .18,    0,   0,   0,   .55); }

// 文字与分隔线用系统语义色，深浅两套自动切。
UIColor *BCThemeLabel(void)  { return [UIColor labelColor]; }
UIColor *BCThemeLabel2(void) { return [UIColor secondaryLabelColor]; }
UIColor *BCThemeLabel3(void) { return [UIColor tertiaryLabelColor]; }
UIColor *BCThemeSep(void)    { return [UIColor separatorColor]; }

UIColor *BCThemeAccent(void) { return BCDyn(91, 75, 224, 1,     150, 170, 255, 1); }
UIColor *BCThemeCyan(void)   { return BCDyn(14, 165, 165, 1,    124, 247, 212, 1); }
UIColor *BCThemeRed(void)    { return BCDyn(239, 68, 68, 1,     255, 138, 138, 1); }
UIColor *BCThemeGreen(void)  { return BCDyn(16, 185, 129, 1,    59, 217, 138, 1); }
UIColor *BCThemeYellow(void) { return BCDyn(234, 179, 8, 1,     255, 209, 102, 1); }
UIColor *BCThemeOrange(void) { return BCDyn(249, 115, 22, 1,    255, 176, 124, 1); }

UIColor *BCThemePage(void)   { return BCDyn(0xEE, 0xF3, 0xFF, 1,   0x08, 0x0C, 0x1C, 1); }

#pragma mark - 玻璃卡统一配置

void BCGlassApply(UIView *card, CGFloat radius) {
    if (!card) return;
    card.backgroundColor = BCThemeGlass();
    card.layer.cornerRadius = radius;
    if (@available(iOS 13.0, *)) card.layer.cornerCurve = kCACornerCurveContinuous;
    card.layer.borderWidth = 0.5;
    card.layer.borderColor = BCThemeBorder().CGColor;
    card.layer.shadowColor = BCThemeShadow().CGColor;
    card.layer.shadowOpacity = 1.0;
    card.layer.shadowRadius = 16.0;
    card.layer.shadowOffset = CGSizeMake(0, 6.0);
    card.layer.masksToBounds = NO;
}

void BCGlassRefresh(UIView *card, CGFloat radius) {
    if (!card) return;
    card.backgroundColor = BCThemeGlass();
    card.layer.cornerRadius = radius;
    card.layer.borderColor = BCThemeBorder().CGColor;
    card.layer.shadowColor = BCThemeShadow().CGColor;
}

void BCGlassShadowPath(UIView *card) {
    if (!card) return;
    CGFloat r = card.layer.cornerRadius;
    card.layer.shadowPath =
        [UIBezierPath bezierPathWithRoundedRect:card.bounds cornerRadius:r].CGPath;
}

#define BC_BLUR_TAG 0xBCB1

void BCGlassBlurAdd(UIView *card) {
    if (!card || [card viewWithTag:BC_BLUR_TAG]) return;
    UIBlurEffect *effect = nil;
    if (@available(iOS 13.0, *)) {
        effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
    } else {
        effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleLight];
    }
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:effect];
    blur.tag = BC_BLUR_TAG;
    blur.userInteractionEnabled = NO;
    blur.clipsToBounds = YES;
    blur.frame = card.bounds;
    blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [card insertSubview:blur atIndex:0];
}

void BCGlassBlurLayout(UIView *card) {
    UIView *blur = [card viewWithTag:BC_BLUR_TAG];
    if (!blur) return;
    blur.frame = card.bounds;
    blur.layer.cornerRadius = card.layer.cornerRadius;
    if (@available(iOS 13.0, *)) blur.layer.cornerCurve = kCACornerCurveContinuous;
}

#pragma mark - 渐变背景

// 四层 CAGradientLayer：一层底色 + 三团光斑。
// 浅色是「左上淡青蓝、右上淡蓝、底部淡紫粉」，深色是「顶部深蓝、底部近黑」，
// 光斑更收敛，卡片才能浮起来而不至于糊成一片。
@interface BCThemeBackdropView : UIView
@end

@implementation BCThemeBackdropView {
    CAGradientLayer *_base;
    CAGradientLayer *_violet;
    CAGradientLayer *_cyan;
    CAGradientLayer *_pink;
    BOOL _dark;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.userInteractionEnabled = NO;
    self.backgroundColor = [UIColor clearColor];
    self.opaque = NO;

    _base = [CAGradientLayer layer];
    _base.startPoint = CGPointMake(0.15, 0.0);
    _base.endPoint = CGPointMake(0.85, 1.0);

    _violet = [self blob];
    _cyan = [self blob];
    _pink = [self blob];

    [self.layer addSublayer:_base];
    [self.layer addSublayer:_violet];
    [self.layer addSublayer:_cyan];
    [self.layer addSublayer:_pink];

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
        _base.colors = @[(id)BCRGB(0x12, 0x1A, 0x3A, 1).CGColor,
                         (id)BCRGB(0x0A, 0x12, 0x2C, 1).CGColor,
                         (id)BCRGB(0x07, 0x0A, 0x18, 1).CGColor];
        _violet.colors = @[(id)BCRGB(92, 92, 220, .34).CGColor, (id)[UIColor clearColor].CGColor];
        _cyan.colors   = @[(id)BCRGB(40, 150, 230, .22).CGColor, (id)[UIColor clearColor].CGColor];
        _pink.colors   = @[(id)BCRGB(180, 100, 200, .18).CGColor, (id)[UIColor clearColor].CGColor];
    } else {
        _base.colors = @[(id)BCRGB(0xEA, 0xF2, 0xFF, 1).CGColor,
                         (id)BCRGB(0xE9, 0xF0, 0xFF, 1).CGColor,
                         (id)BCRGB(0xF7, 0xEE, 0xFB, 1).CGColor];
        _violet.colors = @[(id)BCRGB(140, 120, 240, .20).CGColor, (id)[UIColor clearColor].CGColor];
        _cyan.colors   = @[(id)BCRGB(80, 180, 240, .22).CGColor, (id)[UIColor clearColor].CGColor];
        _pink.colors   = @[(id)BCRGB(240, 140, 200, .18).CGColor, (id)[UIColor clearColor].CGColor];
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
    _violet.frame = CGRectMake(-s.width * 0.34, -s.height * 0.12, s.width * 1.10, s.height * 0.62);
    _cyan.frame   = CGRectMake(s.width * 0.40, s.height * 0.04, s.width * 0.96, s.height * 0.58);
    _pink.frame   = CGRectMake(-s.width * 0.06, s.height * 0.56, s.width * 1.14, s.height * 0.62);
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
