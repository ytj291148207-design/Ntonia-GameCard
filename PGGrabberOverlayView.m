#import "PGGrabberOverlayView.h"
#import "PGControlDeckView.h"
#import "PGGlowProgressView.h"
#import "PGQuickPanel.h"
#import "PGHardwareMetrics.h"
#import "PGNowPlaying.h"
#import "PerfectGrabberPreferences.h"
#import <QuartzCore/QuartzCore.h>
#import <AudioToolbox/AudioToolbox.h>
#import <objc/message.h>
#import <math.h>
#import <float.h>

@interface SBUIController : NSObject
+ (instancetype)sharedInstance;
- (NSInteger)batteryCapacityAsPercentage;
- (BOOL)isOnAC;
@end

/// 在高度 y 处，圆角矩形左边界到 view 左沿的水平距离。
/// 胶囊卡片如果只给固定 padding，文字会压在端部的圆弧上（截图里 19:53 就是这样被切的）。
static CGFloat PGRadiusInset(CGFloat y, CGFloat height, CGFloat radius) {
    if (radius <= 0.5 || height <= 0.0) return 0.0;
    CGFloat r = MIN(radius, height * 0.5);
    CGFloat dy = 0.0;
    if (y < r) dy = r - y;
    else if (y > height - r) dy = y - (height - r);
    else return 0.0;
    CGFloat inner = sqrt(MAX(0.0, r * r - dy * dy));
    return MAX(0.0, r - inner);
}

/// 一段内容（minY...maxY）要在圆角矩形内完整可见，左右各需要让出多少。
/// 取上下两端内缩的较大值：只用中心高度算，顶边会伸进弧线里被切掉。
static CGFloat PGFrameInset(CGFloat minY, CGFloat maxY, CGFloat height, CGFloat radius) {
    return MAX(PGRadiusInset(minY, height, radius), PGRadiusInset(maxY, height, radius));
}

static CGFloat PGClamp(CGFloat value, CGFloat minimum, CGFloat maximum) {
    if (!isfinite(value)) return minimum;
    return MIN(maximum, MAX(minimum, value));
}

/// 电池图标按剩余电量分档；iOS 15 用 battery.75，iOS 16+ 用 battery.75percent，
/// 取不到就继续降级，绝不退回“▣”这种方块字符。
static NSString *PGBatterySymbol(NSInteger percent, BOOL charging) {
    NSInteger bucket = 100;
    if (percent <= 12) bucket = 0;
    else if (percent <= 37) bucket = 25;
    else if (percent <= 62) bucket = 50;
    else if (percent <= 87) bucket = 75;
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if (charging) {
        [candidates addObject:[NSString stringWithFormat:@"battery.%ldpercent.bolt", (long)bucket]];
        [candidates addObject:[NSString stringWithFormat:@"battery.%ld.bolt", (long)bucket]];
        [candidates addObject:@"battery.100.bolt"];
        [candidates addObject:@"bolt.fill"];
    } else {
        [candidates addObject:[NSString stringWithFormat:@"battery.%ldpercent", (long)bucket]];
        [candidates addObject:[NSString stringWithFormat:@"battery.%ld", (long)bucket]];
        [candidates addObject:@"battery.100"];
    }
    for (NSString *name in candidates) {
        if ([UIImage systemImageNamed:name]) return name;
    }
    return charging ? @"bolt.fill" : @"battery.100";
}

/// 把图标转成“文字高度”的尺寸：高度与文字行高一致，宽度按原比例缩放。
/// 电池图标额外逆时针旋转 90°（横向电池 → 竖立电池，电极朝上）。
static UIImage *PGStatusIcon(NSString *symbol, UIFont *font, UIColor *color, BOOL rotateCCW) {
    UIImage *image = [UIImage systemImageNamed:symbol];
    if (!image) return nil;
    UIImage *tinted = [image imageWithTintColor:color renderingMode:UIImageRenderingModeAlwaysOriginal];
    if (!tinted) tinted = image;
    CGFloat targetHeight = MAX(8.0, ceil(font.pointSize * 1.06));
    if (rotateCCW) {
        CGSize rotatedSize = CGSizeMake(tinted.size.height, tinted.size.width);
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
        format.opaque = NO;
        format.scale = UIScreen.mainScreen.scale;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:rotatedSize format:format];
        UIImage *rotated = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            CGContextRef ctx = context.CGContext;
            CGContextTranslateCTM(ctx, rotatedSize.width * 0.5, rotatedSize.height * 0.5);
            CGContextRotateCTM(ctx, (CGFloat)-M_PI_2);
            [tinted drawInRect:CGRectMake(-tinted.size.width * 0.5, -tinted.size.height * 0.5,
                                          tinted.size.width, tinted.size.height)];
        }];
        if (rotated) tinted = rotated;
    }
    CGFloat scale = targetHeight / MAX(1.0, tinted.size.height);
    CGSize size = CGSizeMake(ceil(tinted.size.width * scale), targetHeight);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = NO;
    format.scale = UIScreen.mainScreen.scale;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [tinted drawInRect:CGRectMake(0.0, 0.0, size.width, size.height)];
    }];
}

static NSAttributedString *PGStatusItem(NSString *symbol, NSString *fallback, NSString *value,
                                        UIFont *font, UIColor *color, BOOL rotateCCW) {
    font = font ?: [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
    color = color ?: UIColor.whiteColor;
    NSMutableAttributedString *result = [NSMutableAttributedString new];
    UIImage *icon = PGStatusIcon(symbol, font, color, rotateCCW);
    if (icon) {
        NSTextAttachment *attachment = [NSTextAttachment new];
        attachment.image = icon;
        // 图标底边对齐文字基线，垂直方向上与文字同高居中。
        attachment.bounds = CGRectMake(0.0, (font.capHeight - icon.size.height) * 0.5,
                                       icon.size.width, icon.size.height);
        [result appendAttributedString:[NSAttributedString attributedStringWithAttachment:attachment]];
    } else {
        [result appendAttributedString:[[NSAttributedString alloc] initWithString:fallback attributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:color}]];
    }
    [result appendAttributedString:[[NSAttributedString alloc] initWithString:[@" " stringByAppendingString:value ?: @"—"] attributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:color}]];
    return result;
}

@interface PGGrabberOverlayView () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, strong) UIView *tintView;
@property (nonatomic, strong) UIView *gaussianBlurBackdrop;
// 光感材质：顶部柔光 + 缓慢扫过的高光带 + 底部反光。
@property (nonatomic, strong) UIView *sheenContainer;
@property (nonatomic, strong) CAGradientLayer *topSheenLayer;
@property (nonatomic, strong) CAGradientLayer *sweepSheenLayer;
@property (nonatomic, strong) CAGradientLayer *bottomSheenLayer;
@property (nonatomic, assign) BOOL sheenRunning;
@property (nonatomic, assign) CGFloat sheenWidth;
@property (nonatomic, strong) UILabel *timeLabel;
@property (nonatomic, strong) UILabel *batteryLabel;
@property (nonatomic, strong) UILabel *temperatureLabel;
@property (nonatomic, strong) UILabel *cpuLabel;
@property (nonatomic, strong) UIButton *closeButton; // chevron: expand/collapse
@property (nonatomic, strong) UIButton *dismissButton; // xmark: remove the card
@property (nonatomic, strong) UIImageView *artworkView;
@property (nonatomic, strong) UILabel *artworkFallbackLabel;
/// 点击封面 → 回到正在播放的音乐 App。
@property (nonatomic, strong) UITapGestureRecognizer *artworkTap;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *artistLabel;
@property (nonatomic, strong) UILabel *lyricsLabel;
@property (nonatomic, strong) UIButton *previousButton;
@property (nonatomic, strong) UIButton *playPauseButton;
@property (nonatomic, strong) UIButton *nextButton;
@property (nonatomic, strong) UILongPressGestureRecognizer *cardLongPress;
@property (nonatomic, strong) UIPanGestureRecognizer *expandPan;
@property (nonatomic, strong) UITapGestureRecognizer *modeTap;
/// 双指长按 → 快速调节面板（每个滑块的调节项直接搬进卡片）。
@property (nonatomic, strong) UILongPressGestureRecognizer *quickPanelPress;
@property (nonatomic, strong) PGQuickPanel *quickPanel;
@property (nonatomic, assign) BOOL quickPanelVisible;
@property (nonatomic, assign) CGFloat quickPanelRestoreHeight;
/// 面板挂在卡片下面（卡片外面），卡片高度/位置变化时靠这个定时器跟住。
@property (nonatomic, strong) NSTimer *quickPanelFollowTimer;
@property (nonatomic, strong, readwrite) UISwipeGestureRecognizer *dismissSwipeRecognizer;
@property (nonatomic, strong) PGControlDeckView *controlDeck;
@property (nonatomic, strong, readwrite) UITapGestureRecognizer *interactionShieldRecognizer;
@property (nonatomic, assign, readwrite) BOOL interactiveExpansion;
@property (nonatomic, assign) CGFloat interactiveProgress;
@property (nonatomic, assign) CGFloat interactiveStartProgress;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, strong) NSTimer *progressTimer;
@property (nonatomic, copy) NSData *displayedArtworkData;
@property (nonatomic, copy) NSString *currentLyricKey;
@property (nonatomic, copy) NSString *currentLyrics;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *lyricsCache;
@property (nonatomic, strong) NSURLSessionDataTask *lyricsTask;
@property (nonatomic, assign) NSUInteger lyricsRequestGeneration;
@property (nonatomic, strong) UILabel *elapsedLabel;
@property (nonatomic, strong) UILabel *durationLabel;
@property (nonatomic, assign, readwrite, getter=isExpanded) BOOL expanded;
@property (nonatomic, assign) BOOL hasPendingPlaybackState;
@property (nonatomic, assign) BOOL pendingPlaybackState;
@property (nonatomic, strong) NSDate *pendingPlaybackDeadline;
@property (nonatomic, strong) PGGlowProgressView *progressSlider;
@property (nonatomic, assign) BOOL isSeeking;
/// 最近一次拖动/点按进度条的时刻。手势被系统抢走时 touchesEnded 可能不来，
/// isSeeking 卡在 YES 会让进度条和秒数永久冻住 —— 用它做超时自愈。
@property (nonatomic, assign) NSTimeInterval seekTouchStamp;
@property (nonatomic, assign) double displayedSeekElapsed;
@property (nonatomic, assign) NSInteger lastHapticStep;
@property (nonatomic, assign) NSInteger seekDetentCount;
@property (nonatomic, strong) UISelectionFeedbackGenerator *seekHaptics;
@property (nonatomic, assign) BOOL vibrationFeedbackEnabled;
@property (nonatomic, copy) NSString *compactStatusText;
@property (nonatomic, copy) NSString *compactTrackText;
- (UILabel *)newLabelWithWeight:(UIFontWeight)weight alignment:(NSTextAlignment)alignment;
- (UIButton *)buttonWithSymbol:(NSString *)symbol fallback:(NSString *)fallback accessibility:(NSString *)accessibility;
- (void)updateContents;
- (CGFloat)collapsedHeightForWidth:(CGFloat)width;
- (CGFloat)expandedHeightForWidth:(CGFloat)width;
- (CGFloat)expansionProgress;
- (void)finishInteractiveExpansion:(BOOL)expand velocity:(CGFloat)velocity;
- (void)dismissCardAnimated;
- (void)toggleCardMode;
- (void)applyModeVisibility;
- (void)updateSheenAnimation;
@end

@implementation PGGrabberOverlayView

