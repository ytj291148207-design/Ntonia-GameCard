# 可选地球主体 PNG：不影响外环 / 彗星 / 涟漪

## 3.3 图标主体说明

设置 → 控制中心 → VPN切换内，「图标主体」用一套大小（50%–150%）与已连接 / 未连接颜色同时控制矢量地球和 PNG 素材：有有效 PNG 时优先显示 PNG，否则显示矢量地球。颜色取透明轮廓，不保留原 RGB；旧版白色/蓝色仅是默认配色，不再是固定限制。改这一套参数会同时写入矢量与 PNG 两组底层键，不缩放外环或磁贴。以下文件路径、读取优先级及安全限制保持有效。

默认不提供启用的 `CustomGlyph.png`，因此仍用 `Sources/BCVTileView.m` 里的 CAShapeLayer 地球，原有动画保留。原源码 `Resources/Icon*.png`、`SettingsIcon*.png`、`IconSquare.png` 是模块列表 / 设置 / 软件源素材，不是运行时地球主体。

## 方法 A：随源码一起构建（沙盒阻止外部目录时使用）

将自己的透明底 PNG 放在：

```text
VPNControlCenter/Resources/CustomGlyph.png
```

重新构建并安装 deb。Theos 将它放在 `BetterCCVPN.bundle/CustomGlyph.png`；Rootless 和 RootHide 都从 `NSBundle bundleForClass:` 查找，不依赖写死的 /var/jb 或隐藏越狱根路径。

- 文件名大小写必须一致。
- 建议 512×512 或 1024×1024，RGBA 透明底，地球主体居中，尽量减少无效透明留白。
- 只放主体，不要把外环、彗星或整块磁贴背景烘焙到图片里，否则它们会与矢量外环重复。
- PNG 等比完整显示、不裁剪，**仅取 alpha 透明轮廓作为模板**：未连接白色（0.95 alpha），确认已连接后为与默认矢量地球一致的蓝色。源图片 RGB 被忽略，半透明边缘保留；连接中不会因目标为开启而提前变蓝。请使用真实透明底 PNG，不透明底会变成整块实心色。Sileo 包图标不受该规则影响。
- `Artwork/CustomGlyph-example.png` 是透明主体示例；仅作示例，不会自动启用。复制到上述路径并改名后才会启用。
- 删除或改名 CustomGlyph.png 再重新打包，即恢复默认矢量。

## 方法 B：安装后更换（推荐，不重新打包）

安装后至少打开一次包含 VPN 磁贴的控制中心，模块会按需创建用户素材目录和两份说明文本，但**不会生成或启用 PNG**。在 Filza 的「前往路径」中直接输入以下目录（不是相册、Downloads，也不是 deb 的安装目录）：

```text
/var/mobile/Library/Preferences/com.brkr1.tweaks.betterccvpn/
```

把自己的静态透明 PNG 放在：

```text
/var/mobile/Library/Preferences/com.brkr1.tweaks.betterccvpn/CustomGlyph.png
```

`/var` 通常映射到 `/private/var`，所以下面通常是**同一份文件**，不需要放两遍：

```text
/private/var/mobile/Library/Preferences/com.brkr1.tweaks.betterccvpn/CustomGlyph.png
```

### 目录不存在 / RootHide 映射 / 沙盒

探测优先级是：上述 `/var/mobile` → `/private/var/mobile` → `NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES)` 返回的**当前宿主实际 Library** → 由 `NSBundle bundleForClass:` 定位的 `CustomGlyph.png`。重复的相同字符串路径只保留一次；别名路径仍各自探测，以免沙盒只允许其中一种写法。

说明文件写入上述第一个实际可写的用户素材目录；公开路径被沙盒拒绝时，才退到宿主 Library。不会为了“修权限”改为 777、添加沙盒权限、写 bundle、扫描/猜测随机 `.jbroot-*` 或硬编码 `/var/jb`。

- `README-CustomGlyph.txt`：写明本进程实际可写目录、解析后的目录，以及应放置 PNG 的完整路径。
- `CustomGlyph-status.txt`：记录每个候选路径、解析路径、文件元数据、失败原因、实际选用文件，或明确写出当前是「默认 CAShapeLayer 矢量地球」。权限错误会保留错误码；找到高优先级素材后，后备路径只记元数据、不再解码。
- 如果公开目录没出现，先确认 VPN 模块已实际显示，再用 Filza 搜索 `README-CustomGlyph.txt`。宿主私有容器的 UUID 无法在未运行目标手机前预知，以生成文件中的完整路径为准。
- 如果所有用户目录都被沙盒拒绝，模块仍安全使用可读 PNG / 默认矢量，但无法生成说明；不会弹窗，也不能凭空突破沙盒。可改用方法 A 并 respring。
- 文本是自动生成的快照，不应放入私人内容；不是系统日志，不按帧写入。删掉说明文本后，respring 或改变 PNG/目录元数据可重建。

