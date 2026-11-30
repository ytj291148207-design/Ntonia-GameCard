# 电池周期亮屏统计（0.2.0 设置页版）

0.2.0 改为通过「设置 → 电池周期统计」独立查看，不再依赖注入原生电池页的文本标签。页面用系统原生静态行显示亮屏/熄屏累计、统计状态、电源、电量和本轮起点，每 2 秒刷新。

面向 iOS 16.x、Dopamine RootHide/rootless 的独立越狱插件。SpringBoard 侧以 `UIDevice` 电池状态和 `com.apple.springboard.hasBlankedScreen` / `hasUnblankedScreen` Darwin 通知累计屏幕亮/灭时长；Preferences 侧提供独立统计设置页，每 2 秒读取并显示已保存数据。状态保存在 `/var/mobile/Library/Preferences/com.netskao.batterycycletime.plist`。

## 计时约定

- 安装后必须实际观察到充电状态下 `batteryLevel == 100%`（或 `batteryState == full`），然后检测到拔线，才启动首轮；安装前的屏幕时间无法还原。
- 有活跃统计时只要检测到接入充电器，就结束并清零本轮；下一次拔线开始新一轮，不要求再次充到 100%。
- 以 SpringBoard 的熄屏/亮屏通知累计实际时长；重启时不把 SpringBoard 不在运行的时间估算进去。
- 系统 Battery UI 类名/具体标签层级可能随 iOS 版本变化；本测试版按屏幕文字和近邻时长 UILabel 动态查找，须实机核验。

## GitHub Actions

`Build BatteryCycleTime DEBs` workflow 在 `battery-cycle-time` 分支 push 或手动触发时，构建 Rootless DEB 和转换后的 RootHide DEB，并上传为 Actions artifact。主 `Ntonia` 包构建不变。
