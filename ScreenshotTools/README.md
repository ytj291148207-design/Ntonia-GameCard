# 截图工具 0.3.1-sbs-cc-test1（左右拼图 + 控制中心开关实验版）

目标：iOS 15.0–17.3.1。开发分支 `screenshot-sidebyside-test`，仓库 `ytj291148207-design/Ntonia-GameCard`，不改 `main`。

## 开关和使用
- 系统设置 → 截图工具 → **显示截图拼图按键**：开启后，在系统截图预览附近显示「左右拼图」按键。
- 也可把 **截图拼图** 模块添加到控制中心；点模块切换选中状态/开关。状态通过同一 `CFPreferences` 域和 Darwin 通知，在控制中心、设置、SpringBoard 三处同步。
- 开关开启后，系统截图编辑预览至少持有两张截图时，点「左右拼图」读取最后两张原图，左右并排，保存到系统照片。

## 实现
- Control Center 模块参考随附 SnapFrame Lite DEB 的架构：`/Library/ControlCenter/Bundles/ScreenshotToolsCC.bundle`，Info.plist 指定 `STScreenshotToolsCCModule`，由 `CCUIContentModule` 提供 `CCUIButtonModuleViewController` 子类。
- 模块点击只切换 `STSideBySideEnabled`，不直接拼图；浮层按键执行 Darwin 通知转给 ScreenshotServicesService。
- `SSSScreenshotsViewController.visibleScreenshots/currentScreenshot` + `SSSScreenshot.requestImageInTransition:withBlock:` 取当前预览图；`SSScreenshotAssetManager` 保存结果。

## 验证边界
- 静态 Objective-C/Objective-C++ 严格语法和 plist/shell 检查通过；需要 GitHub Actions macOS CI 重编 Rootless/RootHide。
- 仍需真机验证控制中心模块是否被系统发现/加入、选中状态同步、截图队列是否有两张、浮层位置以及相册保存；RootHide 对多个进程/bundle 的加载需设备确认。
- 此为 Apple 私有截图接口实验包。若出现截图服务异常，请卸载插件并重新启动设备。
