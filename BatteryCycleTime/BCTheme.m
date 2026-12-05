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

// 3.12 起改成苹果「设置」的实色分组风：
// 浅色白卡、深色 #1C1C1E，压在 systemGroupedBackground 上。
// 不再用半透明玻璃——那层透明会把背景渐变透上来，和系统设置放一起就不像了。
UIColor *BCThemeGlass(void)     { return [UIColor secondarySystemGroupedBackgroundColor]; }
UIColor *BCThemeGlassDeep(void) { return [UIColor tertiarySystemFillColor]; }
// 苹果分组卡没有描边，靠底色和背景的明度差分层
UIColor *BCThemeBorder(void)    { return [UIColor clearColor]; }
UIColor *BCThemeShadow(void)    { return [UIColor clearColor]; }

// 文字与分隔线直接用系统语义色：和「设置」里的灰阶完全一致，
// 深色模式也不用自己再调一套。
UIColor *BCThemeLabel(void)  { return [UIColor labelColor]; }
UIColor *BCThemeLabel2(void) { return [UIColor secondaryLabelColor]; }
UIColor *BCThemeLabel3(void) { return [UIColor tertiaryLabelColor]; }
UIColor *BCThemeSep(void)    { return [UIColor separatorColor]; }

// 主数据色。深色底上白色最清楚；浅色底上换靛蓝，保持「这是主要数据」的层级。
UIColor *BCThemeAccent(void) { return BCDyn(91,75,224,1,     255,255,255,1); }
UIColor *BCThemeCyan(void)   { return BCDyn(14,165,165,1,    124,247,212,1); }
UIColor *BCThemeRed(void)    { return BCDyn(239,68,68,1,     255,138,138,1); }
UIColor *BCThemeGreen(void)  { return BCDyn(16,185,129,1,    59,217,138,1); }
UIColor *BCThemeYellow(void) { return BCDyn(234,179,8,1,     255,209,102,1); }
UIColor *BCThemeOrange(void) { return BCDyn(249,115,22,1,    255,176,124,1); }

UIColor *BCThemePage(void)   { return [UIColor systemGroupedBackgroundColor]; }

#pragma mark - 渐变背景

// 四个 CAGradientLayer 叠出来：一层底色 + 三团光斑。
// 光斑用 kCAGradientLayerRadial，中心不透明、边缘全透明，叠在底色上
// 就是参考图里那种「左上紫、右上青、底部粉」的观感。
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
        _base.colors = @[(id)BCRGB(0x15, 0x10, 0x33, 1).CGColor,
                         (id)BCRGB(0x0A, 0x12, 0x30, 1).CGColor,
                         (id)BCRGB(0x08, 0x10, 0x1E, 1).CGColor];
        _violet.colors = @[(id)BCRGB(124, 92, 255, .40).CGColor, (id)[UIColor clearColor].CGColor];
        _cyan.colors   = @[(id)BCRGB(34, 211, 238, .30).CGColor, (id)[UIColor clearColor].CGColor];
        _pink.colors   = @[(id)BCRGB(244, 114, 182, .26).CGColor, (id)[UIColor clearColor].CGColor];
    } else {
        _base.colors = @[(id)BCRGB(0xF8, 0xF6, 0xFF, 1).CGColor,
                         (id)BCRGB(0xF2, 0xFA, 0xFF, 1).CGColor,
                         (id)BCRGB(0xFE, 0xF7, 0xFB, 1).CGColor];
        _violet.colors = @[(id)BCRGB(124, 92, 255, .20).CGColor, (id)[UIColor clearColor].CGColor];
        _cyan.colors   = @[(id)BCRGB(34, 211, 238, .17).CGColor, (id)[UIColor clearColor].CGColor];
        _pink.colors   = @[(id)BCRGB(244, 114, 182, .14).CGColor, (id)[UIColor clearColor].CGColor];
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

// 苹果「设置」的底色是 systemGroupedBackground（浅灰 / 纯黑），
// 不需要渐变。返回一个普通视图，动态色会自动跟随深浅切换。
UIView *BCThemeBackdrop(void) {
    UIView *v = [[UIView alloc] initWithFrame:CGRectZero];
    v.tag = BC_BACKDROP_TAG;
    v.userInteractionEnabled = NO;
    v.backgroundColor = [UIColor systemGroupedBackgroundColor];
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
