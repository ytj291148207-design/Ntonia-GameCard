//
//  BCCPanel.h
//  BatteryCycleTime 控制中心模块
//

#import <UIKit/UIKit.h>
#import "BCCProtocols.h"

// 面板控制器：收起时只显示一枚 logo；单击 platter 由自己调 CC 的
// requestExpandModule 撑开成三列（亮屏 / 息屏 / 合计）＋ 一条带
// ☀ / ☾ 两端百分比与渐变胶囊的比例条。展开卡不铺底色，直接透系统毛玻璃。
@interface BCCPanelViewController : UIViewController <CCUIContentModuleContentViewController>
// ControlCenter 通过 setContentModuleContext: 塞进来的上下文，用来请求展开/收起。
@property (nonatomic, strong) id moduleContext;
@end
