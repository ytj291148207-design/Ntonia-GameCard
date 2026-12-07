#import "BCVContentViewController.h"
#import "BCVPanelView.h"
#import "BCVRowView.h"
#import "BCVStatusPill.h"
#import "BCVTileView.h"
#import "BCVVPNStore.h"
#import "BCVTheme.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

static const CGFloat kBCVHeaderHeight = 88.0;
static const CGFloat kBCVRowHeight = 56.0;
static const CGFloat kBCVRowGap = 8.0;
static const CGFloat kBCVChromeHeight = 130.0;
static const CGFloat kBCVPanelSideInset = 12.0;

// 列表滚动与控制中心收起手势的交接：
// - 列表能滚时，让祖先 pan 等待列表 pan；
// - 到顶/到底继续拖时返回 NO，把手势还给控制中心用于收起。
@interface BCVScrollView : UIScrollView
@end

@implementation BCVScrollView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        // 不要接管 pan 的 delegate，也不要给控制中心的收起手势设 failure 依赖。
        // 之前写成“列表手势等待控制中心手势失败”，方向反了，导致列表几乎不能滚。
        self.directionalLockEnabled = YES;
        self.alwaysBounceVertical = YES;
        self.bounces = YES;
        self.decelerationRate = UIScrollViewDecelerationRateNormal;
        self.showsVerticalScrollIndicator = YES;
        self.indicatorStyle = UIScrollViewIndicatorStyleDefault;
        self.delaysContentTouches = NO;
        self.canCancelContentTouches = YES;
        self.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        self.scrollsToTop = NO;
    }
    return self;
}
@end

// 展开卡的宽度比控制中心给的容器窄，两侧会留白。
// 让根视图在卡片外的区域直接穿透，这样点空白处仍然能触发控制中心自己的收起。
@interface BCVHostView : UIView
@property (nonatomic, weak) UIView *bcv_interactiveView;
@property (nonatomic, assign) BOOL bcv_passthroughOutsideInteractiveView;
@end

@implementation BCVHostView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.bcv_passthroughOutsideInteractiveView && self.bcv_interactiveView) {
        CGPoint local = [self convertPoint:point toView:self.bcv_interactiveView];
        if (![self.bcv_interactiveView pointInside:local withEvent:event]) {
            return nil;
        }
    }
    return [super hitTest:point withEvent:event];
}
@end

@interface BCVContentViewController () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) BCVTileView *tileView;
@property (nonatomic, strong) BCVPanelView *panelView;
@end

@implementation BCVContentViewController {
    UIView *_headerView;
    UILabel *_eyebrowLabel;
    UILabel *_titleLabel;
    UILabel *_detailLabel;
    BCVStatusPill *_statusPill;
    UIView *_divider;

    BCVScrollView *_scrollView;
    UIStackView *_rowsStack;
    NSArray<BCVRowView *> *_rows;
    NSString *_rowSignature;

    UIView *_emptyView;
    UIImageView *_emptyIcon;
    UILabel *_emptyTitle;
    UILabel *_emptyDetail;
    UILabel *_footerLabel;

    NSTimer *_pollTimer;
    NSTimer *_settleTimer;
    NSDate *_operationStart;
    BCVVPNEntry *_pendingEntry;
    BOOL _busy;
    BOOL _pendingTarget;
    NSUInteger _operationToken;
    NSUInteger _contentToken;
    BOOL _expanded;
    BOOL _ccVisible;

    NSString *_errorMessage;
    NSDate *_errorUntil;

    NSMutableArray<UIGestureRecognizer *> *_blockedAncestorPans;
    BOOL _panBlockActive;

    UIPanGestureRecognizer *_listPan;
    CGFloat _listPanStartOffset;
    CADisplayLink *_scrollLink;
    CGFloat _scrollVelocity;
    BOOL _scrollInertia;
}

#pragma mark - 生命周期

- (void)loadView {
    self.view = [[BCVHostView alloc] initWithFrame:CGRectMake(0, 0, 320, 64)];
    self.view.backgroundColor = [UIColor clearColor];
    self.view.clipsToBounds = NO;

    [self bcv_buildTile];
    [self bcv_buildPanel];
    [self refreshCollapsedAppearance];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self bcv_ccBecameVisible];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self bcv_ccBecameHidden];
}

- (void)dealloc {
    [_scrollLink invalidate];
    [_pollTimer invalidate];
    [_settleTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    _tileView.frame = self.view.bounds;
    _tileView.hidden = NO;

    if (!_expanded) {
        // 收起时面板不可见；给它一个正常的展开尺寸，避免 62×62 的临时 frame
        // 让内部约束出现负高度/负宽度，导致 Auto Layout 反复打断。
        self.view.layer.masksToBounds = NO;
        CGFloat panelWidth = MAX(320.0, [self preferredExpandedContentWidth]);
        CGFloat panelHeight = MAX(300.0, [self preferredExpandedContentHeight]);
        _panelView.frame = CGRectMake(0, 0, panelWidth, panelHeight);
        return;
    }

    CGRect panelFrame = [self bcv_panelFrameForBounds:self.view.bounds];
    if (!CGRectEqualToRect(panelFrame, _panelView.frame)) {
        _panelView.frame = panelFrame;
    }
    _panelView.cornerRadius = MIN(BCVPanelCornerRadius(), 30.0);
    [_panelView setNeedsLayout];
    [self bcv_updateAncestorPanGestures];
}

#pragma mark - 视图搭建

- (void)bcv_buildTile {
    _tileView = [[BCVTileView alloc] initWithFrame:self.view.bounds];
    _tileView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:_tileView];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                         action:@selector(bcv_tileTapped)];
    tap.cancelsTouchesInView = NO;
    [_tileView addGestureRecognizer:tap];
}

