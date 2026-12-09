#import "BCVAppearanceSettingsController.h"
#import "BCVAppearance.h"
#import "BCVTheme.h"
#import <math.h>

static float BCVSnappedScale(float value, float maximum) {
    return fminf(maximum, fmaxf(0.50f, roundf(value * 20.0f) / 20.0f));
}

static NSString *BCVPercent(float value) {
    return [NSString stringWithFormat:@"%ld%%", (long)lroundf(value * 100.0f)];
}

// 必须与 BCVTileView.m 的 BCVExternalGlyphPaths 指向同一目录，Filza 才跳得准。
static NSString * const BCVGlyphFolderPath = @"/var/mobile/Library/Preferences/com.brkr1.tweaks.betterccvpn";
static NSString * const BCVGlyphFilePath = @"/var/mobile/Library/Preferences/com.brkr1.tweaks.betterccvpn/CustomGlyph.png";

static UILabel *BCVLabel(UIFontTextStyle style, UIColor *color) {
    UILabel *label = [[UILabel alloc] init];
    label.font = [UIFont preferredFontForTextStyle:style];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = color;
    label.highlightedTextColor = color;
    label.numberOfLines = 0;
    return label;
}

static void BCVInstallStack(UITableViewCell *cell, UIStackView *stack) {
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    cell.contentView.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(10, 16, 10, 16);
    [cell.contentView addSubview:stack];
    UILayoutGuide *margins = cell.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:margins.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor]
    ]];
}

// Keep dynamic semantic UIColors, never cached resolved colors / CGColors. Some
// Preferences hosts have a legacy white UITableViewCell UIAppearance default.
// Own every state instead of relying on that proxy or UIKit's default cell fill.
@interface BCVAppearanceCell : UITableViewCell
- (void)bcv_applyTheme;
@end

@implementation BCVAppearanceCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    self = [super initWithStyle:style reuseIdentifier:identifier];
    if (self) {
        self.automaticallyUpdatesBackgroundConfiguration = NO;
        self.automaticallyUpdatesContentConfiguration = NO;
        [self bcv_applyTheme];
    }
    return self;
}
- (void)bcv_applyTheme {
    UIColor *fill = (self.selected || self.highlighted)
        ? UIColor.tertiarySystemGroupedBackgroundColor : UIColor.secondarySystemGroupedBackgroundColor;
    UIBackgroundConfiguration *background = [UIBackgroundConfiguration listGroupedCellConfiguration];
    background.backgroundColor = fill;
    background.backgroundColorTransformer = nil;
    background.visualEffect = nil;
    // 3.3 真机反馈卡片太宽：每个 cell 的背景左右各收 10pt，整张卡窄 20pt。
    // 只缩背景，分组圆角与分隔线仍由系统按 section 计算。
    background.backgroundInsets = NSDirectionalEdgeInsetsMake(0, 10, 0, 10);
    self.backgroundConfiguration = background;
    self.backgroundColor = fill;
    self.contentView.backgroundColor = fill;
    self.tintColor = UIColor.systemBlueColor;
}
- (void)updateConfigurationUsingState:(UICellConfigurationState *)state {
    [super updateConfigurationUsingState:state];
    [self bcv_applyTheme];
}
- (void)setSelected:(BOOL)selected animated:(BOOL)animated {
    [super setSelected:selected animated:animated];
    [self bcv_applyTheme];
}
- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated {
    [super setHighlighted:highlighted animated:animated];
    [self bcv_applyTheme];
}
- (void)prepareForReuse {
    [super prepareForReuse];
    [self bcv_applyTheme];
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self bcv_applyTheme];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self bcv_applyTheme];
}
@end

@interface BCVAppearanceSectionView : UITableViewHeaderFooterView
@property (nonatomic, strong) UILabel *caption;
- (void)bcv_applyTheme;
@end

@implementation BCVAppearanceSectionView
- (instancetype)initWithReuseIdentifier:(NSString *)identifier {
    self = [super initWithReuseIdentifier:identifier];
    if (!self) return nil;
    self.automaticallyUpdatesBackgroundConfiguration = NO;
    _caption = BCVLabel(UIFontTextStyleFootnote, UIColor.secondaryLabelColor);
    _caption.translatesAutoresizingMaskIntoConstraints = NO;
    self.contentView.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(7, 16, 7, 16);
    [self.contentView addSubview:_caption];
    UILayoutGuide *margins = self.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_caption.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [_caption.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [_caption.topAnchor constraintEqualToAnchor:margins.topAnchor],
        [_caption.bottomAnchor constraintEqualToAnchor:margins.bottomAnchor]
    ]];
    [self bcv_applyTheme];
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    // 多行脚注必须拿到确定宽度，否则 UITableView 首次估高会把两行文字压成一行，
    // 出现文字互相重叠（3.2 反馈里的显示 bug）。
    CGFloat width = CGRectGetWidth(self.contentView.bounds) - 32.0;
    if (width > 0) self.caption.preferredMaxLayoutWidth = width;
}
- (void)bcv_applyTheme {
    UIBackgroundConfiguration *background = [UIBackgroundConfiguration clearConfiguration];
    background.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.backgroundConfiguration = background;
    self.contentView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.caption.textColor = UIColor.secondaryLabelColor;
}
- (void)prepareForReuse { [super prepareForReuse]; [self bcv_applyTheme]; }
- (void)didMoveToWindow { [super didMoveToWindow]; [self bcv_applyTheme]; }
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self bcv_applyTheme];
}
@end

