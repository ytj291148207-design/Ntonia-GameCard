#import "BetterCCVPNContentViewController.h"
#import "VPNStore.h"
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>

extern "C" CGFloat CCUIExpandedModuleContinuousCornerRadius(void);

static const CGFloat kRowHeight = 44.0;
static const CGFloat kExpandedPadding = 12.0;
static const CGFloat kTitleHeight = 28.0;

static const void *kBCVRowEntryKey = &kBCVRowEntryKey;

// Keep native UIScrollView touch handling and inertia. The list's pan asks an
// ancestor Control Center pan to fail only when there is content in the drag
// direction; at edges it declines so Control Center can dismiss the module.
@interface BCVPNRowsScrollView : UIScrollView <UIGestureRecognizerDelegate>
@end

@implementation BCVPNRowsScrollView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) self.panGestureRecognizer.delegate = self;
    return self;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer != self.panGestureRecognizer) return YES;
    [self layoutIfNeeded];
    CGPoint velocity = [(UIPanGestureRecognizer *)gestureRecognizer velocityInView:self];
    CGFloat maxOffset = MAX(0.0, self.contentSize.height - self.bounds.size.height);
    BOOL vertical = fabs(velocity.y) > fabs(velocity.x) * 1.15 && fabs(velocity.y) > 12.0;
    BOOL atTopPullingDown = self.contentOffset.y <= 0.5 && velocity.y > 0.0;
    BOOL atBottomPullingUp = self.contentOffset.y >= maxOffset - 0.5 && velocity.y < 0.0;
    return vertical && maxOffset > 1.0 && !atTopPullingDown && !atBottomPullingUp;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRequireFailureOfGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    if (gestureRecognizer != self.panGestureRecognizer ||
        ![otherGestureRecognizer isKindOfClass:[UIPanGestureRecognizer class]]) return NO;
    for (UIView *ancestor = self.superview; ancestor; ancestor = ancestor.superview) {
        if (otherGestureRecognizer.view == ancestor) {
            CGPoint velocity = [self.panGestureRecognizer velocityInView:self];
            CGFloat maxOffset = MAX(0.0, self.contentSize.height - self.bounds.size.height);
            BOOL vertical = fabs(velocity.y) > fabs(velocity.x) * 1.15 && fabs(velocity.y) > 12.0;
            BOOL atTopPullingDown = self.contentOffset.y <= 0.5 && velocity.y > 0.0;
            BOOL atBottomPullingUp = self.contentOffset.y >= maxOffset - 0.5 && velocity.y < 0.0;
            // Outer CC pan must wait for the child scroll pan if the list can move.
            return vertical && maxOffset > 1.0 && !atTopPullingDown && !atBottomPullingUp;
        }
    }
    return NO;
}
@end

@interface BetterCCVPNContentViewController ()
@property (nonatomic, strong) UIView *tileBackgroundView;
@property (nonatomic, strong) UIImageView *glyphView;
@property (nonatomic, strong) UIImageView *orbitTrackView;
@property (nonatomic, strong) UIImageView *orbitArrowView;
@property (nonatomic, strong) NSTimer *vpnStatusTimer;
@property (nonatomic, strong) NSHashTable<UIGestureRecognizer *> *deferredAncestorPanRecognizers;
@property (nonatomic, copy) NSString *lastVPNStateSignature;
@property (nonatomic, assign) BOOL hasRenderedVPNState;
@property (nonatomic, assign) BOOL lastRenderedVPNActive;
@property (nonatomic, assign) BOOL controlCenterVisible;
@property (nonatomic, strong) UIView *expandedContainer;
@property (nonatomic, strong) UILabel *expandedTitleLabel;
@property (nonatomic, strong) UIScrollView *rowsScrollView;
@property (nonatomic, strong) UIStackView *rowStack;
@property (nonatomic, assign) BOOL expanded;
@end

@implementation BetterCCVPNContentViewController

@synthesize preferredExpandedContentHeight = _preferredExpandedContentHeight;
@synthesize preferredExpandedContentWidth = _preferredExpandedContentWidth;
@synthesize providesOwnPlatter = _providesOwnPlatter;