- (void)bcv_buildPanel {
    _panelView = [[BCVPanelView alloc] initWithFrame:self.view.bounds];
    _panelView.hidden = YES;
    if ([self.view isKindOfClass:[BCVHostView class]]) {
        ((BCVHostView *)self.view).bcv_interactiveView = _panelView;
    }
    _panelView.alpha = 1.0;
    [self.view addSubview:_panelView];

    _headerView = [[UIView alloc] initWithFrame:CGRectZero];
    _headerView.translatesAutoresizingMaskIntoConstraints = NO;
    [_panelView addSubview:_headerView];

    _eyebrowLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _eyebrowLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _eyebrowLabel.attributedText = [[NSAttributedString alloc] initWithString:@"VPN 切换"
                                                                   attributes:@{
        NSFontAttributeName: [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: BCVGlassBlueTextColor(),
        NSKernAttributeName: @1.4,
    }];
    [_headerView addSubview:_eyebrowLabel];

    _titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.text = @"选择 VPN";
    _titleLabel.font = [UIFont systemFontOfSize:21.0 weight:UIFontWeightBold];
    _titleLabel.textColor = BCVGlassTextColor();
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_headerView addSubview:_titleLabel];

    _detailLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _detailLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
    _detailLabel.textColor = BCVGlassSecondaryTextColor();
    _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [_headerView addSubview:_detailLabel];

    _statusPill = [[BCVStatusPill alloc] initWithFrame:CGRectZero];
    _statusPill.translatesAutoresizingMaskIntoConstraints = NO;
    [_statusPill setState:BCVStatusPillStateOff text:@"未连接" animated:NO];
    [_headerView addSubview:_statusPill];

    _divider = [[UIView alloc] initWithFrame:CGRectZero];
    _divider.translatesAutoresizingMaskIntoConstraints = NO;
    _divider.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.08];
    [_panelView addSubview:_divider];

    _scrollView = [[BCVScrollView alloc] initWithFrame:CGRectZero];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView.contentInset = UIEdgeInsetsMake(2.0, 0.0, 8.0, 0.0);
    // 不用 UIScrollView 自己的 pan：在控制中心容器里它拿不到稳定的连续手势，
    // 表现就是“不跟手”。改由面板上的自定义 pan 直接驱动 contentOffset。
    _scrollView.panGestureRecognizer.enabled = NO;
    [_panelView addSubview:_scrollView];

    _listPan = [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                       action:@selector(bcv_handleListPan:)];
    _listPan.maximumNumberOfTouches = 1;
    _listPan.cancelsTouchesInView = YES;
    _listPan.delegate = self;
    [_scrollView addGestureRecognizer:_listPan];

    _rowsStack = [[UIStackView alloc] initWithFrame:CGRectZero];
    _rowsStack.translatesAutoresizingMaskIntoConstraints = NO;
    _rowsStack.axis = UILayoutConstraintAxisVertical;
    _rowsStack.spacing = kBCVRowGap;
    [_scrollView addSubview:_rowsStack];

    _footerLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _footerLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _footerLabel.text = @"轻点切换 · 上下滑动浏览";
    _footerLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightRegular];
    _footerLabel.textColor = BCVGlassTertiaryTextColor();
    _footerLabel.textAlignment = NSTextAlignmentCenter;
    [_panelView addSubview:_footerLabel];

    [self bcv_buildEmptyView];

    [NSLayoutConstraint activateConstraints:@[
        [_headerView.topAnchor constraintEqualToAnchor:_panelView.topAnchor],
        [_headerView.leadingAnchor constraintEqualToAnchor:_panelView.leadingAnchor],
        [_headerView.trailingAnchor constraintEqualToAnchor:_panelView.trailingAnchor],
        [_headerView.heightAnchor constraintEqualToConstant:kBCVHeaderHeight],

        [_eyebrowLabel.leadingAnchor constraintEqualToAnchor:_headerView.leadingAnchor constant:18.0],
        [_eyebrowLabel.topAnchor constraintEqualToAnchor:_headerView.topAnchor constant:15.0],
        [_eyebrowLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_statusPill.leadingAnchor constant:-8.0],

        [_titleLabel.leadingAnchor constraintEqualToAnchor:_headerView.leadingAnchor constant:18.0],
        [_titleLabel.topAnchor constraintEqualToAnchor:_eyebrowLabel.bottomAnchor constant:1.0],
        [_titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_statusPill.leadingAnchor constant:-10.0],

        [_detailLabel.leadingAnchor constraintEqualToAnchor:_headerView.leadingAnchor constant:18.0],
        [_detailLabel.topAnchor constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2.0],
        [_detailLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_headerView.trailingAnchor constant:-18.0],

        [_statusPill.trailingAnchor constraintEqualToAnchor:_headerView.trailingAnchor constant:-16.0],
        [_statusPill.topAnchor constraintEqualToAnchor:_headerView.topAnchor constant:18.0],

        [_divider.leadingAnchor constraintEqualToAnchor:_panelView.leadingAnchor constant:16.0],
        [_divider.trailingAnchor constraintEqualToAnchor:_panelView.trailingAnchor constant:-16.0],
        [_divider.topAnchor constraintEqualToAnchor:_headerView.bottomAnchor],
        [_divider.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale],

        [_footerLabel.leadingAnchor constraintEqualToAnchor:_panelView.leadingAnchor constant:18.0],
        [_footerLabel.trailingAnchor constraintEqualToAnchor:_panelView.trailingAnchor constant:-18.0],
        [_footerLabel.bottomAnchor constraintEqualToAnchor:_panelView.bottomAnchor constant:-9.0],
        [_footerLabel.heightAnchor constraintEqualToConstant:16.0],

        [_scrollView.topAnchor constraintEqualToAnchor:_divider.bottomAnchor constant:4.0],
        [_scrollView.leadingAnchor constraintEqualToAnchor:_panelView.leadingAnchor constant:kBCVPanelSideInset],
        [_scrollView.trailingAnchor constraintEqualToAnchor:_panelView.trailingAnchor constant:-kBCVPanelSideInset],
        [_scrollView.bottomAnchor constraintEqualToAnchor:_footerLabel.topAnchor constant:-4.0],

        [_rowsStack.topAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.topAnchor],
        [_rowsStack.leadingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.leadingAnchor],
        [_rowsStack.trailingAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.trailingAnchor],
        [_rowsStack.bottomAnchor constraintEqualToAnchor:_scrollView.contentLayoutGuide.bottomAnchor],
        [_rowsStack.widthAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.widthAnchor],

        [_emptyView.centerXAnchor constraintEqualToAnchor:_scrollView.centerXAnchor],
        [_emptyView.centerYAnchor constraintEqualToAnchor:_scrollView.centerYAnchor],
        [_emptyView.widthAnchor constraintEqualToAnchor:_scrollView.widthAnchor constant:-40.0],
        [_emptyTitle.widthAnchor constraintLessThanOrEqualToAnchor:_emptyView.widthAnchor],
        [_emptyDetail.widthAnchor constraintLessThanOrEqualToAnchor:_emptyView.widthAnchor],
    ]];
}