@synthesize cardScale = _cardScale;
@synthesize blurAmount = _blurAmount;
@synthesize backgroundOpacity = _backgroundOpacity;
@synthesize cornerRadius = _cornerRadius;
@synthesize cardHeightScale = _cardHeightScale;
@synthesize fontWeight = _fontWeight;
@synthesize longPressControls = _longPressControls;
@synthesize lyricsLookupEnabled = _lyricsLookupEnabled;
@synthesize cornerStyle = _cornerStyle;
@synthesize expanded = _expanded;
@synthesize compactMode = _compactMode;
@synthesize deferNativeGrabberDismissal = _deferNativeGrabberDismissal;
@synthesize cardMode = _cardMode;
@synthesize cardBackgroundColor = _cardBackgroundColor;

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    PerfectGrabberPreferences *preferences = PerfectGrabberPreferences.sharedPreferences;
    _cardScale = PGClamp(preferences.cardScale, 0.65, 1.60);
    _blurAmount = PGClamp(preferences.cardBlur, 0.0, 1.0);
    _backgroundOpacity = PGClamp(preferences.cardOpacity, 0.0, 1.0);
    _cornerRadius = PGClamp(preferences.cardCornerRadius, 0.0, 160.0);
    _cornerStyle = MAX(0, MIN(3, preferences.cornerStyle));
    _cardHeightScale = PGClamp(preferences.cardHeightScale, 0.20, 1.00);
    _fontWeight = PGClamp(preferences.fontWeight, 0.0, 1.0);
    _longPressControls = YES;
    _expanded = NO; // 固定两行默认；下拉展开进度与控制，长按切换形态，上滑回收卡片。
    _cardMode = PGCardModeMedia;
    _cardBackgroundColor = preferences.cardBackgroundColor ?: [UIColor colorWithRed:0.035 green:0.06 blue:0.095 alpha:1.0];
    _lyricsLookupEnabled = preferences.lyricsLookupEnabled;
    _lyricsCache = [NSMutableDictionary dictionary];
    _seekHaptics = [UISelectionFeedbackGenerator new];
    _seekDetentCount = 30;

    self.backgroundColor = UIColor.clearColor;
    self.clipsToBounds = YES;
    self.layer.masksToBounds = YES;
    self.vibrationFeedbackEnabled = preferences.vibrationFeedback;
    self.userInteractionEnabled = YES;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 1.0 / MAX(UIScreen.mainScreen.scale, 1.0);
    self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;

    UIBlurEffect *effect;
    if (@available(iOS 13.0, *)) {
        effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark];
    } else {
        effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
    }
    _blurView = [[UIVisualEffectView alloc] initWithEffect:effect];
    _blurView.userInteractionEnabled = NO;
    [self addSubview:_blurView];
    _gaussianBlurBackdrop = [UIView new];
    _gaussianBlurBackdrop.userInteractionEnabled = NO;
    _gaussianBlurBackdrop.backgroundColor = [UIColor colorWithWhite:0.72 alpha:0.52];
    _gaussianBlurBackdrop.hidden = YES;

    _tintView = [UIView new];
    _tintView.userInteractionEnabled = NO;
    _tintView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:_backgroundOpacity];
    [self addSubview:_tintView];
    [self insertSubview:_gaussianBlurBackdrop belowSubview:_blurView];

    // 光感材质：顶部柔光、斜向缓慢扫过的高光、底部反光，叠在底色之上、内容之下。
    _sheenContainer = [UIView new];
    _sheenContainer.userInteractionEnabled = NO;
    _sheenContainer.backgroundColor = UIColor.clearColor;
    _sheenContainer.clipsToBounds = YES;
    [self addSubview:_sheenContainer];

    _topSheenLayer = [CAGradientLayer layer];
    _topSheenLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.18].CGColor,
                              (id)[UIColor colorWithWhite:1.0 alpha:0.045].CGColor,
                              (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor];
    _topSheenLayer.locations = @[@0.0, @0.42, @1.0];
    _topSheenLayer.startPoint = CGPointMake(0.0, 0.0);
    _topSheenLayer.endPoint = CGPointMake(0.15, 1.0);
    [_sheenContainer.layer addSublayer:_topSheenLayer];

    _sweepSheenLayer = [CAGradientLayer layer];
    // 全覆盖扫光：与卡片同宽同高的水平渐变光带，从左滑到右，整张卡片都会被扫过。
    _sweepSheenLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
                                (id)[UIColor colorWithWhite:1.0 alpha:0.62].CGColor,
                                (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor];
    _sweepSheenLayer.locations = @[@(-1.0), @(-0.9), @(-0.8)];
    _sweepSheenLayer.startPoint = CGPointMake(0.0, 0.5);
    _sweepSheenLayer.endPoint = CGPointMake(1.0, 0.5);
    _sweepSheenLayer.compositingFilter = @"plusLighter";
    [_sheenContainer.layer addSublayer:_sweepSheenLayer];

    _bottomSheenLayer = [CAGradientLayer layer];
    _bottomSheenLayer.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
                                 (id)[UIColor colorWithWhite:1.0 alpha:0.055].CGColor];
    _bottomSheenLayer.startPoint = CGPointMake(0.0, 0.0);
    _bottomSheenLayer.endPoint = CGPointMake(0.0, 1.0);
    [_sheenContainer.layer addSublayer:_bottomSheenLayer];

    _controlDeck = [PGControlDeckView new];
    _controlDeck.hidden = YES;
    __weak typeof(self) weakDeckSelf = self;
    _controlDeck.onInteract = ^(BOOL began) {
        if (began) [weakDeckSelf tapHaptic];
    };
    [self addSubview:_controlDeck];

    _timeLabel = [self newLabelWithWeight:UIFontWeightSemibold alignment:NSTextAlignmentLeft];
    _timeLabel.adjustsFontSizeToFitWidth = YES;
    _timeLabel.minimumScaleFactor = 0.70;
    [self addSubview:_timeLabel];

    _batteryLabel = [self newLabelWithWeight:UIFontWeightMedium alignment:NSTextAlignmentCenter];
    _temperatureLabel = [self newLabelWithWeight:UIFontWeightRegular alignment:NSTextAlignmentCenter];
    _cpuLabel = [self newLabelWithWeight:UIFontWeightRegular alignment:NSTextAlignmentCenter];
    for (UILabel *label in @[_batteryLabel, _temperatureLabel, _cpuLabel]) {
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = 0.60;
        [self addSubview:label];
    }

    _closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImage *closeImage = [UIImage systemImageNamed:@"xmark"];
    if (closeImage) [_closeButton setImage:closeImage forState:UIControlStateNormal];
    else [_closeButton setTitle:@"×" forState:UIControlStateNormal];
    _closeButton.accessibilityLabel = @"关闭卡片";
    _closeButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    _closeButton.layer.cornerRadius = 10.0;
    _closeButton.clipsToBounds = YES;   // 底色先裁成正圆，避免方角被卡片圆弧切掉
    _closeButton.tintColor = UIColor.whiteColor;
    UIImage *initialArrow = [UIImage systemImageNamed:@"chevron.down"];
    if (initialArrow) [_closeButton setImage:initialArrow forState:UIControlStateNormal]; else [_closeButton setTitle:@"⌄" forState:UIControlStateNormal];
    _closeButton.accessibilityLabel = @"展开卡片内容";
    [_closeButton addTarget:self action:@selector(toggleExpandedTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_closeButton];

    _dismissButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImage *dismissImage = [UIImage systemImageNamed:@"xmark"];
    if (dismissImage) [_dismissButton setImage:dismissImage forState:UIControlStateNormal];
    else [_dismissButton setTitle:@"×" forState:UIControlStateNormal];
    _dismissButton.accessibilityLabel = @"关闭卡片";
    _dismissButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.18];
    _dismissButton.layer.cornerRadius = 12.0;
    _dismissButton.clipsToBounds = YES;
    _dismissButton.tintColor = UIColor.whiteColor;
    [_dismissButton addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_dismissButton];

    _artworkView = [UIImageView new];
    _artworkView.contentMode = UIViewContentModeScaleAspectFill;
    _artworkView.clipsToBounds = YES;
    _artworkView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    _artworkView.userInteractionEnabled = YES;
    _artworkView.isAccessibilityElement = YES;
    _artworkView.accessibilityLabel = @"打开播放器";
    _artworkView.accessibilityTraits = UIAccessibilityTraitButton;
    [self addSubview:_artworkView];
    _artworkTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleArtworkTap:)];
    _artworkTap.numberOfTapsRequired = 1;
    [_artworkView addGestureRecognizer:_artworkTap];
    _artworkFallbackLabel = [self newLabelWithWeight:UIFontWeightRegular alignment:NSTextAlignmentCenter];
    _artworkFallbackLabel.text = @"♫";
    [self addSubview:_artworkFallbackLabel];

    _titleLabel = [self newLabelWithWeight:UIFontWeightSemibold alignment:NSTextAlignmentLeft];
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleLabel.text = @"暂无播放内容";
    [self addSubview:_titleLabel];
    _artistLabel = [self newLabelWithWeight:UIFontWeightRegular alignment:NSTextAlignmentLeft];
    _artistLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _artistLabel.text = @"—";
    [self addSubview:_artistLabel];
    _lyricsLabel = [self newLabelWithWeight:UIFontWeightRegular alignment:NSTextAlignmentLeft];
    _lyricsLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.66];
    _lyricsLabel.text = @"暂无歌词";
    [self addSubview:_lyricsLabel];
    _progressSlider = [PGGlowProgressView new];
    _progressSlider.hidden = YES;
    __weak typeof(self) weakSliderSelf = self;
    _progressSlider.onSeekBegan = ^(float value) { [weakSliderSelf progressBeganAtValue:value]; };
    _progressSlider.onSeekChanged = ^(float value) { [weakSliderSelf progressChangedToValue:value]; };
    _progressSlider.onSeekEnded = ^(float value) { [weakSliderSelf progressEndedAtValue:value]; };
    _progressSlider.onSeekCancelled = ^{ [weakSliderSelf progressCancelled]; };
    [self addSubview:_progressSlider];

    _elapsedLabel = [self newLabelWithWeight:UIFontWeightRegular alignment:NSTextAlignmentLeft];
    _elapsedLabel.text = @"0:00";
    _elapsedLabel.hidden = YES;
    [self addSubview:_elapsedLabel];
    _durationLabel = [self newLabelWithWeight:UIFontWeightRegular alignment:NSTextAlignmentRight];
    _durationLabel.text = @"0:00";
    _durationLabel.hidden = YES;
    [self addSubview:_durationLabel];

    _previousButton = [self buttonWithSymbol:@"backward.end.fill" fallback:@"|◀" accessibility:@"上一首"];
    [_previousButton addTarget:self action:@selector(previousTapped) forControlEvents:UIControlEventTouchUpInside];
    _playPauseButton = [self buttonWithSymbol:@"playpause.fill" fallback:@"▶︎/Ⅱ" accessibility:@"播放或暂停"];
    [_playPauseButton addTarget:self action:@selector(playPauseTapped) forControlEvents:UIControlEventTouchUpInside];
    _nextButton = [self buttonWithSymbol:@"forward.end.fill" fallback:@"▶|" accessibility:@"下一首"];
    [_nextButton addTarget:self action:@selector(nextTapped) forControlEvents:UIControlEventTouchUpInside];
    for (UIButton *button in @[_previousButton, _playPauseButton, _nextButton]) {
        button.hidden = YES;
        [self addSubview:button];
    }

    // 长按 = 在媒体卡与控制卡之间切换；上滑 = 回收卡片。
    _cardLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleCardLongPress:)];
    _cardLongPress.minimumPressDuration = 0.55;
    _cardLongPress.allowableMovement = 12.0;
    _cardLongPress.cancelsTouchesInView = NO;
    _cardLongPress.delegate = self;
    [self addGestureRecognizer:_cardLongPress];

    // 控制卡模式下单击空白处退回媒体卡；滑杆/按钮（UIControl）上的点击不触发。
    _modeTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleModeTap:)];
    _modeTap.cancelsTouchesInView = NO;
    _modeTap.delaysTouchesBegan = NO;
    _modeTap.delegate = self;
    [_modeTap requireGestureRecognizerToFail:_cardLongPress];
    [self addGestureRecognizer:_modeTap];

    _dismissSwipeRecognizer = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(handleSwipeUpDismiss:)];
    _dismissSwipeRecognizer.direction = UISwipeGestureRecognizerDirectionUp;
    _dismissSwipeRecognizer.numberOfTouchesRequired = 1;
    _dismissSwipeRecognizer.cancelsTouchesInView = NO;
    _dismissSwipeRecognizer.delegate = self;
    [self addGestureRecognizer:_dismissSwipeRecognizer];

    // 下拉卡片：高度跟手增长，松手按进度/速度吸附到展开或收起，过渡全程连续。
    _expandPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleExpandPan:)];
    _expandPan.minimumNumberOfTouches = 1;
    _expandPan.maximumNumberOfTouches = 1;
    _expandPan.cancelsTouchesInView = NO;
    _expandPan.delegate = self;
    [self addGestureRecognizer:_expandPan];

    // 双指长按 = 打开快速调节面板（单指长按仍是切换媒体卡/控制卡）。
    _quickPanelPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleQuickPanelPress:)];
    _quickPanelPress.numberOfTouchesRequired = 2;
    _quickPanelPress.minimumPressDuration = 0.45;
    _quickPanelPress.allowableMovement = 24.0;
    _quickPanelPress.cancelsTouchesInView = NO;
    _quickPanelPress.delegate = self;
    [self addGestureRecognizer:_quickPanelPress];

    self.interactionShieldRecognizer=[[UITapGestureRecognizer alloc]initWithTarget:self action:@selector(ignoreInteractionShieldTap:)];
    self.interactionShieldRecognizer.cancelsTouchesInView=NO;
    self.interactionShieldRecognizer.delaysTouchesBegan=NO;
    self.interactionShieldRecognizer.delaysTouchesEnded=NO;
    self.interactionShieldRecognizer.delegate=self;
    [self addGestureRecognizer:self.interactionShieldRecognizer];
    [self.interactionShieldRecognizer requireGestureRecognizerToFail:_cardLongPress];

    [self refreshAppearance];
    [self updateContents];
    return self;
}

- (UILabel *)newLabelWithWeight:(UIFontWeight)weight alignment:(NSTextAlignment)alignment {
    UILabel *label = [UILabel new];
    label.textColor = UIColor.whiteColor;
    label.font = [UIFont systemFontOfSize:13.0 weight:weight];
    label.textAlignment = alignment;
    label.numberOfLines = 1;
    label.backgroundColor = UIColor.clearColor;
    return label;
}

- (UIButton *)buttonWithSymbol:(NSString *)symbol fallback:(NSString *)fallback accessibility:(NSString *)accessibility {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImage *image = [UIImage systemImageNamed:symbol];
    if (image) [button setImage:image forState:UIControlStateNormal];
    else [button setTitle:fallback forState:UIControlStateNormal];
    button.tintColor = UIColor.whiteColor;
    // 极简：只有白色图标，没有底色、描边和圆角。
    button.backgroundColor = UIColor.clearColor;
    button.layer.cornerRadius = 0.0;
    button.layer.borderWidth = 0.0;
    if (@available(iOS 13.0, *)) {
        // 图标再收一档：46pt 按钮里 21pt 的符号显得偏大，18pt 和缩小后的文字更协调。
        UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration configurationWithPointSize:18.0 weight:UIImageSymbolWeightSemibold];
        [button setPreferredSymbolConfiguration:configuration forImageInState:UIControlStateNormal];
    }
    button.accessibilityLabel = accessibility;
    button.hidden = YES;
    return button;
}

