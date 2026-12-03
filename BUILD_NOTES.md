# 1.1-85 反馈修复

## 修复
- **设置页时间格式闪退**：整项移除，时间固定 24 小时制（`HH:mm`）。
- **长按切控制卡后亮度无效**：`SBDisplayBrightnessController`（double）/ `SBBacklightController`（float）按方法签名派发，三条路径（含 `UIScreen.brightness`）同时下发；拖动时不再被读数刷新顶回。
- **滑块没有标题**：每个滑块上方加 group header 作为标题（PSSliderCell 自带 label 在 iOS 16 上不渲染）。
- **卡片高度滑块**：移除，高度按内容自适应。
- **卡片宽度**：滑块上限 2000pt，取消横竖屏/展开态的 380/440 二次限制；超出屏幕时居中溢出。

## 视觉
- 卡片流光改为**波浪光带**：正弦形遮罩 + 3.4s 相位变形，横向 7.4s 扫过，亮度从 0.10 提到 0.58。
- 进度条加料：高速火花（1.55s，仅在已播放段内）、填充渐变 5.6s 变色（白→冰蓝→淡紫）、光点光晕呼吸。

---

# 1.1-84 控制卡与光感改版

## 交互
- **长按卡片**：媒体卡 ⇄ 控制卡（亮度 / 音量）切换，交叉淡化 + 高度弹簧过渡。
- **上滑回收**：收起态上滑直接移除卡片；展开态上滑先收回两行，再上滑才移除。回收时 heavy 震动 + 系统 1520 触感。
- **下拉**：仍用于展开播放控制；控制卡上不响应下拉（避免与上滑冲突）。

## 视觉
- 专辑封面默认圆形，带发丝描边。
- 播放按钮去掉底色与描边，只留白色 SF Symbol（18pt semibold）。
- 进度条换成 `PGGlowProgressView`：渐变填充 + 2.6s 循环扫光 + 发光圆点，拖动时逐格 selection 触感。
- 卡片改为光感材质：顶部柔光、7.4s 斜向扫光、底部反光，叠在毛玻璃与自定义底色之上。
- 电池图标按电量分档（battery.0/25/50/75/100，iOS 16 用 *percent 命名），充电固定带闪电；不再依赖开关。

## 设置
- 顺序：启动插件 → 时间格式（24/12 小时）→ 卡片宽度 / 高度 / 文字大小 / 文字粗细 / 透明度 / 模糊度 / 卡片圆角 → 卡片背景颜色。
- 每个滑块右上角常显数值（pt 或 %），不再有底部说明；圆角“收起胶囊”样式移除。
- 新增 `CardBackgroundColor`（hex），透明度滑杆控制其上实色比例。

## 新增文件
- `PGGlowProgressView.h/.m`、`PGControlDeckView.h/.m`；`Makefile` 增加 `MediaPlayer` 框架。

---

# 1.1-83 手势与命名调整

- **展开改为下拉卡片**：在卡片任意空白处向下拖动，卡片高度实时跟手增长，进度条与播放控制随高度淡入 / 从下缘滑出；松手按“进度 + 速度”吸附到展开或收起，宿主与卡片使用同一条弹簧曲线（0.36s / damping 0.86），不再有长按触发的跳变。展开后向上推回即可收起。
- **上滑回收改为长按回收**：移除 `UISwipeGestureRecognizer`；长按卡片 0.75s（可配置震动反馈）执行缩放 + 淡出回收，替代原来的上滑关闭。
- 拖动过程中宿主的高度重排（0.5s 方向定时器 / 设置刷新）会跳过，避免把跟手的高度抢回去。
- 播放控制（上一首/播放/下一首、进度条、时间）在拖动中按进度分段淡入，半高时不会与曲目行重叠；收起态仍是固定两行（时间-电量-温度-CPU + 封面/曲目）。
- 插件名称改为 **Ntonia-游戏卡片**，`control` 与设置入口同步；设置页移除已失效的“长按显示播放控制”开关，说明文案改为“下拉展开 / 上推收起 / 长按回收”。
- 介绍文案更新为：方便游戏时无需下拉完通知中心即可查看（时间-电量-电池温度-CPU使用率）等各种消息，播放歌曲可以方便切歌跟调整进度条。

> 说明：本机（Linux + clang 18 + lld）交叉编译产物只有 arm64 切片；`make package` 在 macOS Actions 上仍会产出 arm64 + arm64e 通用包。arm64 切片可在 arm64e 设备上运行，但正式发布建议用仓库自带 workflow 重新构建。

---

# 1.1-65 capsule gesture and orientation revision

- Add a no-op tap shield. Parent SpringBoard tap recognizers wait for the shield/long-press so tapping card content does not collapse the panel; Control Center swipe/pan recognizers are untouched.
- Keep one card view; when the panel dismisses, move that same card into this scene's MainDisplay overlay window (no duplicate card view). X remains the explicit close.
- Show in landscape, hide in portrait, restore in landscape. iOS has no public universal game-category test; per user choice visibility follows orientation.
- Inherited X/settings/lyrics controls from 1.1-63. Static source compile passed; not device-tested.

---

# 1.1-63 修复：方向、关闭按钮、进度条实时性

本版只改 `GrabberCardRootHide/GrabberCard`（RootHide 打包用的那套实现），顶层 `Tweak.xm` 旧实现未动。

## 1. 卡片方向不对

旧实现把卡片塞进 `SBGrabberTongue` 所在的面板窗口，用 `host.bounds` 竖屏坐标布局，并且
卡片固定画在锚点**下方**。横屏游戏里抓取条在左边缘，`y = 锚点.maxY + 8` 算出来放不下，
又被夹回屏幕左上角；自建的 `UIWindow` 还是按 `[UIScreen mainScreen].bounds` 建的，没有
`rootViewController`，横屏时窗口本身不会转，所以卡片看起来是横的/跑偏。

现在：

- 卡片挂在与原生面板**同一个 `UIWindowScene`** 的独立窗口（`initWithWindowScene:`），
  窗口带 `rootViewController`，`supportedInterfaceOrientations` 返回全方向，跟着设备转；
- 布局改成"离哪条边最近就贴哪一侧"：上边缘 → 画在下方，左边缘 → 画在右侧，
  右边缘 → 画在左侧，下边缘 → 画在上方，再按 `safeAreaInsets` 夹进屏幕；
- 旋转 / 状态栏变化都会重新对位。

## 2. 没有关闭按钮、卡片缩不回去

旧实现右上角是一个 `chevron.up` 按钮，白字白底放在浅色毛玻璃上几乎看不见，而且
`layoutSubviews` 每次都会把统计标签盖在它上面；卡片被 `frontDisplayDidChange:` 钩子
在切前台时直接移除，用户也没有稳定的关闭入口。

现在：

- 右上角常驻 **× 关闭按钮**（`PGCloseButton`，32pt，热区扩到 48pt），深色半透明底 + 白色
  图标，任何背景下都看得见；每次布局后 `bringSubviewToFront`，不再被标签盖住；
- 顶部小横条改成按钮，点一下即可**展开 / 收起**（长按仍然可用）；
- 关闭后卡片和覆盖窗口一起移除，下次下拉重新出现；不再在 `frontDisplayDidChange:` 里
  偷偷移除卡片。

## 3. 拉进度条不实时

- `PGProgressBar.setProgress:` 里直接重算 fill / knob 的 frame，不再等 `layoutSubviews`；
- 进度条纵向热区从 4pt 扩到 44pt，手指不用精确戳在细线上；
- 拖动时 `scrubbing = YES`，0.5 秒刷新不会把进度拉回去；松手 seek 后 1.2 秒内忽略
  播放器回传的旧进度（`_seekHoldUntil`），避免"拉完又弹回"；
- 显示进度不再完全依赖播放器回传：记录 `_lastSyncElapsed / _lastSyncTime`，按
  `playbackRate` 本地推算，播放器回传值与推算值差超过 1.5 秒才重新对齐，进度条每 0.5 秒
  平滑前进；暂停时速率归零，不会乱走。

## 4. 触摸穿透

旧的覆盖窗口 `userInteractionEnabled = YES` 且整屏只有一个卡片子视图，`UIWindow.hitTest`
会返回窗口本身 —— 面板收起后**整块屏幕都点不动**。现在：

