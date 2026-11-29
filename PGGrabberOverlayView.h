#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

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
/// 独立的展开态卡片高度倍率（0.7–1.6）。
@property (nonatomic, assign) CGFloat cardHeightScale;
/// 保留字段（历史设置项）。展开方式已固定为“下拉卡片”，长按改为回收卡片。
@property (nonatomic, assign) BOOL longPressControls;
/// 字体粗细（0–1）。
@property (nonatomic, assign) CGFloat fontWeight;
@property (nonatomic, assign) BOOL lyricsLookupEnabled;
/// 圆角策略：0 统一 / 1 收起强制胶囊 / 2 全部半高 / 3 小圆角。半径始终会被夹到不超过半高。
@property (nonatomic, assign) NSInteger cornerStyle;


/// Called when the card should be removed (close button / long press).
@property (nonatomic, copy, nullable) void (^onClose)(void);
@property (nonatomic, copy, nullable) void (^onLongPressStateChange)(BOOL active);
@property (nonatomic, strong, readonly) UILongPressGestureRecognizer *cardLongPressRecognizer;
/// 下拉展开 / 上推收起的拖拽手势（替代旧的“上滑回收”）。
@property (nonatomic, strong, readonly) UIPanGestureRecognizer *cardPanRecognizer;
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
