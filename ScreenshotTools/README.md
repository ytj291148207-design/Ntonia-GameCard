# 截图工具 0.3.0-sbs-test1（左右拼图实验版）

当前目标：iOS 15.0–17.3.1。开发分支 `screenshot-sidebyside-test`，仓库 `ytj291148207-design/Ntonia-GameCard`，不改 `main`。

## 使用流程
1. 从 GitHub Actions 下载与你越狱类型匹配的 Rootless 或 RootHide DEB；两种包不要同时安装。
2. 安装后重新启动 SpringBoard 与 ScreenshotServicesService（安装器可处理；否则手动 respring/restart）。
3. 在同一批截图编辑预览中，确保有两张截图。点左下角缩略图旁的「左右拼图」。
4. 插件读取当前预览的最后两张截图原图，左右并排（等比例完整显示、垂直居中、白色补边），调用系统 ScreenshotServices 照片资产管理器写入照片图库。

## 实现路径
- ScreenshotServicesService 内读取 `SSSScreenshotsViewController.visibleScreenshots/currentScreenshot`，用 `SSSScreenshot.requestImageInTransition:withBlock:` 读取预览持有的当前截图原始图片。
- 独立 SpringBoard 透明 UIWindow 提供可点击按钮，避免按钮随 screenshot remote editor 的预览画面一起缩放；只拦截按钮区域触摸，其他区域透传。
- 跨进程 Darwin notification 传递“显示/隐藏/执行左右拼图”动作。
- 保存通过系统 `SSScreenshotAssetManager.registerImageForPersistable:options:withRegistrationBlock:`；回调按 `(BOOL success, NSString *identifier)` 处理。

## 测试边界与已知风险
- 这是一次最小功能验证，不含自动滚动截图、长图、设置项等。
- iOS 公共 runtime headers 确认 iOS 15、16、17 均有截图窗口 root controller、`SSSScreenshotsViewController.visibleScreenshots/currentScreenshot`，iOS15 `SSSScreenshot` 有 `requestImageInTransition:withBlock:`，iOS14/17 资产管理器注册 API 有同名接口。私有接口会随 iOS 改变；当前尚无真机验证。
- 预览队列是否跨连续截图保留两张、按钮相对于缩略图的位置是否适合全部机型、相册回调及照片写入必须设备确认。RootHide 多进程注入也须 RootHide/ElleKit 环境设备验证。
- 若当前预览只含一张或系统队列未保留两张，按钮执行后会提示，不应宣称已拼接。保存失败检查 Photos 权限/系统兼容性。
- 输出限制为 48 MP、单边 16000px，超限时明确失败避免 SpringBoard 内存暴涨。用户原截图不修改。
- 出现 ScreenshotServices 崩溃或系统异常时，卸载插件并重启设备。

## 构建与验证
`.github/workflows/screenshot-tools.yml` 在 GitHub macOS runner 从 Theos 编译 arm64/arm64e，产生 Rootless 与 RootHide DEB，并校验 payload、filter plist、Settings bundle 和二进制切片。RootHide 重打包使用 `.jbroot` 依赖改写。构建/静态验证不等价于设备已测试；包下载在本次 Actions 的 artifacts。