- `PGOverlayWindow.hitTest` 只在命中卡片容器时返回视图，其余返回 `nil`；
- `PGCardContainer.hitTest` 只把落在卡片 `bounds` 内的点转给卡片。

## 5. 顺手修掉的问题

- **设置面板会把系统 API 换掉**：旧 `Settings.m` 给 `PSSpecifier` 加了个和系统方法同名的
  分类（只是参数类型不同），等于替换了整个 Preferences 进程里的
  `+preferenceSpecifierNamed:...cell:edit:`，别的面板传 `NSInteger` 进来会被当 Class 指针
  直接崩。改成 `pg_` 前缀的独立方法，内部仍调用系统 API。
- 滑杆把存进去的 `0`（圆角 0、透明度 0）当成"没设置"而回落默认值；改成 `stored != nil`。
- 时间格式分段默认显示"12 小时"但实际按 24 小时走：索引改成 1 = 24 小时，与布尔值一致。
- 偏好读取加内存缓存（`PGAllPrefs` 最多 0.25 秒 stat 一次文件），之前每取一个键都要
  读盘 + 解析 plist。
- 封面只在数据变化时重新解码，之前每 0.5 秒 `imageWithData:` 一次。
- 电量/温度/CPU 降到 2 秒采样一次；卡片不在窗口里时停掉定时器。
- 歌词 `NSURLSession` 用完 `invalidateAndCancel`，不再泄漏。

## 验证

本次只做了静态结构检查（括号配平、`@interface`/`@implementation`/`@end` 配对、调用点
一致性），**未在真机编译安装**。请在 iPhone 14 Pro Max / iOS 16.3.1 / Dopamine RootHide
上重新用 GitHub Actions 构建 `GrabberCard_1.1-63+roothide` 安装验证，重点看：

1. 横屏游戏里卡片是否贴在抓取条右侧且方向正确；
2. × 是否能关掉卡片、顶部横条是否能收起；
3. 拖动进度条是否跟手、松手是否弹回；
4. 卡片以外的区域能否正常操作游戏。

---

# 1.1-59 修复：内容被圆角裁掉

上一版把圆角做对了，但留白只按"行中心高度"算：胶囊顶部 y=3 处圆弧已经向内吃掉 10.9pt，
旧布局只让了 8.7pt，于是 `19:53` 的第一位数字、关闭按钮的方角都被弧线切掉；
展开态进度条的右端也贴着下弧线被削平。

- 新增 `PGFrameInset(minY, maxY, height, radius)`：一段内容按上下两端取较大的内缩，
  状态行、关闭按钮、封面、进度条全部改用它计算左右留白。
- 关闭按钮加 `clipsToBounds = YES`：半透明底色先裁成正圆，不再出现"方角伸到弧线外被切"的缺角。
- 宽卡片（非紧凑）布局同样接入 `sidePad`，首个数字和 × 不再贴边。
- 进度条按自身纵向区间让位，右端圆头完整。

---

# 1.1-58 四个问题的修复

## 1. 圆角：形状被"切平"、右端露出一块

根因有两层：

- `cornerRadius` 没有夹到半高。收起态卡片只有 44pt 高，半径滑到 34（再乘 cardScale 可能到 50+）时
  `CALayer` 的圆弧半径超过半高，连续曲率失效：四角的弧接不上，上下边被拉成直线，看起来就是
  "左上圆、左下尖、右边多一块"。现在统一由 `-pgEffectiveCornerRadius` 计算并 `MIN(radius, height/2)`。
- 圆角只设给了 `self.layer` 和 blur/tint，`closeButton`(20pt, r=13)、播放按钮(24pt, r=19) 也都超了半边长，
  同样会被切。现在按边长的一半设置。

另外状态行原来从 y=0 开始，胶囊端部的弧直接压在 `19:53` 上；现在按每行的中心高度算出
"圆角在这一行吃进去多少"，再补到 padding 上（`PGRadiusInset`）。

圆角策略新增 `CornerStyle`（0 统一 / 1 收起胶囊 / 2 全部半高 / 3 小圆角），默认按方案 B：统一 34pt，
收起态因为夹到半高自然是胶囊，展开是连续大圆角。

## 2. 滑块只在松手时震动

`PSSliderCell` 内部的 slider 默认只在提交时发 `valueChanged`（松手）。现在：

- `slider.continuous = YES`，拖动过程就发事件；
- 触感从"按时间节流 75ms"改成"按格"：0–1 区间切 40 格，跨一格 `UISelectionFeedbackGenerator`
  响一次，手感是逐格步进，慢拖也不会漏；
- 卡片里的进度条同样改成 30 格 selection 触感，不再用 `AudioServicesPlaySystemSound(1519)`；
- 连续拖动时 `CFPreferences` 写入不变，但 Darwin 通知合并到 100ms 一次，避免 SpringBoard 每秒重排几十次。

## 3. 长按呼不出播放控制 / 4. 卡片自己缩回去

这两个是同一个根因。旧实现把卡片塞进 `SBGrabberTongue._tongueContainer`，再把容器的 frame 改成卡片大小：

- SpringBoard 每次布局都会把 tongue 的 frame 重置回原生尺寸 → 卡片被压回 44pt（第 4 条）；
- tongue 自己带 `clipsToBounds`，展开多出来的高度被裁掉 → 看着像长按没反应（第 3 条）；
- tongue 的胶囊端头和 ∧ 箭头没被完全盖住 → 圆角外侧露出那块（第 1 条截图右侧）。

现在：

- 下拉时卡片作为 **窗口级独立视图**（`PGEdgeCardContainer`）挂在面板窗口最上层，不碰 tongue；
- 面板收起（`_willDismiss`）时把卡片搬进自建的 `PGOverlayWindow`（`UIWindowLevelAlert + 1`），
  层级高于 App，所以卡片会一直留在顶部，不会跟着面板消失；
- 悬浮窗的 `hitTest` 只放行卡片区域，其余点击全部穿透，不会挡到下面的 App；
- 移除了所有延时收起逻辑：只有点 × 或关掉总开关才移除；展开状态在换窗时保持不变；
- 长按 0.32s 触发，开始时有一次 medium 触感，`allowableMovement` 放宽到 24pt。

## 5. 封面占位符是一根竖条

`artworkFallbackLabel` 的字号写死 25pt，而 label 只有 18×18（收起态），字形被裁成一条竖线。
现在字号跟着封面尺寸走（`art * 0.62`）。

## 6. 字体大小滑杆把状态行撑爆

`configuredFontWithSize:` 之前忽略传进来的 size，直接把"字体大小"（默认 15）当字号用，
9pt 的状态行被撑成 15pt。现在按 `fontSize / 15` 的比例缩放各档字号，滑杆仍能整体放大缩小。

## 验证

静态检查：括号/结构配平、`@interface`/`@end`、`%hook`/`%end` 配对已过。
仍需在 iPhone 14 Pro Max / iOS 16.3.1 / Dopamine RootHide 上实机验证，日志在
`/var/mobile/Media/PerfectGrabber.log`（`[PG] present in ...` / `[PG] docked in ...` / `[PG] hide`）。

## 1.1-60 原生面板内嵌实验包（仅候选测试）

此改动依据用户选择，尝试把卡片放进原生面板窗口的内容视图树，不创建 alert-level 浮窗。下拉面板收起时卡片随之移除；该挂载点仍未在 iPhone 14 Pro Max / iOS 16.3.1 真机核实，可能被 SpringBoard 自身布局重排或裁剪，也可能并非抓取器私有面板窗口。展开高度滑块受到面板可用高度约束。

加入独立展开高度/字体粗细设置；长按展开可选；箭头按钮手动展开/收起；歌词通过 LRCLIB 网络查询，默认关闭，仅发送曲名/歌手，且尝试在关闭、切歌、面板收起时取消请求。歌词匹配、音乐 App 的 seek/按钮状态需真机验证。歌词服务返回歌词文本时应遵守其许可。

**实验候选，不是已验证修复版。**构建失败或设置页/面板异常时请先卸载，不要用旧包覆盖安装；先确认目标设备回滚路径。未安装/测试到 iPhone 14 Pro Max / iOS 16.3.1 / Dopamine RootHide。