// UISlider's stock VoiceOver step depends on its range; make every input use 5%.
@interface BCVAppearanceSlider : UISlider
@property (nonatomic, copy) NSString *preferenceKey;
@end

@implementation BCVAppearanceSlider
- (void)bcv_accessibilityStep:(float)step {
    self.value = BCVSnappedScale(self.value + step, self.maximumValue);
    [self sendActionsForControlEvents:UIControlEventValueChanged];
    [self sendActionsForControlEvents:UIControlEventEditingDidEnd];
}
- (void)accessibilityIncrement { [self bcv_accessibilityStep:0.05f]; }
- (void)accessibilityDecrement { [self bcv_accessibilityStep:-0.05f]; }
@end

@interface BCVAppearanceSliderCell : BCVAppearanceCell
@property (nonatomic, strong) UIStackView *rowStack;
@property (nonatomic, strong) UILabel *heading;
@property (nonatomic, strong) UILabel *percentage;
@property (nonatomic, strong) BCVAppearanceSlider *slider;
- (void)updatePercentage;
@end

@implementation BCVAppearanceSliderCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    self = [super initWithStyle:style reuseIdentifier:identifier];
    if (!self) return nil;
    self.selectionStyle = UITableViewCellSelectionStyleNone;
    _heading = BCVLabel(UIFontTextStyleBody, UIColor.labelColor);
    _heading.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    [_heading setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_heading setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _percentage = BCVLabel(UIFontTextStyleHeadline, UIColor.systemBlueColor);
    _percentage.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleHeadline]
        scaledFontForFont:[UIFont monospacedDigitSystemFontOfSize:19 weight:UIFontWeightSemibold]];
    _percentage.textAlignment = NSTextAlignmentRight;
    [_percentage setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_percentage setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _slider = [[BCVAppearanceSlider alloc] init];
    _slider.minimumValue = 0.50f;
    _slider.tintColor = UIColor.systemBlueColor;
    _slider.accessibilityHint = @"以 5% 为一步调整。完成调整后保存。";
    [_slider setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [_slider.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [_slider.widthAnchor constraintGreaterThanOrEqualToConstant:80].active = YES;
    // 一行三件：标题 → 滑块 → 百分比，百分比贴最右。
    _rowStack = [[UIStackView alloc] initWithArrangedSubviews:@[_heading, _slider, _percentage]];
    _rowStack.axis = UILayoutConstraintAxisHorizontal;
    _rowStack.spacing = 12;
    _rowStack.alignment = UIStackViewAlignmentCenter;
    BCVInstallStack(self, _rowStack);
    self.contentView.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(10, 16, 10, 16);
    _heading.isAccessibilityElement = NO;
    _percentage.isAccessibilityElement = NO;
    self.isAccessibilityElement = NO;
    self.accessibilityElements = @[_slider];
    [self bcv_updateHeadingLayout];
    return self;
}
// 系统默认 2pt 轨道太细；用 6pt 圆角轨道图替代，滑块仍是原生 thumb 与手感。
- (UIImage *)bcv_trackImageWithColor:(UIColor *)color {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(6, 6) format:format];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        (void)context;
        [color setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, 6, 6) cornerRadius:3] fill];
    }];
    return [image resizableImageWithCapInsets:UIEdgeInsetsMake(0, 3, 0, 3)];
}
- (void)bcv_applyTheme {
    [super bcv_applyTheme];
    self.heading.textColor = UIColor.labelColor;
    self.heading.highlightedTextColor = UIColor.labelColor;
    self.percentage.textColor = UIColor.systemBlueColor;
    self.percentage.highlightedTextColor = UIColor.systemBlueColor;
    self.slider.minimumTrackTintColor = UIColor.systemBlueColor;
    self.slider.maximumTrackTintColor = UIColor.tertiarySystemFillColor;
    [self.slider setMinimumTrackImage:[self bcv_trackImageWithColor:UIColor.systemBlueColor]
                             forState:UIControlStateNormal];
    [self.slider setMaximumTrackImage:[self bcv_trackImageWithColor:UIColor.tertiarySystemFillColor]
                             forState:UIControlStateNormal];
    [self bcv_updateHeadingLayout];
}
- (void)bcv_updateHeadingLayout {
    CGFloat width = CGRectGetWidth(self.contentView.bounds);
    BOOL vertical = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory)
        || (width > 0 && width < 300);
    // 常规：标题—滑块—百分比同一行；超大字体或极窄卡片才退回三行，避免互相挤压。
    self.rowStack.axis = vertical ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    self.rowStack.alignment = vertical ? UIStackViewAlignmentFill : UIStackViewAlignmentCenter;
    self.rowStack.spacing = vertical ? 6 : 12;
}
- (void)layoutSubviews {
    [self bcv_updateHeadingLayout];
    [super layoutSubviews];
}
- (void)updatePercentage {
    self.percentage.text = BCVPercent(self.slider.value);
    self.slider.accessibilityValue = self.percentage.text;
}
@end

// A checkerboard makes even fully transparent and white colors understandable.
@interface BCVAppearanceSwatch : UIView
@property (nonatomic, strong) UIColor *color;
@end

