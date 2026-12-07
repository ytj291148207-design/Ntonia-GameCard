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

@end