- (BOOL)providesOwnPlatter { return _providesOwnPlatter; }

- (void)dealloc {
    [self.vpnStatusTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)loadView {
    self.view = [[UIView alloc] init];
    self.view.backgroundColor = [UIColor whiteColor];

    _providesOwnPlatter = YES;
    CGFloat screenWidth = [UIScreen mainScreen].bounds.size.width;
    _preferredExpandedContentWidth = screenWidth;
    _preferredExpandedContentHeight = kTitleHeight + kRowHeight + kExpandedPadding * 2;

    [self bcv_buildCollapsedContent];
    [self bcv_buildExpandedContent];
    self.expandedContainer.alpha = 0.0;
}

- (void)bcv_buildCollapsedContent {
    self.tileBackgroundView = [[UIView alloc] init];
    self.tileBackgroundView.translatesAutoresizingMaskIntoConstraints = NO;
    self.tileBackgroundView.layer.cornerRadius = 16;
    self.tileBackgroundView.layer.cornerCurve = kCACornerCurveContinuous;
    self.tileBackgroundView.backgroundColor = [UIColor whiteColor];
    [self.view addSubview: self.tileBackgroundView];

    NSBundle *bundle = [NSBundle bundleForClass:[self class]];
    UIImage *globe = [UIImage imageNamed:@"GlobeGlyph" inBundle:bundle compatibleWithTraitCollection:nil] ?: [UIImage imageNamed:@"Icon" inBundle:bundle compatibleWithTraitCollection:nil];
    self.glyphView = [[UIImageView alloc] initWithImage:[globe imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]];
    self.glyphView.translatesAutoresizingMaskIntoConstraints = NO;
    self.glyphView.contentMode = UIViewContentModeScaleAspectFit;
    [self.tileBackgroundView addSubview:self.glyphView];

    UIImage *track = [UIImage imageNamed:@"OrbitTrack" inBundle:bundle compatibleWithTraitCollection:nil];
    if (track) {
        self.orbitTrackView = [[UIImageView alloc] initWithImage:[track imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]];
        self.orbitTrackView.translatesAutoresizingMaskIntoConstraints = NO;
        self.orbitTrackView.contentMode = UIViewContentModeScaleAspectFit;
        self.orbitTrackView.userInteractionEnabled = NO;
        [self.tileBackgroundView addSubview:self.orbitTrackView];
    }
    UIImage *orbit = [UIImage imageNamed:@"OrbitArrow" inBundle:bundle compatibleWithTraitCollection:nil];
    if (orbit) {
        self.orbitArrowView = [[UIImageView alloc] initWithImage:[orbit imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]];
        self.orbitArrowView.translatesAutoresizingMaskIntoConstraints = NO;
        self.orbitArrowView.contentMode = UIViewContentModeScaleAspectFit;
        self.orbitArrowView.userInteractionEnabled = NO;
        [self.tileBackgroundView addSubview:self.orbitArrowView];
    }

    [NSLayoutConstraint activateConstraints: @[
        [self.tileBackgroundView.leadingAnchor constraintEqualToAnchor: self.view.leadingAnchor],
        [self.tileBackgroundView.trailingAnchor constraintEqualToAnchor: self.view.trailingAnchor],
        [self.tileBackgroundView.topAnchor constraintEqualToAnchor: self.view.topAnchor],
        [self.tileBackgroundView.bottomAnchor constraintEqualToAnchor: self.view.bottomAnchor],

        [self.glyphView.centerXAnchor constraintEqualToAnchor: self.tileBackgroundView.centerXAnchor],
        [self.glyphView.centerYAnchor constraintEqualToAnchor: self.tileBackgroundView.centerYAnchor],
        [self.glyphView.widthAnchor constraintEqualToConstant: 42],
        [self.glyphView.heightAnchor constraintEqualToConstant: 42],
    ]];
    if (self.orbitTrackView) {
        [NSLayoutConstraint activateConstraints:@[
            [self.orbitTrackView.centerXAnchor constraintEqualToAnchor:self.tileBackgroundView.centerXAnchor],
            [self.orbitTrackView.centerYAnchor constraintEqualToAnchor:self.tileBackgroundView.centerYAnchor],
            [self.orbitTrackView.widthAnchor constraintEqualToConstant:42],
            [self.orbitTrackView.heightAnchor constraintEqualToConstant:42],
        ]];
    }
    if (self.orbitArrowView) {
        [NSLayoutConstraint activateConstraints:@[
            [self.orbitArrowView.centerXAnchor constraintEqualToAnchor:self.tileBackgroundView.centerXAnchor],
            [self.orbitArrowView.centerYAnchor constraintEqualToAnchor:self.tileBackgroundView.centerYAnchor],
            [self.orbitArrowView.widthAnchor constraintEqualToConstant:40],
            [self.orbitArrowView.heightAnchor constraintEqualToConstant:40],
        ]];
    }

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget: self action: @selector(bcv_tileTapped)];
    [self.tileBackgroundView addGestureRecognizer: tap];
    self.tileBackgroundView.userInteractionEnabled = YES;
    self.glyphView.layer.zPosition = 2.0;
    self.orbitTrackView.layer.zPosition = 1.0;
    self.orbitArrowView.layer.zPosition = 3.0;

    [self refreshCollapsedAppearance];
}