@implementation BCVAppearanceSwatch
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.isAccessibilityElement = NO;
        self.contentMode = UIViewContentModeRedraw;
    }
    return self;
}
- (void)setColor:(UIColor *)color { _color = color; [self setNeedsDisplay]; }
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect {
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGContextSaveGState(context);
    UIBezierPath *shape = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.bounds, 0.5, 0.5) cornerRadius:8];
    [shape addClip];
    for (NSInteger y = 0; y < (NSInteger)ceil(CGRectGetHeight(self.bounds) / 4); y++) {
        for (NSInteger x = 0; x < (NSInteger)ceil(CGRectGetWidth(self.bounds) / 4); x++) {
            [[UIColor colorWithWhite:((x + y) % 2 ? 0.78 : 1.0) alpha:1] setFill];
            UIRectFill(CGRectMake(x * 4, y * 4, 4, 4));
        }
    }
    [self.color setFill];
    UIRectFillUsingBlendMode(self.bounds, kCGBlendModeNormal);
    CGContextRestoreGState(context);
    [UIColor.separatorColor setStroke];
    shape.lineWidth = 1;
    [shape stroke];
}
@end

@interface BCVAppearanceColorCell : BCVAppearanceCell
@property (nonatomic, strong) UILabel *heading;
@property (nonatomic, strong) UILabel *encodedValue;
@property (nonatomic, strong) BCVAppearanceSwatch *swatch;
@end

@implementation BCVAppearanceColorCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    self = [super initWithStyle:style reuseIdentifier:identifier];
    if (!self) return nil;
    self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.isAccessibilityElement = YES;
    _heading = BCVLabel(UIFontTextStyleBody, UIColor.labelColor);
    _encodedValue = BCVLabel(UIFontTextStyleFootnote, UIColor.secondaryLabelColor);
    _encodedValue.numberOfLines = 1;
    _encodedValue.lineBreakMode = NSLineBreakByTruncatingTail;
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[_heading, _encodedValue]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 2;
    _swatch = [[BCVAppearanceSwatch alloc] initWithFrame:CGRectZero];
    [_swatch.widthAnchor constraintEqualToConstant:30].active = YES;
    [_swatch.heightAnchor constraintEqualToConstant:30].active = YES;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[text, _swatch]];
    stack.spacing = 12;
    stack.alignment = UIStackViewAlignmentCenter;
    BCVInstallStack(self, stack);
    self.contentView.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(12, 16, 12, 16);
    return self;
}
- (void)bcv_applyTheme {
    [super bcv_applyTheme];
    self.heading.textColor = UIColor.labelColor;
    self.heading.highlightedTextColor = UIColor.labelColor;
    self.encodedValue.textColor = UIColor.secondaryLabelColor;
    self.encodedValue.highlightedTextColor = UIColor.secondaryLabelColor;
    [self.swatch setNeedsDisplay];
}
@end

// Do not expose inherited PSListController table delegate callbacks to UIKit.
// They expect private specifier-backed cells; forward only our own callbacks.
@interface BCVAppearanceSettingsController (BCVSectionText)
- (NSString *)bcv_headerTextForSection:(NSInteger)section;
- (NSString *)bcv_footerTextForSection:(NSInteger)section;
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section;
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section;
@end

@interface BCVAppearanceTableAdapter : NSObject <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, weak) BCVAppearanceSettingsController *owner;
@end

@implementation BCVAppearanceTableAdapter
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return [self.owner numberOfSectionsInTableView:tableView];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return [self.owner tableView:tableView numberOfRowsInSection:section];
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    return [self.owner tableView:tableView cellForRowAtIndexPath:path];
}
// 故意不实现 titleForHeader/Footer：一旦提供文字标题，UIKit 会在自定义页眉页脚之外
// 再画一份默认标题，3.3 真机上就是两份说明文字叠在一起。文字只由下面的 view 提供。
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return [self.owner tableView:tableView heightForHeaderInSection:section];
}
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return [self.owner tableView:tableView heightForFooterInSection:section];
}
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    BCVAppearanceSectionView *view = [tableView dequeueReusableHeaderFooterViewWithIdentifier:@"section-header"];
    view.caption.text = [self.owner bcv_headerTextForSection:section];
    view.caption.accessibilityTraits = UIAccessibilityTraitHeader;
    [view bcv_applyTheme];
    return view;
}
- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    // 页眉与页脚分开复用池，避免共享 identifier 时拿到错高度/错角色。
    BCVAppearanceSectionView *view = [tableView dequeueReusableHeaderFooterViewWithIdentifier:@"section-footer"];
    view.caption.text = [self.owner bcv_footerTextForSection:section];
    view.caption.accessibilityTraits = UIAccessibilityTraitStaticText;
    [view bcv_applyTheme];
    return view;
}
- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)path {
    if ([cell isKindOfClass:BCVAppearanceCell.class]) [(BCVAppearanceCell *)cell bcv_applyTheme];
}
- (BOOL)tableView:(UITableView *)tableView shouldHighlightRowAtIndexPath:(NSIndexPath *)path {
    return path.section == 3 || path.row != 0;
}
- (NSIndexPath *)tableView:(UITableView *)tableView willSelectRowAtIndexPath:(NSIndexPath *)path {
    return [self.owner tableView:tableView willSelectRowAtIndexPath:path];
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [self.owner tableView:tableView didSelectRowAtIndexPath:path];
}
@end