### 文件要求与刷新

文件名严格为 `CustomGlyph.png`。仅接受**普通文件**，不接受 PNG 符号链接、目录、FIFO、伪装成 PNG 的 JPEG/GIF；读取前限制编码大小 **4 MiB**，IHDR 每边 **1–2048 像素**，然后用 ImageIO 校验类型、单图及完整解码。建议 512×512 或 1024×1024；不要放入含多帧的动画 PNG。超限/不可解码/读取期间改动的文件会跳过，不会无限分配内存。

目录需 SpringBoard 用户可遍历，PNG 需可读；模块新建目录采用 0755，不修改已有目录权限/所有者。请用完整 PNG **原子替换**，不要在控制中心显示期间分段覆写。替换后关闭再打开控制中心；需要时 respring。初始化、进入 window、恢复持续动画时只检查路径和文件/目录元数据；元数据不变不重新读取 PNG、不重新解码、不写快照，布局/动画帧不读盘。目录本身不比较 mtime/大小，避免生成说明触发无限刷新。

无效外部文件会继续尝试其他用户路径及 bundle，最后才回退矢量。删除外部 PNG 不一定恢复矢量：若 bundle 里也有 PNG，仍会使用它；要恢复矢量需将所有候选 PNG 删除/改名。若刻意保留原 mtime/大小/inode 等元数据覆盖内容，请 respring 强制重新检查。

## 保留与变化

只隐藏 `_globe` / `_globeFill`，用 `_customGlobeMask` 的 PNG alpha 蒙住 `_customGlobeLayer` 的连接态填色；它与默认地球共用同一 `ink` 和 0.32 秒配色动画，不修改 PNG 文件、不在状态切换中重读/解码或生成染色位图；`_orbitTrack` / `_cometLayer` / `_pulseRing` 不替换。忙碌旋转、连接成功涟漪、失败红色轨道和抖动、按压缩放 / 回弹、Reduce Motion 行为继续使用原有动画逻辑。

2.0.1-test1 的图标放大定义为：常驻外圈含描边的可见外径比旧版增加 4pt，保持居中；不是只把内部容器加 4pt 后导致实际外圈只增长约 2pt。3.0.1 不再放大地球、磁贴或常驻外环：彗星拖尾厚度、亮点直径、白色核心与柔光尺寸目标相对原始基准为 1.40×（比 3.0 的 1.20× 再大约 16.7%）；成功涟漪描边也为 1.40×，最大扩散目标为 1.72×1.40 = 2.408×。紧凑边界下仍限制扩散/柔光，已达到安全边界时不再继续扩大外径，但描边更明显；预留失败抖动与按压回弹空间，避免裁切。速度、相位、持续时间不变，Reduce Motion 时不新增成功涟漪动画。

## 建议真机自检

1. 不放任何 PNG，打开控制中心：目录及两份说明生成，状态写明默认矢量；连续开关控制中心，未改素材时文本 mtime 不应不断变化。
2. 放入 512×512 的有效透明静态 PNG：未连接白色，确认连接后蓝色，断开后回白色；在系统原本已连接时替换 PNG，也应立即按蓝色轮廓显示。检查透明边缘、不透明素材提示、横竖非正方形素材等比居中、删除 PNG 回矢量；仅地球替换，外环/彗星/涟漪和按压仍正常。
3. 依次测试改名、损坏文件、JPEG 改后缀、超过 4 MiB、2049×1 PNG、符号链接及无读取权限：有合法后备就用后备，否则默认矢量，不闪退/卡住。
4. `/var/mobile` 与 `/private/var/mobile` 若映射到同一目录，修改任一路径后另一处应立即看到同一文件；RootHide 私有映射以状态文件记录的路径/错误为准，不去随机 jbroot 放文件。
5. 测试连接成功、连接中、失败抖动、快速按压、展开/收起，以及「减少动态效果」；小尺寸下彗星柔光与扩散不能在边沿被切掉。

本说明和实现经过本地 iOS arm64 语法检查；实际 RootHide 沙盒可见性、材质与动效仍须在目标手机上测试。