- (void)dealloc {
    [_timer invalidate];
    [_sweepSheenLayer removeAllAnimations];
}

#pragma mark - Public configuration

- (CGFloat)cardScale { return _cardScale; }
- (void)setCardScale:(CGFloat)value {
    CGFloat next = PGClamp(value, 0.65, 1.60);
    if (fabs(next - _cardScale) < 0.001) return;
    _cardScale = next;
    [self refreshAppearance];
    [self setNeedsLayout];
}

- (CGFloat)blurAmount { return _blurAmount; }
- (void)setBlurAmount:(CGFloat)value {
    _blurAmount = PGClamp(value, 0.0, 1.0);
    [self refreshAppearance];
}

- (CGFloat)backgroundOpacity { return _backgroundOpacity; }
- (void)setBackgroundOpacity:(CGFloat)value {
    _backgroundOpacity = PGClamp(value, 0.0, 1.0);
    [self refreshAppearance];
}

- (PGCardMode)cardMode { return _cardMode; }
- (void)setCardMode:(PGCardMode)mode {
    PGCardMode next = mode == PGCardModeControls ? PGCardModeControls : PGCardModeMedia;
    if (next == _cardMode) return;
    _cardMode = next;
    if (next == PGCardModeControls) {
        if (_expanded || self.interactiveExpansion) {
            _expanded = NO;
            self.interactiveExpansion = NO;
            self.interactiveProgress = 0.0;
        }
        [self.controlDeck refreshValues];
    }
    [self applyModeVisibility];
    [self setNeedsLayout];
    if (self.onModeChange) self.onModeChange(next);
}

- (UIColor *)cardBackgroundColor { return _cardBackgroundColor; }
- (void)setCardBackgroundColor:(UIColor *)color {
    _cardBackgroundColor = color;
    [self refreshAppearance];
}

- (CGFloat)cornerRadius { return _cornerRadius; }
- (void)setCornerRadius:(CGFloat)value {
    _cornerRadius = PGClamp(value, 0.0, 160.0);
    [self refreshAppearance];
    [self setNeedsLayout];
}

- (BOOL)isExpanded { return _expanded; }
- (UILongPressGestureRecognizer *)cardLongPressRecognizer { return _cardLongPress; }
- (UIPanGestureRecognizer *)cardPanRecognizer { return _expandPan; }
- (UITapGestureRecognizer *)interactionShieldRecognizer { return _interactionShieldRecognizer; }
- (void)ignoreInteractionShieldTap:(UITapGestureRecognizer *)recognizer { /* deliberate no-op */ }
- (CGFloat)cardHeightScale { return _cardHeightScale; }
- (void)setCardHeightScale:(CGFloat)value {
    CGFloat next = PGClamp(value, 0.20, 1.00);
    if (fabs(next - _cardHeightScale) < 0.001) return;
    _cardHeightScale = next;
    CGFloat height = [self heightForCurrentWidth];
    if (self.onHeightChange) self.onHeightChange(height);
    else { CGRect f = self.frame; f.size.height = height; self.frame = f; }
    [self setNeedsLayout];
    [self layoutIfNeeded];
}
- (CGFloat)fontWeight { return _fontWeight; }
- (void)setFontWeight:(CGFloat)value {
    _fontWeight = PGClamp(value, 0.0, 1.0);
    [self refreshAppearance];
    [self setNeedsLayout];
}
- (BOOL)longPressControls { return _longPressControls; }
- (void)setLongPressControls:(BOOL)value {
    // Preserve the backing ivar for ARC/Clang while keeping the fixed design enabled.
    _longPressControls = YES;
    (void)value;
}
- (BOOL)lyricsLookupEnabled { return _lyricsLookupEnabled; }
- (void)setLyricsLookupEnabled:(BOOL)value {
    if (_lyricsLookupEnabled == value) return;
    _lyricsLookupEnabled = value;
    self.lyricsRequestGeneration += 1;
    [self.lyricsTask cancel];
    self.lyricsTask = nil;
    self.currentLyricKey = nil;
    self.currentLyrics = @"暂无歌词";
    [self updateContents];
}
- (BOOL)isCompactMode { return _compactMode; }
- (void)setCompactMode:(BOOL)value { _compactMode=value; [self setNeedsLayout]; }
- (BOOL)deferNativeGrabberDismissal { return _deferNativeGrabberDismissal; }
- (void)setDeferNativeGrabberDismissal:(BOOL)value { _deferNativeGrabberDismissal=value; }

- (void)setExpanded:(BOOL)expanded animated:(BOOL)animated {
    if (self.cardMode == PGCardModeControls) expanded = NO;   // 控制卡不参与展开
    if (_expanded == expanded) return;
    _expanded = expanded;
    self.interactiveExpansion = NO;
    self.interactiveProgress = expanded ? 1.0 : 0.0;
    CGFloat targetHeight = [self heightForCurrentWidth];
    [self setNeedsLayout];

    // 面板内嵌宿主同步调整高度；不同时自改 frame，避免与 SpringBoard 布局动画争抢。
    if (self.onHeightChange) {
        self.onHeightChange(targetHeight);
        return;
    }
    if (CGRectGetWidth(self.bounds) <= 0.0) { [self layoutIfNeeded]; return; }
    void (^layoutBlock)(void) = ^{
        CGRect frame = self.frame;
        frame.size.height = targetHeight;
        self.frame = frame;
        [self layoutIfNeeded];
    };
    if (animated) {
        [UIView animateWithDuration:0.36 delay:0
             usingSpringWithDamping:0.86 initialSpringVelocity:0.2
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:layoutBlock completion:nil];
    } else {
        layoutBlock();
    }
}

- (CGFloat)collapsedHeightForWidth:(CGFloat)width {
    CGFloat scale = PGClamp(self.cardScale, 0.65, 1.60);
    CGFloat vertical = PGClamp(self.cardHeightScale, 0.20, 1.00);
    BOOL compact = self.compactMode;
    CGFloat statusH = [self statusRowHeightForCompact:compact scale:scale];
    CGFloat baseline = (compact ? 106.0 : 112.0) * scale;
    // 大字号时状态行变高，卡片最小高度同步长高，避免内容被裁切。
    // 高度滑块下限已放到 20%，这里只保留"状态行不被裁切"的绝对底线。
    return MAX(44.0 * scale, baseline * vertical + MAX(0.0, statusH - (compact ? 22.0 : 27.0) * scale));
}

/// 控制卡（亮度/音量）的固定高度：状态行 + 两条滑杆。
- (CGFloat)controlsHeightForWidth:(CGFloat)width {
    CGFloat scale = PGClamp(self.cardScale, 0.65, 1.60);
    CGFloat vertical = PGClamp(self.cardHeightScale, 0.20, 1.00);
    CGFloat statusH = [self statusRowHeightForCompact:YES scale:scale];
    CGFloat content = (8.0 + statusH / scale + 5.0 + 88.0 + 8.0) * scale;
    return MAX(104.0 * scale, content * MAX(0.20, MIN(1.00, vertical)));
}

- (CGFloat)expandedHeightForWidth:(CGFloat)width {
    CGFloat scale = PGClamp(self.cardScale, 0.65, 1.60);
    CGFloat delta = MAX(0.0, [self statusRowHeightForCompact:self.compactMode scale:scale] -
                            (self.compactMode ? 22.0 : 27.0) * scale);
    if (self.compactMode) {
        CGFloat vertical = PGClamp(self.cardHeightScale, 0.20, 1.00);
        // 用屏幕坐标空间判断横竖屏：面板窗口本身可能是竖屏形状，游戏却是横屏。
        CGSize screen = UIScreen.mainScreen.coordinateSpace.bounds.size;
        BOOL landscape = screen.width > screen.height * 1.05;
        // Reserve enough space for the status row, album row, controls, and the
        // separate progress/time footer even when the height slider is minimized.
        CGFloat compactStatus = [self statusRowHeightForCompact:YES scale:scale];
        CGFloat minimumPlayerHeight = (3.0 + compactStatus / scale + 4.0 + 42.0 + 6.0 + 46.0 + 6.0 + 22.0 + 14.0) * scale;
        CGFloat maximum = 700.0 * scale + delta * 2.0;
        CGFloat landscapeFloor = MAX(160.0, minimumPlayerHeight);
        if (landscape) return MIN(maximum, MAX(landscapeFloor, 198.0 * vertical * scale + delta * 2.0));
        CGFloat controlContentHeight = (193.0 * vertical + 24.0) * scale + delta * 2.0;
        return MIN(maximum, MAX(landscapeFloor, controlContentHeight));
    }
    CGFloat nonCompactStatus = [self statusRowHeightForCompact:NO scale:scale];
    CGFloat nonCompactMinimum = (7.0 + nonCompactStatus / scale + 5.0 + 72.0 + 5.0 + 52.0 + 5.0 + 22.0 + 14.0) * scale;
    CGFloat requestedHeight = (112.0 + 64.0 * self.cardHeightScale) * scale + delta;
    return MAX(nonCompactMinimum, requestedHeight);
}

- (CGFloat)heightForWidth:(CGFloat)width {
    // 快速调节面板已经独立挂在卡片下面，卡片不用再为它长高。
    if (self.cardMode == PGCardModeControls) return [self controlsHeightForWidth:width];
    return self.isExpanded ? [self expandedHeightForWidth:width] : [self collapsedHeightForWidth:width];
}

/// 0 = 完全收起，1 = 完全展开。拖动时取手指进度，否则取稳定状态。
- (CGFloat)expansionProgress {
    if (self.interactiveExpansion) return PGClamp(self.interactiveProgress, 0.0, 1.0);
    return self.isExpanded ? 1.0 : 0.0;
}

- (CGFloat)heightForCurrentWidth {
    return [self heightForWidth:CGRectGetWidth(self.bounds)];
}

#pragma mark - Corner radius（唯一入口）

/// 半径永远夹在 [0, 高度/2]：超过半高在视觉上没有任何区别，只会让 CALayer 的连续曲率
/// 在四角被硬切，看起来像"圆角没生效"。所有子视图共用同一个半径，避免出现外圆内方。
- (CGFloat)pgEffectiveCornerRadius {
    CGFloat scale = PGClamp(self.cardScale, 0.65, 1.60);
    CGFloat height = CGRectGetHeight(self.bounds);
    if (height <= 1.0) height = [self heightForWidth:CGRectGetWidth(self.bounds)];
    CGFloat half = MAX(0.0, floor(height * 0.5));
    if (self.cornerStyle == 1) {
        // 小圆角：受滑杆控制，上限放宽到 40pt（原 18pt 太小，滑杆大半段没有变化）。
        CGFloat small = PGClamp(self.cornerRadius * scale * 0.45, 6.0 * scale, 40.0 * scale);
        return MIN(small, half);
    }
    // 全圆角：半径直接取半高，四角与两端都是完整圆弧。
    return half;
}

- (void)pgApplyCornerRadius {
    CGFloat radius = [self pgEffectiveCornerRadius];
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.cornerRadius = radius;
    self.layer.masksToBounds = YES;
    for (UIView *view in @[_blurView, _tintView, _gaussianBlurBackdrop, _sheenContainer]) {
        if (!view.superview) continue;
        view.layer.cornerCurve = kCACornerCurveContinuous;
        view.layer.cornerRadius = radius;
        view.layer.masksToBounds = YES;
        view.clipsToBounds = YES;
    }
    // 直角时不要再留发丝描边，否则四条边会各多出一条 1px 亮线。
    self.layer.borderWidth = radius > 0.5 ? (1.0 / MAX(UIScreen.mainScreen.scale, 1.0)) : 0.0;
    self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.30].CGColor;
    self.layer.shadowColor = [UIColor blackColor].CGColor;
    self.layer.shadowOpacity = 0.24;
    self.layer.shadowRadius = 18.0 * PGClamp(self.cardScale, 0.65, 1.60);
    self.layer.shadowOffset = CGSizeMake(0.0, 8.0 * PGClamp(self.cardScale, 0.65, 1.60));
}

#pragma mark - Appearance and layout

- (UIFont *)configuredFontWithSize:(CGFloat)size weight:(UIFontWeight)weight {
    // 以前是拿"字体大小"直接当字号用：默认 15 会把 9pt 的状态行撑成 15pt，
    // 结果一排文字把 17pt 的行塞满、被圆角切掉。改成按比例缩放，滑杆仍能整体放大缩小。
    PerfectGrabberPreferences *preferences = PerfectGrabberPreferences.sharedPreferences;
    // 字号上限已放宽到 50pt（默认 15），比例上限同步放宽，保证大字号真的变大。
    CGFloat ratio = PGClamp((preferences.fontSize > 0.0 ? preferences.fontSize : 15.0) / 15.0, 0.55, 2.60);
    CGFloat requested = size * self.cardScale * ratio;
    CGFloat userWeight = PGClamp(preferences.fontWeight, 0.0, 1.0);
    CGFloat adjustedWeight = PGClamp((CGFloat)weight + (userWeight - 0.5) * 0.8, UIFontWeightUltraLight, UIFontWeightBlack);
    return [UIFont systemFontOfSize:MAX(7.0, MIN(40.0, requested)) weight:adjustedWeight];
}