- (void)bcv_buildEmptyView {
    _emptyView = [[UIView alloc] initWithFrame:CGRectZero];
    _emptyView.translatesAutoresizingMaskIntoConstraints = NO;
    _emptyView.hidden = YES;
    [_panelView addSubview:_emptyView];

    _emptyIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.shield"]];
    _emptyIcon.translatesAutoresizingMaskIntoConstraints = NO;
    _emptyIcon.tintColor = BCVGlassGrayTextColor();
    _emptyIcon.contentMode = UIViewContentModeScaleAspectFit;

    _emptyTitle = [[UILabel alloc] initWithFrame:CGRectZero];
    _emptyTitle.translatesAutoresizingMaskIntoConstraints = NO;
    _emptyTitle.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold];
    _emptyTitle.textColor = BCVGlassTextColor();
    _emptyTitle.textAlignment = NSTextAlignmentCenter;

    _emptyDetail = [[UILabel alloc] initWithFrame:CGRectZero];
    _emptyDetail.translatesAutoresizingMaskIntoConstraints = NO;
    _emptyDetail.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
    _emptyDetail.textColor = BCVGlassSecondaryTextColor();
    _emptyDetail.textAlignment = NSTextAlignmentCenter;
    _emptyDetail.numberOfLines = 0;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_emptyIcon, _emptyTitle, _emptyDetail]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 6.0;
    [_emptyView addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [_emptyIcon.widthAnchor constraintEqualToConstant:30.0],
        [_emptyIcon.heightAnchor constraintEqualToConstant:30.0],
        [stack.topAnchor constraintEqualToAnchor:_emptyView.topAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:_emptyView.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:_emptyView.trailingAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:_emptyView.bottomAnchor],
    ]];
}

#pragma mark - 滚动手势

- (BOOL)bcv_listCanScroll {
    if (!_scrollView) return NO;
    CGFloat visible = CGRectGetHeight(_scrollView.bounds);
    CGFloat content = _scrollView.contentSize.height +
                      _scrollView.contentInset.top + _scrollView.contentInset.bottom;
    return content > visible + 1.0;
}

// 展开时列表要独占上下滑；控制中心外层的“下拉收起”pan 会和它抢。
// 列表能滚就临时关掉外层 pan，收起改为点卡片外。
- (BOOL)bcv_isDragGesture:(UIGestureRecognizer *)gesture {
    if ([gesture isKindOfClass:[UIPanGestureRecognizer class]]) return YES;
    NSString *name = NSStringFromClass([gesture class]);
    return [name containsString:@"Pan"] || [name containsString:@"Drag"] ||
           [name containsString:@"Sheet"] || [name containsString:@"Dismiss"];
}

// 展开后内容会被移动到新的容器里，手势也跟着换了一批。
// 所以不能只在展开时扫一次：每次布局都重新扫，把外层所有拖拽类手势
// 设成“必须等列表手势失败”，并直接关掉，避免整张卡片跟着手指走。
- (void)bcv_updateAncestorPanGestures {
    if (!_expanded) {
        for (UIGestureRecognizer *gesture in _blockedAncestorPans) {
            gesture.enabled = YES;
        }
        [_blockedAncestorPans removeAllObjects];
        _panBlockActive = NO;
        return;
    }

    if (!_blockedAncestorPans) _blockedAncestorPans = [NSMutableArray array];
    _panBlockActive = YES;

    for (UIView *view = self.view.superview; view; view = view.superview) {
        for (UIGestureRecognizer *gesture in [view.gestureRecognizers copy]) {
            if (gesture == _listPan || gesture == _scrollView.panGestureRecognizer) continue;
            if (![self bcv_isDragGesture:gesture]) continue;
            if (![_blockedAncestorPans containsObject:gesture]) {
                [_blockedAncestorPans addObject:gesture];
            }
            if (_listPan) [gesture requireGestureRecognizerToFail:_listPan];
            if (gesture.enabled) gesture.enabled = NO;
        }
    }
}

#pragma mark - 手指跟随

static CGFloat BCVRubberBand(CGFloat offset, CGFloat min, CGFloat max, CGFloat dimension) {
    if (dimension <= 0.0) return offset;
    if (offset < min) {
        CGFloat over = min - offset;
        return min - (1.0 - 1.0 / (over * 0.55 / dimension + 1.0)) * dimension;
    }
    if (offset > max) {
        CGFloat over = offset - max;
        return max + (1.0 - 1.0 / (over * 0.55 / dimension + 1.0)) * dimension;
    }
    return offset;
}

- (void)bcv_scrollRangeMin:(CGFloat *)minOut max:(CGFloat *)maxOut {
    UIScrollView *scrollView = _scrollView;
    CGFloat minY = -scrollView.contentInset.top;
    CGFloat maxY = scrollView.contentSize.height + scrollView.contentInset.bottom -
                   CGRectGetHeight(scrollView.bounds);
    if (maxY < minY) maxY = minY;
    if (minOut) *minOut = minY;
    if (maxOut) *maxOut = maxY;
}

