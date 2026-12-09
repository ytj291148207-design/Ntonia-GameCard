# 自动锁定cc模块（RootHide）

- 目标：iOS 15+，iPhone arm64/arm64e；面向 Dopamine RootHide，同时兼容普通 rootless / rootful。
- 名称：**自动锁定cc模块**。
- **单击**控制中心模块的独立紧凑态图标按钮 → 展开 CCUIContentModule 原生大卡片；不把首击交给 toggle 默认的选中/反选状态。
- 时长：30秒、1、2、3、4、5分钟、永不，另有 **自定义…**（30–3600 秒任填）。实际设置仍由 ManagedConfiguration 的 `MCFeatureAutoLockTime` 写入并回读验证。
- 磁贴使用 35/70/105 方形 glyph；模块列表使用 29/58/87 的 SettingsIcon，均由同一母版缩放。

## 图标（正四边形 · 无描边）

- Sileo 包图标与“设置 → 控制中心”模块列表用同一张「时钟+锁」母图：白→`#D8E2F2` 不透明渐变底 + `#1F3E62` 深蓝线稿，**四角为 90° 直角**，**不画外框细线**（旧版那条 hairline 已去掉，四边直接是渐变）。
- 控制中心磁贴是同图的白色透明版，由 `art/cc-glyph-master.png` **直接按目标像素渲染**（105/70/35），不是截图放大；锁周围留 20px 透明护城河（757px 母版尺度），105px 下约 2.8px 空隙，圆环、指针、锁不会粘连。
- 两套母版：`art/icon-master.png`（深蓝）与 `art/cc-glyph-master.png`（白）。改图只改这两张，`python3 ci/gen-icons.py` 会重新派生全部尺寸。安装包内会为两个位置派生各自像素尺寸的图标：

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

## 设置页（设置 → 控制中心 → 自动锁定cc模块）

- 点击「设置 → 控制中心」里的本模块，会 push 一个设置页，页面上只有一行
  **用 Filza 打开素材目录**（0.1.31 起去掉了复制路径 / 重新检测 / 诊断信息与页脚说明）。
- 设置页由独立的 `CCLightTimePrefs.dylib` 提供，只注入 `com.apple.Preferences`；
  CCSupport 从模块 `Info.plist` 的 `CCSPreferencesRootListController` 读取类名并 push。
- 0.1.29 起设置页是普通 `UIViewController + UITableView`，不再继承 `PSListController`、
  也不用 `PSSpecifier`：旧的 `-init` / `-initWithSpecifier:` 互相调用会递归闪退，
  且 `PSSpecifier` 的私有属性在各系统版本上不保证存在。
- 隐根（roothide）的素材目录在
  `/var/containers/Bundle/Application/.jbroot-XXXXXXXXXXXX/Library/ControlCenter/Bundles/CCLightTimeModule.bundle`，
  `.jbroot-` 后面那串编号每次重装都会变。
- 0.1.30 起路径解析改为**模块上报 + 多级兜底**：隐根下「设置」进程里 `/var/jb` 不是真实路径，
  自己解析不到 `.jbroot-XXXX`，所以由 SpringBoard 里的模块算好真实路径写入
  `/var/mobile/Library/Preferences/com.ytj.cclighttime.materialpath.plist`；
  设置页优先读它，读不到再依次试「已加载镜像里的 `.jbroot-` → 模块类 bundle → 本 dylib 反推 →
  扫描 `/var/containers/Bundle/Application/.jbroot-*` → `/var/jb` → `/Library`」。
  **不需要手动改路径**；无根设备固定落在 `/var/jb/Library/ControlCenter/Bundles/CCLightTimeModule.bundle`。

## 版本

- **0.1.31（RootHide `0.1.31+roothide.1`）**
  - 设置页精简：只保留「用 Filza 打开素材目录」一行，去掉复制路径 / 重新检测 / 诊断信息与页脚说明。
  - 路径解析逻辑不变（模块上报 + `.jbroot-*` 扫描兜底），解析过程仍打在系统日志 `[CCLightTimePrefs]` 里。