/// 状态行（时间/电量/温度/CPU）统一的字体与颜色：图标尺寸也跟着这个字体走。
- (UIFont *)statusItemFont {
    return [self configuredFontWithSize:11.0 weight:UIFontWeightSemibold];
}

- (UIColor *)statusTextColor {
    UIColor *color = PerfectGrabberPreferences.sharedPreferences.textColor;
    return color ?: UIColor.whiteColor;
}

/// 状态行高度随字体增长，避免大字号被上下裁切。
- (CGFloat)statusRowHeightForCompact:(BOOL)compact scale:(CGFloat)scale {
    UIFont *font = [self statusItemFont];
    CGFloat base = (compact ? 22.0 : 27.0) * scale;
    return MAX(base, ceil(font.lineHeight) + (compact ? 6.0 : 8.0) * scale);
}

- (void)applyAppearance {
    [self refreshAppearance];
}

- (void)refreshAppearance {
    UIColor *textColor = UIColor.whiteColor;
    @try {
        UIColor *preferred = PerfectGrabberPreferences.sharedPreferences.textColor;
        if (preferred) textColor = preferred;
    } @catch (__unused NSException *exception) { }

    CGFloat blur = PGClamp(self.blurAmount, 0.0, 1.0);
    NSInteger mode = PerfectGrabberPreferences.sharedPreferences.backgroundMode;
    UIBlurEffectStyle style = mode == 0 ? UIBlurEffectStyleSystemThinMaterialDark
                              : (mode == 1 ? UIBlurEffectStyleSystemMaterialDark : UIBlurEffectStyleSystemChromeMaterialDark);
    if (@available(iOS 13.0, *)) self.blurView.effect = [UIBlurEffect effectWithStyle:style];
    self.blurView.alpha = (0.35 + blur * 0.65) * (mode == 2 ? 0.35 : 1.0);
    self.gaussianBlurBackdrop.hidden = mode != 2;
    self.gaussianBlurBackdrop.backgroundColor = [UIColor colorWithWhite:0.70 alpha:0.18 + blur * 0.48];
    // 背景色由用户自定义，透明度滑杆控制其上叠加的实色比例。
    CGFloat alpha = PGClamp(0.10 + self.backgroundOpacity * 0.88, 0.06, 1.0);
    UIColor *base = self.cardBackgroundColor ?: [UIColor colorWithRed:0.035 green:0.06 blue:0.095 alpha:1.0];
    self.tintView.backgroundColor = [base colorWithAlphaComponent:alpha];
    self.blurView.hidden = NO;
    [self pgApplyCornerRadius];
    self.timeLabel.textColor = textColor;
    self.batteryLabel.textColor = textColor;
    self.temperatureLabel.textColor = textColor;
    self.cpuLabel.textColor = textColor;
    self.titleLabel.textColor = textColor;
    self.artistLabel.textColor = [textColor colorWithAlphaComponent:0.88];
    self.lyricsLabel.textColor = [textColor colorWithAlphaComponent:0.64];
    self.artworkFallbackLabel.textColor = textColor;
    self.closeButton.tintColor = textColor;
    self.dismissButton.tintColor = textColor;
    self.dismissButton.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    self.dismissButton.layer.borderWidth = 0.5;
    self.dismissButton.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.24].CGColor;
    [self.controlDeck applyTextColor:textColor scale:PGClamp(self.cardScale, 0.65, 1.60)];
    // 进度条颜色与样式跟随设置页（ProgressColor / ProgressStyle）。
    [self.progressSlider reloadFluidColorFromPreferences];
    self.progressSlider.style = (PGProgressStyle)PerfectGrabberPreferences.sharedPreferences.progressStyle;
    if (self.quickPanel) {
        [self.quickPanel applyTextColor:textColor scale:PGClamp(self.cardScale, 0.75, 1.35)];
    }

    for (UILabel *label in @[_timeLabel, _batteryLabel, _temperatureLabel, _cpuLabel]) {
        label.font = [self statusItemFont];
    }
    self.titleLabel.font = [self configuredFontWithSize:15.0 weight:UIFontWeightSemibold];
    self.artistLabel.font = [self configuredFontWithSize:12.0 weight:UIFontWeightRegular];
    self.lyricsLabel.font = [self configuredFontWithSize:11.0 weight:UIFontWeightRegular];
    self.artworkFallbackLabel.font = [UIFont systemFontOfSize:25.0 * self.cardScale weight:UIFontWeightLight];
    self.closeButton.layer.cornerRadius = 10.0 * self.cardScale;
    for (UIButton *button in @[_previousButton, _playPauseButton, _nextButton]) {
        button.tintColor = textColor;
        button.layer.cornerRadius = 12.0 * self.cardScale;
    }
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    CGFloat scale = PGClamp(self.cardScale, 0.65, 1.60);
    [self pgApplyCornerRadius];
    if (self.quickPanelVisible) [self pgLayoutQuickPanel];
    self.blurView.frame = self.bounds;
    self.gaussianBlurBackdrop.frame = self.bounds;
    self.tintView.frame = self.bounds;

    // 光感层：顶部柔光 + 全覆盖扫光 + 底部反光。
    self.sheenContainer.frame = self.bounds;
    self.topSheenLayer.frame = CGRectMake(0.0, 0.0, width, MAX(1.0, height * 0.62));
    self.bottomSheenLayer.frame = CGRectMake(0.0, height * 0.76, width, MAX(1.0, height * 0.24));
    self.sweepSheenLayer.frame = CGRectMake(0.0, 0.0, width, height);
    [self updateSheenAnimation];

    // 控制卡：状态行 + 亮度/音量两条滑杆，媒体元素全部退场。
    if (self.cardMode == PGCardModeControls) {
        CGFloat radius = [self pgEffectiveCornerRadius];
        CGFloat pad = 12.0 * scale;
        CGFloat statusY = 3.0 * scale;
        CGFloat statusH = [self statusRowHeightForCompact:YES scale:scale];
        CGFloat side = pad + PGFrameInset(statusY, statusY + statusH, height, radius);
        CGFloat gap = 5.0 * scale;
        CGFloat usable = MAX(0.0, width - side * 2.0);
        CGFloat col = MAX(0.0, (usable - gap * 3.0) / 4.0);
        NSArray<UILabel *> *statusLabels = @[_timeLabel, _batteryLabel, _temperatureLabel, _cpuLabel];
        for (NSUInteger index = 0; index < statusLabels.count; index++) {
            UILabel *label = statusLabels[index];
            label.frame = CGRectMake(side + index * (col + gap), statusY, col, statusH);
            label.textAlignment = NSTextAlignmentCenter;
            label.font = [self statusItemFont];
            label.adjustsFontSizeToFitWidth = YES;
            label.minimumScaleFactor = 0.72;
            label.hidden = NO;
        }
        self.closeButton.hidden = YES;
        self.closeButton.frame = CGRectZero;
        self.dismissButton.hidden = YES;
        self.dismissButton.frame = CGRectZero;
        for (UIView *view in @[_artworkView, _artworkFallbackLabel, _titleLabel, _artistLabel, _lyricsLabel,
                               _progressSlider, _elapsedLabel, _durationLabel,
                               _previousButton, _playPauseButton, _nextButton]) {
            view.hidden = YES;
            view.alpha = 0.0;
        }
        CGFloat deckTop = statusY + statusH + 5.0 * scale;
        CGFloat deckHeight = MAX(0.0, height - deckTop - 8.0 * scale);
        CGFloat deckInset = pad + PGFrameInset(deckTop, deckTop + deckHeight, height, radius);
        self.controlDeck.frame = CGRectMake(deckInset, deckTop, MAX(0.0, width - deckInset * 2.0), deckHeight);
        self.controlDeck.hidden = NO;
        [self bringSubviewToFront:self.controlDeck];
        return;
    }
    self.controlDeck.hidden = YES;
    for (UIView *view in @[_artworkView, _artworkFallbackLabel, _titleLabel, _artistLabel, _lyricsLabel,
                           _progressSlider, _elapsedLabel, _durationLabel,
                           _previousButton, _playPauseButton, _nextButton]) {
        view.alpha = 1.0;
    }
    // 圆按钮的半径必须正好是边长的一半；超过一半 CALayer 会把圆弧切平（× 和上一首/下一首会变形）
    self.closeButton.layer.cornerRadius = 10.0 * scale;
    for (UIButton *button in @[_previousButton, _playPauseButton, _nextButton]) {
        button.layer.cornerRadius = 12.0 * scale;
    }

    if (self.compactMode) {
        CGFloat radius = [self pgEffectiveCornerRadius];
        CGFloat pad = 12.0 * scale;
        // 状态行整体上移（8 → 5），给下面的专辑封面让出高度。
        CGFloat statusY = 3.0 * scale;
        CGFloat statusH = [self statusRowHeightForCompact:YES scale:scale];
        CGFloat side = pad + PGFrameInset(statusY, statusY + statusH, height, radius);
        CGFloat gap = 5.0 * scale;
        CGFloat usable = MAX(0.0, width - side * 2.0);
        CGFloat col = MAX(0.0, (usable - gap * 3.0) / 4.0);
        NSArray<UILabel *> *status = @[_timeLabel, _batteryLabel, _temperatureLabel, _cpuLabel];
        for (NSUInteger i = 0; i < status.count; i++) {
            UILabel *label = status[i];
            label.frame = CGRectMake(side + i * (col + gap), statusY, col, statusH);
            label.textAlignment = NSTextAlignmentCenter;
            label.font = [self statusItemFont];
            label.adjustsFontSizeToFitWidth = YES;
            label.minimumScaleFactor = 0.72;
            label.hidden = NO;
        }
        self.closeButton.frame = CGRectZero;
        self.closeButton.hidden = YES;
        self.dismissButton.frame = CGRectZero;
        self.dismissButton.hidden = YES;
        self.lyricsLabel.hidden = YES;

        // Row two: artwork and track text. Expanded mode reserves a fixed footer
        // for buttons first, then the seek rail and timestamps; artwork shrinks into
        // whatever remains so no card-height setting can make rows overlap.
        CGFloat albumY = statusY + statusH + 4.0 * scale;
        BOOL expandedLayout = self.isExpanded || self.interactiveExpansion;
        // 底部锚定：进度条与按钮行从卡片下沿往上排，封面只吃剩下的高度。
        // 旧写法是自上而下累加（封面 → 按钮 → 进度条），卡片一矮进度条就整个
        // 掉到卡片外面，被下方 8pt 处的快速调节面板盖住半截（真机上 0:00 只剩一半）。
        CGFloat buttonSize = 41.0 * scale;
        CGFloat buttonGap = 33.0 * scale;
        CGFloat sliderH = 22.0 * scale;
        // 底部留 18pt：进度条自身带 5pt 辉光，贴到圆角边缘会被裁掉一圈；
        // 14pt 时时间文字底边正好擦着胶囊弧线，真机上看着像被切掉半截。
        CGFloat bottomPad = 18.0 * scale;
        CGFloat progressY = MAX(albumY + 6.0 * scale, height - bottomPad - sliderH);
        CGFloat controlsY = MAX(albumY, progressY - 6.0 * scale - buttonSize);
        CGFloat artMax = expandedLayout ? (controlsY - 6.0 * scale - albumY) : (height - albumY - 8.0 * scale);
        // 封面从 64pt 收到 54pt：原尺寸在紧凑卡片里几乎顶满，缩小后在媒体区垂直居中，
        // 歌名/歌手不再贴着卡片上沿。
        CGFloat art = MAX(0.0, MIN(54.0 * scale, artMax));
        CGFloat artY = albumY + MAX(0.0, (artMax - art) * 0.5);
        CGFloat albumInset = pad + PGFrameInset(artY, artY + art, height, radius);
        self.artworkView.frame = CGRectMake(albumInset, artY, art, art);
        // 专辑封面默认圆形。
        self.artworkView.layer.cornerRadius = art * 0.5;
        self.artworkView.layer.borderWidth = 1.0 / MAX(UIScreen.mainScreen.scale, 1.0);
        self.artworkView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
        self.artworkFallbackLabel.frame = self.artworkView.frame;
        self.artworkFallbackLabel.font = [UIFont systemFontOfSize:MAX(8.0, art * 0.55) weight:UIFontWeightLight];
        self.artworkView.hidden = NO;
        self.artworkFallbackLabel.hidden = (self.artworkView.image != nil);
        CGFloat textX = CGRectGetMaxX(self.artworkView.frame) + 10.0 * scale;
        // 文字块左右留同样的边距：文字中线 = 卡片中轴，和居中的播放按键、进度条对齐。
        CGFloat albumTextW = MAX(0.0, width - textX * 2.0);
        CGFloat lineH = MIN(18.0 * scale, art * 0.45);
        CGFloat textY = artY + MAX(0.0, (art - lineH * 2.0) * 0.5);
        self.titleLabel.frame = CGRectMake(textX, textY, albumTextW, lineH);
        self.artistLabel.frame = CGRectMake(textX, textY + lineH, albumTextW, lineH);
        self.titleLabel.font = [self configuredFontWithSize:12.0 weight:UIFontWeightSemibold];
        self.artistLabel.font = [self configuredFontWithSize:10.0 weight:UIFontWeightRegular];
        self.titleLabel.textAlignment = NSTextAlignmentCenter;
        self.artistLabel.textAlignment = NSTextAlignmentCenter;
        self.lyricsLabel.textAlignment = NSTextAlignmentCenter;
        self.titleLabel.adjustsFontSizeToFitWidth = YES;
        self.artistLabel.adjustsFontSizeToFitWidth = YES;
        self.titleLabel.minimumScaleFactor = 0.70;
        self.artistLabel.minimumScaleFactor = 0.70;
        self.titleLabel.text = self.compactTrackText.length ? self.compactTrackText : @"未播放";
        NSString *artist = PGNowPlaying.sharedInstance.artist ?: @"";
        NSString *album = PGNowPlaying.sharedInstance.album ?: @"";
        self.artistLabel.text = artist.length ? (album.length ? [NSString stringWithFormat:@"%@ · %@", artist, album] : artist) : (album.length ? album : @"暂无专辑信息");
        self.titleLabel.hidden = NO;
        self.artistLabel.hidden = NO;

        CGFloat expansion = [self expansionProgress];
        CGFloat controlsW = buttonSize * 3.0 + buttonGap * 2.0;
        CGFloat controlsX = (width - controlsW) * 0.5;

        self.progressSlider.hidden = !expandedLayout;
        self.elapsedLabel.hidden = !expandedLayout;
        self.durationLabel.hidden = !expandedLayout;
        self.previousButton.hidden = !expandedLayout;
        self.playPauseButton.hidden = !expandedLayout;
        self.nextButton.hidden = !expandedLayout;
        if (expandedLayout) {
            // Transport controls first; seek rail and time row stay strictly below.
            // 居中进度条，时间秒数分列左右两侧： 0:42 ▬▬▬▬ 3:58
            // PGFrameInset 只保证"不越界"：算出来的内缩刚好让时间文字底边擦着
            // 弧线，视觉上仍像被圆角切了一刀。这里再加 6pt 呼吸位。
            CGFloat progressInset = pad + PGFrameInset(progressY, progressY + sliderH, height, radius) + 16.0 * scale;
            CGFloat rowW = MAX(0.0, width - progressInset * 2.0);
        CGFloat timeW = MIN(48.0 * scale, MAX(36.0 * scale, rowW * 0.15));
        CGFloat timeGap = 14.0 * scale;
            CGFloat sliderW = MAX(24.0, rowW - (timeW + timeGap) * 2.0);
            CGFloat sliderX = progressInset + timeW + timeGap;
            CGFloat labelH = 14.0 * scale;
            CGFloat labelY = progressY + (sliderH - labelH) * 0.5;
            self.previousButton.frame = CGRectMake(controlsX, controlsY, buttonSize, buttonSize);
            self.playPauseButton.frame = CGRectMake(controlsX + buttonSize + buttonGap, controlsY, buttonSize, buttonSize);
            self.nextButton.frame = CGRectMake(controlsX + (buttonSize + buttonGap) * 2.0, controlsY, buttonSize, buttonSize);
            self.progressSlider.frame = CGRectMake(sliderX, progressY, sliderW, sliderH);
            self.elapsedLabel.frame = CGRectMake(progressInset, labelY, timeW, labelH);
            self.durationLabel.frame = CGRectMake(sliderX + sliderW + timeGap, labelY, timeW, labelH);
            self.elapsedLabel.textAlignment = NSTextAlignmentRight;
            self.durationLabel.textAlignment = NSTextAlignmentLeft;
            UIFont *timeFont = [UIFont monospacedDigitSystemFontOfSize:11.0 * scale weight:UIFontWeightMedium];
            self.elapsedLabel.font = timeFont;
            self.durationLabel.font = timeFont;
            CGFloat controlsAlpha = PGClamp((expansion - 0.24) / 0.22, 0.0, 1.0);
            CGFloat seekAlpha = PGClamp((expansion - 0.58) / 0.30, 0.0, 1.0);
            self.previousButton.alpha = controlsAlpha;
            self.playPauseButton.alpha = controlsAlpha;
            self.nextButton.alpha = controlsAlpha;
            self.progressSlider.alpha = seekAlpha;
            self.elapsedLabel.alpha = seekAlpha;
            self.durationLabel.alpha = seekAlpha;
        } else {
            self.progressSlider.frame = CGRectZero;
            self.elapsedLabel.frame = CGRectZero;
            self.durationLabel.frame = CGRectZero;
            self.previousButton.frame = CGRectZero;
            self.playPauseButton.frame = CGRectZero;
            self.nextButton.frame = CGRectZero;
        }
        return;
    }

    CGFloat pad = 12.0 * scale;
    CGFloat top = 7.0 * scale;
    CGFloat statusHeight = [self statusRowHeightForCompact:NO scale:scale];
    CGFloat closeSize = 25.0 * scale;
    CGFloat radius = [self pgEffectiveCornerRadius];
    // Reserve independent space for the chevron and unmistakable × dismiss button.
    CGFloat sidePad = pad + PGFrameInset(top, top + statusHeight, height, radius);
    self.dismissButton.hidden = NO;
    CGFloat dismissSize = MIN(34.0 * scale, MAX(26.0, height - top - 4.0 * scale));
    self.dismissButton.frame = CGRectMake(MAX(sidePad, width - sidePad - dismissSize), top,
                                          dismissSize, dismissSize);
    self.dismissButton.layer.cornerRadius = dismissSize * 0.30;
    self.dismissButton.hidden = NO;
    CGFloat chevronRight = CGRectGetMinX(self.dismissButton.frame) - 4.0 * scale;
    self.closeButton.frame = CGRectMake(MAX(sidePad, chevronRight - closeSize), top, closeSize, closeSize);
    self.closeButton.hidden = NO;
    CGFloat rightEdge = CGRectGetMinX(self.closeButton.frame) - 5.0 * scale;
    CGFloat statusWidth = MAX(0.0, rightEdge - sidePad);

    // Give every status item a useful minimum before shrinking on compact screens.
    CGFloat timeWidth = MIN(68.0 * scale, statusWidth * 0.21);
    CGFloat batteryWidth = MIN(90.0 * scale, statusWidth * 0.24);
    CGFloat temperatureWidth = MIN(78.0 * scale, statusWidth * 0.22);
    CGFloat cpuWidth = MAX(0.0, statusWidth - timeWidth - batteryWidth - temperatureWidth);
    self.timeLabel.frame = CGRectMake(sidePad, top, timeWidth, statusHeight);
    CGFloat cursor = sidePad + timeWidth;
    self.batteryLabel.frame = CGRectMake(cursor, top, batteryWidth, statusHeight);
    cursor += batteryWidth;
    self.temperatureLabel.frame = CGRectMake(cursor, top, temperatureWidth, statusHeight);
    cursor += temperatureWidth;
    self.cpuLabel.frame = CGRectMake(cursor, top, cpuWidth, statusHeight);

    if (self.isExpanded) {
        CGFloat buttonSize = 46.0 * scale;
        CGFloat gap = 31.0 * scale;
        CGFloat controlsWidth = buttonSize * 3.0 + gap * 2.0;
        // 底部同样留 18pt（进度条自带辉光，贴边会被圆角裁掉一圈；
        // 之前 14pt 时时间文字底边擦着胶囊弧线，横屏大卡上看着像被切掉半截）。
        CGFloat controlsY = MAX(0.0, height - (buttonSize + 6.0 + 22.0 + 18.0) * scale);
        CGFloat startX = MAX(pad, (width - controlsWidth) / 2.0);
        self.previousButton.frame = CGRectMake(startX, controlsY, buttonSize, buttonSize);
        self.playPauseButton.frame = CGRectMake(startX + buttonSize + gap, controlsY, buttonSize, buttonSize);
        self.nextButton.frame = CGRectMake(startX + (buttonSize + gap) * 2.0, controlsY, buttonSize, buttonSize);
    } else {
        self.previousButton.frame = CGRectZero;
        self.playPauseButton.frame = CGRectZero;
        self.nextButton.frame = CGRectZero;
    }

    CGFloat mediaTop = top + statusHeight + 5.0 * scale;
    CGFloat mediaBottom = self.isExpanded ? CGRectGetMinY(self.previousButton.frame) - 4.0 * scale : height - 8.0 * scale;
    CGFloat mediaHeight = MAX(0.0, mediaBottom - mediaTop);
    CGFloat artSize = MIN(61.0 * scale, MAX(34.0 * scale, mediaHeight - 2.0 * scale));
    CGFloat artY = mediaTop + MAX(0.0, (mediaHeight - artSize) / 2.0);
    self.artworkView.frame = CGRectMake(pad, artY, artSize, artSize);
    self.artworkView.layer.cornerRadius = artSize * 0.5;
    self.artworkView.layer.borderWidth = 1.0 / MAX(UIScreen.mainScreen.scale, 1.0);
    self.artworkView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
    self.artworkFallbackLabel.frame = self.artworkView.frame;

    CGFloat textX = CGRectGetMaxX(self.artworkView.frame) + 10.0 * scale;
    // 与紧凑布局一致：文字块左右边距相等，歌名/歌手/歌词的中点落在卡片中轴上，
    // 视觉上和下面居中的播放按键、进度条是一条线。
    CGFloat textWidth = MAX(0.0, width - textX * 2.0);
    CGFloat titleHeight = 19.0 * scale;
    CGFloat artistHeight = 16.0 * scale;
    CGFloat lyricsHeight = 15.0 * scale;
    CGFloat textBlockHeight = titleHeight + artistHeight + lyricsHeight;
    CGFloat textY = mediaTop + MAX(0.0, (mediaHeight - textBlockHeight) / 2.0);
    self.titleLabel.frame = CGRectMake(textX, textY, textWidth, titleHeight);
    self.artistLabel.frame = CGRectMake(textX, textY + titleHeight, textWidth, artistHeight);
    self.lyricsLabel.frame = CGRectMake(textX, textY + titleHeight + artistHeight, textWidth, lyricsHeight);
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.artistLabel.textAlignment = NSTextAlignmentCenter;
    self.lyricsLabel.textAlignment = NSTextAlignmentCenter;
    if (self.isExpanded) {
        // Place the seek rail below, never across, the transport button row.
        CGFloat controlsY = CGRectGetMaxY(self.previousButton.frame);
        CGFloat sliderY = controlsY + 6.0 * scale;
        CGFloat sliderH = 22.0 * scale;
        CGFloat sliderInset = PGFrameInset(sliderY, sliderY + sliderH, height, radius) + 16.0 * scale;
        CGFloat rowX = sidePad + sliderInset;
        CGFloat rowW = MAX(40.0, width - rowX * 2.0);
        CGFloat timeW = MIN(52.0 * scale, MAX(38.0 * scale, rowW * 0.13));
        CGFloat timeGap = 14.0 * scale;
        CGFloat sliderW = MAX(30.0, rowW - (timeW + timeGap) * 2.0);
        CGFloat sliderX = rowX + timeW + timeGap;
        CGFloat labelH = 14.0 * scale;
        self.progressSlider.frame = CGRectMake(sliderX, sliderY, sliderW, sliderH);
        self.elapsedLabel.frame = CGRectMake(rowX, sliderY + (sliderH - labelH) * 0.5, timeW, labelH);
        self.durationLabel.frame = CGRectMake(sliderX + sliderW + timeGap, sliderY + (sliderH - labelH) * 0.5, timeW, labelH);
        self.elapsedLabel.textAlignment = NSTextAlignmentRight;
        self.durationLabel.textAlignment = NSTextAlignmentLeft;
        UIFont *timeFont = [UIFont monospacedDigitSystemFontOfSize:11.0 * scale weight:UIFontWeightMedium];
        self.elapsedLabel.font = timeFont;
        self.durationLabel.font = timeFont;
        self.progressSlider.hidden = NO;
        self.elapsedLabel.hidden = NO;
        self.durationLabel.hidden = NO;
    } else {
        self.progressSlider.frame = CGRectZero;
        self.progressSlider.hidden = YES;
        self.elapsedLabel.frame = CGRectZero;
        self.durationLabel.frame = CGRectZero;
        self.elapsedLabel.hidden = YES;
        self.durationLabel.hidden = YES;
    }

    BOOL controlsVisible = self.isExpanded;
    self.previousButton.hidden = !controlsVisible;
    self.playPauseButton.hidden = !controlsVisible;
    self.nextButton.hidden = !controlsVisible;
    self.titleLabel.hidden = NO;
    self.artistLabel.hidden = NO;
    self.lyricsLabel.hidden = NO;
    [self bringSubviewToFront:self.closeButton];
    [self bringSubviewToFront:self.dismissButton];
}