- (void)bcv_stopScrollInertia {
    _scrollInertia = NO;
    [_scrollLink invalidate];
    _scrollLink = nil;
    _scrollVelocity = 0.0;
}

- (void)bcv_scrollTick:(CADisplayLink *)link {
    if (!_scrollInertia) return;
    CGFloat minY = 0.0, maxY = 0.0;
    [self bcv_scrollRangeMin:&minY max:&maxY];

    CGFloat dt = MIN(link.duration, 1.0 / 30.0);
    CGFloat y = _scrollView.contentOffset.y + _scrollVelocity * dt;
    _scrollVelocity *= exp(-3.4 * dt);

    if (y < minY || y > maxY) {
        y = BCVRubberBand(y, minY, maxY, CGRectGetHeight(_scrollView.bounds));
        _scrollView.contentOffset = CGPointMake(0, y);
        [self bcv_stopScrollInertia];
        [self bcv_scrollBackToBounds];
        return;
    }

    _scrollView.contentOffset = CGPointMake(0, y);
    if (fabs(_scrollVelocity) < 18.0) {
        [self bcv_stopScrollInertia];
    }
}

- (void)bcv_scrollBackToBounds {
    CGFloat minY = 0.0, maxY = 0.0;
    [self bcv_scrollRangeMin:&minY max:&maxY];
    CGFloat y = _scrollView.contentOffset.y;
    CGFloat target = MAX(minY, MIN(maxY, y));
    if (fabs(target - y) < 0.5) return;
    [_scrollView setContentOffset:CGPointMake(0, target) animated:YES];
}

- (void)bcv_handleListPan:(UIPanGestureRecognizer *)pan {
    if (!_expanded) return;
    UIScrollView *scrollView = _scrollView;
    CGFloat minY = 0.0, maxY = 0.0;
    [self bcv_scrollRangeMin:&minY max:&maxY];

    switch (pan.state) {
        case UIGestureRecognizerStateBegan: {
            [self bcv_stopScrollInertia];
            // UIPan 有约 10pt 起始死区，这里补掉，避免一开始跳一下。
            CGPoint translation = [pan translationInView:scrollView];
            _listPanStartOffset = scrollView.contentOffset.y + translation.y;
            break;
        }

        case UIGestureRecognizerStateChanged: {
            if (maxY - minY <= 0.5) break;
            CGPoint translation = [pan translationInView:scrollView];
            CGFloat raw = _listPanStartOffset - translation.y;
            CGFloat y = BCVRubberBand(raw, minY, maxY,
                                      CGRectGetHeight(scrollView.bounds));
            scrollView.contentOffset = CGPointMake(0, y);
            break;
        }

        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled: {
            CGFloat velocity = -[pan velocityInView:scrollView].y;
            CGFloat y = scrollView.contentOffset.y;
            if (y < minY - 0.5 || y > maxY + 0.5) {
                [self bcv_scrollBackToBounds];
                break;
            }
            [scrollView flashScrollIndicators];
            if (fabs(velocity) < 40.0) break;
            [self bcv_stopScrollInertia];
            _scrollInertia = YES;
            _scrollVelocity = velocity;
            _scrollLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(bcv_scrollTick:)];
            [_scrollLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
            break;
        }

        default:
            break;
    }
}

#pragma mark - 面板尺寸

- (CGFloat)preferredExpandedContentHeight {
    NSInteger entryCount = (NSInteger)[BCVVPNStore sharedStore].entries.count;
    NSInteger visibleRows = MIN(MAX(1, entryCount), 4);
    CGFloat gaps = MAX(0, visibleRows - 1) * kBCVRowGap;
    CGFloat content = kBCVChromeHeight + visibleRows * kBCVRowHeight + gaps;
    if (entryCount == 0) {
        content += 46.0;              // 空状态：图标 + 两行文案
    } else if (entryCount > visibleRows) {
        content += 6.0;               // 多出来的行露一点，提示可以滚
    }
    CGFloat maxHeight = MIN(400.0, CGRectGetHeight(UIScreen.mainScreen.bounds) - 300.0);
    return MIN(content, MAX(196.0, maxHeight));
}

- (CGFloat)preferredExpandedContentWidth {
    // 整屏宽会贴到屏幕边缘，看起来像一块大板；左右各留 20pt。
    CGFloat width = CGRectGetWidth(UIScreen.mainScreen.bounds);
    return MIN(MAX(320.0, width - 44.0), 400.0);
}

- (BOOL)providesOwnPlatter {
    return YES;
}

- (CGRect)bcv_panelFrameForBounds:(CGRect)bounds {
    if (!_expanded) return bounds;
    UIView *host = self.view.superview;
    if (!host) return bounds;

    // 部分系统版本会把 content view 内缩进 platter 里，这里按实际内缩量
    // 反向补出去，保证展开背景真正铺满 platter，不露出一圈灰边。
    CGRect hostRect = [self.view convertRect:host.bounds fromView:host];
    CGFloat left = -CGRectGetMinX(hostRect);
    CGFloat top = -CGRectGetMinY(hostRect);
    CGFloat right = CGRectGetMaxX(hostRect) - CGRectGetMaxX(bounds);
    CGFloat bottom = CGRectGetMaxY(hostRect) - CGRectGetMaxY(bounds);
    const CGFloat maxBleed = 28.0;
    BOOL sane = left >= -0.5 && top >= -0.5 && right >= -0.5 && bottom >= -0.5 &&
                left <= maxBleed && top <= maxBleed && right <= maxBleed && bottom <= maxBleed;
    if (!sane) return bounds;

    CGFloat width = MIN(CGRectGetWidth(bounds) + left + right, [self preferredExpandedContentWidth]);
    CGFloat height = MIN(CGRectGetHeight(bounds) + top + bottom, [self preferredExpandedContentHeight]);
    CGFloat originX = CGRectGetMidX(bounds) - width / 2.0;
    CGFloat originY = CGRectGetMinY(bounds) - top;
    // 垂直方向的 bleed 保留（部分系统会把 content view 内缩），水平方向不再撑满。
    return CGRectMake(originX, originY, width, height);
}