- (void)bcv_buildExpandedContent {
    self.expandedContainer = [[UIView alloc] init];
    self.expandedContainer.translatesAutoresizingMaskIntoConstraints = NO;
    self.expandedContainer.backgroundColor = [UIColor colorWithWhite:0.025 alpha:1.0];
    CGFloat expandedRadius = CCUIExpandedModuleContinuousCornerRadius();
    if (expandedRadius < 1.0) expandedRadius = 28.0;
    self.expandedContainer.layer.cornerRadius = expandedRadius;
    self.expandedContainer.layer.cornerCurve = kCACornerCurveContinuous;
    self.expandedContainer.layer.borderWidth = 0.0;
    self.expandedContainer.layer.borderColor = [UIColor clearColor].CGColor;
    self.expandedContainer.clipsToBounds = YES;
    [self.view addSubview: self.expandedContainer];

    [NSLayoutConstraint activateConstraints: @[
        [self.expandedContainer.leadingAnchor constraintEqualToAnchor: self.view.leadingAnchor],
        [self.expandedContainer.trailingAnchor constraintEqualToAnchor: self.view.trailingAnchor],
        [self.expandedContainer.topAnchor constraintEqualToAnchor: self.view.topAnchor],
        [self.expandedContainer.bottomAnchor constraintEqualToAnchor: self.view.bottomAnchor],
    ]];

    self.expandedTitleLabel = [[UILabel alloc] init];
    self.expandedTitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.expandedTitleLabel.text = @"VPN切换 · 上下滑动";
    self.expandedTitleLabel.adjustsFontSizeToFitWidth = YES;
    self.expandedTitleLabel.minimumScaleFactor = 0.72;
    self.expandedTitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.expandedTitleLabel.font = [UIFont boldSystemFontOfSize: 17];
    self.expandedTitleLabel.textColor = [UIColor whiteColor];
    [self.expandedContainer addSubview: self.expandedTitleLabel];

    self.rowsScrollView = [[BCVPNRowsScrollView alloc] initWithFrame:CGRectZero];
    self.rowsScrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.rowsScrollView.alwaysBounceVertical = YES;
    self.rowsScrollView.showsVerticalScrollIndicator = YES;
    self.rowsScrollView.delaysContentTouches = NO;
    self.rowsScrollView.panGestureRecognizer.delegate = (id<UIGestureRecognizerDelegate>)self.rowsScrollView;
    self.rowsScrollView.clipsToBounds = YES;
    [self.expandedContainer addSubview: self.rowsScrollView];

    self.rowStack = [[UIStackView alloc] init];
    self.rowStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.rowStack.axis = UILayoutConstraintAxisVertical;
    self.rowStack.spacing = 4;
    [self.rowsScrollView addSubview: self.rowStack];

    [NSLayoutConstraint activateConstraints: @[
        [self.expandedTitleLabel.topAnchor constraintEqualToAnchor: self.expandedContainer.topAnchor],
        [self.expandedTitleLabel.leadingAnchor constraintEqualToAnchor: self.expandedContainer.leadingAnchor constant: kExpandedPadding],
        [self.expandedTitleLabel.trailingAnchor constraintEqualToAnchor: self.expandedContainer.trailingAnchor constant: -kExpandedPadding],
        [self.expandedTitleLabel.heightAnchor constraintEqualToConstant: kTitleHeight],

        [self.rowsScrollView.topAnchor constraintEqualToAnchor: self.expandedTitleLabel.bottomAnchor constant: 4],
        [self.rowsScrollView.leadingAnchor constraintEqualToAnchor: self.expandedContainer.leadingAnchor constant: 12.0],
        [self.rowsScrollView.trailingAnchor constraintEqualToAnchor: self.expandedContainer.trailingAnchor constant: -12.0],
        [self.rowsScrollView.bottomAnchor constraintEqualToAnchor: self.expandedContainer.bottomAnchor],

        [self.rowStack.topAnchor constraintEqualToAnchor: self.rowsScrollView.contentLayoutGuide.topAnchor],
        [self.rowStack.leadingAnchor constraintEqualToAnchor: self.rowsScrollView.contentLayoutGuide.leadingAnchor],
        [self.rowStack.trailingAnchor constraintEqualToAnchor: self.rowsScrollView.contentLayoutGuide.trailingAnchor],
        [self.rowStack.bottomAnchor constraintEqualToAnchor: self.rowsScrollView.contentLayoutGuide.bottomAnchor],
        [self.rowStack.widthAnchor constraintEqualToAnchor: self.rowsScrollView.frameLayoutGuide.widthAnchor],
    ]];
}