## 1.1-62 截图反馈修订（待编译）

- 温度显示改为 ASCII `T xx°`，避免 ♨ 字形在设备上缺失；收起行重排时间/电量/温度/CPU，取消中间空白。
- 长按卡片展开后切到穿透触摸的高层覆盖窗口，隐藏原生胶囊的视觉图层，并在覆盖层中保持卡片展开。
- 长按开始先展开再转到高层、游戏触摸穿透窗口；松开不再自动收起，只有箭头按钮控制收放。
- 用户截图显示长按松手/原生面板 dismiss 会撤销卡片；本版将展开卡片迁到可穿透的 RootHide 高层窗口。其窗口、手势路由与横屏安全区坐标未真机验证。

在 iPhone 14 Pro Max、iOS 16.3.1、Dopamine RootHide 上未实测。仅在静态结构检查通过，需重新用 GitHub Actions 构建并实际安装后验证。

## 打包

macOS GitHub Actions 出 rootless 与 roothide 两种包，命令不变：

```bash
make clean && make package THEOS_PACKAGE_SCHEME=rootless FINALPACKAGE=1
./roothide-repack.sh packages/*rootless.deb dist/xxx_roothide.deb
```

## 1.1-86（2026-11-30）
- 卡片宽度滑块改为 240–900pt（代码内钳制同步收紧）。
- 亮度第三次修复：新增 5 路并发 setter（UIApplication.backlightLevel、SBBrightnessController._setBrightnessLevel:showHUD:、SBBacklightController.setBacklightLevel:source: 及单参版、SBDisplayBrightnessController.setBrightnessLevel:、UIScreen.brightness），全部按 ObjC 类型编码经 NSInvocation 派发；读值路径加 UIApplication.backlightLevel。
- 控制卡（亮度/音量）上单击空白处即可退回媒体卡（滑杆/按钮上的点击不触发，长按仍可用）。
- 设置页：数值标签移到最右侧并垂直居中，滑块相应缩短，不再重合；所有 group 标题字号加大到 17pt Semibold。
- 流光弃用波浪遮罩，改为与卡片同宽同高的水平渐变光带，从左到右全卡覆盖扫过（时长随宽度自适应）。
- 播放控制按钮加大（非紧凑 34→52pt、紧凑 34→46pt，图标 pointSize 18→24）。
- 卡片高度滑块重新加入设置页，范围放宽 60%–220%（CardHeightScale，按百分比显示），代码内所有高度钳制同步放宽。

## 1.1-87（2026-11-30）
- 文字大小滑块上限 24 → 50pt；字号比例上限同步放宽（0.55–2.60），实际字号上限 40pt，防止极端值撑爆。
- 状态行（时间/电量/温度/CPU）图标随字号缩放，图标高度与文字一致（按字体 pointSize 与 capHeight 对齐）。
- 电池图标逆时针旋转 90°（横向 → 竖立，电极朝上），充电闪电电池同样旋转。
- 状态行高度随字号自适应（收起/展开/控制卡三套布局），卡片最小高度同步长高，大字号不再被裁切。
- 退出游戏回桌面或切换其它 App 时自动关闭卡片：0.5s 定时检查前台应用（SpringBoard._accessibilityFrontMostApplication 为主，SBS 私有函数兜底），变化或连续 1s 取不到即 hide。
- 设置页新增「圆角模式」：全圆角（半径=半高）/ 小圆角（6–18pt），点击切换。
- 设置页新增「卡片质感」：默认 / 毛玻璃 / 高斯模糊，点击循环切换。
- 设置页圆角模式、质感、背景色三行按钮统一为点击式。
- 双指长按卡片弹出「快速调节」面板：卡片宽度/高度/文字大小/粗细/透明度/模糊度/圆角七个滑块内嵌，面板打开时卡片自动长高，关闭恢复；面板打开期间禁用卡片手势避免误触。
- 新增 PGQuickPanel.h/.m。

## 1.1-88（2026-11-30）
- 滑块全面改成参考图的胶囊样式（− / 细轨道 / 大圆点带投影 / + / 右侧数值）：新增 PGSliderBar，快速调节面板与设置页共用同一实现；设置页改用自定义 PGSliderCell（透明 cell + 66pt 行高），不再依赖 PSSliderCell。
- 卡片流光改为"色标动画"：光层与卡片同宽同高，渐变里的三个色标从 -1 走到 2，任意卡片宽度都能从最左完整扫到最右（之前移动的是图层位置，拉宽后动画仍按旧宽度计算，所以扫不完整）。
- 卡片高度范围改为 20%–200%（设置页、快速面板、偏好读取、布局钳制同步）。
- 播放控制按钮改为紧贴进度条/时间行下方，卡片高度调大时空余留在底部，不再把按钮越推越远。
- 进度条换成 GPU 流体着色器（Metal + 运行时编译 MSL：FBM 噪声平流 + 流动光带 + 边缘柔光 + 发光把手），Metal 不可用或编译失败时自动回退原 CA 动效。
- 修复展开态回桌面卡死：彻底移除 SpringBoard._accessibilityFrontMostApplication 与 SBSCopyFrontmostApplicationDisplayIdentifier（前者会阻塞辅助功能服务把 SpringBoard 主线程钉死 → 桌面冻住，后者在此机型会把 0x10000003 当 CFString 返回 → 崩安全模式），前台判断改走 LSApplicationWorkspace 且只在后台队列执行，1.5s 超时即永久停用轮询；隐藏卡片统一 requestHide 延后一拍执行，避免在回调里重入拆视图树。
- 快速调节面板临时高度 360→420pt。

## 1.1-89（2026-11-30）
- 双指长按的「快速调节」面板改为**独立挂在卡片下面**（不再覆盖播放卡片）：面板是容器里卡片之外的平级视图，顶边始终在卡片底边之下，卡片不再为面板临时长高。
- 面板布局紧凑化：标题移到滑块左侧同一行（行高 33pt），去掉了每行的独立标题行；宽度 ≥400pt 时自动并成两列（7 项从 7 行压到 4 行），整体高度从约 420pt 降到约 180–275pt。
- 面板跟随卡片：卡片高度/位置变化时按 0.15s 定时器 + layoutSubviews 双重跟随；卡片被回收时面板同步撤掉，不留孤立滑块条。
- 卡片容器 PGEdgeCardContainer 的 hitTest 增加对卡片外附加视图（面板）的命中，面板滑块可以正常拖动。
- 新增「卡片位置」设置项（EdgeSnap，默认开启）：按呼出位置落在屏幕左半/右半，卡片直接贴住对应侧的屏幕边缘（已计入横屏安全区），宽度不超过屏宽时才会贴边；关闭则恢复跟随手势居中。浮层分支（overlayWindow）同步。

## 1.1-90（2026-11-30）
- 修复流体进度条"卡住不动"：CADisplayLink 只在首次激活时启动过，卡片回收再呼出后（didMoveToWindow 重挂）永不重启，Metal 层永远停在最后一帧。现在 didMoveToWindow / layoutLayers 都会重新拉起 displayLink。
- 修复进度"秒数不准确"：PGNowPlaying.elapsed 之前只要读到 PlaybackRate = 0 就直接返回快照值，而不少音乐 App 根本不上报该字段，结果进度只在 1.5s 轮询时跳一下。现在 rate 缺失或为 0 时按 1.0 倍推算，且加 2.5s 播放宽限 + "有曲目有总时长且近期有信号"的乐观判定，进度连续平滑；换歌/无曲目时重置为 0，seek 后以目标值为锚点前进。
- MediaRemote 轮询从 1.5s 加密到 1.0s，时间校准更勤。
- CAMetalLayer 设置 allowsNextDrawableTimeout = NO、maximumDrawableCount = 3，避免在 SpringBoard 里偶发等待 drawable 卡住。
- 卡片位置固定贴"下拉通知中心那条边"：竖屏固定贴状态栏下方，横屏固定贴视觉顶部，不再跟随胶囊 y 值。
- 修复横屏顺时针/逆时针握持时卡片跑到屏幕下方：overlay 根控制器的界面方向改为以游戏场景的真实方向（targetScene.interfaceOrientation）为准，不再用设备方向反推（旧映射在另一种握法下会把窗口转 180°）。

