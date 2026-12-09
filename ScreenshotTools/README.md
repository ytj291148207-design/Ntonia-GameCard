# ScreenshotTools 0.2.0（实验版）

独立越狱插件，目标 iOS 15.0–17.3.1；仓库 `ytj291148207-design/Ntonia-GameCard` 的 `screenshot-tools-prototype` 分支，未改 main。

## 当前流程
- 在系统截图编辑预览页增加较大的「长截图」「拼图」按钮。
- 点击后直接读取 `SSSScreenshotsViewController.visibleScreenshots` 当前预览持有的截图，不再打开相册挑图。
- 最多处理设置页指定的 2–10 张；长图会尝试自动匹配相邻截图重叠，拼图生成双列版面。
- 默认调用 ScreenshotServices 的照片资产管理器保存结果到照片；关闭「处理后自动保存」则打开分享面板。
- 设置页提供顶部裁切、底部裁切、按钮大小、参与张数、自动保存开关。

## 限制与测试边界
- 输入严格限于**当前截图编辑器队列**，不扫描相册历史照片。若当前预览只有一张，插件会提示队列不足两张；用户需在系统允许的截图流程中先连续截取多张并进入这些截图所在的预览。
- 不是自动滚动截屏。顶部裁切是百分比启发式（默认 7.5%），不同设备状态栏/方向可能仍需调节；不要把裁切调太大以免吃正文。
- 自动重叠是灰度纹理抽样算法，复杂背景、滚动位置差异、动画、上下固定栏和方向变化仍可能造成接缝错位。
- 写入照片库使用 Apple 私有 ScreenshotServices API。虽然接口按公开 runtime/source 头核对，**截图队列是否包含全部连续截图、图库权限及最终保存行为均未真机验证**。
- 不改动原始截图。装包前确认 Rootless/RootHide 类型，只安装匹配的一份；如 ScreenshotServices 崩溃，卸载插件后重启设备。

## 构建
GitHub Actions `.github/workflows/screenshot-tools.yml` 在独立分支生成 Rootless 与 RootHide DEB，并验证两个切片和 Settings bundle。源码改动已推送后等待 CI 产物；本地 Theos Linux clang 无法启动。
