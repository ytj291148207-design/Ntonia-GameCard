# VPN切换 · 控制中心模块 3.8

## 3.8：回滚等级映射，修复切换拨号时序

入口仍为 **设置 → 控制中心 → VPN切换**。

- **3.7 回滚**：把 `service-grade` 的 0/1 对调是错的方向。这批 App 配置 grade 为 0，走 `setEnterpriseVPNActive:` 才能拨号；对调后单击也连不上。3.8 已恢复 `Enterprise=0 / Personal=1`。
- **长按切换的真实原因**：`changeActiveVPN:` 会重建 specifier，系统写入 current 配置也有延迟，立即拨号会打到上一条上。3.8 改为切换后延迟 0.35s、重新加载列表，用当前 specifier 拨号。
- 连续切换或中途断开时，用递增 token 作废尚未执行的延迟拨号，避免「断开又被连回去」。
- 3.6 的分屏 Filza、VPN 文案、3.5 的彗星发光、3.4 的布局改动全部保留。
- Rootless / RootHide 均为 **3.8，build 39**。完整说明见 [RELEASE-3.8.md](RELEASE-3.8.md)。

## 以下为 3.7 发布历史

## 3.7：VPN 等级修复（已回滚）

入口仍为 **设置 → 控制中心 → VPN切换**。

- iPad 分屏 / Slide Over 打开 Filza 时，`openURL` 的 completion 仍可能返回失败。3.6 增加 `canOpenURL` 前置判断：确认 Filza 已安装就静默，不再弹「未检测到」。
- 展开列表不再把所有条目标成「企业 VPN」。系统 `service-grade` 对第三方 App 的配置也可能给 0，无法可靠区分，统一改为中性的「VPN 配置」。
- 删除未被引用的 `Resources/GlobeGlyph@3x.png`（31KB）。
- 3.5 的彗星发光、3.4 的布局/路径/脚注改动全部保留。
- Rootless / RootHide 均为 **3.6，build 37**。完整说明见 [RELEASE-3.6.md](RELEASE-3.6.md)。

## 以下为 3.5 发布历史

## 3.5：Filza 跳转误报修复 + 彗星发光

入口仍为 **设置 → 控制中心 → VPN切换**。

- 3.4 用「1.2 秒后仍在前台」当失败判据，跳转成功时也会误报。3.5 删除状态猜测，只在 `openURL` 明确回调失败（fallback 两次都失败）时提示。
- 彗星头部光晕由 `side * 0.154` 放大到 `side * 0.22`、不透明度 0.58→0.86；头部圆点加同色 `shadow` 辉光，尾部渐变提亮，失败红光同步。
- 跳转路径、卡片宽度、行内滑块、脚注高度等 3.4 改动全部保留。
- Rootless / RootHide 均为 **3.5，build 36**。完整说明见 [RELEASE-3.5.md](RELEASE-3.5.md)。

## 以下为 3.4 发布历史

## 3.4：卡片收窄、滑块行内、脚注双份文字根治、Filza 隐根路径

入口仍为 **设置 → 控制中心 → VPN切换**。

- 卡片背景左右各收 10pt，整张卡窄 20pt；内容边距同步，分组圆角与分隔线仍由系统计算。
- 滑块行改为「标题 → 滑块 → 百分比」同一行，百分比贴最右；超大字体或极窄宽度自动退回三行。
- 根治脚注文字叠两份：不再实现 `titleForHeader/FooterInSection`，说明文字只由自定义页眉页脚提供；高度仍显式计算。
- Filza 跳转改用运行中 `NSBundle` 的真实 bundle 路径，隐根 `.jbroot-XXXX` 后缀每次重启变化也能跳对；无根自动 `/var/jb`，有根自动 `/Library`。
- Rootless / RootHide 均为 **3.4，build 35**。完整说明见 [RELEASE-3.4.md](RELEASE-3.4.md)。

## 以下为 3.3 发布历史

## 3.3：图标主体合并设置、布局与文字修复、Filza 素材入口

入口仍为 **设置 → 控制中心 → VPN切换**。

- 「矢量地球」与「透明 PNG」两组合并为 **图标主体**：一套大小（50%–150%）与已连接 / 未连接颜色同时控制矢量与 PNG，界面只改一处；底层两组键同事务写入，旧设置无损保留。
- 设置页改为四组：图标主体、彗星、成功涟漪、素材与重置；滑块行改为「标题 + 右侧大号百分比 + 整宽粗滑轨」，去掉挤在下方的小字。
- 修复多行说明文字被压成一行、上下重叠的显示 bug：页眉页脚改为显式多行高度计算，页眉与页脚分离复用池。
- 新增 **打开素材文件夹**：用 `filza://view` 直达 CustomGlyph.png 所在目录；未装 Filza 时提示并可直接复制路径。
- 保留全部十项偏好键、默认值与升级兼容；Rootless / RootHide 均为 **3.3，build 34**。完整说明见 [RELEASE-3.3.md](RELEASE-3.3.md)。