- (void)bcv_setVPNActiveAppearance:(BOOL)active {
    BOOL wasRendered = self.hasRenderedVPNState;
    BOOL stateChanged = wasRendered && active != self.lastRenderedVPNActive;
    self.hasRenderedVPNState = YES;
    self.lastRenderedVPNActive = active;

    // The platter stays white; the globe/orbit is dark navy off, blue on.
    UIColor *stateColor = active
        ? [UIColor colorWithRed:0.12 green:0.40 blue:0.96 alpha:1.0]
        : [UIColor colorWithRed:0.06 green:0.14 blue:0.28 alpha:1.0];
    self.tileBackgroundView.backgroundColor = [UIColor whiteColor];
    self.glyphView.tintColor = stateColor;
    self.orbitArrowView.tintColor = stateColor;
    self.orbitTrackView.tintColor = active
        ? [UIColor colorWithRed:0.14 green:0.42 blue:0.96 alpha:0.82]
        : [UIColor colorWithWhite:0.18 alpha:0.82];

    // Every actual VPN state change—connect or disconnect—gets one complete orbit.
    // Repeated status polls with an unchanged state do not restart the animation.
    if (stateChanged && self.orbitArrowView) {
        [self.orbitArrowView.layer removeAnimationForKey:@"VPNOrbitRotation"];
        self.orbitArrowView.transform = CGAffineTransformIdentity;
        CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
        spin.fromValue = @(0.0);
        spin.toValue = @(M_PI * 2.0);
        spin.duration = 0.95;
        spin.repeatCount = 1.0;
        spin.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [self.orbitArrowView.layer addAnimation:spin forKey:@"VPNOrbitRotation"];
        self.orbitArrowView.transform = CGAffineTransformIdentity;
    }
}

- (void)bcv_deferAncestorPansToList {
    if (!self.rowsScrollView) return;
    if (!self.deferredAncestorPanRecognizers) self.deferredAncestorPanRecognizers = [NSHashTable weakObjectsHashTable];
    UIGestureRecognizer *listPan = self.rowsScrollView.panGestureRecognizer;
    for (UIView *ancestor = self.rowsScrollView.superview; ancestor; ancestor = ancestor.superview) {
        for (UIGestureRecognizer *recognizer in ancestor.gestureRecognizers) {
            if (recognizer == listPan || ![recognizer isKindOfClass:[UIPanGestureRecognizer class]] ||
                [self.deferredAncestorPanRecognizers containsObject:recognizer]) continue;
            [recognizer requireGestureRecognizerToFail:listPan];
            [self.deferredAncestorPanRecognizers addObject:recognizer];
        }
    }
}

