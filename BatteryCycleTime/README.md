# 电池周期亮屏统计（0.1.1 修复测试版）

0.1.1 修复：持续扫描 Preferences 的前台窗口和电池统计行；支持富文本标题；透明点击热区覆盖“屏幕打开/关闭”标题和相邻时长数值，并显示“系统统计/上次充电”模式标记。

面向 iOS 16.x、Dopamine RootHide/rootless 的独立越狱插件。SpringBoard 侧以 `UIDevice` 电池状态和 `com.apple.springboard.hasBlankedScreen` / `hasUnblankedScreen` Darwin 通知累计屏幕亮/灭时长；Preferences 侧查找系统“屏幕打开/屏幕关闭”行的数值 UILabel，点击数值区域在系统 24 小时值与本插件累计值间切换。状态保存在 `/var/mobile/Library/Preferences/com.netskao.batterycycletime.plist`。

## 计时约定

- 安装后必须实际观察到充电状态下 `batteryLevel == 100%`（或 `batteryState == full`），然后检测到拔线，才启动首轮；安装前的屏幕时间无法还原。
- 有活跃统计时只要检测到接入充电器，就结束并清零本轮；下一次拔线开始新一轮，不要求再次充到 100%。
- 以 SpringBoard 的熄屏/亮屏通知累计实际时长；重启时不把 SpringBoard 不在运行的时间估算进去。
- 系统 Battery UI 类名/具体标签层级可能随 iOS 版本变化；本测试版按屏幕文字和近邻时长 UILabel 动态查找，须实机核验。

## GitHub Actions

`Build BatteryCycleTime DEBs` workflow 在 `battery-cycle-time` 分支 push 或手动触发时，构建 Rootless DEB 和转换后的 RootHide DEB，并上传为 Actions artifact。主 `Ntonia` 包构建不变。