## 以下为 3.2 发布历史

## 3.2：深浅模式卡片修复、紧凑设置布局、矢量图自定义

入口仍为 **设置 → 控制中心 → VPN切换**。

- 设置卡片、内容区、选中态与标题采用一致的系统语义配色；随宿主深浅模式切换重新应用，避免白色卡片配浅色文字。
- 重新整理图标与动效设置，缩短页内说明和冗余留白；长 PNG 路径移入素材帮助，颜色与百分比更便于查看。
- 新增 **默认矢量地球大小 50%–150%、真实已连接色、未连接色**。PNG 仍有自己独立的大小和两项颜色，不互相覆盖；矢量调整不改变外环、彗星、涟漪或 PNG 尺寸。
- 保留 3.1 的七项偏好及素材读取优先级，升级不清空已有设置。新增三项默认为 100%／原颜色，恢复默认覆盖本页全部十项。
- Rootless / RootHide 均为 **3.2，build 33**。完整变更与验证范围见 [RELEASE-3.2.md](RELEASE-3.2.md)。编译与静态检查不能代替真机深浅切换、实际连接态与页面布局测试。

## 以下为 3.1 发布历史

## 3.1：在控制中心设置中自定义外观

入口：**设置 → 控制中心 → VPN切换**，点击模块这一行进入。此入口依赖适配当前越狱环境的 CCSupport，不另装 App 或 PreferenceLoader 设置包。

- **彗星**：大小 50%–200%，头部／尾迹／柔光随倍率调整，独立颜色及透明度。
- **涟漪**：大小 50%–200%，描边和扩散受安全边界限幅，独立颜色及透明度。
- **PNG 素材图标**：大小 50%–150%，独立的实际已连接／未连接颜色；只替换 PNG 主体，不缩放原生磁贴或外环。开启色依据真实连接，不提前跟随目标态。
- 默认倍率均为 100%，默认颜色保持 3.0.1 效果；支持单项默认颜色和全部恢复默认。
- 大小在松手时保存，颜色通过系统选色器选择。保存后通知 SpringBoard 刷新；若系统合并通知，下次显示控制中心会重新加载。
- 原有透明 PNG 路径与优先级不变，未安装素材时仍显示矢量地球。系统“减弱动态效果”保持生效，不强制播放动画。
- Rootless 与 RootHide 均为 **3.1 / build 32**。安装其中一种，重新启动 SpringBoard。编译与静态校验不等于设置入口、颜色刷新和动画已真机验证。

完整变更及设备测试清单见 [RELEASE-3.1.md](RELEASE-3.1.md)。

## 以下为 3.0.1 发布历史

## 3.0.1：自定义主体自动变蓝、特效再放大、Sileo 详情更新

- 修复自定义 PNG 不跟随连接态：PNG 取 alpha 轮廓，未连接白色，确认已连接后与默认地球同蓝；共享同一份颜色和过渡动画。原 RGB 不保留，透明和半透明轮廓保留。连接中不按乐观目标提前变蓝。
- 彗星头部、核心、拖尾厚度、柔光和涟漪描边目标由 1.20× 调至 1.40×，比 3.0 再大约 16.7%；扩散目标 2.408×，紧凑尺寸仍安全限幅，不再放大地球、磁贴或常驻外环。
- Sileo 详情按用户要求改为：控制中心 VPN 开关：轻点连接/断开，长按展开列表支持切换；自定义图标路径：Library/ControlCenter/Bundles/BetterCCVPN.bundle，文件命名为 CustomGlyph.png。
- 上述是相对实际越狱根的 bundle 路径：无根通常在 `/var/jb/Library/ControlCenter/Bundles/BetterCCVPN.bundle/`；隐根在设备实际越狱根下查找，不写死随机 `.jbroot-*`。用户数据目录仍兼容且优先，已有外部 PNG 会覆盖 bundle PNG。
- Rootless / RootHide 版本均为 **3.0.1**，build **31**；Sileo 蓝底地球图标保留。验收与变更范围见 [RELEASE-3.0.1.md](RELEASE-3.0.1.md)。

## 以下为 3.0 发布历史：Sileo 与控制中心使用同款图标