#pragma mark - 状态同步

- (void)refreshCollapsedAppearance {
    if (!self.isViewLoaded) return;
    BCVVPNStore *store = [BCVVPNStore sharedStore];
    [store reloadEntries];
    BOOL connected = [store anyConnected];
    if (!_busy) [_tileView setConnected:connected animated:NO];
    [self bcv_updateHeaderWithConnected:connected];
}

- (void)bcv_ccBecameVisible {
    [self loadViewIfNeeded];
    BOOL wasVisible = _ccVisible;
    _ccVisible = YES;
    [_tileView setMotionEnabled:YES];
    if (!wasVisible) {
        [[BCVVPNStore sharedStore] reloadEntries];
        [self bcv_applyStoreStateAnimated:YES];
    }
    [self bcv_startPolling];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer == _listPan) {
        CGPoint velocity = [_listPan velocityInView:_scrollView];
        if (fabs(velocity.x) > fabs(velocity.y) * 1.2) return NO;
    }
    return YES;
}

- (void)bcv_ccBecameHidden {
    _ccVisible = NO;
    [self bcv_stopScrollInertia];
    _expanded = NO;
    _panBlockActive = NO;
    [self bcv_updateAncestorPanGestures];
    _expanded = NO;
    [self bcv_updateAncestorPanGestures];
    [_pollTimer invalidate];
    _pollTimer = nil;
    [_settleTimer invalidate];
    _settleTimer = nil;
    if (_busy) {
        _busy = NO;
        BCVRowView *pendingRow = [self bcv_rowForEntry:_pendingEntry];
        pendingRow.switching = NO;
        _pendingEntry = nil;
        _operationToken++;
    }
    [_tileView setBusy:NO targetingOn:NO];
    [_tileView setMotionEnabled:NO];
}

- (void)bcv_startPolling {
    if (!_ccVisible || _pollTimer) return;
    __weak typeof(self) weakSelf = self;
    _pollTimer = [NSTimer timerWithTimeInterval:0.8 repeats:YES block:^(NSTimer *timer) {
        [weakSelf bcv_pollTick];
    }];
    [[NSRunLoop mainRunLoop] addTimer:_pollTimer forMode:NSRunLoopCommonModes];
}

- (void)bcv_pollTick {
    if (!_ccVisible || !self.isViewLoaded) return;
    BCVVPNStore *store = [BCVVPNStore sharedStore];
    [store refreshStatuses];

    if (_busy) {
        [self bcv_checkSettledWithConnected:[store anyConnected]];
        return;
    }

    BOOL connected = [store anyConnected];
    [_tileView setConnected:connected animated:YES];
    [self bcv_updateHeaderWithConnected:connected];
    if (_expanded) [self bcv_syncRows];
}

- (void)bcv_applyStoreStateAnimated:(BOOL)animated {
    BCVVPNStore *store = [BCVVPNStore sharedStore];
    BOOL connected = [store anyConnected];
    if (!_busy) [_tileView setConnected:connected animated:animated];
    [self bcv_updateHeaderWithConnected:connected];
    if (_expanded) {
        [self bcv_syncRows];
    } else {
        [self bcv_updateEmptyState];
    }
}

- (void)bcv_updateHeaderWithConnected:(BOOL)connected {
    BCVVPNStore *store = [BCVVPNStore sharedStore];

    if (_busy) {
        _titleLabel.text = @"正在切换…";
    } else {
        _titleLabel.text = @"选择 VPN";
    }

    BOOL showingError = _errorMessage.length > 0 && _errorUntil &&
                        [_errorUntil timeIntervalSinceNow] > 0.0;
    if (showingError) {
        _detailLabel.text = _errorMessage;
        _detailLabel.textColor = BCVDangerColor();
    } else {
        if (_errorMessage.length) {
            _errorMessage = nil;
            _errorUntil = nil;
        }
        _detailLabel.textColor = BCVGlassSecondaryTextColor();
        BCVVPNEntry *live = [store connectedEntry];
        BCVVPNEntry *preferred = [store preferredEntry];
        if (connected && live) {
            _detailLabel.text = [NSString stringWithFormat:@"当前连接：%@", live.name];
        } else if (preferred && preferred.isSelected) {
            _detailLabel.text = [NSString stringWithFormat:@"当前配置：%@", preferred.name];
        } else if (preferred) {
            _detailLabel.text = [NSString stringWithFormat:@"上次使用：%@", preferred.name];
        } else if (!store.available) {
            _detailLabel.text = store.unavailableReason.length ? store.unavailableReason : @"无法读取 VPN 设置";
        } else {
            _detailLabel.text = @"尚未添加 VPN";
        }
    }

    if (_busy) {
        [_statusPill setState:BCVStatusPillStateBusy
                         text:(_pendingTarget ? @"连接中…" : @"断开中…")
                     animated:YES];
    } else if (connected) {
        [_statusPill setState:BCVStatusPillStateOn text:@"已连接" animated:YES];
    } else {
        [_statusPill setState:BCVStatusPillStateOff text:@"未连接" animated:YES];
    }

    _footerLabel.text = store.available ? @"轻点切换 · 上下滑动浏览" : @"请检查 CCSupport 与 VPN 配置";
}

- (void)bcv_showError:(NSString *)message {
    _errorMessage = message.length ? message : @"操作失败";
    _errorUntil = [NSDate dateWithTimeIntervalSinceNow:3.2];
    [self bcv_updateHeaderWithConnected:[[BCVVPNStore sharedStore] anyConnected]];
}

- (void)bcv_clearError {
    _errorMessage = nil;
    _errorUntil = nil;
}