#pragma mark - Content updates

static NSString *PGFirstLyricLine(NSString *lyrics) {
    for (NSString *line in [lyrics componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *candidate = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!candidate.length || [candidate hasPrefix:@"[ar:"] || [candidate hasPrefix:@"[ti:"] || [candidate hasPrefix:@"[al:"]) continue;
        NSRegularExpression *prefix = [NSRegularExpression regularExpressionWithPattern:@"^(?:\\[\\d{1,2}:\\d{2}(?:\\.\\d{1,3})?\\])+\\s*" options:0 error:nil];
        candidate = [prefix stringByReplacingMatchesInString:candidate options:0 range:NSMakeRange(0, candidate.length) withTemplate:@""];
        if (candidate.length) return candidate;
    }
    return nil;
}

static NSString *PGTimedLyricAtTime(NSString *lrc, double seconds) {
    if (lrc.length == 0) return nil;
    NSArray<NSString *> *lines = [lrc componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    double bestTime = -1.0;
    NSString *bestText = nil;
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:@"\\[(\\d{1,2}):(\\d{2})(?:\\.(\\d{1,3}))?\\]" options:0 error:nil];
    for (NSString *line in lines) {
        NSArray<NSTextCheckingResult *> *matches = [regex matchesInString:line options:0 range:NSMakeRange(0, line.length)];
        if (!matches.count) continue;
        NSTextCheckingResult *last = matches.lastObject;
        NSString *text = [line substringFromIndex:NSMaxRange([last range])];
        for (NSTextCheckingResult *match in matches) {
            double mm = [[line substringWithRange:[match rangeAtIndex:1]] doubleValue];
            double ss = [[line substringWithRange:[match rangeAtIndex:2]] doubleValue];
            double t = mm * 60.0 + ss;
            if ([match rangeAtIndex:3].location != NSNotFound) {
                NSString *fraction = [line substringWithRange:[match rangeAtIndex:3]];
                t += fraction.doubleValue / pow(10.0, fraction.length);
            }
            if (t <= seconds && t >= bestTime) { bestTime = t; bestText = text; }
        }
    }
    return bestText.length ? bestText : nil;
}