- **0.1.30（RootHide `0.1.30+roothide.1`）**
  - 修复隐根下设置页显示「素材目录不存在」（误判成无根 `/var/jb`）：模块在 SpringBoard 里解析真实
    `.jbroot-XXXX` 路径并写入 `com.ytj.cclighttime.materialpath.plist`，设置页优先读取。
  - 设置页新增扫描 `/var/containers/Bundle/Application/.jbroot-*` 与「已加载镜像路径」两条兜底。
- **0.1.29（RootHide `0.1.29+roothide.1`）**
  - 修复点击「设置 → 控制中心 → 自动锁定cc模块」闪退：设置页改为普通 UIViewController + UITableView，
    去掉 PSListController / PSSpecifier 依赖，去掉 dlsym 调用 `jbroot()` 的不确定签名。
  - 素材路径仍按「模块 bundle → dylib 路径反推 → /var/jb → /Library（libroot）」动态解析，
    隐根 `.jbroot-XXXX` 编号变化自动跟随。
- **0.1.28（RootHide `0.1.28+roothide.1`）**
  - 新增「设置 → 控制中心」模块设置页：一键用 Filza 打开素材目录，可复制路径、重新检测路径。
  - 隐根素材路径按 `.jbroot-XXXX` 动态解析，重装后编号变化也能自动跟随；无根仍为 `/var/jb`。
  - 模块 bundle 不再链接 ControlCenterUIKit，避免在设置进程里额外加载 CCUI 框架。
- **0.1.27（RootHide `0.1.27+roothide.1`）**
  - Sileo 包图标与“设置 → 控制中心”列表换成新的「时钟+锁」图（更粗的圆环、U 形锁环 + 钥匙孔），四边为纯渐变，**无描边、无虚影**。
  - CC 磁贴同步换图，锁周围留 20px 透明护城河，105/70/35 三档均不粘连；不再使用外框细线。
  - 交付 rootless（`iphoneos-arm64`）与 roothide（`iphoneos-arm64e`）两个包，目标 iOS 16.0–17.3.1。
- **0.1.26（RootHide `0.1.26+roothide.1`）**
  - 图标整套换成图一（时钟+锁，深蓝 `#1F3E62` / 浅底 `#D8E2F2`），Sileo 详情页与 CC 模块列表同步。
  - CC 磁贴改为从 1024 母版渲染到 105/70/35，边缘更干净；锁与外圈、指针之间留出 2px 级空隙。
  - 交付 rootless（`iphoneos-arm64`）与 roothide（`iphoneos-arm64e`）两个包，目标 iOS 16.0–17.3.1。
- **0.1.25（RootHide `0.1.25+roothide.1`）**
  - 图标改为方案 E「浅雾灰」直角母图，Sileo 详情页与 CC 模块列表同步。
  - CC 磁贴改用指定半透明线稿（`CCModuleGlyph@3x.png` 字节级原图）。
  - 显式 `-fixup_chains`，交付 rootless（`iphoneos-arm64`）与 roothide（`iphoneos-arm64e`）两个包，目标 iOS 16.0–17.3.1。
- **0.1.17（RootHide `0.1.17+roothide.1`）**
  - 新增 `/tmp/cclight.log` 加载探针：记录镜像加载、类注册、模块初始化、contentViewController、viewDidLoad 五个节点。
- **0.1.16（RootHide `0.1.16+roothide.1`）**
  - 链接改用 `-fixup_chains`，与 CI（Apple ld64）产物结构一致；0.1.15 用的是旧式 LC_DYLD_INFO 修复表，iOS 16 的 SpringBoard 加载 bundle 时可能直接拒绝。
