# 截图工具实验版 0.1.0

目标：iOS 15.0–17.3.1 越狱环境下，在系统截图编辑界面提供“长截图”和“拼图”入口。该包是独立测试 tweak，不改 Ntonia 游戏卡片源码/主分支。

## 当前原型范围
- `ScreenshotTools` hooks `SSSScreenshotsViewController` in the `ScreenshotServicesService` process (iOS 15 and iOS 17 runtime-header declarations were checked).
- 使用系统 `PHPickerViewController` 从照片图库按选择顺序选取 2–6 张图；不请求完整 Photos 图库权限。
- 长截图尝试用灰度行相似度估计相邻图重叠并垂直拼接；匹配失败时退化为无重叠纵向接图。
- 拼图以两列卡片输出。结果交给 iOS 系统分享面板，用户可选择存到照片、文件或其他 App。
- 保留原系统截图编辑/标注/分享按钮行为；不改写系统截图文件。

## 边界和风险
- 这是实验性接入：截图 UI 是 Apple 私有实现，尽管 iOS 15/17 runtime headers 均有 `SSSScreenshotsViewController`，未在真机确认 view 生命周期、窗口层级和相册 picker 能否从截图服务进程呈现。
- 本版**不是**自动滚动捕获。用户需先用游戏/网页自身滚动，连续截图后手动选图；无自动读取其他 App 的屏幕内容。
- 自动重叠匹配目前是灰度抽样启发式算法，复杂背景、动画、状态栏/导航栏变化、缩放不同可能错位；选图顺序需由用户确认。
- iOS 的 Photos picker 可选择截图或其他图片，本版没有截图类型过滤；只处理用户主动选择的内容。
- 安装后首测建议做好越狱环境恢复准备。若截图服务异常/安全模式，移除 `com.netskao.screenshottools` 并重启 SpringBoard。

## 构建
GitHub Actions workflow `.github/workflows/screenshot-tools.yml` 在独立分支 `screenshot-tools-prototype` 构建 Rootless 与 RootHide 两个 DEB，并上传 Actions artifact。根目录 `ScreenshotTools/` 为独立 Theos 子工程。

## 真机测试建议
1. 确认设备 iOS 15.0–17.3.1 与 Rootless/RootHide 类型；只装匹配的一个包。
2. 普通截图，观察系统预览下沿是否出现工具条；测试系统标注、取消、完成/删除仍正常。
3. 各选 2 张、3 张连续滚动截图测试长图；测试 2–6 张图拼图；取消 picker、选取非截图、非连续图、不同方向/分辨率图。
4. 分享页选择“存储图像”并检查照片尺寸、方向、清晰度和拼接缝。
5. 记录 ScreenshotServicesService 是否闪退、越狱日志和截图原图供修复。

未真机编译/安装/运行验证。