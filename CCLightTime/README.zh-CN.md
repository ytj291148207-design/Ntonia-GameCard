# 自动锁定cc模块（RootHide）

- 目标：iOS 15+，iPhone arm64/arm64e；面向 Dopamine RootHide，同时兼容普通 rootless / rootful。
- 名称：**自动锁定cc模块**。
- **单击**控制中心模块的独立紧凑态图标按钮 → 展开 CCUIContentModule 原生大卡片；不把首击交给 toggle 默认的选中/反选状态。
- 时长：30秒、1、2、3、4、5分钟、永不，另有 **自定义…**（30–3600 秒任填）。实际设置仍由 ManagedConfiguration 的 `MCFeatureAutoLockTime` 写入并回读验证。
- 磁贴使用 120×120 主图；模块列表使用由同一源图缩放生成的 80×80 别名。

## 图标（默认图 + 自定义路径）

默认图已内置于 `Resources/icon@3x.png`（由你刚提供的透明钟表加锁图裁切缩放），同一图源用于 CC 磁贴和“设置 → 控制中心”模块列表。安装包内会为两个位置派生各自像素尺寸的图标：

```
/Library/ControlCenter/Bundles/CCLightTimeModule.bundle/icon@3x.png
RootHide/rootless 实机路径：/var/jb/Library/ControlCenter/Bundles/CCLightTimeModule.bundle/icon@3x.png
```

当前版本会优先使用包内这张指定图。若想换成自定义图标，可把图片放到下面的兼容路径（仅当包内图不可读时作为后备）：

1. 用户自定义路径（后备）

   ```
   mkdir -p /var/mobile/Library/CCLightTime
   cp 你的新图标.png /var/mobile/Library/CCLightTime/icon@3x.png
   ```

2. 直接替换已安装模块内的图标

   ```
   cp 你的新图标.png /var/jb/Library/ControlCenter/Bundles/CCLightTimeModule.bundle/icon@3x.png
   ```

3. 改源码后重新构建：覆盖 `Resources/icon@3x.png`（120×120），`make package` 会自动派生 `Icon.png`（40）、`Icon@2x.png`（80）、`SettingsIcon.png`（40）、`SettingsIcon@2x.png`（80）供模块库列表使用。

列表里的 80×80 图标是安装包内的派生文件，替换 120 图只影响磁贴；要同时改列表图标，替换后重新构建（或把 80 图也放进 bundle）。

图标必须是 **120×120、PNG、带透明通道**。当前包优先使用随包图标；图像无法加载时才回退到系统 `lock.clock` 符号。

加载顺序：包内主图 → 包内 Resources → 用户自定义路径 → RootHide/rootful 固定路径 → SF Symbol 最终回退。

## 单击展开 / 长按不展开

- 短按：compact 内容控制器中的 UIButton 记录 touch-down/up，短于 0.45 秒时调用模块 context 的原生 requestExpandModule。
- 展开只依赖 requestPickerExpansion 的单次授权；请求发出后 5 秒内若未收到过渡回调就清掉授权，避免旧手势状态残留。
- 长按在 compact UIButton touch-up 时间检查处过滤掉，不设置展开授权。系统没有 native context 时只写日志，不显示伪造大卡片的普通弹窗。

## 版本

- **0.1.11（RootHide `0.1.11+roothide.1` 诊断测试版）**
  - 结构：不再继承 `CCUIToggleModule`，改由自有 `CCUIContentModule` compact UIButton 接收短按，并通过 context request 原生展开。
  - 图标：CC glyph 35×48、70×96、105×144；SettingsIcon 和 Icon 提供 29、58、87 像素对应倍率。
  - 诊断：日志记录 module context、compact touch、requestExpand 与 transition 回调；安装后重新添加模块测试。
- 0.1.8：修正 macOS 大小写不敏感克隆时 `icon@3x.png` 丢失，重打包时从源码兜底复制并生成设置列表图标。

## 构建

```
make package
# RootHide 重打包（改架构与 dylib id）
./roothide-repack.sh build/com.minis.cclighttime_0.1.11_iphoneos-arm64.deb build/CCLightTime_0.1.11-r1_RootHide.deb
python3 ci/verify-package.py build/CCLightTime_0.1.11-r1_RootHide.deb

```

依赖 Theos 与 iOS SDK；`sips` 缺失时（如非 macOS 构建机）图标别名由 `roothide-repack.sh` 生成。

## 安装

依赖 `com.opa334.ccsupport`。此测试包不在包管理器安装后自动 kill SpringBoard；请先确认安装完成且设备仍正常，再手动 respring 观察行为。若 respring 再次安全模式，立即停用该包并导出新的 SpringBoard `.ips`；当前旧日志不含 CCLightTime，不能据此视作安全模式已修复。进入正常模式后，从“设置 → 控制中心”移除旧模块并重新添加 **自动锁定cc模块**。

## 验证范围

0.1.11 尚未实机验证。请先确认安装时不会自动重启 SpringBoard；安装后 respring、移除旧 tile 并重新添加。确认 CC compact button 显示图标且短按出现 transition/request 日志，再测试自定义时长。若仍无响应，请提供安装管理器记录、SpringBoard 本次 `.ips` 及控制台中 `[CCLightTime]` 日志。
