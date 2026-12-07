//
//  BCCProtocols.h
//  BatteryCycleTime 控制中心模块
//
//  控制中心并没有公开这套协议的头文件，这里按运行时的真实名字自行声明。
//  ControlCenter 用 NSBundle 的 principalClass 实例化 bundle 里的模块类，
//  再读 contentViewController，方法都是 respondsToSelector 逐个问的，
//  所以本地声明只要「类名 / 协议名 / 选择器名」对得上就能被接上。
//

#import <UIKit/UIKit.h>

// 控制中心模块在网格里占几格。CCSupport 会调 moduleSizeForOrientation:，
// 也读 Info.plist 里的 CCSModuleSize；两处都写，少一处就可能注册不上。
typedef struct CCUILayoutSize {
    unsigned long long width;
    unsigned long long height;
} CCUILayoutSize;

@protocol CCUIContentModuleBackgroundViewController <NSObject>
@end

@protocol CCUIContentModuleContentViewController <NSObject>

// 展开后的高度；返回 0 表示这个模块不可展开。
@property (nonatomic, readonly) CGFloat preferredExpandedContentHeight;
// 展开后的宽度；不实现时系统按内置默认宽度给。
@property (nonatomic, readonly) CGFloat preferredExpandedContentWidth;
// YES 表示模块自己画底板（毛玻璃、圆角都要自己来）；NO 用系统的 platter。
@property (nonatomic, readonly) BOOL providesOwnPlatter;

@optional
- (void)willTransitionToExpandedContentMode:(BOOL)willTransition;
- (void)didTransitionToExpandedContentMode:(BOOL)didTransition;
- (BOOL)shouldBeginTransitionToExpandedContentModule;
- (BOOL)canDismissPresentedContent;
- (void)dismissPresentedContentAnimated:(BOOL)animated completion:(void (^)(void))completion;
@end

// 控制中心发给模块的上下文。requestExpandModule / requestCollapseModule 是
// 「以编程方式展开/收起自己」的官方入口，但它是异步派发的，单击时作为兜底使用；
// 主路径直接命令模块容器（setExpanded:animated:），抬手就进转场动画。
@protocol CCUIContentModuleContext <NSObject>
@optional
- (void)requestExpandModule;
- (void)requestCollapseModule;
@end

@protocol CCUIContentModule <NSObject>
@optional
@property (nonatomic, readonly, strong) UIViewController<CCUIContentModuleContentViewController> *contentViewController;
@property (nonatomic, readonly, strong) UIViewController<CCUIContentModuleBackgroundViewController> *backgroundViewController;
- (void)setContentModuleContext:(id)context;
// 模块尺寸（宽、高各占几格）。不实现的时候 CCSupport 只能靠 Info.plist。
- (CCUILayoutSize)moduleSizeForOrientation:(int)orientation;
@end
