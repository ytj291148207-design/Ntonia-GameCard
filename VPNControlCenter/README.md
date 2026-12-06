# VPN切换 · 控制中心模块 0.3.4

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