- (NSString *)bcv_liveVPNStateSignature {
    // Include every configured entry and its current state so disconnecting in
    // Settings immediately changes the signature even if selection persists.
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (BCVPNEntry *entry in [[BCVPNStore sharedStore] availableVPNs]) {
        [parts addObject:[NSString stringWithFormat:@"%lu:%@:%d:%d", (unsigned long)entry.grade, entry.serviceID, entry.connected, entry.active]];
    }
    [parts sortUsingSelector:@selector(compare:)];
    return [parts componentsJoinedByString:@"|"];
}

- (void)bcv_refreshVPNStatus:(NSTimer *)timer {
    (void)timer;
    if (!self.isViewLoaded || !self.controlCenterVisible) return;
    NSString *signature = [self bcv_liveVPNStateSignature];
    BOOL active = [[BCVPNStore sharedStore] isAnyVPNActive];
    BOOL rowsChanged = !self.lastVPNStateSignature || ![signature isEqualToString:self.lastVPNStateSignature];
    BOOL connectionChanged = !self.hasRenderedVPNState || active != self.lastRenderedVPNActive;
    self.lastVPNStateSignature = signature;
    [self bcv_setVPNActiveAppearance:active];
    BOOL stateChanged = connectionChanged || rowsChanged;
    if (self.expanded && stateChanged) {
        CGFloat oldOffset = self.rowsScrollView.contentOffset.y;
        [self bcv_rebuildExpandedRows];
        [self.view layoutIfNeeded];
        CGFloat maxOffset = MAX(0.0, self.rowsScrollView.contentSize.height - self.rowsScrollView.bounds.size.height);
        [self.rowsScrollView setContentOffset:CGPointMake(0.0, MIN(oldOffset, maxOffset)) animated:NO];
    }
}

- (void)refreshCollapsedAppearance {
    NSString *signature = [self bcv_liveVPNStateSignature];
    BOOL connected = [[BCVPNStore sharedStore] isAnyVPNActive];
    self.lastVPNStateSignature = signature;
    [self bcv_setVPNActiveAppearance:connected];
}

- (void)bcv_startVPNStatusTimer {
    if (self.vpnStatusTimer) return;
    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.75 repeats:YES block:^(NSTimer *tick) {
        [weakSelf bcv_refreshVPNStatus:tick];
    }];
    self.vpnStatusTimer = timer;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    [self bcv_refreshVPNStatus:nil];
}

- (void)bcv_stopVPNStatusTimer {
    [self.vpnStatusTimer invalidate];
    self.vpnStatusTimer = nil;
    [self.orbitArrowView.layer removeAnimationForKey:@"VPNOrbitRotation"];
}

- (void)bcv_tileTapped {
    BOOL currentlyActive = [[BCVPNStore sharedStore] isAnyVPNActive];
    [[BCVPNStore sharedStore] setAnyVPNActive:!currentlyActive];
    // Wait for the system connection state; animate only if it really changed.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self bcv_refreshVPNStatus:nil];
    });
}