- (void)bcv_updateEmptyState {
    BCVVPNStore *store = [BCVVPNStore sharedStore];
    if (!store.available) {
        _emptyTitle.text = @"无法读取 VPN 列表";
        _emptyDetail.text = @"请确认已安装 CCSupport，并重新载入控制中心。";
    } else if (store.entries.count == 0) {
        _emptyTitle.text = @"没有可用的 VPN 配置";
        _emptyDetail.text = @"请先在 设置 › 通用 › VPN 与设备管理 中添加。";
    }
}

#pragma mark - 列表

- (NSString *)bcv_rowSignatureForEntries:(NSArray<BCVVPNEntry *> *)entries {
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:entries.count];
    for (BCVVPNEntry *entry in entries) {
        [parts addObject:[NSString stringWithFormat:@"%lu:%@:%@",
                          (unsigned long)entry.grade, entry.serviceID, entry.name]];
    }
    return [parts componentsJoinedByString:@"|"];
}

- (BCVRowView *)bcv_rowForEntry:(BCVVPNEntry *)entry {
    if (!entry) return nil;
    for (BCVRowView *row in _rows) {
        if (row.entry.grade == entry.grade &&
            [[row.entry.serviceID description] isEqual:[entry.serviceID description]]) {
            return row;
        }
    }
    return nil;
}

- (void)bcv_rebuildRows {
    for (UIView *view in _rowsStack.arrangedSubviews) {
        [_rowsStack removeArrangedSubview:view];
        [view removeFromSuperview];
    }

    NSArray<BCVVPNEntry *> *entries = [BCVVPNStore sharedStore].entries;
    NSMutableArray<BCVRowView *> *rows = [NSMutableArray arrayWithCapacity:entries.count];
    for (BCVVPNEntry *entry in entries) {
        BCVRowView *row = [[BCVRowView alloc] initWithFrame:CGRectZero];
        [row addTarget:self action:@selector(bcv_rowTapped:) forControlEvents:UIControlEventTouchUpInside];
        [row.heightAnchor constraintEqualToConstant:kBCVRowHeight].active = YES;
        [row updateWithEntry:entry];
        if (_busy && _pendingEntry && [self bcv_entry:_pendingEntry matches:entry]) {
            row.switching = YES;
        }
        [_rowsStack addArrangedSubview:row];
        [rows addObject:row];
    }
    _rows = rows;
    _rowSignature = [self bcv_rowSignatureForEntries:entries];

    BOOL empty = entries.count == 0;
    _scrollView.hidden = empty;
    _emptyView.hidden = !empty;
    [self bcv_updateEmptyState];
    [self.view setNeedsLayout];
}

- (void)bcv_syncRows {
    NSArray<BCVVPNEntry *> *entries = [BCVVPNStore sharedStore].entries;
    NSString *signature = [self bcv_rowSignatureForEntries:entries];
    if (![_rowSignature isEqualToString:signature] || _rows.count != entries.count) {
        [self bcv_rebuildRows];
        return;
    }
    for (NSUInteger index = 0; index < _rows.count; index++) {
        BCVRowView *row = _rows[index];
        BOOL switching = _busy && _pendingEntry && [self bcv_entry:_pendingEntry matches:entries[index]];
        row.switching = switching;
        [row updateWithEntry:entries[index]];
    }
}

- (BCVVPNEntry *)bcv_currentEntryFor:(BCVVPNEntry *)entry {
    if (!entry) return nil;
    for (BCVVPNEntry *candidate in [BCVVPNStore sharedStore].entries) {
        if (candidate.grade == entry.grade &&
            [[candidate.serviceID description] isEqual:[entry.serviceID description]]) {
            return candidate;
        }
    }
    return entry;
}

- (BOOL)bcv_entry:(BCVVPNEntry *)left matches:(BCVVPNEntry *)right {
    return left && right && left.grade == right.grade &&
        [[left.serviceID description] isEqual:[right.serviceID description]];
}

- (void)bcv_scrollToActiveRow {
    if (_rows.count == 0 || _scrollView.hidden) return;
    BCVRowView *target = nil;
    for (BCVRowView *row in _rows) {
        if (row.entry.isConnected) { target = row; break; }
    }
    if (!target) {
        for (BCVRowView *row in _rows) {
            if (row.entry.isSelected) { target = row; break; }
        }
    }
    if (!target) return;
    [_scrollView scrollRectToVisible:CGRectInset(target.frame, 0, -6.0) animated:NO];
}

#pragma mark - 交互

- (void)bcv_tileTapped {
    if (!_ccVisible) _ccVisible = YES;
    BCVVPNStore *store = [BCVVPNStore sharedStore];
    [store refreshStatuses];
    BOOL connected = [store anyConnected];

    if (!store.available || [store entries].count == 0) {
        [self bcv_clearError];
        [_tileView playFailure];
        [self bcv_showError:(store.available ? @"没有可用的 VPN 配置" : store.unavailableReason)];
        BCVHapticNotify(UINotificationFeedbackTypeError);
        return;
    }

    if (_busy) {
        if (!_pendingTarget) return; // 断开中不重复触发，等结果落定
        // 连接过程中再点一次：先明确发一次断开，取消正在建立的隧道，
        // 再按“关闭”目标走，避免请求还在飞但界面已显示断开。
        [[BCVVPNStore sharedStore] disconnectEntry:_pendingEntry];
        [self bcv_startOperationToState:NO sourceRow:nil];
        return;
    }

    [self bcv_startOperationToState:!connected sourceRow:nil];
}

- (void)bcv_rowTapped:(BCVRowView *)row {
    BCVVPNEntry *entry = row.entry;
    if (!entry) return;

    BCVVPNEntry *current = [self bcv_currentEntryFor:entry] ?: entry;

    if (_busy) {
        BCVVPNEntry *pending = [self bcv_currentEntryFor:_pendingEntry];
        if (_pendingTarget && pending && [self bcv_entry:pending matches:current]) {
            return; // 正在连的就是这一条，忽略重复点击
        }
        // 不等上一条连完：先取消它，再立刻切到新点的那一条。
        if (_pendingTarget) [[BCVVPNStore sharedStore] disconnectEntry:_pendingEntry];
    }

    BCVVPNStore *store = [BCVVPNStore sharedStore];
    [store refreshStatuses];
    entry = current;
    [row updateWithEntry:entry];

    if (entry.isConnected) {
        // 展开状态下点已连接项 = 关闭 VPN，符合“再点一次关闭”的直觉。
        [self bcv_startOperationToState:NO sourceRow:row];
    } else {
        [self bcv_startOperationToState:YES sourceRow:row];
    }
}