- **0.1.15（RootHide `0.1.15+roothide.1`）**
  - RootHide 包的 `Architecture` 改回 `iphoneos-arm64e`，与 RootHide 的 dpkg 架构一致（0.1.13/0.1.14 标成 `iphoneos-arm64` 会被判为架构不匹配）。
  - 二进制仍是 arm64 slice（Linux 的 ld64.lld 不支持 arm64e 输出），在 arm64e 设备上由 dyld 正常加载。
- **0.1.14（RootHide `0.1.14+roothide.1`）**
  - `control` 增加 `Icon:` 字段，指向仓库内 `art/package-icon-512.png` 直链，Sileo/Zebra 详情页显示插件图标。
  - 版本：`control`/`Info.plist` 升到 0.1.14（CFBundleVersion 7）。
- **0.1.13（RootHide `0.1.13+roothide.1`）**
  - 包管理器详情页介绍改为「自定义多少时间锁屏控制中心模块」。
  - 新增商店图标 `art/package-icon-512.png`（同时导出 `CydiaIcon.png`），由 `art/make-package-icon.py` 从同一母版生成；在 `control` 里加 `Icon: <图片直链>` 即可在 Sileo/Zebra 详情页显示。
  - 版本：`control`/`Info.plist` 升到 0.1.13（CFBundleVersion 6）。
- **0.1.12（RootHide `0.1.12+roothide.1`）**
  - 图标：CC glyph 与 SettingsIcon 换成细线「时钟+锁」图形，@1x/@2x/@3x 全部按新图重绘；CC glyph 改为方形 35/70/105。
  - 磁贴：白色 glyph 增加一层柔和投影，浅色卡片上不再和背景糊在一起。
  - 面板：未选中档位改为可见的实色底 + 细描边（明暗两套取值），文字改用高对比标签色；应用中的禁用态也保持可读；「当前：x」副标题提升对比度。
  - 版本：`control`/`Info.plist` 升到 0.1.12（CFBundleVersion 5）。
- **0.1.11（RootHide `0.1.11+roothide.1` 诊断测试版）**
  - 结构：不再继承 `CCUIToggleModule`，改由自有 `CCUIContentModule` compact UIButton 接收短按，并通过 context request 原生展开。
  - 图标：CC glyph 35×48、70×96、105×144；SettingsIcon 和 Icon 提供 29、58、87 像素对应倍率。
  - 诊断：日志记录 module context、compact touch、requestExpand 与 transition 回调；安装后重新添加模块测试。
- 0.1.8：修正 macOS 大小写不敏感克隆时 `icon@3x.png` 丢失，重打包时从源码兜底复制并生成设置列表图标。

## 构建

```
make package
# RootHide 重打包（改架构与 dylib id）
./roothide-repack.sh build/com.minis.cclighttime_0.1.17_iphoneos-arm64.deb build/CCLightTime_0.1.17-r1_RootHide.deb
python3 ci/verify-package.py build/CCLightTime_0.1.17-r1_RootHide.deb

```

依赖 Theos 与 iOS SDK；`sips` 缺失时（如非 macOS 构建机）图标别名由 `roothide-repack.sh` 生成。

## 安装

依赖 `com.opa334.ccsupport`。此测试包不在包管理器安装后自动 kill SpringBoard；请先确认安装完成且设备仍正常，再手动 respring 观察行为。若 respring 再次安全模式，立即停用该包并导出新的 SpringBoard `.ips`；当前旧日志不含 CCLightTime，不能据此视作安全模式已修复。进入正常模式后，从“设置 → 控制中心”移除旧模块并重新添加 **自动锁定cc模块**。

## 验证范围

0.1.17 尚未实机验证。请先确认安装时不会自动重启 SpringBoard；安装后 respring、移除旧 tile 并重新添加。确认 CC compact button 显示图标且短按出现 transition/request 日志，再测试自定义时长。若仍无响应，请提供安装管理器记录、SpringBoard 本次 `.ips` 及控制台中 `[CCLightTime]` 日志。