## 1.1-91（2026-11-30）
- 卡片位置改回**默认水平居中**（EdgeSnap 默认关闭）：无论竖屏/横屏、从左还是从右呼出，卡片都在屏幕中线；「卡片位置」仍可切到贴边模式。
- 卡片顶边改为**贴屏幕最上沿（0pt）**：去掉竖屏 72pt / 横屏 12pt 的预留，浮层分支与横屏旋转分支同步为 0。
- 「快速调节」面板：宽度固定 **500pt**（屏幕更窄时按安全边距收）、**水平居中**在媒体卡片正下方，方向随卡片（横竖屏一致）；面板与卡片同一条中轴线。
- 圆角上限放大：设置页/快速面板滑杆 80 → **160**，小圆角模式实际上限 18 → **40**（全圆角仍按半高）。
- **修复设置页闪退（重点）**：bundle 以 `-undefined dynamic_lookup` 链接，之前直接引用了 `_OBJC_IVAR_$_PSListController._specifiers` 以及一批 `PS*Key` 外部常量；只要系统里这些符号名对不上，dyld 在加载 bundle 时就会 "Symbol not found" 直接崩（表现就是一进插件页闪退）。现在：
  - specifier 键名全部改成等价字符串字面量（PGSpecifierKeys.h），不再产生 PS* 常量符号引用；
  - 不再读写父类 `_specifiers` ivar，改用 `[super specifiers]` 读取、`setSpecifiers:nil` + `reloadSpecifiers` 刷新；
  - 删掉依赖私有 `specifierAtIndexPath:` 的行高重写（Preferences 自己会读 `height` 键）；
  - PGSliderCell 兼容两种 PSTableCell 初始化路径，`refreshCellContentsWithSpecifier:` 全部加异常保护；
  - 新增未捕获异常日志 `/var/mobile/Media/PerfectGrabber-settings.log`，再闪退可直接把这个文件发回来定位。
- **修复亮度调节无效**：新增最底层的 `BKSDisplayBrightnessSet`（BackBoardServices，用 dlopen/dlsym 运行时取），并补上 `SBDisplayBrightnessController` 的多种单例名（sharedInstance / sharedBrightnessController / sharedController）与 `setBrightnessLevel:animated:`；松手后 0.12s / 0.45s 再各下发一次，抵消自动亮度把值拉回；启动时把可用链路写进日志。
- 新增设置项「**进度条颜色**」（ProgressColor，调色板选择）：流体的 deep / aqua 双色由所选颜色派生，实时生效；选了自定义色后不再自动变色。
- **去掉流体周围的虚影**：删掉轨道外圈 halo 与把手 glow 两段着色器发光，把手改为纯白实心圆点（CA 回退版本同步去掉 halo 层与投影）。

## 1.1-92（2026-11-30）
- **修复设置页空白**（1.1-91 去掉 ivar 访问后的副作用）：重写 `specifiers` getter 时父类内部走的是 ivar，不经过 getter，所以列表被当成空的。现在三路兜底：① 重写 `loadSpecifiersFromPlistName:target:`（标准扩展点）；② 重写 `specifiers` getter 并通过 `[super setSpecifiers:]` 回写父类缓存（不碰 ivar 符号）；③ `viewDidLoad` 里若仍为空则 `setSpecifiers:` + `reloadSpecifiers`。并把 specifier 数量写进 `/var/mobile/Media/PerfectGrabber-settings.log`，万一还空白可据此定位。
- **修复快速调节面板方向错乱**（横屏时滑块竖排、整块跑到卡片右边、文字竖写）：根因是卡片在横屏时自己带 90° transform 来抵消窗口方向，而面板以 identity 挂上去就躺倒了。现在面板**套用与卡片完全相同的 transform**，位置按卡片的本地坐标（卡片本地 +y = 玩家看到的下方）换算到宿主坐标，固定 **500pt 宽**、与卡片同中线、紧贴卡片下沿；下方空间不足时压缩高度（面板内部可滚动）。
- 面板出现/消失动画只做淡入淡出，不再改 transform（旧的位移动画会把旋转覆盖掉，导致面板"跳"一下再躺倒）。

## 1.1-93（2026-11-30）
- **修复设置页闪退（SIGABRT @ -[PSListController tableView:cellForRowAtIndexPath:]）**：根因是"specifier 的 cell 类型是 PSSliderCell、cellClass 却指向自定义的 PGSliderCell"，PSListController 会向这个混合体发送滑块相关消息，PGSliderCell 没实现 → unrecognized selector → 转发崩溃。设置页滑块改回**系统原生 PSSliderCell**（不再设 cellClass / 高度），只保留 group 标题的加粗放大。
- specifier 数组不再在 `specifiers` getter 里调 `[super setSpecifiers:]`（父类 setter 会释放旧数组，tableView 还持有旧 cell 的 specifier → 野指针），改成 `viewDidLoad` 里一次性交给父类；刷新统一走 `pgReloadSpecifiers`（先建好新数组再整体替换）。
- **快速调节面板滑块拉不动**：① `UIScrollView` 设 `delaysContentTouches=NO`、`canCancelContentTouches=NO`，不再抢滑块的触摸；② PGSliderBar 新增紧凑模式，面板里隐藏 ± 按钮，轨道宽度从约 32pt 放宽到约 130pt；③ 行内标题宽度 56 → 50。
- 媒体卡片顶边 0pt → **1pt**（三个布局分支同步）。

## 1.1-94（2026-11-30）
- **修复设置页整页空白（彻底换路径）**：界面结构改由 bundle 内的 **`Root.plist`（标准 Preferences 格式）** 描述，`PSListController` 走它自己的原生加载流程 —— 不再重写 `specifiers` getter、不再手动 `setSpecifiers:`、不碰父类 ivar。1.1-91 的闪退源于 `PS*Key` 这批 `FOUNDATION_EXPORT` 外部常量在设备上绑定失败（已全部换成字面量），而 1.1-92/93 的空白是因为代码构建的数组没有进入 PSListController 内部真正用于渲染的那份数据源。plist 路径由框架自己创建 specifier，target / action / get / set / defaults 全部由框架配置，不会再出现"数组非空但表格为空"。
- `viewDidLoad` 三级保障：① 父类已加载则直接用；② 为空则显式 `loadSpecifiersFromPlistName:@"Root" target:self`；③ 仍为空才用代码构建兜底。三级都会把数量写进 `/var/mobile/Media/PerfectGrabber-settings.log`。
- 动态按钮标题（圆角模式 / 质感 / 位置 / 两种颜色）改为**只更新已有 specifier 的 label** 后 `reloadSpecifiers`，不再重建整个数组。
- 设置页滑块沿用**系统 PSSliderCell**（整行宽，可直接拖动）。

## 1.1-95（2026-11-30）
- **快速调节面板改成一列**：`pgColumnCountForWidth:` 固定返回 1，7 个滑块自上而下逐行排列（标题在左、胶囊轨道在右），不再在宽屏时自动并两列。
- **设置页每个滑块左侧加名称**：1.1-94 的日志确认 `Root.plist` 已加载 22 项、无异常，但系统 `PSSliderCell` 在这台设备上只画滑块不显示 label。现在 `willDisplayCell` 里对滑块 cell 自绘一个左侧标签（13pt Semibold，secondaryLabel 色），并把系统滑块整体右移、宽度收到数值标签之前；布局做两遍（系统 layoutSubviews 可能重置 frame），保证位置稳定。

## 1.1-96（2026-11-30）
- **修复「点击切换按钮后整页空白」**：根因是 `pgReloadSpecifiers` 调了 `-reloadSpecifiers`，它会清空/重建 specifier 数组，而我们的数组是 `viewDidLoad` 里显式从 Root.plist 加载的，清掉之后不会再加载 → 表格变空。现在改成只调 `[table reloadData]` 重绘（数组完全不动），`reloadSpecifiers` 仅在 table 还没建立时兜底。「恢复默认设置」也改走同一路径。
- **砍掉「卡片位置」切换**：按钮没用还容易让卡片跑偏。`Root.plist` 里对应项、控制器里的 `toggleEdgeSnap` / `edgeSnapButtonTitle` 全部删除；`Tweak.xm` 三处布局分支（面板、浮层、旋转）里的 `edgeSnap` 判断一并移除，卡片**始终水平居中**。
- **设置页滑块标签重新实现**：不再按 cell 类名（`PSSliderCell`）判断——不同系统上实际类名/层级不同，之前整个跳过。现在直接遍历 `contentView` 找 `UISlider`，命中即自绘左侧名称标签并把滑块右移；specifier 取不到时再用 `specifierAtIndexPath:` 兜底。