@interface BCVAppearanceSettingsController () <UIColorPickerViewControllerDelegate, UIAdaptivePresentationControllerDelegate>
@property (nonatomic, strong) UITableView *appearanceTableView;
@property (nonatomic, strong) BCVAppearanceTableAdapter *appearanceTableAdapter;
@property (nonatomic, copy) NSDictionary<NSString *, id> *appearanceValues;
@property (nonatomic, weak) BCVAppearanceSlider *activeSlider;
@property (nonatomic) BOOL refreshScheduled;
@property (nonatomic, strong) UIColorPickerViewController *activeColorPicker;
@property (nonatomic, copy) NSString *colorKey;
@property (nonatomic) BOOL colorChanged;
@property (nonatomic) BOOL writeFailurePending;
@end

@implementation BCVAppearanceSettingsController

- (void)loadView {
    // Own the UIKit table. Never touch Preferences.framework's _table/_specifiers.
    self.appearanceValues = BCVAppearanceValues();
    UITableView *table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.appearanceTableView = table;
    self.appearanceTableAdapter = [[BCVAppearanceTableAdapter alloc] init];
    self.appearanceTableAdapter.owner = self;
    table.delegate = self.appearanceTableAdapter;
    table.dataSource = self.appearanceTableAdapter;
    table.backgroundColor = UIColor.systemGroupedBackgroundColor;
    table.separatorColor = UIColor.separatorColor;
    table.tintColor = UIColor.systemBlueColor;
    table.rowHeight = UITableViewAutomaticDimension;
    table.estimatedRowHeight = 72;
    table.sectionHeaderHeight = UITableViewAutomaticDimension;
    table.estimatedSectionHeaderHeight = 30;
    table.sectionHeaderTopPadding = 0;
    table.sectionFooterHeight = UITableViewAutomaticDimension;
    table.estimatedSectionFooterHeight = 42;
    table.tableHeaderView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1, 8)];
    table.tableFooterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1, 8)];
    table.tableHeaderView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    table.tableFooterView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    [table registerClass:BCVAppearanceSliderCell.class forCellReuseIdentifier:@"scale"];
    [table registerClass:BCVAppearanceColorCell.class forCellReuseIdentifier:@"color"];
    [table registerClass:BCVAppearanceCell.class forCellReuseIdentifier:@"action"];
    [table registerClass:BCVAppearanceSectionView.class forHeaderFooterViewReuseIdentifier:@"section-header"];
    [table registerClass:BCVAppearanceSectionView.class forHeaderFooterViewReuseIdentifier:@"section-footer"];
    self.view = table;
    [self bcv_connectOwnTable];
}

- (void)bcv_connectOwnTable {
    // Some Preferences versions reconfigure the table during their lifecycle.
    self.appearanceTableView.delegate = self.appearanceTableAdapter;
    self.appearanceTableView.dataSource = self.appearanceTableAdapter;
    [self bcv_applyTableTheme];
}

- (void)bcv_applyTableTheme {
    UITableView *table = self.appearanceTableView;
    table.backgroundView = nil;
    table.backgroundColor = UIColor.systemGroupedBackgroundColor;
    table.separatorColor = UIColor.separatorColor;
    table.tintColor = UIColor.systemBlueColor;
    table.tableHeaderView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    table.tableFooterView.backgroundColor = UIColor.systemGroupedBackgroundColor;
    for (UITableViewCell *cell in table.visibleCells) {
        if ([cell isKindOfClass:BCVAppearanceCell.class]) [(BCVAppearanceCell *)cell bcv_applyTheme];
    }
    for (NSInteger section = 0; section < table.numberOfSections; section++) {
        BCVAppearanceSectionView *header = (BCVAppearanceSectionView *)[table headerViewForSection:section];
        BCVAppearanceSectionView *footer = (BCVAppearanceSectionView *)[table footerViewForSection:section];
        if ([header isKindOfClass:BCVAppearanceSectionView.class]) [header bcv_applyTheme];
        if ([footer isKindOfClass:BCVAppearanceSectionView.class]) [footer bcv_applyTheme];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (!self.isViewLoaded) return;
    [self bcv_applyTableTheme];
    // Dynamic Type also updates row heights; do not interrupt an active drag.
    if (![previousTraitCollection.preferredContentSizeCategory isEqualToString:self.traitCollection.preferredContentSizeCategory]) {
        [self bcv_scheduleRefresh];
    }
}

// Public aliases accommodate PSListController lifecycle calls without private ivars.
- (UITableView *)table {
    if (!self.appearanceTableView) [self loadViewIfNeeded];
    return self.appearanceTableView;
}
- (UITableView *)tableView {
    if (!self.appearanceTableView) [self loadViewIfNeeded];
    return self.appearanceTableView;
}
- (NSMutableArray *)specifiers { return [NSMutableArray array]; }
- (void)reloadSpecifiers { [self bcv_scheduleRefresh]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    [self bcv_connectOwnTable];
    self.title = @"VPN 外观";
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(bcv_appearanceChanged:)
                   name:BCVAppearanceDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(bcv_becameActive:)
                   name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(bcv_willResignActive:)
                   name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(bcv_appearanceChanged:)
                   name:UIContentSizeCategoryDidChangeNotification object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self bcv_connectOwnTable];
    // Re-read the shared domain, including changes made while Settings was away.
    BCVAppearanceReload();
    [self bcv_scheduleRefresh];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self bcv_connectOwnTable];
    [self bcv_showPendingWriteFailure];
}