- 修复 Debian `control` 未声明 `Icon:` 导致 Sileo 缺少包图标。改用公开 HTTPS 图标地址，安装前预览也无需依赖手机本地文件；Rootless 与 RootHide 不再各自猜绝对路径。
- 图标复用 `Resources/IconSquare.png`（1024×1024 蓝底白色地球），与 `Artwork/SileoIcon-1024.png` 字节一致，是现有控制中心图标的同款正方形高清素材。控制中心现有 Icon/SettingsIcon 文件及运行时矢量动效不变。
- Rootless、RootHide 的 Debian 版本均为 **3.0**；模块显示版本 **3.0**，build **30**。
- 保留 2.0.1-test2 的点击、尺寸隔离、转场防护、滚动条通道、自定义 PNG 和特效调整，本轮不改 Objective-C 功能源码。
- 首次显示网络图标需能连接 GitHub Raw；Sileo 的缓存与界面实际显示仍需目标手机验证。发布到 APT 仓库时，Packages 索引也须保留相同的 `Icon:` 字段。
- 三份交付：Rootless.deb、RootHide.deb、完整 Source.zip。发布核验说明见 [RELEASE-3.0.md](RELEASE-3.0.md)。

## 沿用的交互回归修复（基于上传的 2.0 源码）

- **点击与背景分离**：稳定的宿主控制器 + 固定紧凑尺寸的原生按钮子控制器；不再在系统基类完成加载后替换其根视图。单一显式 TouchUpInside 点击链，图标覆盖层始终不接管触摸。原生 `selected` 仍仅跟随真实 VPN 状态。
- **收起不出现巨型图标**：展开/收起中保持紧凑按钮隐藏；系统完成回调和真实 1×1 边界都恢复后才显示。转场取消、直接关闭控制中心走统一清理。
- **滚动条有独立空间**：右侧 12pt 专用通道，行卡保持左右各 16pt 对称；去掉永久手势 failure 依赖，仅临时暂停原本启用的祖先拖动手势。
- **自定义主体 PNG 的手机完整路径**：`/var/mobile/Library/Preferences/com.brkr1.tweaks.betterccvpn/CustomGlyph.png`。首次显示磁贴时按需创建目录及说明/加载状态文件。RootHide/沙盒后备路径和失败原因见 [素材说明](Resources/CustomGlyph-README.md)。
- **彗星与涟漪更清晰**：头部、拖尾厚度、柔光、涟漪描边目标增大 20%，涟漪最大扩散目标 1.72× → 2.064×，小尺寸限幅避免裁切；地球、磁贴与常驻外环不再额外放大。
- 保留 test1 已调整的行颜色、展开总宽缩小 6pt、可见常驻外环外径相对 2.0 增加 4pt。默认仍为矢量；不放 PNG 不会启用示例。
- **转场边界防护**：展开/收起的中间帧即使仍为 64/76pt，卡片也保持有效展开尺寸，由宿主裁剪，不将固定头尾约束压出负高度；关闭或 inactive 会作废待完成转场，迟到、无待完成状态或重复的完成回调不再重开卡片。
- 新增真实生产 C 策略的可执行回归测试：22,271 项断言，含 1,200 轮转场、405 种宽度、过渡卡片高度及完成回调门控，另有 18 项接线静态检查；**不等价于真机 UIKit / SpringBoard 测试**。

运行：`python3 Scripts/run_regression_checks.py`。本轮测试步骤和证据边界见 [TESTING-2.0.1-test2.md](TESTING-2.0.1-test2.md)。正式安装用 GitHub Actions 双架构签名包。

## 以下为历史说明，仅供追溯，不代表 test2 当前材质、尺寸或手势实现


一个 iOS 越狱控制中心（Control Center）模块：轻点开关当前 VPN，长按展开列表切换，列表支持上下滑动，带完整的连接/断开动效。

**0.3.2 是交互与尺寸修订版**：未连接不铺底色、涟漪改为从地球居中扩散、头部柔光缩小、展开卡收窄到最多 4 行并修复列表滚动。0.3.1 是 0.3.0 的轨道/辉光修订版：把等宽轨道弧改成头粗尾尖的水滴拖尾，去掉整块背景泛光和呼吸，成功时只留一圈细涟漪。0.3.0 本身是按新结构重写的版本，保留了 0.2.0-test4 里验证过的 `VPNController` / `VPNConnectionStore` 调用方式。

![预览](Artwork/preview.png)

## 交互