## 1.1-97（2026-11-30）
- **设置页滑块文字与轨道重合**：根因是 `PSSliderCell` 的 `UISlider` 藏在内部容器里，之前只在 `contentView` 的第一层找，拿到 nil → 自绘的左侧标签没有把滑块推开，正压在轨道上。现在递归查找 UISlider，并改成**两行式**：名称固定在左上角（13pt Semibold），滑块与右侧数值用 `transform` 整体下移 —— transform 不会被系统的 `layoutSubviews` 还原，位置稳定；每个滑块行高 64（Root.plist `height`）。
- **点击切换后文字不变**：Root.plist 里按钮写的是 `action` 字符串，`buttonAction` 可能为空 → 标题刷新循环直接 `continue`。现在两条路都取（buttonAction / action 字符串）；`viewDidLoad` 里还会把 `action` 补写成 selector（点了没反应的情况一起修）；`reloadData` 后再把可见 cell 的文字直接压一遍。
- **媒体卡状态行上移、专辑放大**：状态行 y 8→5（媒体卡与控制卡同步），状态行到封面的间距 7→4，封面 42→56pt（受剩余高度约束）；展开态封面 60→72pt。
- **进度条流体更自然**：噪声频率与速度整体降下来（0.026/0.85 → 0.020/0.34），两层噪声用 smoothstep 平滑混合，去掉 `pow(...,3)` 的硬带状高光，进度边缘过渡 1pt→1.6pt；把手改成**半透明玻璃圆点**（alpha 0.58，边缘柔和），CA 回退版同步改成 62% 白色。
- **改名 + 图标**：`Name` / 设置页标题 / 分组标题统一为「Ntonia-游戏便捷信息卡片」；`icon:` 换成本仓库 `icon/NtoniaGameCard.png`（蓝青玻璃卡片：状态行四图标 + 圆形专辑 + 流体进度条，一眼是"游戏内信息卡"）。

## 1.1-100（2026-12-01）
- **设置页滑块震动沿用卡片同款**：把 `PGSliderBar` 的触觉实现抽成 `PGSliderPrepareHaptic` / `PGSliderImpactHaptic`（常驻 Light 反馈器、按下 prepare、每跨 1 个整数刻度触发一次），设置页与双指长按的快速调节面板调用同一份代码；同时删掉设置页里的「滑动触觉反馈」开关（不再需要单独控制）。
- **修复暂停后再播放，时间秒数不走**：根因是暂停时伪造了 `hasPlaybackRate = YES / rate = 0`，很多 App 的 now-playing 字典本来就不带 PlaybackRate，恢复播放后仍读到 0 → 永久冻结；且解除暂停锁定要求 `mrIsPlaying && ratePositive` 同时为真，MR 缓存滞后时永远解不开。现在暂停只锁 override、不再伪造速率；播放时重新起锚并给 4s 宽限窗口；只要时间轴真的前进就立刻解除暂停锁定并按在播处理（新增 `advancingUntil` 窗口）。
- **时间秒数移到进度条两侧**：展开态改成 `0:42 ▬▬▬▬ 3:58` 的单行布局，进度条严格居中，左右时间等宽；播放条高度 15 → 22pt，触控区域同步变高。
- **播放进度条加粗 + 流光改色**：轨道从 1.2pt 加粗到 5–6pt（Metal 与 CA 回退版同步）；已播放段整段使用设置里的进度条颜色（深→亮同色相渐变 + 流动噪声 + 双速光带），不再向灰色轨道/橙色尾巴衰减；GPU 着色器真正读取 deepColor/aquaColor，修复「设置项进度条颜色无效」。
- **卡片高度上限 100%**：设置页与快速面板的「卡片高度」滑杆上限 200% → 100%，各处内部钳制同步改为 0.20–1.00。
- **插件介绍改为使用说明**：`control` 的 Description 与设置页分组 footer 都换成完整使用说明（呼出/展开/跳转/长按切换/快速调节/自定义）。

<!-- build retry 1.1-100 -->

## 1.1-101（2026-12-01）读秒整体重做

**根因**：旧实现把「是否在播 / 进度该不该走 / 能不能回退」塞进 `elapsed` getter，用 `advancingUntil`、`stationarySampleCount`、手动 override 等一堆启发式互相打架；同时完全没用 MediaRemote 的 `kMRMediaRemoteNowPlayingInfoTimestamp`，而 `ElapsedTime` 是 App 推送那一刻的值，直接当"现在"用，秒数必然永远落后推送间隔，表现为时快时慢、暂停后不走、跳一下再停。另外关闭卡片时移除了通知观察者，但"只注册一次"的标记导致重新打开后不再挂载，只剩 1 秒轮询兜底。

**重做方案（时钟模型）**：
- `当前秒数 = clockBase + (CACurrentMediaTime() - clockStamp) × clockRate`。getter 变成纯函数，不再有任何判断分支；`isPlaying` 直接由 `clockRate > 0` 决定，"在播"和"秒数在走"从此不可能不一致。
- **时间戳补偿**：用 `Timestamp` 把采样值补到"此刻"（`elapsed + age × rate`），彻底消除推送间隔带来的固定滞后。
- **校准只向前**：采样比本地钟快 → 向前对齐；比本地钟慢 1 秒以内 → 忽略（单调钟比滞后样本准）；回退 1–2 秒需连续两次一致才认；超过 2 秒的大跳（拖动/换歌/长时间无采样）直接重锚。
- **换挡定格**：播放↔暂停、倍速变化时先把当前秒数定格再改速率，绝不重复计时或倒算。
- **按键即时生效**：点播放/暂停立刻改速率并定格，2.5 秒宽限内以按键为准；宽限之后，只要时间轴确实在前进就继续按在播处理，不再被字典里缓存的 `PlaybackRate=0` 冻住。
- **拖动保护窗口**：拖动后 3 秒内等 MediaRemote 追上目标位置，避免松手瞬间被旧样本拉回去。
- **观察者每次挂载**：MR 通知注册只做一次，观察者跟随每次监听，重新打开卡片也能即时收到暂停/切歌推送。
- UI 侧进度刷新 0.1s → 0.05s，且文本不变时不再重复赋值。

## 1.1-102（2026-12-01）

- **进度条/秒数卡死自愈**：手势被系统或父视图抢走时 `touchesEnded` 可能不回调，`isSeeking` 会永久停在 YES，之后进度条和秒数再也不刷新。现在 4 秒没有拖动事件就自动解除，并且触摸被取消时不再误触发跳转（新增 `onSeekCancelled`）。
- **秒数定期超前再倒回**：部分 App 播放中不再刷新 `Timestamp`，同一份旧字典被轮询反复读到，旧逻辑会把「时间戳补偿」越推越远、再被大跳分支拉回。现在只有**确实收到新推送**（时间戳变化）才允许跳转/回退，同一份推送只做小幅向前对齐；时间戳夹住上限而不是清零（清零会造成一次可见的倒退）。
- **循环/重播立即生效**：播到尾部又回到开头时直接重锚，不再等两拍确认。
- **进度刷新不再依赖展开判定**，改为看进度条是否可见；秒数先更新、总时长缺失也不影响。
- **新增读秒诊断日志**（每 5 秒一行：位置/速率/时钟有效/原始值/距上次采样/有无推送）。
- **插件介绍**改为使用说明：游戏界面下拉通知栏感受震动呼出卡片 / 1.上滑回收卡片 / 2.长按切换卡片调节亮度音量 / 3.双指长按呼出滑块调节（`control` 与设置页 footer 同步）。