- (void)viewWillDisappear:(BOOL)animated {
    // A navigation/app interruption can end a drag without a normal touch-up.
    if (self.activeSlider) [self bcv_sliderEnded:self.activeSlider];
    [super viewWillDisappear:animated];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    _appearanceTableView.delegate = nil;
    _appearanceTableView.dataSource = nil;
    _activeColorPicker.delegate = nil;
    _activeColorPicker.presentationController.delegate = nil;
}

- (void)bcv_becameActive:(NSNotification *)notification {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf bcv_connectOwnTable];
        BCVAppearanceReload();
        [weakSelf bcv_scheduleRefresh];
        [weakSelf bcv_showPendingWriteFailure];
    });
}

- (void)bcv_willResignActive:(NSNotification *)notification {
    if (self.activeSlider) [self bcv_sliderEnded:self.activeSlider];
}

- (void)bcv_appearanceChanged:(NSNotification *)notification {
    // The appearance layer already reloaded when delivering this notification.
    [self bcv_scheduleRefresh];
}

- (BOOL)bcv_isTracking {
    if (self.activeSlider) return YES;
    for (UITableViewCell *cell in self.appearanceTableView.visibleCells) {
        if ([cell isKindOfClass:BCVAppearanceSliderCell.class] &&
            ((BCVAppearanceSliderCell *)cell).slider.isTracking) return YES;
    }
    return NO;
}

- (void)bcv_scheduleRefresh {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf bcv_scheduleRefresh]; });
        return;
    }
    if (self.refreshScheduled) return;
    self.refreshScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (!self) return;
        self.refreshScheduled = NO;
        if (!self.isViewLoaded || [self bcv_isTracking]) return;
        self.appearanceValues = BCVAppearanceValues();
        [self.appearanceTableView reloadData];
    });
    // If tracking deferred this refresh, the touch-end/cancel handler retries it.
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 4; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (section == 0 || section == 3) ? 3 : 2;
}
- (NSString *)bcv_headerTextForSection:(NSInteger)section {
    switch (section) {
        case 0: return @"图标主体";
        case 1: return @"彗星";
        case 2: return @"成功涟漪";
        default: return @"素材与重置";
    }
}
- (NSString *)bcv_footerTextForSection:(NSInteger)section {
    switch (section) {
        case 0: return @"矢量地球与透明 PNG 共用这一套大小和颜色：有有效 CustomGlyph.png 时显示 PNG，否则显示矢量地球。大小 50%–150%，每步 5%。";
        case 1: return @"大小 50%–200%，每步 5%，松手后保存。默认保留多层配色，色块仅作高光参考。";
        case 2: return @"仅调整成功涟漪的大小与颜色；不改变时长，仍遵循“减少动态效果”。";
        default: return @"重置全部 10 项：4 项大小与 6 项颜色。不删除素材，不连接或断开 VPN。";
    }
}

// 图标主体把矢量与 PNG 合并成一套界面：显示一行的值，写入时两个底层键同时更新，
// 模块端无需改动，旧版本分别调过的值也能无损带入。
- (NSArray<NSString *> *)bcv_keysForStoredKey:(NSString *)key {
    if ([key isEqualToString:BCVVectorSizeKey]) return @[BCVVectorSizeKey, BCVGlyphSizeKey];
    if ([key isEqualToString:BCVVectorOnColorKey]) return @[BCVVectorOnColorKey, BCVGlyphOnColorKey];
    if ([key isEqualToString:BCVVectorOffColorKey]) return @[BCVVectorOffColorKey, BCVGlyphOffColorKey];
    return key ? @[key] : @[];
}

// 合并后的显示值：非默认的一侧优先（说明用户调过它），两侧都默认则显示默认。
- (id)bcv_iconDisplayValueForRow:(NSInteger)row {
    if (row == 0) {
        double vector = [self.appearanceValues[BCVVectorSizeKey] doubleValue];
        double glyph = [self.appearanceValues[BCVGlyphSizeKey] doubleValue];
        BOOL vectorDefault = fabs(vector - 1.0) < 0.0001;
        BOOL glyphDefault = fabs(glyph - 1.0) < 0.0001;
        return (glyphDefault && !vectorDefault) ? @(vector) : @(glyph);
    }
    NSString *vectorKey = row == 1 ? BCVVectorOnColorKey : BCVVectorOffColorKey;
    NSString *glyphKey = row == 1 ? BCVGlyphOnColorKey : BCVGlyphOffColorKey;
    id glyph = self.appearanceValues[glyphKey];
    return [glyph isEqualToString:@"default"] ? self.appearanceValues[vectorKey] : glyph;
}

- (NSString *)bcv_keyForIndexPath:(NSIndexPath *)path {
    if (path.section == 0) {
        if (path.row == 0) return BCVVectorSizeKey;
        return path.row == 1 ? BCVVectorOnColorKey : BCVVectorOffColorKey;
    }
    if (path.section == 1) return path.row == 0 ? BCVCometSizeKey : BCVCometColorKey;
    if (path.section == 2) return path.row == 0 ? BCVRippleSizeKey : BCVRippleColorKey;
    return nil;
}