| 操作 | 行为 |
| --- | --- |
| 收起状态轻点 | 开启当前 VPN；已连接时再次轻点关闭 |
| 连接过程中再次轻点 | 取消本次连接并关闭 |
| 长按模块 | 展开 VPN 列表 |
| 展开后轻点某一行 | 切换到该 VPN |
| 轻点已连接的那一行 | 断开 VPN（行内文案会提示“轻点断开”） |
| 上下滑动列表 | 浏览更多 VPN；到顶/到底继续拖，手势交还给控制中心用于收起 |
| 轻点面板外 | 收起控制中心模块 |

连接/断开会先进入 **进行中** 状态：轨道加速旋转、状态胶囊显示“连接中…/断开中…”，确认系统状态后才落定。连接 15 秒、断开 7 秒仍未完成会判定超时，图标抖动一下并短暂显示红色轨道。

## 视觉

- **收起磁贴**：白色瓷面 + 深海军蓝地球，连接后地球与轨道变成系统蓝；成功连接时有一圈蓝色辉光和轻微回弹。
- **轨道动画**：不是整张图旋转，而是“彗星”沿轨道运行。未连接时隐藏，连接后缓慢绕行，切换时加速，成功后减速停在右上角。
- **展开面板**：近不透明的深墨蓝，顶部一条蓝色高光，和背后模糊的控制中心形成明显对比；行卡片用绿色表示已连接、蓝色表示当前配置。
- **列表滚动**：自定义 `UIScrollView` 在可滚动时要求控制中心的收起手势等待，到边缘时主动让出，避免“想滑动却把控制中心关了”。

## 安装

1. 通过 Sileo / Zebra 安装 deb，依赖 `mobilesubstrate` 和 `com.opa334.ccsupport`。
2. **先在控制中心里移除旧版“VPN切换”模块**（如果装过 0.2.0），再 respring。
3. 打开控制中心 → 左上角“+” → 添加“VPN切换”。

包标识仍然是 `com.brkr1.tweaks.betterccvpn`，可以直接覆盖升级旧版。安装后必须 respring，控制中心才会重新扫描 bundle。

## 构建

