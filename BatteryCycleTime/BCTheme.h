#import <UIKit/UIKit.h>

// 全局视觉层：渐变玻璃 + 一套统一的设计变量。
// 所有颜色用 colorWithDynamicProvider 定义，跟随系统「外观」自动切换，
// 不写在页面里，避免主设置页深色、充电页浅色这种割裂。

#pragma mark - 设计变量 · 尺寸档位
// 只用 16 / 24 / 32 / 40 四档；hero 图标 64 = 40 + 24，仍是档位组合。
// 同类图标、头像一律用同一个容器尺寸，不再各写各的 28/29/30/31。
extern const CGFloat BCSize16;
extern const CGFloat BCSize24;
extern const CGFloat BCSize32;
extern const CGFloat BCSize40;
extern const CGFloat BCSize64;

#pragma mark - 设计变量 · 间距（4 / 8 的倍数）
// 同级元素之间一律等距；卡片内边距 16、内嵌卡内边距 8。
extern const CGFloat BCSpace4;
extern const CGFloat BCSpace8;
extern const CGFloat BCSpace12;
extern const CGFloat BCSpace16;
extern const CGFloat BCSpace24;
extern const CGFloat BCSpace32;

#pragma mark - 设计变量 · 圆角（同心）
// 外卡 20，内卡 = 20 - 8 = 12，胶囊 / 小标签 8。
// BCInnerRadius 就是规范里的 max(0, 外圆角 - 内边距)。
extern const CGFloat BCRadiusCard;
extern const CGFloat BCRadiusInner;
extern const CGFloat BCRadiusChip;
CGFloat BCInnerRadius(CGFloat outerRadius, CGFloat padding);

#pragma mark - 设计变量 · 对齐
// 同级元素共用一条左对齐线：卡片左内边距 + 图标容器 + 图标与文字间距。
extern const CGFloat BCInset;        // 卡片左右留白 16
extern const CGFloat BCTextLeft;     // 行内文字的左对齐线 = 16 + 24 + 8 = 48
extern const CGFloat BCRowHeight;    // 行高 40
extern const CGFloat BCHeroIcon;     // hero 图标 64

#pragma mark - 玻璃卡统一配置
// 所有卡片走这一套，避免每个类各写一遍圆角 / 描边 / 投影。
void BCGlassApply(UIView *card, CGFloat radius);
void BCGlassRefresh(UIView *card, CGFloat radius);   // 深浅切换时重设 CGColor
void BCGlassShadowPath(UIView *card);                // layoutSubviews 里调用
// 在卡片最底层插一张实时模糊（磨砂），并在 layoutSubviews 里铺满、跟随圆角。
// 表格行不逐行模糊：分组圆角是系统逐行画的，逐行模糊会留拼缝且滚动掉帧。
void BCGlassBlurAdd(UIView *card);
void BCGlassBlurLayout(UIView *card);

#pragma mark - 颜色
UIColor *BCThemeCard(void);         // 卡片底色（不透明，全局唯一）
UIColor *BCThemeGlass(void);        // 旧名，等同 BCThemeCard
UIColor *BCThemeGlassDeep(void);    // 内嵌行 / 分段控件底 / 轨道
UIColor *BCThemeBorder(void);       // 1px 高光边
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
UIColor *BCThemeOrange(void);       // 温度偏高（40~45°C）
UIColor *BCThemePage(void);         // 页面兜底色（backdrop 之下的保险）

// 渐变背景。返回的视图会自己跟着 frame 和深浅色更新，
// 用 autoresizingMask 铺满父视图即可。
UIView *BCThemeBackdrop(void);

// 给普通 UIViewController 铺背景（插到 index 0）。
void BCThemeInstall(UIViewController *vc);

// 给 UITableViewController / PSListController 铺背景。
// 表格本身透明，渐变从 cell 之间透出来。
void BCThemeInstallTable(UITableView *table);