// 显式计算页眉/页脚高度：3.2 里多行说明被 UITableView 首次估高压成一行，文字上下重叠。
// insetGrouped 卡片左右各约 20pt + 内部 16pt 边距，这里再保守多扣一些，宁可留白不压字。
- (CGFloat)bcv_captionHeightForText:(NSString *)text inTable:(UITableView *)tableView {
    if (text.length == 0) return 0.01;
    CGFloat width = CGRectGetWidth(tableView.bounds);
    if (width <= 0) width = CGRectGetWidth(UIScreen.mainScreen.bounds);
    CGFloat maxWidth = MAX(120.0, width - 80.0);
    UIFont *font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
    paragraph.lineBreakMode = NSLineBreakByWordWrapping;
    CGRect rect = [text boundingRectWithSize:CGSizeMake(maxWidth, CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
        attributes:@{NSFontAttributeName: font, NSParagraphStyleAttributeName: paragraph}
        context:nil];
    return ceil(CGRectGetHeight(rect)) + 18.0;
}
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return [self bcv_captionHeightForText:[self bcv_headerTextForSection:section] inTable:tableView];
}
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return [self bcv_captionHeightForText:[self bcv_footerTextForSection:section] inTable:tableView];
}

- (NSString *)bcv_titleForColorKey:(NSString *)key {
    if ([key isEqualToString:BCVGlyphOnColorKey] || [key isEqualToString:BCVVectorOnColorKey]) return @"已连接颜色";
    if ([key isEqualToString:BCVGlyphOffColorKey] || [key isEqualToString:BCVVectorOffColorKey]) return @"未连接颜色";
    return [key isEqualToString:BCVCometColorKey] ? @"彗星颜色" : @"涟漪颜色";
}

- (UIColor *)bcv_defaultColorForKey:(NSString *)key {
    if ([key isEqualToString:BCVGlyphOnColorKey] || [key isEqualToString:BCVVectorOnColorKey]) return [UIColor colorWithRed:0.04 green:0.40 blue:0.98 alpha:1];
    if ([key isEqualToString:BCVGlyphOffColorKey] || [key isEqualToString:BCVVectorOffColorKey]) return [UIColor colorWithWhite:1 alpha:0.95];
    return BCVAccentBrightColor();
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    if (path.section == 3) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"action" forIndexPath:path];
        BOOL reset = path.row == 2;
        UIColor *tint = reset ? UIColor.systemRedColor : UIColor.systemBlueColor;
        NSArray<NSString *> *titles = @[@"打开素材文件夹", @"PNG 安装与使用说明", @"恢复默认外观…"];
        NSArray<NSString *> *icons = @[@"folder", @"info.circle", @"arrow.counterclockwise"];
        UIListContentConfiguration *content = [UIListContentConfiguration cellConfiguration];
        content.text = titles[path.row];
        content.textProperties.color = tint;
        content.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        content.textProperties.adjustsFontForContentSizeCategory = YES;
        content.textProperties.numberOfLines = 0;
        content.image = [UIImage systemImageNamed:icons[path.row]];
        content.imageProperties.tintColor = tint;
        cell.contentConfiguration = content;
        cell.accessoryType = reset ? UITableViewCellAccessoryNone : UITableViewCellAccessoryDisclosureIndicator;
        cell.accessibilityTraits = UIAccessibilityTraitButton;
        if (path.row == 0) {
            cell.accessibilityHint = @"用 Filza 打开 CustomGlyph.png 所在的素材文件夹。";
        } else if (path.row == 1) {
            cell.accessibilityHint = @"查看素材路径、透明度和加载规则。";
        } else {
            cell.accessibilityHint = @"需要确认。不会删除素材或更改连接状态。";
        }
        [(BCVAppearanceCell *)cell bcv_applyTheme];
        return cell;
    }
    NSString *key = [self bcv_keyForIndexPath:path];
    if (path.row == 0) {
        BCVAppearanceSliderCell *cell = [tableView dequeueReusableCellWithIdentifier:@"scale" forIndexPath:path];
        NSArray<NSString *> *titles = @[@"主体大小", @"彗星大小", @"涟漪大小"];
        cell.heading.text = titles[path.section];
        cell.slider.preferenceKey = key;
        cell.slider.maximumValue = path.section == 0 ? 1.50f : 2.00f;
        cell.slider.value = path.section == 0
            ? [[self bcv_iconDisplayValueForRow:0] doubleValue]
            : [self.appearanceValues[key] floatValue];
        cell.slider.accessibilityLabel = cell.heading.text;
        [cell updatePercentage];
        [cell.slider removeTarget:self action:NULL forControlEvents:UIControlEventAllEvents];
        [cell.slider addTarget:self action:@selector(bcv_sliderBegan:) forControlEvents:UIControlEventTouchDown];
        [cell.slider addTarget:self action:@selector(bcv_sliderChanged:) forControlEvents:UIControlEventValueChanged];
        [cell.slider addTarget:self action:@selector(bcv_sliderEnded:)
              forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventEditingDidEnd];
        return cell;
    }
    BCVAppearanceColorCell *cell = [tableView dequeueReusableCellWithIdentifier:@"color" forIndexPath:path];
    NSString *encoded = path.section == 0
        ? [self bcv_iconDisplayValueForRow:path.row]
        : self.appearanceValues[key];
    BOOL isDefault = [encoded isEqualToString:@"default"];
    UIColor *color = BCVAppearanceColor(encoded, [self bcv_defaultColorForKey:key]);
    cell.heading.text = [self bcv_titleForColorKey:key];
    cell.encodedValue.text = isDefault
        ? [NSString stringWithFormat:@"默认 · %@", BCVAppearanceHexFromColor(color)] : encoded;
    cell.swatch.color = color;
    cell.accessibilityLabel = cell.heading.text;
    cell.accessibilityValue = cell.encodedValue.text;
    cell.accessibilityHint = @"选择颜色、透明度，或单独恢复默认颜色。";
    return cell;
}

