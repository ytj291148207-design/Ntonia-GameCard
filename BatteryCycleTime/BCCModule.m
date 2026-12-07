//
//  BCCModule.m
//  BatteryCycleTime 控制中心模块
//
//  ControlCenter 加载 /Library/ControlCenter/Bundles/BatteryCycleTimeCC.bundle 后，
//  按 Info.plist 的 NSPrincipalClass 建这个对象，再取 contentViewController 放进
//  控制中心的网格里。除了这两个约定，剩下的全是 respondsToSelector，所以不需要
//  任何私有头文件。
//

#import <Foundation/Foundation.h>
#import "BCCProtocols.h"
#import "BCCPanel.h"

@interface BCCModule : NSObject <CCUIContentModule>
@property (nonatomic, strong) BCCPanelViewController *contentViewController;
@end

@implementation BCCModule

- (instancetype)init {
    self = [super init];
    if (self) {
        _contentViewController = [[BCCPanelViewController alloc] init];
    }
    return self;
}

// 收起态占 1×1 一格，和「低电量模式」那些一样是图标格。CCSupport 枚举模块时
// 会问这个尺寸，返回 0×0 或者干脆不实现，模块就不会出现在「添加控件」里。
- (CCUILayoutSize)moduleSizeForOrientation:(int)orientation {
    (void)orientation;
    return (CCUILayoutSize){ .width = 1, .height = 1 };
}

@end
