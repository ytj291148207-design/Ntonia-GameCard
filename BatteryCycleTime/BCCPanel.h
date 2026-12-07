//
//  BCCPanel.h
//  BatteryCycleTime 控制中心模块
//

#import <UIKit/UIKit.h>
#import "BCCProtocols.h"

// 面板控制器：收起时只显示「亮屏时长 + 亮/暗比例条」，
// 点一下 platter 由系统展开成三列（亮屏 / 息屏 / 合计）。
@interface BCCPanelViewController : UIViewController <CCUIContentModuleContentViewController>
@end