- (void)fetchLyricsForTitle:(NSString *)title artist:(NSString *)artist album:(NSString *)album duration:(double)duration {
    NSString *key = [NSString stringWithFormat:@"%@|%@|%@", title ?: @"", artist ?: @"", album ?: @""];
    if (key.length < 3 || [key isEqualToString:self.currentLyricKey]) return;
    [self.lyricsTask cancel];
    self.lyricsTask = nil;
    NSUInteger generation = ++self.lyricsRequestGeneration;
    self.currentLyricKey = key;
    if (self.lyricsCache[key]) { self.currentLyrics = self.lyricsCache[key]; return; }
    self.currentLyrics = @"正在查找歌词…";
    NSURLComponents *components = [NSURLComponents componentsWithString:@"https://lrclib.net/api/search"];
    components.queryItems = @[[NSURLQueryItem queryItemWithName:@"q" value:[NSString stringWithFormat:@"%@ %@", title ?: @"", artist ?: @""]]];
    NSURL *url = components.URL;
    if (!url) { self.currentLyrics = @"暂无歌词"; return; }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReturnCacheDataElseLoad timeoutInterval:8.0];
    [request setValue:@"Ntonia-GameCard/1.1 (iOS lyrics lookup)" forHTTPHeaderField:@"User-Agent"];
    __weak typeof(self) weakSelf = self;
    self.lyricsTask = [[NSURLSession sharedSession] dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        BOOL validResponse = !error && data.length > 0 && (!http || (http.statusCode >= 200 && http.statusCode < 300));
        NSArray *rows = validResponse ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSDictionary *best = nil;
        double bestScore = -DBL_MAX;
        if ([rows isKindOfClass:NSArray.class]) for (NSDictionary *row in rows) {
            NSString *plain = [row[@"plainLyrics"] isKindOfClass:NSString.class] ? row[@"plainLyrics"] : nil;
            NSString *synced = [row[@"syncedLyrics"] isKindOfClass:NSString.class] ? row[@"syncedLyrics"] : nil;
            if (!plain.length && !synced.length) continue;
            double candidateDuration = [row[@"duration"] respondsToSelector:@selector(doubleValue)] ? [row[@"duration"] doubleValue] : 0.0;
            double score = 0.0;
            if (duration > 0.0 && candidateDuration > 0.0) score -= fabs(candidateDuration - duration) * 0.25;
            NSString *rowArtist = [row[@"artistName"] description] ?: @"";
            if (artist.length && [rowArtist localizedCaseInsensitiveContainsString:artist]) score += 20.0;
            NSString *rowTitle = [row[@"trackName"] description] ?: @"";
            if (title.length && ![rowTitle localizedCaseInsensitiveContainsString:title]) continue;
            if (title.length) score += 30.0;
            if (synced.length) score += 2.0;
            if (score > bestScore) { bestScore = score; best = row; }
        }
        NSString *lyric = [best[@"syncedLyrics"] isKindOfClass:NSString.class] ? best[@"syncedLyrics"] : nil;
        if (!lyric.length) lyric = [best[@"plainLyrics"] isKindOfClass:NSString.class] ? best[@"plainLyrics"] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            PGGrabberOverlayView *strongSelf = weakSelf;
            if (!strongSelf || !strongSelf.lyricsLookupEnabled ||
                strongSelf.lyricsRequestGeneration != generation || ![strongSelf.currentLyricKey isEqualToString:key]) return;
            strongSelf.lyricsTask = nil;
            if (!validResponse) {
                strongSelf.currentLyrics = @"歌词查询失败";
                [strongSelf setNeedsLayout];
                return; // transient network/HTTP errors must not poison the cache
            }
            strongSelf.currentLyrics = lyric.length ? lyric : @"暂无歌词";
            if (lyric.length) strongSelf.lyricsCache[key] = lyric;
            if (strongSelf.lyricsCache.count > 40) [strongSelf.lyricsCache removeObjectForKey:strongSelf.lyricsCache.allKeys.firstObject];
            [strongSelf updateContents];
        });
    }];
    [self.lyricsTask resume];
}

- (NSString *)formattedTime:(double)seconds {
    if (!isfinite(seconds) || seconds < 0.0) seconds = 0.0;
    NSInteger total = (NSInteger)floor(seconds);
    return [NSString stringWithFormat:@"%ld:%02ld", (long)(total / 60), (long)(total % 60)];
}

- (NSInteger)currentBatteryPercentage {
    Class cls = NSClassFromString(@"SBUIController");
    if ([cls respondsToSelector:@selector(sharedInstance)]) {
        SBUIController *controller = [cls sharedInstance];
        if ([controller respondsToSelector:@selector(batteryCapacityAsPercentage)]) {
            NSInteger percent = [controller batteryCapacityAsPercentage];
            if (percent >= 0 && percent <= 100) return percent;
        }
    }
    UIDevice.currentDevice.batteryMonitoringEnabled = YES;
    float level = UIDevice.currentDevice.batteryLevel;
    return level < 0.0 ? 0 : (NSInteger)lroundf(level * 100.0f);
}

- (BOOL)isCharging {
    Class cls = NSClassFromString(@"SBUIController");
    if ([cls respondsToSelector:@selector(sharedInstance)]) {
        SBUIController *controller = [cls sharedInstance];
        if ([controller respondsToSelector:@selector(isOnAC)]) return [controller isOnAC];
    }
    UIDeviceBatteryState state = UIDevice.currentDevice.batteryState;
    return state == UIDeviceBatteryStateCharging || state == UIDeviceBatteryStateFull;
}

- (void)updateContents {
    if (self.isSeeking && CACurrentMediaTime() - self.seekTouchStamp > 4.0) self.isSeeking = NO;
    PGNowPlaying *nowPlaying = PGNowPlaying.sharedInstance;
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = NSLocale.currentLocale;
    formatter.dateFormat = @"HH:mm";   // 固定 24 小时制
    self.timeLabel.attributedText = PGStatusItem(@"clock", @"◷", [formatter stringFromDate:NSDate.date] ?: @"--:--",
                                                 [self statusItemFont], [self statusTextColor], NO);

    PerfectGrabberPreferences *preferences = PerfectGrabberPreferences.sharedPreferences;
    self.vibrationFeedbackEnabled = preferences.vibrationFeedback;
    NSString *batteryValue = [NSString stringWithFormat:@"%ld%%", (long)[self currentBatteryPercentage]];
    BOOL chargingNow = [self isCharging];
    // 充电时固定显示闪电电池图标（设置里已取消该开关）；未充电用当前电量档位的电池图标。
    // 电池图标逆时针旋转 90°：横向电池 → 竖立电池（电极朝上）。
    self.batteryLabel.attributedText = PGStatusItem(PGBatterySymbol([self currentBatteryPercentage], chargingNow), @"▤", batteryValue,
                                                    [self statusItemFont], [self statusTextColor], YES);

    double temperature = PGBatteryTemperatureCelsius();
    self.temperatureLabel.attributedText = PGStatusItem(@"thermometer.medium", @"♨", isfinite(temperature) ? [NSString stringWithFormat:@"%.0f°", temperature] : @"—",
                                                        [self statusItemFont], [self statusTextColor], NO);
    double cpu = PGCPUUsagePercent();
    self.cpuLabel.attributedText = PGStatusItem(@"cpu", @"▤", isfinite(cpu) ? [NSString stringWithFormat:@"%.0f%%", cpu] : @"—",
                                                [self statusItemFont], [self statusTextColor], NO);

    NSString *title = nowPlaying.title;
    NSString *artist = nowPlaying.artist;
    NSString *album = nowPlaying.album;
    if (self.lyricsLookupEnabled && preferences.lyricsLookupEnabled && title.length) {
        self.lyricsLookupEnabled = preferences.lyricsLookupEnabled;
        [self fetchLyricsForTitle:title artist:artist album:album duration:nowPlaying.duration];
    } else {
        self.lyricsLookupEnabled = preferences.lyricsLookupEnabled;
        self.lyricsRequestGeneration += 1;
        [self.lyricsTask cancel];
        self.lyricsTask = nil;
        self.currentLyricKey = nil;
        self.currentLyrics = @"暂无歌词";
    }
    NSData *artworkData = nowPlaying.artworkData;
    // Save the last valid track so the idle card still has artwork/metadata after playback stops.
    if (artworkData.length && ![artworkData isEqualToData:self.displayedArtworkData]) {
        self.displayedArtworkData = [artworkData copy];
        self.artworkView.image = [UIImage imageWithData:artworkData];
    }
    BOOL showPlaying = nowPlaying.isPlaying;
    self.hasPendingPlaybackState = NO;
    self.titleLabel.text = title.length ? title : (showPlaying ? @"正在播放" : @"未播放");
    self.artistLabel.text = artist.length ? ([album length] ? [NSString stringWithFormat:@"%@ · %@", artist, album] : artist) : ([album length] ? album : @"—");
    NSString *lyric = (nowPlaying.duration > 0.0) ? PGTimedLyricAtTime(self.currentLyrics, nowPlaying.elapsed) : nil;
    if (!lyric.length && self.currentLyrics.length && ![self.currentLyrics isEqualToString:@"暂无歌词"] && ![self.currentLyrics isEqualToString:@"正在查找歌词…"]) lyric = PGFirstLyricLine(self.currentLyrics);
    self.lyricsLabel.text = lyric.length ? lyric : (self.currentLyrics.length ? self.currentLyrics : @"暂无歌词");
    self.elapsedLabel.text = [self formattedTime:self.isSeeking ? self.displayedSeekElapsed : nowPlaying.elapsed];
    self.durationLabel.text = [self formattedTime:nowPlaying.duration];
    self.compactStatusText = [NSString stringWithFormat:@"%@ %@ ♨%.0f° CPU%.0f%%", self.timeLabel.text ?: @"--:--", self.batteryLabel.text ?: @"—", isfinite(temperature)?temperature:0.0, isfinite(cpu)?cpu:0.0];
    self.compactTrackText = title.length ? title : (showPlaying ? @"正在播放" : @"未播放");
    if(!self.isSeeking&&nowPlaying.duration>0)[self.progressSlider setProgress:(float)MIN(1.0,MAX(0.0,nowPlaying.elapsed/nowPlaying.duration)) animated:NO];
    self.progressSlider.enabled = nowPlaying.canSeek;
    self.artworkFallbackLabel.hidden = (self.artworkView.image != nil);

    if (showPlaying) {
        UIImage *pause = [UIImage systemImageNamed:@"pause.fill"];
        if (pause) [self.playPauseButton setImage:pause forState:UIControlStateNormal];
        else [self.playPauseButton setTitle:@"Ⅱ" forState:UIControlStateNormal];
    } else {
        UIImage *play = [UIImage systemImageNamed:@"play.fill"];
        if (play) [self.playPauseButton setImage:play forState:UIControlStateNormal];
        else [self.playPauseButton setTitle:@"▶︎" forState:UIControlStateNormal];
    }
    [self setNeedsLayout];
}

#pragma mark - Gestures and controls

- (void)progressBeganAtValue:(float)value {
    PGNowPlaying *nowPlaying = PGNowPlaying.sharedInstance;
    if (nowPlaying.duration <= 0.0) { self.isSeeking = NO; return; }
    self.isSeeking = YES;
    self.seekTouchStamp = CACurrentMediaTime();
    // 拖动以整秒为触觉刻度；进度条本身仍连续绘制，松手时落到最近整秒。
    self.seekDetentCount = MAX(1, (NSInteger)ceil(nowPlaying.duration));
    self.lastHapticStep = (NSInteger)llround(value * nowPlaying.duration);
    self.displayedSeekElapsed = MIN(nowPlaying.duration, (double)self.lastHapticStep);
    if (self.vibrationFeedbackEnabled) [self.seekHaptics prepare];
}

- (void)progressChangedToValue:(float)value {
    double duration = PGNowPlaying.sharedInstance.duration;
    if (!self.isSeeking || duration <= 0.0) return;
    NSInteger step = (NSInteger)llround(value * duration);
    if (self.vibrationFeedbackEnabled && step != self.lastHapticStep) {
        // 拖动过程中就逐格触发，不等松手。
        [self.seekHaptics selectionChanged];
        [self.seekHaptics prepare];
    }
    self.lastHapticStep = step;
    self.seekTouchStamp = CACurrentMediaTime();
    self.displayedSeekElapsed = MIN(duration, (double)step);
    self.elapsedLabel.text = [self formattedTime:self.displayedSeekElapsed];
}

