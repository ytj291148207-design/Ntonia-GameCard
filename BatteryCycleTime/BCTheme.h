#import <UIKit/UIKit.h>

// 全局视觉层：玻璃质感（磨砂卡片 + 极光背景）。
// 所有颜色都用 colorWithDynamicProvider 定义，跟随系统「外观」自动切换，
// 不写在某个页面里，避免主设置页深色、充电页浅色这种割裂。

UIColor *BCThemeGlass(void);        // 卡片底色（没有模糊时的兜底 / 表格行底色）
UIColor *BCThemeGlassDeep(void);    // 需要更实一点的地方（轨道、分段控件底）
UIColor *BCThemeBorder(void);       // 卡片高光描边
UIColor *BCThemeShadow(void);       // 卡片投影
UIColor *BCThemeLabel(void);
UIColor *BCThemeLabel2(void);
UIColor *BCThemeLabel3(void);
UIColor *BCThemeSep(void);

UIColor *BCThemeAccent(void);       // 主数据：电量曲线、环形进度
UIColor *BCThemeCyan(void);         // 功率曲线
UIColor *BCThemeRed(void);          // 温度曲线、危险值
UIColor *BCThemeGreen(void);        // 正常、效率
UIColor *BCThemeYellow(void);
UIColor *BCThemeOrange(void);     // 温度偏高（40~45°C）
UIColor *BCThemePage(void);         // 页面兜底色（backdrop 之下的保险）

// 极光渐变背景。返回的视图会自己跟着 frame 和深浅色更新，
// 用 autoresizingMask 铺满父视图即可。
UIView *BCThemeBackdrop(void);

// 给普通 UIViewController 铺背景（插到 index 0）。
void BCThemeInstall(UIViewController *vc);

// 给 UITableViewController / PSListController 铺背景。
// 表格本身透明，渐变从 cell 之间透出来。
void BCThemeInstallTable(UITableView *table);

// 给任意卡片套一层毛玻璃：内部插 UIVisualEffectView、圆角裁剪、1px 高光边、柔和投影。
// 幂等，深浅色切换后再调一次只会刷新颜色，不会叠第二层模糊。
// 调用时机：init 里加完自己的子视图之前/之后都行（模糊层固定在最底下）。
void BCGlassApply(UIView *card, CGFloat radius);

// 只刷新描边 / 投影 / 底色，不碰模糊层。traitCollectionDidChange 里用。
void BCGlassRefresh(UIView *card, CGFloat radius);

// 给投影补 shadowPath：显式路径省掉 Core Animation 每帧推算轮廓的离屏渲染。
// 卡片尺寸是动态算的，所以在各自的 layoutSubviews 里调。
void BCGlassShadowPath(UIView *card);
