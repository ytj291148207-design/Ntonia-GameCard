# 自动锁定cc模块（RootHide）

- 目标：iOS 15+，iPhone arm64/arm64e；面向 Dopamine RootHide，同时兼容普通 rootless / rootful。
- 名称：**自动锁定cc模块**。
- **单击**控制中心模块 → 展开面板选择自动锁屏时间；**长按不再展开**（长按只会有系统的轻微按压反馈，不弹面板）。
- 时长：30秒、1、2、3、4、5分钟、永不，另有 **自定义…**（30–3600 秒任填）。实际设置仍由 ManagedConfiguration 的 `MCFeatureAutoLockTime` 写入并回读验证。
- 图标：控制中心**模块磁贴 120×120**（`icon@3x.png`），**“设置 → 控制中心”列表 80×80**（`Icon@2x.png` / `SettingsIcon@2x.png`，由 120 图自动缩放出图）；磁贴图标可随时替换，无需重新打包。

## 图标（默认图 + 自定义路径）

默认图已内置于 `Resources/icon@3x.png`（就是你提供的那张半透明图），打包后会落到：

```
/Library/ControlCenter/Bundles/CCLightTimeModule.bundle/icon@3x.png
RootHide/rootless 实机路径：/var/jb/Library/ControlCenter/Bundles/CCLightTimeModule.bundle/icon@3x.png
```

**以后想换图标，按下面任一方式替换即可（推荐第一种，升级插件也不会被覆盖）：**

1. 用户自定义路径（优先级最高，运行时自动读取）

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

替换后注销或重启 SpringBoard 生效（`killall -9 SpringBoard`，或包管理器里的 Respring）。图标必须是 **120×120、PNG、带透明通道**；模块以模板方式渲染，**透明区域决定形状，颜色由控制中心着色**，所以半透明/镂空的图效果最好。找不到图时会自动回退到系统 `lock.clock` 符号，不会出现空白磁贴。

加载顺序（逐级兜底，命中即用，并按文件修改时间自动刷新缓存）：

```
/var/mobile/Library/CCLightTime/icon@3x.png
<bundle>/icon@3x.png  →  <bundle>/Resources/icon@3x.png
/var/jb/Library/.../CCLightTimeModule.bundle/icon@3x.png
/Library/.../CCLightTimeModule.bundle/icon@3x.png
SF Symbol 兜底
```

## 单击展开 / 长按不展开

- 磁贴保持“瞬时按钮”行为（`isSelected` 恒为 `NO`），不会变成开关。
- 单击：短按触发 `setSelected:`，打上一次性展开标记（带 1.2 秒时间窗），随后请求控制中心展开面板。
- 长按：不经过 `setSelected:`，`shouldBeginTransitionToExpandedContentModule` 直接返回 `NO`，因此不会弹出面板。
- 兜底：个别系统版本 `requestExpandModule` 不可用时，会自动用同样的面板以弹窗形式呈现，保证“单击一定有反应”。

## 版本

- **0.1.9**
  - 图标：内置 120×120 半透明默认图，新增 `/var/mobile/Library/CCLightTime/icon@3x.png` 用户自定义路径（含修改时间缓存刷新、SF Symbol 兜底）；控制中心磁贴与模块库列表统一使用该图。
  - 交互：彻底取消长按展开，单击展开选择面板；面板在点击成功应用后自动收起。
  - 面板：新增“自定义…”档位（30–3600 秒），当前档位高亮，非预设值会显示在自定义按钮上。
- 0.1.8：修正 macOS 大小写不敏感克隆时 `icon@3x.png` 丢失，重打包时从源码兜底复制并生成设置列表图标。

## 构建

```
make package
# RootHide 重打包（改架构与 dylib id）
./roothide-repack.sh build/com.minis.cclighttime_0.1.9_iphoneos-arm64.deb build/CCLightTime_0.1.9-r1_RootHide.deb
python3 ci/verify-package.py build/CCLightTime_0.1.9-r1_RootHide.deb

```

依赖 Theos 与 iOS SDK；`sips` 缺失时（如非 macOS 构建机）图标别名由 `roothide-repack.sh` 生成。

## 安装

依赖 `com.opa334.ccsupport`。此测试包不在包管理器安装后自动 kill SpringBoard；请先确认安装完成且设备仍正常，再手动 respring 观察行为。若 respring 再次安全模式，立即停用该包并导出新的 SpringBoard `.ips`；当前旧日志不含 CCLightTime，不能据此视作安全模式已修复。进入正常模式后，从“设置 → 控制中心”移除旧模块并重新添加 **自动锁定cc模块**。

## 验证范围

v0.1.9 需在 iPhone 14 Pro Max / iOS 16.3.1 / Dopamine RootHide 实机确认：磁贴显示半透明图标、模块库列表显示同一图标、单击展开、长按不展开、预设与自定义档位生效，以及替换 `/var/mobile/Library/CCLightTime/icon@3x.png` 后 respring 图标更新。