- (void)progressCancelled {
    // 触摸被系统/父视图取消：不是用户确认的跳转，恢复原进度即可。
    self.isSeeking = NO;
    PGNowPlaying *nowPlaying = PGNowPlaying.sharedInstance;
    if (nowPlaying.duration > 0.0) {
        double elapsed = MIN(nowPlaying.duration, MAX(0.0, nowPlaying.elapsed));
        [self.progressSlider setProgress:(float)(elapsed / nowPlaying.duration) animated:NO];
        self.elapsedLabel.text = [self formattedTime:elapsed];
    }
}

- (void)progressEndedAtValue:(float)value {
    double duration = PGNowPlaying.sharedInstance.duration;
    if (self.isSeeking && duration > 0.0) {
        self.displayedSeekElapsed = MIN(duration, MAX(0.0, round(value * duration)));
        [self.progressSlider setProgress:(float)(self.displayedSeekElapsed / duration) animated:NO];
        [PGNowPlaying.sharedInstance seekToElapsedTime:self.displayedSeekElapsed];
    }
    self.isSeeking = NO;
}

/// 上滑回收：展开态先收回两行，收起态直接移除卡片；都有震动。
- (void)dismissCardAnimated {
    [self stopUpdating];
    self.interactiveExpansion = NO;
    [self heavyHaptic];
    CGAffineTransform target = CGAffineTransformConcat(self.transform, CGAffineTransformMakeScale(0.92, 0.92));
    target = CGAffineTransformTranslate(target, 0.0, -26.0);
    [UIView animateWithDuration:0.26 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseIn animations:^{
        self.alpha = 0.0;
        self.transform = target;
    } completion:^(BOOL finished) {
        if (self.onClose) self.onClose();
        else [self removeFromSuperview];
    }];
}

- (void)handleCardLongPress:(UILongPressGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateBegan) return;
    [self heavyHaptic];
    // 长按在“媒体卡 ⇄ 控制卡（亮度/音量）”之间切换。
    [self toggleCardMode];
    if (self.onLongPressStateChange) self.onLongPressStateChange(NO);
}

/// 控制卡上单击 → 退回默认媒体卡（长按仍可再次切换，两种方式都通）。
- (void)handleModeTap:(UITapGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateRecognized) return;
    if (self.cardMode != PGCardModeControls) return;
    [self tapHaptic];
    [self toggleCardMode];
}

#pragma mark - 点击封面回到播放器

/// 封面就是"回到正在播放的 App"的入口：点一下把音乐 App 拉到前台，卡片随之收起。
- (void)handleArtworkTap:(UITapGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateRecognized) return;
    NSString *bundleIdentifier = [PGNowPlaying sharedInstance].bundleIdentifier;
    if (bundleIdentifier.length == 0) {
        // 拿不到来源 App（视频/直播/系统面板）时不猜，给一次警告震动。
        UINotificationFeedbackGenerator *feedback = [UINotificationFeedbackGenerator new];
        [feedback notificationOccurred:UINotificationFeedbackTypeWarning];
        return;
    }

    [self tapHaptic];
    // 按压缩放：先给"按下去"的反馈，再执行跳转，避免 App 切换动画把反馈吃掉。
    [UIView animateWithDuration:0.10 delay:0.0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.artworkView.transform = CGAffineTransformMakeScale(0.88, 0.88);
        self.artworkFallbackLabel.transform = CGAffineTransformMakeScale(0.88, 0.88);
    } completion:nil];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        PGGrabberOverlayView *strongSelf = weakSelf;
        if (!strongSelf) return;
        [UIView animateWithDuration:0.16 delay:0.0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            strongSelf.artworkView.transform = CGAffineTransformIdentity;
            strongSelf.artworkFallbackLabel.transform = CGAffineTransformIdentity;
        } completion:nil];

        // 先收卡片再发启动请求：两者互不等待，界面不会停在"点下去没反应"的状态。
        if (strongSelf.onClose) strongSelf.onClose();

        if (![strongSelf pgLaunchApplicationAsynchronously:bundleIdentifier]) {
            // 快路径不可用才走同步接口，而且必须离开主线程，否则 SpringBoard 会一直卡到
            // 启动事务结束（上一版点封面卡几秒就是 LSApplicationWorkspace 同步等待造成的）。
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                [strongSelf pgOpenApplicationSynchronously:bundleIdentifier];
            });
        }
    });
}

/// 走 SpringBoard 自己的启动入口，调用即返回、不等待启动事务：
/// 1) `-[FBSSystemService openApplication:options:withResult:]`（iOS 13+ 的异步 XPC 接口）
/// 2) `-[SBApplication launch]`（老系统上的原生命令，异步）
/// 返回 NO 表示两条快路径都不可用，调用方需要退回同步接口。
- (BOOL)pgLaunchApplicationAsynchronously:(NSString *)bundleIdentifier {
    if (bundleIdentifier.length == 0) return NO;

    @try {
        Class serviceClass = NSClassFromString(@"FBSSystemService");
        if ([serviceClass respondsToSelector:@selector(sharedService)]) {
            id service = ((id (*)(id, SEL))objc_msgSend)(serviceClass, @selector(sharedService));
            SEL openSelector = NSSelectorFromString(@"openApplication:options:withResult:");
            if ([service respondsToSelector:openSelector]) {
                void (^result)(NSError *) = ^(NSError *error) {};
                ((void (*)(id, SEL, id, id, id))objc_msgSend)(service, openSelector, bundleIdentifier, @{}, (id)result);
                return YES;
            }
        }
    } @catch (__unused NSException *exception) {}

    @try {
        Class controllerClass = NSClassFromString(@"SBApplicationController");
        if ([controllerClass respondsToSelector:@selector(sharedInstance)]) {
            id controller = ((id (*)(id, SEL))objc_msgSend)(controllerClass, @selector(sharedInstance));
            SEL lookupSelector = NSSelectorFromString(@"applicationWithBundleIdentifier:");
            if ([controller respondsToSelector:lookupSelector]) {
                id application = ((id (*)(id, SEL, id))objc_msgSend)(controller, lookupSelector, bundleIdentifier);
                SEL launchSelector = NSSelectorFromString(@"launch");
                if (application && [application respondsToSelector:launchSelector]) {
                    ((void (*)(id, SEL))objc_msgSend)(application, launchSelector);
                    return YES;
                }
            }
        }
    } @catch (__unused NSException *exception) {}

    return NO;
}

/// 同步兜底：返回 YES 只代表调用被接受，且会阻塞调用线程到启动事务结束，别在主线程用。
- (BOOL)pgOpenApplicationSynchronously:(NSString *)bundleIdentifier {
    if (bundleIdentifier.length == 0) return NO;

    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    if ([workspaceClass respondsToSelector:@selector(defaultWorkspace)]) {
        id workspace = ((id (*)(id, SEL))objc_msgSend)(workspaceClass, @selector(defaultWorkspace));
        if ([workspace respondsToSelector:@selector(openApplicationWithBundleID:)]) {
            if (((BOOL (*)(id, SEL, id))objc_msgSend)(workspace, @selector(openApplicationWithBundleID:), bundleIdentifier)) {
                return YES;
            }
        }
        if ([workspace respondsToSelector:@selector(openApplicationWithBundleID:withOptions:)]) {
            if (((BOOL (*)(id, SEL, id, id))objc_msgSend)(workspace, @selector(openApplicationWithBundleID:withOptions:), bundleIdentifier, @{})) {
                return YES;
            }
        }
    }
    return NO;
}

#pragma mark - 快速调节面板（双指长按）

- (void)handleQuickPanelPress:(UILongPressGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateBegan) return;
    if (self.quickPanelVisible) [self hideQuickPanel];
    else [self showQuickPanel];
}

- (void)showQuickPanel {
    if (self.quickPanelVisible) return;
    UIView *host = [self pgQuickPanelAnchorHost];
    if (!host) return;
    self.quickPanelVisible = YES;
    if (!self.quickPanel) {
        PGQuickPanel *panel = [[PGQuickPanel alloc] initWithFrame:CGRectZero];
        __weak typeof(self) weak = self;
        panel.onClose = ^{ [weak hideQuickPanel]; };
        self.quickPanel = panel;
    }
    [self.quickPanel applyTextColor:[self statusTextColor] scale:PGClamp(self.cardScale, 0.75, 1.35)];
    [self.quickPanel reloadValues];
    // 关键：面板挂到卡片外面的同一层容器上，位于卡片正下方，不覆盖播放卡片。
    self.quickPanel.layer.zPosition = 20.0;
    [host addSubview:self.quickPanel];
    [self pgLayoutQuickPanel];
    // 只做淡入：面板在横屏时可能带着旋转，位移动画会把 transform 覆盖掉。
    self.quickPanel.alpha = 0.0;
    [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.quickPanel.alpha = 1.0;
    } completion:nil];
    // 面板打开期间禁用卡片拖拽/长按，避免调节时误把卡片拖走。
    _expandPan.enabled = NO;
    _cardLongPress.enabled = NO;
    _modeTap.enabled = NO;
    _dismissSwipeRecognizer.enabled = NO;
    [self heavyHaptic];
    [self.quickPanelFollowTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.quickPanelFollowTimer = [NSTimer timerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *timer) {
        [weakSelf pgFollowQuickPanel];
    }];
    [[NSRunLoop mainRunLoop] addTimer:self.quickPanelFollowTimer forMode:NSRunLoopCommonModes];
}

- (void)hideQuickPanel {
    if (!self.quickPanelVisible) return;
    self.quickPanelVisible = NO;
    [self.quickPanelFollowTimer invalidate];
    self.quickPanelFollowTimer = nil;
    PGQuickPanel *panel = self.quickPanel;
    [UIView animateWithDuration:0.16 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        panel.alpha = 0.0;
    } completion:^(BOOL finished) {
        [panel removeFromSuperview];
        panel.transform = CGAffineTransformIdentity;
    }];
    _expandPan.enabled = YES;
    _cardLongPress.enabled = YES;
    _modeTap.enabled = YES;
    _dismissSwipeRecognizer.enabled = YES;
    [self tapHaptic];
}

/// 面板要挂到"没有旋转"的那一层：卡片在横屏时自身常常带一个 90° transform 来
/// 抵消窗口方向，如果面板跟着挂在同一层却不带同样的旋转，视觉上就会躺倒
/// （表现成：滑块竖排、标题竖着写、整块跑到卡片右边）。
- (UIView *)pgQuickPanelAnchorHost {
    UIView *rotated = nil;
    for (UIView *view = self; view.superview; view = view.superview) {
        if (!CGAffineTransformIsIdentity(view.transform)) rotated = view;
    }
    return rotated.superview ?: self.superview;
}

/// 把面板摆到卡片正下方：
/// 固定 500pt 宽（屏幕更窄时按安全边距收）、水平居中于卡片，视觉方向和卡片一致；
/// 位置用"卡片在宿主坐标系里的包围盒"来算，卡片带 90° 旋转也能算对。
- (void)pgLayoutQuickPanel {
    PGQuickPanel *panel = self.quickPanel;
    UIView *host = panel.superview;
    if (!panel || !host) return;

    CGFloat scale = PGClamp(self.cardScale, 0.65, 1.60);
    CGSize cardSize = self.bounds.size;
    if (cardSize.width < 2.0 || cardSize.height < 2.0) return;

    CGFloat hostW = CGRectGetWidth(host.bounds);
    CGFloat width = MIN(500.0, MAX(240.0, hostW - 16.0));
    CGFloat height = [panel preferredHeightForWidth:width];

    // 垂直方向按"卡片自己的坐标"算：卡片内容是正的，所以卡片本地 +y 就是
    // 玩家看到的下方。面板套用和卡片完全相同的 transform，方向必然一致
    // （横屏时卡片带 90° 旋转，面板不跟着转就会变成竖排躺倒）。
    CGSize screen = UIScreen.mainScreen.bounds.size;
    CGFloat visualHeight = MIN(screen.width, screen.height);
    CGFloat maxHeight = MAX(90.0, visualHeight - cardSize.height - 16.0);
    height = MIN(height, maxHeight);

    // 卡片在宿主里的实际包围盒（带缩放/旋转时 bounds 不准）。
    CGRect cardBox = [host convertRect:self.bounds fromView:self];
    // 12pt 在真机上看着几乎贴在一起（卡片底部还有 1pt 描边和辉光），
    // 进度条又正好在卡片最下面一行，观感就是"被面板压住了"。拉到 20pt。
    CGFloat gap = 20.0;
    // 面板顶 = 卡片底 + gap，两者绝不重叠。之前只限制了"不超出宿主底部"，
    // 面板一高就被往上顶，直接压住卡片最下面那行进度条/秒数。
    CGFloat hostH = CGRectGetHeight(host.bounds);
    if (hostH > 2.0) {
        CGFloat below = hostH - CGRectGetMaxY(cardBox) - gap - 8.0;
        if (below > 90.0) height = MIN(height, below);
    }

    CGPoint center = [host convertPoint:CGPointMake(CGRectGetMidX(self.bounds),
                                                    CGRectGetMaxY(self.bounds) + gap + height * 0.5)
                               fromView:self];
    // 宿主没有被旋转时（横屏 window 本身就是横的），还能再做一次边界收敛；
    // 收敛时也不许越过卡片下沿。
    if (CGAffineTransformIsIdentity(host.transform) && CGAffineTransformIsIdentity(self.transform)) {
        if (hostH > 2.0 && center.y + height * 0.5 > hostH - 8.0) {
            CGFloat lowestTop = MAX(8.0, CGRectGetMaxY(cardBox) + gap);
            center.y = MAX(lowestTop + height * 0.5, hostH - 8.0 - height * 0.5);
        }
    }
    panel.transform = self.transform;
    panel.bounds = CGRectMake(0.0, 0.0, width, height);
    panel.center = center;
    panel.layer.cornerRadius = 14.0 * scale;
    [panel setNeedsLayout];
}