- (void)bcv_sliderBegan:(BCVAppearanceSlider *)slider { self.activeSlider = slider; }

- (void)bcv_sliderChanged:(BCVAppearanceSlider *)slider {
    slider.value = BCVSnappedScale(slider.value, slider.maximumValue);
    for (UITableViewCell *cell in self.appearanceTableView.visibleCells) {
        if ([cell isKindOfClass:BCVAppearanceSliderCell.class] &&
            ((BCVAppearanceSliderCell *)cell).slider == slider) {
            [(BCVAppearanceSliderCell *)cell updatePercentage];
            break;
        }
    }
    // Deliberately no disk write or notification during a drag.
}

- (void)bcv_sliderEnded:(BCVAppearanceSlider *)slider {
    [self bcv_sliderChanged:slider];
    self.activeSlider = nil;
    [self bcv_commitValue:@(slider.value) forKey:slider.preferenceKey];
    [self bcv_scheduleRefresh];
}

- (void)bcv_commitValue:(id)value forKey:(NSString *)key {
    NSArray<NSString *> *keys = [self bcv_keysForStoredKey:key];
    if (keys.count == 0) return;
    NSMutableDictionary<NSString *, id> *changes = [NSMutableDictionary dictionary];
    BOOL needed = NO;
    for (NSString *storedKey in keys) {
        changes[storedKey] = value;
        if (![BCVAppearanceValues()[storedKey] isEqual:value]) needed = YES;
    }
    // 图标主体一次写入矢量与 PNG 两个键，避免只改到一半或连续两次刷新。
    if (needed && !BCVAppearanceSetValues(changes)) [self bcv_recordWriteFailure];
    [self bcv_scheduleRefresh];
}

- (void)bcv_recordWriteFailure {
    // Rollback is best-effort. Display current CFPreferences values, not verified disk contents.
    BCVAppearanceReload();
    self.writeFailurePending = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf bcv_showPendingWriteFailure];
    });
}

