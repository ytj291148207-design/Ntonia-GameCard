# 自动锁定cc模块（RootHide）

- 目标：iOS 15+，iPhone arm64/arm64e；面向 Dopamine RootHide，同时兼容普通 rootless / rootful。
- 名称：**自动锁定cc模块**。
- **单击**控制中心模块 → 展开 Control Center 原生大卡片选择自动锁定时间；长按不请求展开；没有独立模态弹窗兜底。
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

- 磁贴保持“瞬时按钮”行为（`isSelected` 恒为 `NO`），不会变成开关。
- 单击：`setSelected:YES` 先设置一次性展开授权，再调用 `requestExpandModule`；系统确认进入 expanded transition 时清除授权。
- 未发生 transition 时，授权在 5 秒后清理；长按不应产生单击选择状态，因此不会请求大卡片。
- 只通过 `requestExpandModule` 请求 Control Center 原生大卡片；若系统上下文不可用，只记日志，不会用普通模态弹窗冒充原生卡片。

## 版本

- **0.1.10（RootHide `0.1.10+roothide.1` 测试包）**
  - 图标：使用本次上传的透明钟表加锁图；CC 磁贴和模块库列表使用相同图源，生成对应的 120×120 和 80×80 图像。
  - 交互：短按请求 Control Center 原生大卡片展开，长按不请求展开；不再调用普通模态弹窗兜底。
  - 面板：双列展示预设，保留 30–3600 秒自定义；成功应用后收起原生卡片。
- 0.1.8：修正 macOS 大小写不敏感克隆时 `icon@3x.png` 丢失，重打包时从源码兜底复制并生成设置列表图标。

## 构建

```
make package
# RootHide 重打包（改架构与 dylib id）
./roothide-repack.sh build/com.minis.cclighttime_0.1.10_iphoneos-arm64.deb build/CCLightTime_0.1.10_RootHide.deb
python3 ci/verify-package.py build/CCLightTime_0.1.10_RootHide.deb

```

依赖 Theos 与 iOS SDK；`sips` 缺失时（如非 macOS 构建机）图标别名由 `roothide-repack.sh` 生成。

## 安装

依赖 `com.opa334.ccsupport`。此测试包不在包管理器安装后自动 kill SpringBoard；请先确认安装完成且设备仍正常，再手动 respring 观察行为。若 respring 再次安全模式，立即停用该包并导出新的 SpringBoard `.ips`；当前旧日志不含 CCLightTime，不能据此视作安全模式已修复。进入正常模式后，从“设置 → 控制中心”移除旧模块并重新添加 **自动锁定cc模块**。

## 验证范围

0.1.10 尚未实机验证。请在 iPhone 14 Pro Max / iOS 16.3.1 / Dopamine RootHide 上逐项确认：respring 后未进入安全模式；磁贴与模块库列表均显示新钟表加锁图；短按打开真正的 CC 原生大卡片；卡片内设置预设和自定义秒数成功。若上下文不可用，模块会记日志而不会显示普通模态弹窗。
