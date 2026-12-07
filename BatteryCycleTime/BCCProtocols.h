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

@protocol CCUIContentModuleBackgroundViewController <NSObject>
@end

@protocol CCUIContentModuleContentViewController <NSObject>

// 展开后的高度；返回 0 表示这个模块不可展开。
@property (nonatomic, readonly) CGFloat preferredExpandedContentHeight;
// YES 表示模块自己画底板（毛玻璃、圆角都要自己来）；NO 用系统的 platter。
@property (nonatomic, readonly) BOOL providesOwnPlatter;

@optional
// 展开后的宽度；不实现时由系统按屏幕宽度给，一般不需要管。
@property (nonatomic, readonly) CGFloat preferredExpandedContentWidth;
- (void)willTransitionToExpandedContentMode:(BOOL)willTransition;
- (void)didTransitionToExpandedContentMode:(BOOL)didTransition;
- (BOOL)shouldBeginTransitionToExpandedContentModule;
- (BOOL)canDismissPresentedContent;
- (void)dismissPresentedContentAnimated:(BOOL)animated completion:(void (^)(void))completion;
@end

@protocol CCUIContentModule <NSObject>
@optional
@property (nonatomic, readonly, strong) UIViewController<CCUIContentModuleContentViewController> *contentViewController;
@property (nonatomic, readonly, strong) UIViewController<CCUIContentModuleBackgroundViewController> *backgroundViewController;
- (void)setContentModuleContext:(id)context;
@end