- (void)bcv_rebuildExpandedRows {
    for (UIView *view in self.rowStack.arrangedSubviews) {
        [self.rowStack removeArrangedSubview: view];
        [view removeFromSuperview];
    }

    NSArray<BCVPNEntry *> *entries = [[BCVPNStore sharedStore] availableVPNs];

    if (entries.count == 0) {
        UILabel *emptyLabel = [[UILabel alloc] init];
        emptyLabel.text = [BCVPNStore sharedStore].available
            ? @"Nenhuma VPN configurada"
            : @"Não foi possível ler as VPNs";
        emptyLabel.font = [UIFont systemFontOfSize: 15];
        emptyLabel.textColor = [UIColor colorWithWhite:0.82 alpha:1.0];
        emptyLabel.numberOfLines = 0;
        emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [emptyLabel.heightAnchor constraintGreaterThanOrEqualToConstant: kRowHeight].active = YES;
        [self.rowStack addArrangedSubview: emptyLabel];
    }

    for (BCVPNEntry *entry in entries) {
        UIButton *row = [UIButton buttonWithType: UIButtonTypeSystem];
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [row.heightAnchor constraintEqualToConstant: kRowHeight].active = YES;
        row.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        row.titleLabel.font = [UIFont systemFontOfSize: 16];
        row.backgroundColor = [UIColor colorWithWhite:0.14 alpha:1.0];
        row.layer.cornerRadius = 10;
        row.layer.cornerCurve = kCACornerCurveContinuous;
        // contentEdgeInsets is deprecated but fine as long as .configuration
        // is never set on this button.
        #pragma clang diagnostic push
        #pragma clang diagnostic ignored "-Wdeprecated-declarations"
        row.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
        #pragma clang diagnostic pop

        NSString *marker = entry.connected ? @"● " : (entry.active ? @"✓ " : @"");
        NSString *title = [NSString stringWithFormat: @"%@%@", marker, entry.displayName];
        [row setTitle: title forState: UIControlStateNormal];
        UIColor *stateColor = entry.connected ? [UIColor colorWithRed:0.30 green:0.96 blue:0.55 alpha:1.0] :
            (entry.active ? [UIColor colorWithRed:0.38 green:0.72 blue:1.0 alpha:1.0] :
             [UIColor colorWithWhite:0.96 alpha:1.0]);
        [row setTitleColor:stateColor forState:UIControlStateNormal];

        objc_setAssociatedObject(row, kBCVRowEntryKey, entry, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [row addTarget: self action: @selector(bcv_rowTapped:) forControlEvents: UIControlEventTouchUpInside];

        [self.rowStack addArrangedSubview: row];
    }
}

- (void)bcv_rowTapped:(UIButton *)sender {
    BCVPNEntry *entry = objc_getAssociatedObject(sender, kBCVRowEntryKey);
    if (!entry) return;
    [[BCVPNStore sharedStore] activateEntry:entry];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self bcv_refreshVPNStatus:nil];
    });
}

#pragma mark - CCUIContentModuleContentViewController

- (BOOL)shouldBeginTransitionToExpandedContentModule {
    // Row count has to be fresh before returning, since CC reads
    // preferredExpandedContentHeight right after this to size the panel.
    NSArray<BCVPNEntry *> *entries = [[BCVPNStore sharedStore] availableVPNs];
    NSInteger rowCount = MAX((NSInteger) entries.count, 1);
    _preferredExpandedContentHeight = MIN(
        kTitleHeight + (rowCount * (kRowHeight + 4)) + kExpandedPadding * 2,
        MAX(0.0, [UIScreen mainScreen].bounds.size.height - 220.0));
    return YES;
}

- (void)willTransitionToExpandedContentMode:(BOOL)willTransition {
    self.expanded = willTransition;

    if (willTransition) {
        [self bcv_rebuildExpandedRows];
        [self.rowsScrollView setContentOffset:CGPointZero animated:NO];
    } else {
        [self.rowsScrollView setContentOffset:CGPointZero animated:NO];
    }

    [UIView animateWithDuration: 0.2 animations: ^{
        self.tileBackgroundView.alpha = willTransition ? 0.0 : 1.0;
        self.expandedContainer.alpha = willTransition ? 1.0 : 0.0;
    }];
}

- (void)didTransitionToExpandedContentMode:(BOOL)didTransition {
    if (didTransition) {
        [self.view layoutIfNeeded];
        [self.rowsScrollView layoutIfNeeded];
        [self bcv_deferAncestorPansToList];
        [self.rowsScrollView flashScrollIndicators];
    } else {
        [self refreshCollapsedAppearance];
    }
}

- (BOOL)shouldFinishTransitionToExpandedContentModule {
    return YES;
}

// canDismissPresentedContent / dismissPresentedContentAnimated:completion:
// deliberately not implemented - calling their untyped completion block
// crashed the device once. willTransitionToExpandedContentMode: is enough.

- (void)controlCenterWillPresent {
    self.controlCenterVisible = YES;
    [self refreshCollapsedAppearance];
    [self bcv_startVPNStatusTimer];
}

- (void)controlCenterDidDismiss {
    self.controlCenterVisible = NO;
    [self bcv_stopVPNStatusTimer];
}

- (BOOL)_canShowWhileLocked {
    return YES;
}

@end