## 1.1-103（2026-12-01）
- **设置页图标与 Sileo 图标统一**：用 `icon/NtoniaGameCard.png` 重新生成 `prefs/Resources/NtoniaPGIcon.png / @2x / @3x`（29/58/87），设置列表里的插件入口从此与 Sileo 显示同一张图。

## 1.1-104（2026-12-01）读秒「不跳」专项
- **换歌误判**：以前把 `歌名|时长` 拼成时间轴 key，流媒体常先把 Duration 报成 0 再给真实时长，同一首歌被当成换歌 → 秒数跳回 0。现在只看歌名。
- **校准改为平滑追赶**：单次最多修正 0.30s，差得多就分几拍追上；不再一次对齐一大截。小于 2.5s 的落后直接忽略（本地单调钟更准），所以秒数不会突然倒退。
- **大跳才重锚**：只有差值 > 2.5s 且确实收到新推送时才一次到位；返回跳转要连续两次一致才认。

## 1.1-105（2026-12-01）
- **作者名称改为 Ntonia**：`control` 的 `Author` 字段由 `NetSkao` 改为 `Ntonia`，Sileo 包详情页显示的作者随之更新。

## 1.1-106（2026-12-01）

- **维护者也改为 Ntonia**：`control` 的 `Maintainer` 由 `Huayuarc` 改为 `Ntonia`，与 `Author` 一致。
- **读秒：改用「实测倍速」**。相当多 App（尤其游戏、流媒体）的 `PlaybackRate` 字段是空的，或暂停后一直留着 0，但它推上来的 `ElapsedTime` 是准的。现在用「秒数变化 ÷ 经过时间」反推真实倍速（EMA 平滑），只要时间轴真的在动就一定测得到 1.0/1.25/1.5，完全不依赖字典字段；只有在 MR 说在播或刚刚看到进度前进时才采信实测值，避免暂停后继续跑。
- **采样提到 4Hz**：轮询 1s → 0.25s（播放态/客户端仍 1s 一次）。推送间隔通常 1~5s，采样越密，时间戳补偿要补的年龄越短，误差越小。
- **校准改为平滑追赶**：单拍最多补 0.3s，差值 > 2.5s 且确认是新推送才一次到位，永不倒退。
- **进度条改成流体发光**：轨道加粗胶囊；已播放段竖向「灯管」高光 + 双速流光 + 同色外辉光（贴着已播放段，不外溢成虚影）；进度头白热核心 + 同色 bloom；CA 回退路径同步加辉光阴影。
- **设置页滑块震动手感对齐卡片**：触觉刻度改为「整条行程 100 格」，与卡片滑块完全一致（之前按数值 1 格算，字体、粗细这类窄量程滑块只有十几次震动，手感明显不同）。

## 1.1-107（2026-12-01）设置页改版：方案 B · 深色霓虹

- **整体深色**：设置页强制 `UIUserInterfaceStyleDark`，背景 `#080B10`，分隔线 `#181F27`，导航栏黑色标题浅色。
- **顶部品牌区**：插件图标（与 Sileo 同一张）+ 名称 + 「版本 · 作者 Ntonia」，背后一团蓝色径向光。
- **分组标题**：青色 `#39D6FF` 11.5pt 加粗 + 1.1 字距；分组脚注改为灰蓝 `#6C7C91`。
- **滑块改霓虹轨道**：用图片绘制「蓝→青渐变 + 青色外发光」的 6pt 胶囊轨道（替代纯 tintColor），把手换成带青色辉光的白色圆点；UISlider 的 min/max track image 与 thumb image 全部替换。
- **滑块文字**：名称 14pt Semibold `#DCE4F0`，数值 12.5pt 等宽 Semibold `#4FA8FF`（右对齐，跟着轨道中线）。
- **开关**：onTintColor 统一霓虹蓝 `#0B5BFF`。

## 1.1-108（2026-12-01）设置页对齐 / 滑块刻度音效 / 图标与介绍

- **四行按钮重新排版**：「圆角模式 / 卡片背景颜色 / 进度条颜色 / 卡片质感」不再把取值塞在标题后面（`· 小圆角（点击切换）` 长短不一，中缝参差）。现在名称固定左对齐 16pt，取值右对齐贴在行尾（等宽数字、霓虹蓝），末尾加一个灰色 `›`。行高统一 46，和滑块行同高。取值通过 specifier 属性 `pgDisplayValue` 传递，cell 复用时自动刷新/隐藏。
- **滑块「一格一格」**：拖动吸附到整格（宽度 10pt、圆角 2、其余 1），每跨一格给一次 `UIImpactFeedbackGenerator` 轻震，同时播一声系统 Tock；35ms 内合并，快拖不会糊成噪音。设置页与卡片里的滑块共用同一份 `PGSliderImpactHaptic()`，两边手感、声音一致。
- **新增「滑块音效」开关**（`SliderSoundEnabled`，默认开），随时可关；恢复默认设置会一并还原。
- **设置页图标改为 Sileo 同款**：按 Sileo 的显示方式重新生成 `NtoniaPGIcon`（46/92/138）：白色圆角卡片 + 内缩 5pt 的原图标（半径 12/8.5），与包详情页看到的那张完全一致；顶部品牌区不再二次裁圆角。
- **插件介绍/使用说明**改为：游戏界面下拉通知栏感受震动呼出卡片（再次下拉展开播放控制）／1.长按进入亮度/音量调节／2.双指长按展开滑块调节卡片／3.上滑关闭卡片（`control` 与 `Root.plist` footer 同步）。

<!-- retrigger: ldid 安装网络失败，重新构建 -->

## 1.1-109（2026-12-02）玻璃胶囊滑块 / 新图标

- **设置页滑块改「玻璃胶囊」**：未播放段是真正的玻璃管（上亮下暗的纵向渐变 + 1pt 青色内描边 + 极淡外晕），已播放段是半透青蓝玻璃（横向 深蓝→青→冰蓝 + 竖向白色高光 + 内描边 + 7pt 同色辉光）。轨道由 6pt 加粗到 **9pt**，把手由 14pt 白点放大到 16pt（26pt 图，含冷色内渐变和 0.8pt 淡青描边）。
- **轨道贴图固定 3x 渲染**：`UIGraphicsImageRendererFormat.scale = 3.0`，拉伸后不被系统按 1x 重采样，细描边不糊。
- **图标重做**：以用户给的 1024 参考图为唯一源，按卡片几何中心裁成正方形，卡片高度占 70%（白边 119/120、上下 154/154），裁掉右下角水印，卡片外场景径向压暗。输出 512（Sileo 显示）+ 46/92/138（页头与列表共用，满幅图按连续圆角裁切）。
- **上传产物补全**：workflow 的 artifact 之前只上传 `*roothide.deb`，rootless 包虽然构建成功却没进 zip；现在同时上传 `*rootless.deb`。

## 1.1-110（2026-12-02）自绘滑块轨道 / 图标尺寸修正

- **滑块「怪怪的」的原因**：UISlider 对 `minimumTrackImage` 是**平铺**绘制，真机上一条轨道里会重复出现两三段渐变（截图里“一半浅青、忽然跳到深蓝”的台阶）；另外 cell 布局给滑块加过 `verticalScale = 0.70` 的纵向缩放，轨道被压到 6.3pt、把手也成了椭圆，所以怎么加粗都不明显。
- **改成自绘轨道** `PGNeonTrackView`：放在滑块容器下面一层，宽度按把手位置实时计算，渐变（蓝 → 亮蓝 → 青 → 冰蓝）一次铺满整段，不再有接缝与错位；去掉了未播放段的青色亮边，改成 5.5% 白 + 顶部细高光 + 0.5pt 淡描边，不再像「空心胶囊」。
- **真实加粗到 11pt**（原 9pt 被 0.7 压成 6.3pt），把手 18pt；去掉纵向缩放，只做平移，圆点恢复正圆。
- **图标尺寸修正**：列表里显得大，是因为 `NtoniaPGIcon@3x` 是 138px（=46pt），而列表按图片原始点数显示，于是比别的插件（29pt）大一圈。现在拆成两套：`NtoniaPGIcon` 29/58/87（列表用）、`NtoniaPGIconHeader` 46/92/138（页头用），并重新按 70% 卡片占比、居中裁切生成。