- (void)bcv_startOperationToState:(BOOL)desired sourceRow:(BCVRowView *)row {
    BCVVPNStore *store = [BCVVPNStore sharedStore];
    [self bcv_clearError];

    if (_pendingEntry) {
        BCVRowView *oldRow = [self bcv_rowForEntry:_pendingEntry];
        oldRow.switching = NO;
    }

    _operationToken++;
    _busy = YES;
    _pendingTarget = desired;
    _operationStart = [NSDate date];
    if (row.entry) {
        _pendingEntry = [self bcv_currentEntryFor:row.entry] ?: row.entry;
    } else {
        _pendingEntry = desired ? [store preferredEntry] : [store connectedEntry];
    }

    [_tileView setBusy:YES targetingOn:desired];
    [self bcv_updateHeaderWithConnected:[store anyConnected]];
    if (row) {
        row.switching = YES;
        BCVHapticSelection();
    } else {
        BCVHapticImpact(UIImpactFeedbackStyleLight);
    }

    BOOL accepted;
    if (desired && row) {
        // 行切换必须点对点激活这一条，不能因为“已经有别的 VPN 连着”就提前成功。
        accepted = [store activateEntry:_pendingEntry];
    } else {
        accepted = [store setDesiredState:desired];
    }
    if (!accepted) {
        NSString *message = store.available ? @"没有可用的 VPN 配置"
                                            : (store.unavailableReason ?: @"无法读取 VPN 设置");
        [self bcv_finishOperationFailureWithMessage:message];
        return;
    }
    [self bcv_startSettleTimer];
}

- (void)bcv_startSettleTimer {
    [_settleTimer invalidate];
    __weak typeof(self) weakSelf = self;
    _settleTimer = [NSTimer timerWithTimeInterval:0.28 repeats:YES block:^(NSTimer *timer) {
        [weakSelf bcv_settleTick];
    }];
    [[NSRunLoop mainRunLoop] addTimer:_settleTimer forMode:NSRunLoopCommonModes];
}

- (void)bcv_settleTick {
    if (!_busy) {
        [_settleTimer invalidate];
        _settleTimer = nil;
        return;
    }
    BCVVPNStore *store = [BCVVPNStore sharedStore];
    [store refreshStatuses];
    [self bcv_checkSettledWithConnected:[store anyConnected]];
}

- (void)bcv_checkSettledWithConnected:(BOOL)connected {
    if (!_busy) return;

    BOOL satisfied = NO;
    if (_pendingTarget) {
        // 连接时确认“目标那一条”真的连上了；否则从 A 切到 B 时，
        // A 还连着就会被误判为切换成功。
        if (_pendingEntry) {
            BCVVPNEntry *current = [self bcv_currentEntryFor:_pendingEntry];
            satisfied = current.isConnected;
        } else {
            satisfied = connected;
        }
    } else {
        satisfied = !connected;
    }
    if (satisfied) {
        [self bcv_finishOperationSuccess];
        return;
    }

    NSTimeInterval elapsed = -[_operationStart timeIntervalSinceNow];
    NSTimeInterval limit = _pendingTarget ? 25.0 : 8.0;
    if (elapsed > limit) {
        NSString *message = _pendingTarget
            ? @"连接超时，请确认 VPN 客户端允许从控制中心发起连接"
            : @"断开超时，VPN 可能被客户端自动重连";
        [self bcv_finishOperationFailureWithMessage:message];
        return;
    }

    [self bcv_updateHeaderWithConnected:connected];
    if (_expanded) [self bcv_syncRows];
}

- (void)bcv_finishOperationSuccess {
    if (!_busy) return;
    _busy = NO;
    [_settleTimer invalidate];
    _settleTimer = nil;
    _operationToken++;

    BOOL target = _pendingTarget;
    BCVVPNEntry *pending = _pendingEntry;
    BCVRowView *row = [self bcv_rowForEntry:pending];
    row.switching = NO;
    _pendingEntry = nil;

    [_tileView finishBusyWithConnected:target success:YES];
    BCVHapticNotify(UINotificationFeedbackTypeSuccess);

    BCVVPNStore *store = [BCVVPNStore sharedStore];
    [store refreshStatuses];
    [self bcv_updateHeaderWithConnected:[store anyConnected]];
    if (_expanded) [self bcv_syncRows];

    NSString *name = target ? ([store connectedEntry].name ?: pending.name) : nil;
    NSString *announcement = target
        ? (name.length ? [NSString stringWithFormat:@"VPN 已连接，%@", name] : @"VPN 已连接")
        : @"VPN 已断开";
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, announcement);
}

- (void)bcv_finishOperationFailureWithMessage:(NSString *)message {
    _busy = NO;
    [_settleTimer invalidate];
    _settleTimer = nil;
    _operationToken++;

    BCVVPNStore *store = [BCVVPNStore sharedStore];
    [store refreshStatuses];
    BOOL connected = [store anyConnected];

    BCVRowView *row = [self bcv_rowForEntry:_pendingEntry];
    row.switching = NO;
    _pendingEntry = nil;

    [_tileView finishBusyWithConnected:connected success:NO];
    BCVHapticNotify(UINotificationFeedbackTypeError);
    [self bcv_showError:message];
    if (_expanded) [self bcv_syncRows];
}

#pragma mark - 展开与收起

- (BOOL)shouldBeginTransitionToExpandedContentModule {
    [self loadViewIfNeeded];
    [[BCVVPNStore sharedStore] reloadEntries];
    [self bcv_updateHeaderWithConnected:[[BCVVPNStore sharedStore] anyConnected]];
    return YES;
}

