#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 卡片两种形态：媒体卡（时间/电量/曲目/播放控制）与控制卡（亮度/音量）。
typedef NS_ENUM(NSInteger, PGCardMode) {
    PGCardModeMedia = 0,
    PGCardModeControls = 1,
};

/// Edge-docked media/status card. The SpringBoard host manages its position and size.
@interface PGGrabberOverlayView : UIView

/// Scales the card's internal geometry and preferred width/height (clamped to 0.65–1.60).
@property (nonatomic, assign) CGFloat cardScale;
/// Visual-effect strength, 0.0–1.0. This changes the blur view's alpha.
@property (nonatomic, assign) CGFloat blurAmount;
/// Dark tint opacity over the blur, 0.0–1.0.
@property (nonatomic, assign) CGFloat backgroundOpacity;
/// Corner radius in points at cardScale == 1.0; it scales with cardScale.
@property (nonatomic, assign) CGFloat cornerRadius;
/// 独立的卡片高度倍率（0.7–1.6），收起与展开都生效。
@property (nonatomic, assign) CGFloat cardHeightScale;
/// 保留字段（历史设置项）。
@property (nonatomic, assign) BOOL longPressControls;
/// 字体粗细（0–1）。
@property (nonatomic, assign) CGFloat fontWeight;
@property (nonatomic, assign) BOOL lyricsLookupEnabled;
/// 圆角策略：保留字段，胶囊样式已移除，恒为统一圆角。
@property (nonatomic, assign) NSInteger cornerStyle;
/// 卡片底色（用户自定义），透明度由 backgroundOpacity 控制。
@property (nonatomic, strong, nullable) UIColor *cardBackgroundColor;
/// 当前形态：媒体卡 / 控制卡。长按卡片切换。
@property (nonatomic, assign) PGCardMode cardMode;
/// 形态切换回调（用于宿主重排高度）。
@property (nonatomic, copy, nullable) void (^onModeChange)(PGCardMode mode);

/// Called when the card should be removed (close button / swipe up).
@property (nonatomic, copy, nullable) void (^onClose)(void);
@property (nonatomic, copy, nullable) void (^onLongPressStateChange)(BOOL active);
@property (nonatomic, strong, readonly) UILongPressGestureRecognizer *cardLongPressRecognizer;
/// 下拉展开 / 上推收起的拖拽手势（仅媒体卡、且只响应向下）。
@property (nonatomic, strong, readonly) UIPanGestureRecognizer *cardPanRecognizer;
/// 上滑回收手势。
@property (nonatomic, strong, readonly) UISwipeGestureRecognizer *dismissSwipeRecognizer;
@property (nonatomic, strong, readonly) UITapGestureRecognizer *interactionShieldRecognizer;
@property (nonatomic, assign) BOOL compactMode;
@property (nonatomic, assign) BOOL deferNativeGrabberDismissal;
@property (nonatomic, readonly, getter=isExpanded) BOOL expanded;
/// 手指正在拖拽展开/收起（宿主此时不要重排高度）。
@property (nonatomic, readonly, getter=isInteractiveExpansion) BOOL interactiveExpansion;
/// Called when expansion changes so the edge host can resize its window.
@property (nonatomic, copy, nullable) void (^onHeightChange)(CGFloat height);
/// 拖动过程中逐帧回调，宿主需要无动画地跟随手指改高度。
@property (nonatomic, copy, nullable) void (^onInteractiveResize)(CGFloat height);
- (void)setExpanded:(BOOL)expanded animated:(BOOL)animated;
/// Returns the compact or expanded card height for the supplied width.
- (CGFloat)heightForWidth:(CGFloat)width;
- (void)startUpdating;
- (void)stopUpdating;
- (void)refreshAppearance;

@end

NS_ASSUME_NONNULL_END