- (void)bcv_showPendingWriteFailure {
    if (!self.writeFailurePending || !self.isViewLoaded || !self.view.window) return;
    UIViewController *presented = self.presentedViewController;
    if (presented) {
        if (presented.isBeingDismissed && presented.transitionCoordinator) {
            __weak typeof(self) weakSelf = self;
            [presented.transitionCoordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
                (void)context;
                [weakSelf bcv_showPendingWriteFailure];
            }];
        }
        return;
    }
    self.writeFailurePending = NO;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"未能保存外观设置"
        message:@"保存失败，已尝试恢复原值，但无法确认设置是否已写入磁盘。页面显示的是当前可用值，不代表已成功保存。请确认偏好目录可写后重试；无需切换 VPN。"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (NSIndexPath *)tableView:(UITableView *)tableView willSelectRowAtIndexPath:(NSIndexPath *)path {
    return path.row == 0 && path.section != 3 ? nil : path;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES];
    if (path.section == 3) {
        if (path.row == 0) [self bcv_openGlyphFolder];
        else if (path.row == 1) [self bcv_showPNGHelp];
        else [self bcv_confirmReset];
        return;
    }
    if (path.row == 0 || self.presentedViewController) return;
    NSString *key = [self bcv_keyForIndexPath:path];
    UIAlertController *menu = [UIAlertController alertControllerWithTitle:[self bcv_titleForColorKey:key]
        message:@"支持透明度。完成或关闭颜色面板后保存；“默认”保留模块原有配色。"
        preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [menu addAction:[UIAlertAction actionWithTitle:@"选择颜色…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        [weakSelf dismissViewControllerAnimated:YES completion:^{ [weakSelf bcv_presentColorPickerForKey:key]; }];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"使用默认颜色" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        [weakSelf dismissViewControllerAnimated:YES completion:^{ [weakSelf bcv_commitValue:@"default" forKey:key]; }];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    // Required for action sheets in iPad / narrow multitasking presentations.
    UIPopoverPresentationController *popover = menu.popoverPresentationController;
    popover.sourceView = tableView;
    popover.sourceRect = [tableView rectForRowAtIndexPath:path];
    [self presentViewController:menu animated:YES completion:nil];
}

- (void)bcv_presentColorPickerForKey:(NSString *)key {
    if (self.presentedViewController || !self.view.window) return;
    UIColorPickerViewController *picker = [[UIColorPickerViewController alloc] init];
    picker.title = [self bcv_titleForColorKey:key];
    picker.supportsAlpha = YES;
    picker.selectedColor = BCVAppearanceColor(BCVAppearanceValues()[key], [self bcv_defaultColorForKey:key]);
    picker.modalPresentationStyle = UIModalPresentationPageSheet;
    self.colorKey = key;
    self.colorChanged = NO;
    self.activeColorPicker = picker;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
    picker.presentationController.delegate = self;
}

- (void)colorPickerViewController:(UIColorPickerViewController *)viewController
                  didSelectColor:(UIColor *)color continuously:(BOOL)continuously {
    if (viewController == self.activeColorPicker) self.colorChanged = YES;
    // Staged by UIKit. Save once on close, not for every spectrum/alpha update.
}

- (void)bcv_finishColorPicker:(UIColorPickerViewController *)picker {
    if (picker != self.activeColorPicker) return;
    NSString *key = self.colorKey;
    BOOL changed = self.colorChanged;
    NSString *encoded = BCVAppearanceHexFromColor(picker.selectedColor);
    picker.delegate = nil;
    self.activeColorPicker = nil;
    self.colorKey = nil;
    self.colorChanged = NO;
    if (changed && key) [self bcv_commitValue:encoded forKey:key];
    else [self bcv_scheduleRefresh];
}

- (void)colorPickerViewControllerDidFinish:(UIColorPickerViewController *)viewController {
    // UIKit dismisses its close-button presentation automatically.
    [self bcv_finishColorPicker:viewController];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    if (presentationController.presentedViewController == self.activeColorPicker) {
        [self bcv_finishColorPicker:self.activeColorPicker];
    }
    [self bcv_showPendingWriteFailure];
}

// 隐根（RootHide）的 bundle 在 /var/containers/Bundle/Application/.jbroot-XXXX/...
// 后缀每次重启都变。运行中的 NSBundle 就指向当前真实位置，直接取它，
// 无根会自动是 /var/jb/...、有根是 /Library/...，不需要猜 jbroot 后缀。
- (NSString *)bcv_glyphFolderPath {
    NSString *path = [NSBundle bundleForClass:[BCVAppearanceSettingsController class]].bundlePath;
    if (path.length && [path.lastPathComponent isEqualToString:@"BetterCCVPN.bundle"]) return path;
    return BCVGlyphFolderPath;
}

- (void)bcv_openGlyphFolder {
    if (self.presentedViewController) return;
    NSString *folder = [self bcv_glyphFolderPath];
    // 数据目录可能还没建过；bundle 目录一定存在，按需创建即可。
    if (![NSFileManager.defaultManager fileExistsAtPath:folder]) {
        [NSFileManager.defaultManager createDirectoryAtPath:folder
                               withIntermediateDirectories:YES attributes:nil error:nil];
    }
    UIApplication *application = UIApplication.sharedApplication;
    NSURL *viewURL = [NSURL URLWithString:[@"filza://view" stringByAppendingString:folder]];
    NSURL *fallbackURL = [NSURL URLWithString:[@"filza://" stringByAppendingString:folder]];
    if (!viewURL) { [self bcv_showFilzaMissing:folder]; return; }
    // iPad 分屏 / Slide Over 打开 Filza 时，设置页仍留在前台，openURL 的 completion
    // 也可能返回 NO，但 Filza 其实已经打开了。canOpenURL 为 YES 就说明 Filza 已安装，
    // 此时一律静默，绝不弹「未检测到」。
    BOOL installed = [application canOpenURL:viewURL];
    __weak typeof(self) weakSelf = self;
    [application openURL:viewURL options:@{} completionHandler:^(BOOL success) {
        if (success || installed) return;
        if (!fallbackURL) {
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf bcv_showFilzaMissing:folder]; });
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [UIApplication.sharedApplication openURL:fallbackURL options:@{} completionHandler:^(BOOL fallbackSuccess) {
                if (fallbackSuccess) return;
                dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf bcv_showFilzaMissing:folder]; });
            }];
        });
    }];
}

- (void)bcv_showFilzaMissing:(NSString *)folder {
    if (self.presentedViewController) return;
    NSString *message = [NSString stringWithFormat:@"无法自动打开 Filza。若已安装，请在 Filza 里手动进入下面目录；也可以复制路径后粘贴到 Filza 地址栏。\n\n当前素材目录：\n%@", folder];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"打开素材文件夹"
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"复制路径" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        UIPasteboard.generalPasteboard.string = folder;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)bcv_showPNGHelp {
    if (self.presentedViewController) return;
    NSString *folder = [self bcv_glyphFolderPath];
    NSString *message = [NSString stringWithFormat:@"图标主体优先使用 CustomGlyph.png，没有有效 PNG 时显示矢量地球；两者共用同一套大小与颜色。\n\nPNG 只取透明轮廓，忽略原图 RGB。两个位置都可用：\n\n1）模块目录（「打开素材文件夹」直达；隐根下路径随重启变化）：\n%@/CustomGlyph.png\n\n2）偏好目录（路径固定，推荐长期使用）：\n%@\n\n替换后关闭再打开控制中心。本页不导入或删除素材，不执行 VPN 操作。", folder, BCVGlyphFilePath];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"PNG 安装与使用说明"
        message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"复制模块路径" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        UIPasteboard.generalPasteboard.string = folder;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)bcv_confirmReset {
    if (self.presentedViewController) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"恢复默认外观？"
        message:@"恢复全部 10 项外观设置：图标主体（矢量与 PNG 共用）、彗星与涟漪的 4 项大小恢复 100%，6 项颜色恢复默认。不会删除素材，也不会连接或断开 VPN。"
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"恢复默认" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        (void)action;
        [weakSelf dismissViewControllerAnimated:YES completion:^{
            typeof(self) self = weakSelf;
            if (!self) return;
            if (!BCVAppearanceReset()) [self bcv_recordWriteFailure];
            [self bcv_scheduleRefresh];
        }];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end