<!-- retrigger 1.1-110 build -->

## 1.1-111（2026-12-02）滑块对齐与可见度 / 进度条不再贴底被裁

- **滑块「怪怪的」三处根因**：① 未播放段只有 5.5% 白，卡片背景设成 `#000000` 时在纯黑上等于隐形，整根看着像断成两截；② 填充末端按 `(width - 26) * ratio` 估算，而 UISlider 的 thumb 圆心受 `trackRect` 内缩影响，真机上蓝色填充会越过把手一截；③ 渐变末端取到接近纯白，整条发白。
- **修法**：未播放段提到 13% 白 + 纵向玻璃渐变（18% → 0 → 压暗 12%）+ 0.5pt 淡边，和填充段同粗；填充末端改用 `thumbRectForBounds:trackRect:value:` 取真实圆心（`convertRect:` 转到轨道视图坐标），严格停在把手中心；渐变改 `#0B46FF → #1478FF → #22C6EE → #7FE9FF`，冰蓝只占最后 10%，并加 0.7pt 内描边；轨道 11 → **12pt**，把手 18 → 16pt，外辉光 5.0/0.45 → 4.0/0.38。
- **播放器进度条被遮**：紧凑卡展开时原布局自上而下累加（封面 → 按钮 → 进度条），卡片一矮进度条就整个掉到卡片 `bounds` 外面，落进下方 8pt 处的快速调节面板里，`0:00` 只剩半截。现在改为**底部锚定**：进度条 `bottom = height - 14pt`，按钮行在其上方，封面只吃剩余空间（最小 0，永不溢出）。
- **快速调节面板**：与卡片的间距 8 → 12pt；并新增硬约束「面板顶不得高于卡片底 + 12pt」。原来只限制“不超出宿主底部”，面板一高就被往上顶、压住卡片最后一行。
- 紧凑/普通卡的最小展开高度同步加 6pt（底部留白 8 → 14），避免矮卡片把封面压成 0 还贴边。

<!-- retrigger 1.1-111 build (runner 排队被取消) -->

<!-- retrigger 1.1-112 build -->

## 1.1-112（2026-12-02）数值移出滑条 / 标题栏居中

- **数值不再压在轨道上**：数值 label 之前按滑块中心算 y，正好落在轨道尾部（真机截图里「90」直接压在蓝色滑条上）。现在数值移到**标题行右端**，与名称同一行右对齐；滑块行整行留给轨道，轨道铺满行宽，数值再没有重叠的可能。`pgUpdateSliderValueLabel:` 不再回写 frame（拖动时只刷新文本），位置统一由 `pgDecorateSliderCell:` 的 layout 负责。
- **顶部品牌区居中**：图标、名称、版本号改为中轴居中排列——图标 46pt 在上，名称 16.5pt 与「版本 1.1-112 · 作者 Ntonia」依次居中。
- **分组标题居中**：分组小标题（Ntonia-游戏便捷信息卡片）文字居中；系统给 header 的 frame 左右有缩进，只改 `textAlignment` 会看着仍偏左，所以 frame 也撑到整行宽度。

<!-- retrigger 1.1-113 build -->

## 1.1-113（2026-12-02）播放卡进度条不再贴圆角 / 面板与卡片拉开间距

- **进度条贴弧线**：紧凑卡是胶囊形（全圆角半径 = 卡高的一半），底部只留 14pt 时，时间文字底边正好擦着圆角弧线，真机上 0:00 看着像被切掉一截。底部留白 14 → **18pt**，并在 `PGFrameInset` 算出的内缩之外再加 **6pt** 呼吸位（横屏大卡的进度条同步）。
- **快速调节面板压住卡片底行**：面板与卡片的间距 12 → **20pt**。12pt 在真机上被卡片 1pt 描边和底部辉光吃掉一半，观感就是「面板顶着进度条」。`below` 高度约束同步使用新间距，面板仍不会越出宿主底部。
- **横屏普通卡同步 18pt 留白**：普通（非紧凑）卡的展开进度条底部留白也由 14 → 18pt，与紧凑卡一致，避免横屏大卡上时间文字贴底。

<!-- retrigger 1.1-113 build (runner 排队被取消) -->
<!-- retrigger 1.1-113 build #2 (runner 被取消) -->

## 1.1-114（2026-12-02）时间数字与把手拉开 / 分组标题真正居中 / 滑块拉满填充到顶

- **媒体卡时间数字仍被挡**：竖屏锁屏卡上 0:00 的最后一个 0 被进度条左端把手光晕压住、且整串数字贴着卡片左圆角。时间数字与进度条间距 6 → **14pt**，时间栏内缩 +6 → **+16pt**，时间数字最小宽度 32/34 → 36/38（保证「10:00」这类 5 字符也完整）。
- **分组标题仍未居中**：`pgStyleGroupCell` 的兜底判断把「Ntonia-游戏便捷信息卡片」（15 字符）当成脚注——上限 14 太小。上限放宽到 30，并加逗号排除，分组小标题终于走居中分支。
- **滑块拉满但胶囊没填满**：设置页自绘轨道之前铺满整个 view，而 UISlider 的 trackRect 两端给把手让了半径，把手圆心停在 trackRect.maxX，右侧总留一截灰色。现在轨道改画在 trackRect 内、填充从轨道左端画到把手圆心，拉满时胶囊填到轨道最右端。

<!-- retrigger 1.1-114 build (runner 排队被取消) -->

## 1.1-115（2026-12-02）显示修复

- **媒体卡进度条左端被挡**：起播时 `headX = clamp(progress*w, r, w-r)` 把白色把手夹到轨道左端圆头上，CA 回退版那团 30–52pt 高光带中心也在 `width*progress≈0`，把起点糊住。现在填充末端按真实 `progress*w` 走，只有把手夹进轨道；把手 core/bloom 在 1.2%–4.5% 淡入，CA 的星形把手与高光带 ≤2% 时隐藏。
- **设置页顶栏未居中**：`pgHeaderView` 用 `self.view.bounds.width` 一次性算好 frame 塞进 `tableHeaderView`，首次布局 view 只有 320pt，表格撑到 430pt 后子视图不跟随（实测偏左 54pt）。新增 `PGHeaderView` 在 `layoutSubviews` 按自身 bounds 重新居中，并用 `viewDidLayoutSubviews + pgSyncHeaderWidth` 让页头宽度实时跟随。
- **滑块拉满胶囊没填满**：`trackRectForBounds:` 返回整个 bounds，并不给把手让半径，而把手圆心两端各内缩 13pt。轨道两端改为按 `thumbRectForBounds:trackRect:value:`（最小/最大值）的把手圆心来画，填充末端 = 把手圆心 = 轨道末端。
- 版本号统一到 `1.1-115`，页头版本改为从 bundle 读取。

## 1.1-116（2026-12-02）

- **删除「滑块音效」开关**：设置项与 Root.plist 同步移除，音效本身保留并常开（35ms 防连发）；重置默认的键列表同步清理。
- **播放控制按键缩小**：竖屏 52→46pt、横屏 46→41pt，SF Symbol 24→21pt（仍 Semibold），按钮间距 34/36→31/33，比例重新对齐。
- **设置项顺序调整**：滑块区之后先排「点按切换」类（圆角模式 / 卡片质感 / 进度条样式），颜色选择（卡片背景颜色 / 进度条颜色）排到最后。
- **进度条新增三种样式**（设置页「进度条样式」循环切换，均沿用自定义进度条颜色）：
  - 流体光带（默认，Metal 流体 + 流光 + 发光圆点）
  - 极简细线（3pt 细轨、纯色填充、无把手无光晕）
  - 霓虹灯管（9pt 粗轨、深→亮渐变 + 外发光、末端竖立灯条）
- **修复左端圆头「被啃掉一块」**：把手/灯条圆心 clamp 到轨道左右圆角半径之内，并在进度 0→8% 之间 smoothstep 淡入；GPU 着色器与 CA 回退同步，起播瞬间不再有光斑压在圆头上。

## 1.1-117（2026-12-02）