- (void)willTransitionToExpandedContentMode:(BOOL)willTransition {
    [self loadViewIfNeeded];
    _expanded = willTransition;
    _contentToken++;

    if (willTransition) {
        [[BCVVPNStore sharedStore] reloadEntries];
        if ([self.view isKindOfClass:[BCVHostView class]]) {
            ((BCVHostView *)self.view).bcv_passthroughOutsideInteractiveView = YES;
        }
        _panelView.hidden = NO;
        _panelView.alpha = 1.0;
        _tileView.alpha = 0.0;
        _tileView.userInteractionEnabled = NO;
        _tileView.accessibilityElementsHidden = YES;

        [self bcv_updateHeaderWithConnected:[[BCVVPNStore sharedStore] anyConnected]];
        [self bcv_rebuildRows];
        [self bcv_hideContentForExpansion];
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
        [self bcv_updateAncestorPanGestures];
    } else {
            [self bcv_updateAncestorPanGestures];
        if ([self.view isKindOfClass:[BCVHostView class]]) {
            ((BCVHostView *)self.view).bcv_passthroughOutsideInteractiveView = NO;
        }
        _tileView.userInteractionEnabled = YES;
        _tileView.accessibilityElementsHidden = NO;
        // 面板和磁贴交叉淡入淡出，收起过程中不会出现“空窗”或深色方块。
        [UIView animateWithDuration:0.16 delay:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            self->_panelView.alpha = 0.0;
            self->_tileView.alpha = 1.0;
        } completion:nil];
        [self bcv_animateContentOutWithCompletion:nil];
        // 面板留到收起动画结束再隐藏，避免 platter 还没缩回去就露出后面的背景。
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            BCVContentViewController *strongSelf = weakSelf;
            if (!strongSelf) return;
            if (!strongSelf->_expanded) strongSelf->_panelView.hidden = YES;
        });
    }
}

- (void)didTransitionToExpandedContentMode:(BOOL)didTransition {
    if (didTransition) {
        [self.view layoutIfNeeded];
        [self bcv_updateAncestorPanGestures];
        __weak typeof(self) weakSelf = self;
        for (NSNumber *delay in @[@0.12, @0.35, @0.8]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                BCVContentViewController *strongSelf = weakSelf;
                if (!strongSelf) return;
                if (strongSelf->_expanded) [strongSelf bcv_updateAncestorPanGestures];
            });
        }
        [self bcv_animateContentIn];
        [_scrollView flashScrollIndicators];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.28 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (self->_expanded) [self bcv_scrollToActiveRow];
        });
    } else {
        _panelView.hidden = YES;
        _panelView.alpha = 1.0;
        _tileView.alpha = 1.0;
        [self refreshCollapsedAppearance];
    }
}

- (BOOL)shouldFinishTransitionToExpandedContentModule {
    return YES;
}

- (void)bcv_hideContentForExpansion {
    _headerView.alpha = 0.0;
    _divider.alpha = 0.0;
    _footerLabel.alpha = 0.0;
    _emptyView.alpha = 0.0;
    for (BCVRowView *row in _rows) {
        row.alpha = 0.0;
        row.transform = CGAffineTransformMakeTranslation(0, 10);
    }
}

- (void)bcv_animateContentIn {
    NSUInteger token = ++_contentToken;
    _headerView.alpha = 0.0;
    _headerView.transform = CGAffineTransformMakeTranslation(0, 7);
    _divider.alpha = 0.0;
    _footerLabel.alpha = 0.0;

    [UIView animateWithDuration:0.34 delay:0.0 usingSpringWithDamping:0.9 initialSpringVelocity:0.2
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self->_headerView.alpha = 1.0;
        self->_headerView.transform = CGAffineTransformIdentity;
        self->_divider.alpha = 1.0;
    } completion:nil];

    [UIView animateWithDuration:0.3 delay:0.10 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        self->_footerLabel.alpha = 1.0;
    } completion:nil];

    _emptyView.alpha = _emptyView.hidden ? 0.0 : 1.0;

    [_rows enumerateObjectsUsingBlock:^(BCVRowView *row, NSUInteger index, BOOL *stop) {
        row.alpha = 0.0;
        row.transform = CGAffineTransformMakeTranslation(0, 10);
    }];

    [_rows enumerateObjectsUsingBlock:^(BCVRowView *row, NSUInteger index, BOOL *stop) {
        NSTimeInterval delay = 0.035 + 0.032 * index;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (token != self->_contentToken) return;
            [UIView animateWithDuration:0.34 delay:0.0 usingSpringWithDamping:0.88 initialSpringVelocity:0.3
                                options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                             animations:^{
                row.alpha = 1.0;
                row.transform = CGAffineTransformIdentity;
            } completion:nil];
        });
    }];
}

- (void)bcv_animateContentOutWithCompletion:(void (^)(void))completion {
    NSUInteger token = ++_contentToken;
    [UIView animateWithDuration:0.13 delay:0.0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        self->_headerView.alpha = 0.0;
        self->_headerView.transform = CGAffineTransformMakeTranslation(0, -3);
        self->_divider.alpha = 0.0;
        self->_footerLabel.alpha = 0.0;
        self->_emptyView.alpha = 0.0;
        for (BCVRowView *row in self->_rows) {
            row.alpha = 0.0;
        }
    } completion:^(BOOL finished) {
        if (token != self->_contentToken) return;
        if (completion) completion();
    }];
}

#pragma mark - 控制中心生命周期

- (void)controlCenterWillPresent {
    [self bcv_ccBecameVisible];
}

- (void)controlCenterDidDismiss {
    [self bcv_ccBecameHidden];
}

- (void)willResignActive {
    [self bcv_ccBecameHidden];
}

- (void)willBecomeActive {
    if (self.view.window) [self bcv_ccBecameVisible];
}

- (BOOL)_canShowWhileLocked {
    return YES;
}

@end