- (void)pgFollowQuickPanel {
    if (!self.quickPanelVisible) {
        [self.quickPanelFollowTimer invalidate];
        self.quickPanelFollowTimer = nil;
        return;
    }
    [self pgLayoutQuickPanel];
}

- (void)willMoveToSuperview:(UIView *)newSuperview {
    [super willMoveToSuperview:newSuperview];
    if (newSuperview == nil && self.quickPanelVisible) {
        // 卡片被回收/重挂时，面板立即跟着撤，避免留下一个孤立的滑块条。
        self.quickPanelVisible = NO;
        [self.quickPanelFollowTimer invalidate];
        self.quickPanelFollowTimer = nil;
        [self.quickPanel removeFromSuperview];
        _expandPan.enabled = YES;
        _cardLongPress.enabled = YES;
        _modeTap.enabled = YES;
        _dismissSwipeRecognizer.enabled = YES;
    }
}

- (void)handleSwipeUpDismiss:(UISwipeGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateRecognized) return;
    if (self.cardMode == PGCardModeMedia && (self.isExpanded || self.interactiveExpansion)) {
        // 展开时上滑先收起到两行，再次上滑才回收。
        [self lightHaptic];
        [self setExpanded:NO animated:YES];
        return;
    }
    [self dismissCardAnimated];
}

- (void)toggleCardMode {
    PGCardMode next = self.cardMode == PGCardModeMedia ? PGCardModeControls : PGCardModeMedia;
    if (next == PGCardModeControls && self.isExpanded) {
        _expanded = NO;
        self.interactiveExpansion = NO;
        self.interactiveProgress = 0.0;
    }
    self.cardMode = next;                                   // 内部会刷新可见性并回调 onModeChange
    if (self.onHeightChange) self.onHeightChange([self heightForCurrentWidth]);
    [UIView transitionWithView:self duration:0.26
                       options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction
                    animations:^{
        [self applyModeVisibility];
        [self setNeedsLayout];
        [self layoutIfNeeded];
    } completion:nil];
    if (next == PGCardModeControls) [self.controlDeck refreshValues];
    [self updateContents];
}

- (void)applyModeVisibility {
    BOOL controls = self.cardMode == PGCardModeControls;
    self.controlDeck.hidden = !controls;
    if (controls) {
        for (UIView *view in @[_artworkView, _artworkFallbackLabel, _titleLabel, _artistLabel, _lyricsLabel,
                               _progressSlider, _elapsedLabel, _durationLabel]) {
            view.hidden = YES;
        }
        self.previousButton.hidden = YES;
        self.playPauseButton.hidden = YES;
        self.nextButton.hidden = YES;
    }
    [self setNeedsLayout];
}

- (void)updateSheenAnimation {
    if (!self.sweepSheenLayer) return;
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    if (!self.window || width <= 1.0 || height <= 1.0) {
        [self.sweepSheenLayer removeAnimationForKey:@"pg.sweep"];
        self.sheenRunning = NO;
        self.sheenWidth = 0.0;
        return;
    }
    // 光层都是"整卡大小"，靠移动渐变里的色标位置来扫光：
    // 色标从 -1 走到 2，光带必然从中线左侧外一直走到右侧外，卡片拉多宽都能完整扫过。
    BOOL running = [self.sweepSheenLayer animationForKey:@"pg.sweep"] != nil;
    if (running && fabs(self.sheenWidth - width) < 0.5) return;
    self.sheenWidth = width;

    // 光带宽度先按固定像素算，再折成比例：卡片越宽光带占比越小，看起来始终是一条细光。
    CGFloat band = PGClamp(240.0 / width, 0.10, 0.45);
    NSArray<NSNumber *> *from = @[@(-1.0), @(-1.0 + band * 0.5), @(-1.0 + band)];
    NSArray<NSNumber *> *to = @[@(2.0 - band), @(2.0 - band * 0.5), @(2.0)];
    self.sweepSheenLayer.locations = from;

    CABasicAnimation *sweep = [CABasicAnimation animationWithKeyPath:@"locations"];
    sweep.fromValue = from;
    sweep.toValue = to;
    sweep.duration = MAX(3.4, 2.0 + width / 260.0);
    sweep.repeatCount = HUGE_VALF;
    sweep.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    [self.sweepSheenLayer addAnimation:sweep forKey:@"pg.sweep"];
    self.sheenRunning = YES;
}

- (void)lightHaptic {
    if (!PerfectGrabberPreferences.sharedPreferences.vibrationFeedback) return;
    UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [generator prepare];
    [generator impactOccurred];
}

- (void)heavyHaptic {
    if (!PerfectGrabberPreferences.sharedPreferences.vibrationFeedback) return;
    UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleHeavy];
    [generator prepare];
    [generator impactOccurred];
}

#pragma mark - 下拉展开 / 上推收起

- (void)handleExpandPan:(UIPanGestureRecognizer *)recognizer {
    CGFloat width = CGRectGetWidth(self.bounds);
    if (width <= 1.0) return;
    CGFloat collapsedHeight = [self collapsedHeightForWidth:width];
    CGFloat expandedHeight = [self expandedHeightForWidth:width];
    CGFloat distance = MAX(1.0, expandedHeight - collapsedHeight);

    if (recognizer.state == UIGestureRecognizerStateBegan) {
        self.interactiveExpansion = YES;
        self.interactiveStartProgress = self.isExpanded ? 1.0 : 0.0;
        self.interactiveProgress = self.interactiveStartProgress;
        // 立即切到展开排版（仅为拖拽服务，isExpanded 保持原值，避免宿主宽度跳变）。
        [self setNeedsLayout];
        [self layoutIfNeeded];
        if (self.vibrationFeedbackEnabled) {
            UIImpactFeedbackGenerator *generator = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
            [generator prepare];
            [generator impactOccurred];
        }
        return;
    }

    if (recognizer.state == UIGestureRecognizerStateChanged) {
        // 手指在卡片自身坐标系里“向下”为正，横屏旋转后依然成立。
        CGFloat delta = [recognizer translationInView:self].y;
        CGFloat progress = PGClamp(self.interactiveStartProgress + delta / distance, 0.0, 1.0);
        if (fabs(progress - self.interactiveProgress) < 0.0005) return;
        self.interactiveProgress = progress;
        CGFloat height = collapsedHeight + distance * progress;
        [self setNeedsLayout];
        if (self.onInteractiveResize) self.onInteractiveResize(height);
        else {
            CGRect frame = self.frame;
            frame.size.height = height;
            self.frame = frame;
        }
        return;
    }

    if (recognizer.state == UIGestureRecognizerStateEnded ||
        recognizer.state == UIGestureRecognizerStateCancelled ||
        recognizer.state == UIGestureRecognizerStateFailed) {
        CGFloat progress = self.interactiveProgress;
        CGFloat velocity = [recognizer velocityInView:self].y;
        BOOL expand;
        if (recognizer.state != UIGestureRecognizerStateEnded) {
            expand = progress > 0.5;
        } else if (progress >= 0.5) {
            expand = velocity > -350.0;   // 过中点：除非明显上甩，否则展开
        } else {
            expand = velocity > 550.0;    // 未过中点：只有明显下甩才继续展开
        }
        [self finishInteractiveExpansion:expand velocity:velocity];
    }
}

- (void)finishInteractiveExpansion:(BOOL)expand velocity:(CGFloat)velocity {
    self.interactiveExpansion = NO;
    self.interactiveProgress = expand ? 1.0 : 0.0;
    _expanded = expand;
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat targetHeight = expand ? [self expandedHeightForWidth:width] : [self collapsedHeightForWidth:width];
    [self setNeedsLayout];
    CGFloat springVelocity = MIN(2.0, fabs(velocity) / 1400.0);
    [UIView animateWithDuration:0.36 delay:0
         usingSpringWithDamping:0.86 initialSpringVelocity:springVelocity
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionCurveEaseOut
                     animations:^{ [self layoutIfNeeded]; }
                     completion:nil];
    if (self.onHeightChange) self.onHeightChange(targetHeight);
    else {
        [UIView animateWithDuration:0.36 delay:0
             usingSpringWithDamping:0.86 initialSpringVelocity:springVelocity
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            CGRect frame = self.frame;
            frame.size.height = targetHeight;
            self.frame = frame;
            [self layoutIfNeeded];
        } completion:nil];
    }
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer == _expandPan) {
        // 控制卡没有“展开”概念；向上拖动交给上滑回收，避免两个手势抢。
        if (self.cardMode != PGCardModeMedia) return NO;
        CGPoint velocity = [_expandPan velocityInView:self];
        if (velocity.y < -30.0) return NO;
        return YES;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    if(gestureRecognizer==self.interactionShieldRecognizer||otherGestureRecognizer==self.interactionShieldRecognizer)return YES;
    return NO;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    UIView *v=touch.view;
    while(v&&v!=self){if([v isKindOfClass:UIControl.class])return gestureRecognizer==self.interactionShieldRecognizer;v=v.superview;}
    return YES;
}

- (void)closeTapped {
    [self stopUpdating];
    if (self.onClose) self.onClose();
    else [self removeFromSuperview];
}

- (void)toggleExpandedTapped {
    [self tapHaptic];
    [self setExpanded:!self.isExpanded animated:YES];
}

- (void)tapHaptic {
    if (!PerfectGrabberPreferences.sharedPreferences.vibrationFeedback) return;
    UIImpactFeedbackGenerator *g=[[UIImpactFeedbackGenerator alloc]initWithStyle:UIImpactFeedbackStyleLight];[g prepare];[g impactOccurred];
}
- (void)previousTapped { [self tapHaptic]; [PGNowPlaying.sharedInstance sendCommand:PGMediaCommandPrevious]; }

- (void)playPauseTapped {
    [self tapHaptic];
    BOOL currentlyPlaying = PGNowPlaying.sharedInstance.isPlaying;
    self.pendingPlaybackState = !currentlyPlaying;
    self.hasPendingPlaybackState = YES;
    self.pendingPlaybackDeadline = [NSDate dateWithTimeIntervalSinceNow:2.5];
    UIImage *image = [UIImage systemImageNamed:self.pendingPlaybackState ? @"pause.fill" : @"play.fill"];
    if (image) [self.playPauseButton setImage:image forState:UIControlStateNormal];
    else [self.playPauseButton setTitle:(self.pendingPlaybackState ? @"Ⅱ" : @"▶︎") forState:UIControlStateNormal];
    self.titleLabel.text = self.pendingPlaybackState ? @"正在播放" : @"已暂停";
    [self setNeedsLayout];
    [PGNowPlaying.sharedInstance sendCommand:self.pendingPlaybackState ? PGMediaCommandPlay : PGMediaCommandPause];
}

- (void)nextTapped { [self tapHaptic]; [PGNowPlaying.sharedInstance sendCommand:PGMediaCommandNext]; }

#pragma mark - Monitoring

- (void)refreshProgressOnly {
    // 手势被系统抢走时 touchesEnded/touchesCancelled 可能都不来，isSeeking 会卡住，
    // 之后进度条和秒数就再也不会刷新 —— 4 秒没有任何拖动事件就当拖动结束。
    if (self.isSeeking && CACurrentMediaTime() - self.seekTouchStamp > 4.0) self.isSeeking = NO;
    if (self.isSeeking || self.progressSlider.hidden) return;

    PGNowPlaying *nowPlaying = PGNowPlaying.sharedInstance;
    // 秒数完全由 PGNowPlaying 的时钟给出（单调钟 + 倍速），这里只负责画。
    double elapsed = MAX(0.0, nowPlaying.elapsed);
    if (nowPlaying.duration > 0.0) elapsed = MIN(nowPlaying.duration, elapsed);
    NSString *elapsedText = [self formattedTime:elapsed];
    if (![self.elapsedLabel.text isEqualToString:elapsedText]) self.elapsedLabel.text = elapsedText;

    if (nowPlaying.duration <= 0.0) return;
    [self.progressSlider setProgress:(float)(elapsed / nowPlaying.duration) animated:NO];
    NSString *durationText = [self formattedTime:nowPlaying.duration];
    if (![self.durationLabel.text isEqualToString:durationText]) self.durationLabel.text = durationText;
}

- (void)startUpdating {
    [self stopUpdating];
    [PGNowPlaying.sharedInstance startMonitoring];
    [self refreshAppearance];
    [self updateSheenAnimation];
    [self updateContents];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(updateContents) userInfo:nil repeats:YES];
    // 50ms 一次：秒数边界最多晚 50ms 出现，肉眼看是准点跳的；进度条也跟着走得匀。
    self.progressTimer = [NSTimer timerWithTimeInterval:0.05 target:self selector:@selector(refreshProgressOnly) userInfo:nil repeats:YES];
    self.progressTimer.tolerance = 0.01;
    [[NSRunLoop mainRunLoop] addTimer:self.progressTimer forMode:NSRunLoopCommonModes];
}

- (void)stopUpdating {
    [self.timer invalidate];
    self.timer = nil;
    [self.progressTimer invalidate];
    self.progressTimer = nil;
    self.lyricsRequestGeneration += 1;
    [self.lyricsTask cancel];
    self.lyricsTask = nil;
    [PGNowPlaying.sharedInstance stopMonitoring];
}

@end