需要 macOS + [Theos](https://theos.dev)（arm64e 需要 Xcode 的 clang 支持 `-fno-ptrauth-objc-class-ro`）。

```bash
cd VPNControlCenter
make clean
make package THEOS_PACKAGE_SCHEME=rootless FINALPACKAGE=1
# 产物在 packages/
```

RootHide：

```bash
./roothide-repack.sh packages/*.deb dist/VPN切换_0.3.0_RootHide.deb
```

仓库自带 GitHub Actions（`.github/workflows/build-betterccvpn.yml`），push 后自动构建 Rootless + RootHide 两个包，并校验资源、Info.plist 和 arm64/arm64e 双架构。

> `dist/` 里如果有一个本地测试包，那是 Linux 环境下用 arm64 单架构、未签名编译的验证包；正式安装请用 macOS/Actions 构建出的 arm64e 签名包。

## 换图标

### 1. 控制中心里的矢量图形

收起磁贴的图形不是 PNG，而是 `BCVTileView.m` 里用 `CAShapeLayer` 画的：

- 几何：`-bcv_rebuildPaths`（地球半径、轨道半径、线宽）。
- 配色：`BCVTheme.h` / `BCVTheme.m`（`BCVInkColor`、`BCVAccentColor` 等）。
- 动画：同文件的 `bcv_startSpinWithDuration:`、`bcv_settleOrbitWithCompletion:`。

改颜色只动 `BCVTheme`；换图形改 `bcv_rebuildPaths` 里的 `UIBezierPath` 即可。

### 2. Sileo / 设置 / 模块列表图标

所有 PNG 由同一份脚本生成：

```bash
python3 Scripts/make_artwork.py
```

输出：

| 文件 | 用途 |
| --- | --- |
| `Resources/Icon.png` / `@2x` / `@3x`（35×48 比例） | CCSupport 模块列表图标 |
| `Resources/SettingsIcon.png` / `@2x` / `@3x` | 设置里的模块图标 |
| `Resources/IconSquare.png` | 1024 方形图标（Sileo / 仓库） |
| `Artwork/RepoIcon.png` | 512，放进仓库的 `icons/` 目录 |
| `Artwork/SileoIcon-1024.png` | 同 1024，方便直接上传 |

**Sileo 包图标走的是软件源索引，不是 deb 内部文件。** 把 `Artwork/RepoIcon.png` 上传到你的仓库（例如 `icons/com.brkr1.tweaks.betterccvpn.png`），然后在 `Packages` 条目或 depiction JSON 里加：

```
Icon: https://brkr1.github.io/repo/icons/com.brkr1.tweaks.betterccvpn.png
```

或在 `depiction.json` 里加 `"icon": "https://…/icons/com.brkr1.tweaks.betterccvpn.png"`。刷新源后 Sileo 会重新抓取图标。

### 3. 换整套配色

`BCVTheme.m` 里改这几个返回值即可，磁贴、面板、行、胶囊都会跟着变：

```objc
BCVInkColor()          // 未连接深色
BCVAccentColor()       // 已连接主色
BCVAccentBrightColor() // 轨道高光
BCVSuccessColor()      // “已连接”绿
BCVPanelTopColor()     // 展开面板上缘
BCVPanelBottomColor()  // 展开面板下缘
```

## 目录

```
VPNControlCenter/
├── Sources/
│   ├── BCVModule.*                    模块入口（1×1）
│   ├── BCVContentViewController.*     磁贴/面板、状态机、滚动、动效编排
│   ├── BCVTileView.*                  收起磁贴与轨道动画（纯矢量）
│   ├── BCVPanelView.*                 展开面板背景
│   ├── BCVRowView.*                   列表行
│   ├── BCVStatusPill.*                状态胶囊
│   ├── BCVVPNStore.*                  读取系统 VPN、连接/断开
│   └── BCVTheme.*                     配色、圆角、触感
├── Resources/                         Info.plist 与图标
├── Scripts/make_artwork.py            图标生成
├── Scripts/make_orbit_preview.py      彗星轨道动效预览生成
├── Preview/cc-preview.html            设计预览源文件
├── Frameworks/ControlCenterUIKit.tbd
├── headers/
├── Makefile / control
└── roothide-repack.sh
```

## 实现说明

- **列表来源**：`/System/Library/PreferenceBundles/VPNPreferences.bundle` 里的 `VPNController -specifiers`，按 `vpn-service-id` + `service-grade` 去重，过滤分组行。
- **状态来源**：`VPNConnectionStore -connectionWithServiceID:withGrade:`，`VPNConnection.connected`（等价于 status == 3）。
- **开关**：优先直接调用 `VPNConnection -connect/-disconnect`；不可用时回退到设置里的 `setPersonalVPNActive:specifier:` / `setEnterpriseVPNActive:specifier:`。系统 VPN 切换前会先 `changeActiveVPN:` 写入“当前配置”。
- **App VPN（grade 2）**：iOS 没有全局“当前配置”槽位，模块只能请求对应 `VPNConnection` 隧道连接；是否允许、何时重连仍由客户端/按需策略决定。
- **上次选择**：存在 `com.brkr1.tweaks.betterccvpn` 的 NSUserDefaults，控制中心重启后仍然记得上次用的 VPN。
- **状态轮询**：控制中心可见时 0.8 秒一次；连接中 0.28 秒确认一次；控制中心收起立即停表，避免后台耗电。

## 已知限制

- 主要针对 iOS 15–16；iOS 17/18 的 Control Center 私有结构可能变化，需要重新适配。
- VPN 列表只包含“设置 → 通用 → VPN 与设备管理”里能看到的配置；只在第三方 App 内部存在的节点不会出现。
- 某些客户端会忽略系统发起的连接请求，或自动重连；表现为超时提示，需要在该 App 内操作。
- 没有独立设置页；图标和配色通过源码/脚本替换。
- 展开面板里“点已连接项”会断开**全部**当前连接（模块是全局开关语义）。

## 版本

- **0.3.4**：收起磁贴改用系统自适应 Chrome 玻璃材质，VPN 开启/关闭不再改变底色；展开面板移除自制白色染色层与装饰高光，只保留系统浅色半透玻璃；列表滚动改为手势失败依赖，不再全局禁用控制中心祖先 pan。
- **0.3.2**：未连接态透明；涟漪从地球中心扩散（修复光波偏移）；头部柔光收紧；展开卡宽度收窄、最多 4 行；列表滚动改为原生手势。
- **0.3.1**：彗星轨道重做（水滴拖尾、头部柔光、成功涟漪），移除整块背景泛光/呼吸；图标与预览同步。
- **0.3.0**：重写 UI/状态机/动画；矢量图标；高对比展开面板；滚动与收起手势交接；Sileo/设置图标重绘；失败/超时反馈；记住上次 VPN。
- 0.2.0-test4：旧版（full-bleed platter、App VPN 隧道切换）。

## 致谢

- 系统 VPN 私有接口的调用思路来自原 0.2.0-test4 源码（作者 Ntonia）。
- 图标与预览由 `Scripts/make_artwork.py` 和 `Preview/cc-preview.html` 生成。

