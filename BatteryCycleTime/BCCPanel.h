//
//  BCCPanel.h
//  BatteryCycleTime 控制中心模块
//

#import <UIKit/UIKit.h>
#import "BCCProtocols.h"

// 面板控制器：收起时只显示「亮屏时长 + 亮/暗比例条」，
// 单击 platter 由自己调 CC 的 requestExpandModule 撑开成三列（亮屏 / 息屏 / 合计）。
@interface BCCPanelViewController : UIViewController <CCUIContentModuleContentViewController>
// ControlCenter 通过 setContentModuleContext: 塞进来的上下文，用来请求展开/收起。
@property (nonatomic, strong) id moduleContext;
@end