- **修复霓虹→流体切换后灯条残留**：`_neonCapLayer` 是直接挂在 `self.layer` 上的，之前只在霓虹样式布局里设置显隐；GPU 图层接管后 `layoutLayers` 提前 return，白色灯条没人收，切回流体时一直留在进度条里。现在 `pgActivateFluidIfReady`、`layoutLayers` 的 GPU 分支、`pgApplyStyle` 三处都会收起它并清零透明度。
- **卡片圆角滑块移到卡片高度下面**：`Root.plist` 与代码构建的 specifier 顺序同步调整（卡片宽度 → 卡片高度 → 卡片圆角 → 文字大小 → 文字粗细 → 透明度 → 模糊度）。
- **修复后台回前台设置项空白**：新增 `UIApplicationDidBecomeActiveNotification` 监听，回前台时按入场逻辑恢复 specifier、补按钮 action、刷新标题与主题、重绘表格，并把停在空白处的 `contentOffset` 拉回顶部；`dealloc` 里移除监听。
- **播放控制图标再缩小**：SF Symbol 21 → 18pt（仍 Semibold），按钮尺寸不变（46 / 41pt）。

## 1.1-118（2026-12-02）

- **媒体卡文字居中**：歌名 / 歌手 / 歌词三行改为居中对齐，文字块左右留相同边距，文字中线与播放按键、进度条的中轴重合；紧凑卡片与展开卡片两套布局同步修改。
- **产物命名恢复 Ntonia-GameCard**：deb 文件名从 `Ntonia-PreferenceLoader_*` 改回 `Ntonia-GameCard_*`（`Package:` 标识 `com.netskao.perfectgrabber` 自原始版本起未改动）。

## 1.1-119（2026-12-02）

- **点击封面回到播放器**：媒体卡的专辑封面加单击手势，取 `PGNowPlaying.bundleIdentifier`（MediaRemote 记录的正在播放客户端），用 `LSApplicationWorkspace openApplicationWithBundleID:` 把音乐 App 拉到前台，成功后卡片自动收起；取不到来源 App 时只给警告震动，不猜也不跳。
- **仓库改名同步**：仓库 `Ntonia-PreferenceLoader` → `Ntonia-GameCard`，`control` 的 icon 链接与歌词查询的 User-Agent 一并换到新仓库名。

## 1.1-120（2026-12-02）

- **修复点封面卡几秒**：`LSApplicationWorkspace openApplicationWithBundleID:` 在 SpringBoard 进程里会同步等待整个启动事务（App 冷启动 + 场景创建 + 切换动画）结束才返回，主线程被占住，表现就是"点下去不动，几秒后才进去"。改为先收卡片、再走 FrontBoard 的 `FBSSystemService openApplication:options:withResult:`（异步 XPC，调用即返回）；`SBApplication launch` 作为次选；同步的 `LSApplicationWorkspace` 只作最后兜底且强制放到后台队列，主线程不再被阻塞。

## 1.1-121（2026-12-02）

- **专辑封面缩小**：紧凑布局上限 64 → 54pt，展开布局 72 → 61pt；紧凑布局的封面改为在媒体区垂直居中（原来自上而下顶格），歌名/歌手跟随封面中线，不再贴卡片上沿。
- **Sileo 显示更新说明**：`control` 的 `Description` 增加第 4 条功能，并加一段「1.1-121 更新：新增点击专辑跳转播放器，专辑图标缩小」，安装/更新时 Sileo 详情页可直接看到。

## 1.0（2026-12-02）

- **版本号重新起算**：从这一版开始走 1.0 序列，之前的 1.1-115 ~ 1.1-121 留在 git 历史里，不再出现在更新说明中。
- **Sileo 详情页改回纯 Description 渲染**：移除 `control` 里的 `SileoDepiction` 字段（多 tab 描绘 JSON），不再依赖源索引；改为 markdown 粗体 + 列表，功能说明整块加粗、版本条目加粗，任何源、任何 Sileo 版本都按同一份文本渲染。
- **安装注意**：包版本由 1.1-121 回到 1.0 属于降级，设备上装过旧版时要先卸载再装。

### 1.0 排版微调

- 首句改为「在游戏横屏状态下即可呼出」。
- 功能说明改为粗体标题 + 细体列表（4 条），不再整块加粗。
- 版本条目仍为粗体。

### 1.0 描述渲染方式修正

- 实测 Sileo 读本地 control 的 `Description` 时不做 Debian 的 ` .` 空行转换，也不解析 `**`，导致点号字面显示、段落粘连。
- 改为 `SileoDepiction` 指向单 tab 描绘（`depiction/depiction.json`），由 `DepictionMarkdownView` 负责换行与粗体；`Description` 退回纯文本单行作为加载失败时的兜底。

## 2.0（2026-12-03）

- 版本号从 1.0 升到 2.0。
- 详情页文案：首句「在游戏横屏状态下即可呼出」；「功能使用说明」粗体标题 + 5 条细体列表；空行后「**2.0：新增点击专辑跳转播放器**」整行粗体。

## 2.1（2026-12-03）

- **改名**：插件名称改为「游戏便捷卡片」，`control` 的 `Name`、设置页导航栏标题、页头大标题、`Info.plist` 的 `CFBundleDisplayName` 全部同步；包标识 `com.netskao.perfectgrabber` 未动，可直接覆盖升级。
- **设置页背景自定义**：新增「设置页背景」分组（选择背景图片 / 恢复默认背景）。无自定义图时跟随系统深浅色——浅色用 `#EEF1F6` 近白、深色用原 `#080B10`；选了图则以图片为准，压 58% 黑色遮罩、正文固定浅色，卡片转 72% 半透明让底图透出。图片存盘前压到长边 1600px JPEG。所有主题色改为动态色（`UIColor` + `traitCollection`），浅色下分组标题/数值/轨道渐变同步转深色。「恢复默认设置」一并清除背景图。

## 2.2（2026-12-03）

- **修复设置页选不了照片**：设置页跑在系统「设置」App 进程里，该进程 Info.plist 没有 `NSPhotoLibraryUsageDescription`，`UIImagePickerController` 直读相册会被系统拦掉（点了没反应或弹空白）。改用 `PHPickerViewController`（PhotosUI，iOS 14+）：选图在系统独立进程里完成，只把用户挑中的那张回传，不需要相册权限、也不依赖宿主声明。类未加载时先 `dlopen` PhotosUI；PHPicker 不可用才回退旧接口。
- 新增选图全链路日志（按钮点击 / picker 弹出 / 读取失败 / 写入结果），写到 `/var/mobile/Media/PerfectGrabber-settings.log`，方便真机定位。

## 2.3（2026-12-03）

- **砍掉自定义背景**：真机上 PHPicker 也拿不到图（设置进程的跨进程选图被系统限制），整个功能移除——删掉「设置页背景」分组、选图/恢复按钮、图片存取、单元格半透明、`forcedDark` 强制深色分支，以及只服务于选图的 PhotosUI 代码与头文件。`pgApplyTheme` 回到纯跟随系统深浅色。
- **详情节只留功能说明**：描绘文件删掉 2.0 / 2.1 / 2.2 三行版本记录，只保留首句、「功能使用说明」标题和 5 条功能列表。

## 2.1（2026-12-03，重新发版）

- **改名**：插件名改为「游戏便捷信息」，`control`、`Root.plist`、`Info.plist`、设置页页头全部同步。
- **删按钮**：设置页移除「恢复默认设置」与「注销桌面」两个按钮及对应实现（含 `posix_spawn` 注销逻辑）。
- **版本号**：按用户要求从 2.3 回到 2.1。设备上装过 2.2/2.3 的必须先卸载再装，dpkg 把 2.1 视为降级。

## 3.0（2026-12-03）

- **修正设置入口名称**：截图里系统设置「越狱插件」列表显示的名字来自 `layout/Library/PreferenceLoader/Preferences/PerfectGrabberSettings.plist` 的 `entry.label`，之前几版只改了 control 与设置页内部，漏了这个文件，所以列表里一直显示旧的「Ntonia-游戏便捷信息卡片」。现在统一为「游戏便捷卡片」：control `Name`、PreferenceLoader 入口 label、`Root.plist` title、`Info.plist` CFBundleDisplayName、设置页页头与分组标题全部同步。
- 版本号 2.1 → 3.0。
