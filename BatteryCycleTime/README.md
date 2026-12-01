# 电池周期-屏幕使用情况统计（0.2.2）

> 拔掉充电器之后，手机到底亮屏了多久、熄屏了多久？这个插件把它变成一块**秒级跳动的秒表**。

面向 iOS 15+ / Dopamine（RootHide 与 rootless）的独立越狱插件。SpringBoard 侧负责实测采样与累计，设置里的独立页面负责展示，按 1 秒刷新，数字像秒表一样连续跳动。

![icon](icon/icon-512.png)

## 图标含义

- **白色电池轮廓**：一个完整的电池周期（充满拔线 → 再次插电）
- **橙色电量填充**：本轮的剩余电量
- **电量区里的时钟**：这一轮已经走过的屏幕时间

电池负责「是什么」，时钟负责「在计时」，两者叠在一枚图形里；深蓝底在浅色和深色设置页都有足够对比，29pt 下依然可辨。

## 它统计什么

| 指标 | 含义 |
|---|---|
| 屏幕亮屏 | 上次拔线后，屏幕实际点亮的总时长 |
| 屏幕熄屏 | 上次拔线后，屏幕实际熄灭的总时长（含锁屏待机） |
| 本轮合计 | 亮屏 + 熄屏，理论上等于拔线至今的总时长 |
| 采样状态 | 当前判定屏幕亮灭所走的探测路径，用于排障 |
| 统计状态 | 正在统计 / 本轮已结束 / 等待充满后拔线 |

格式统一为 `时:分:秒（总秒数）`，例如 `4:12:37（15157 秒）`，需要精确读数时直接看括号里的秒数。

## 实时刷新是怎么做到的

插件本身每 5 秒实测一次屏幕状态并落盘，避免每秒写文件带来的无谓 IO。设置页打开后：

1. 每秒读取一次状态文件；
2. 用「最近一次采样时间」到「现在」的时间差做**短窗外推**（最多补 6 秒）；
3. 外推方向由最近一次采样的亮/灭状态决定。

因此秒数始终连续变化，误差不超过一个采样周期。如果 SpringBoard 停止上报超过 120 秒，页面会停止外推并提示「数据已停滞」，不会凭空累加。

## 屏幕状态怎么判定

不 hook 任何私有方法，只用 `respondsToSelector` 探测，按可靠度依次尝试：

1. `SBBacklightController.screenIsOn`
2. `SBBacklightController.backlightLevel`
3. `com.apple.iokit.hid.displayStatus` 通知状态
4. `SBLockScreenManager.isLocked`（降级方案）

`hasBlankedScreen` / `hasUnblankedScreen` 与 displayStatus 变更只作为「立刻采样一次」的触发器，判定永远以探测值为准。三路都拿不到时标记为 unknown，**不记账**，避免把时间倒进错误的桶。

## 计时约定

- 首次安装需观察到充满至 100% 后拔线才开始统计；安装前的历史无法还原。
- 统计期间接入充电器会结束本轮（数值保留，`本轮结束` 可见），下一次拔线开始新一轮，不要求再次充满。
- 熄屏时长按屏幕实际熄灭时间累计，与是否锁屏、是否后台播放音乐无关。
- 进程缺位空档超过 10 分钟不补记，单次补记上限 1 小时。

## 安装

| 包 | 适用 |
|---|---|
| `BatteryCycleTime_0.2.2-4_roothide.deb`（`iphoneos-arm64e`） | Dopamine RootHide |
| `BatteryCycleTime_0.2.2-4_rootless.deb`（`iphoneos-arm64`） | Dopamine rootless / 其他 rootless 越狱 |

装完 Respring，进「设置 → 电池周期-屏幕使用情况统计」。两个包均为 `arm64 + arm64e` 通用二进制。

## 0.2.2-4 更新

- 插件名称改为「电池周期-屏幕使用情况统计」：设置列表入口、页面标题、Sileo 包名三处同步；
- 其余逻辑与 0.2.2-3 完全一致。

## 0.2.2-3 更新

- 图标换成「电池 + 内嵌时钟」：白描边横置电池、橙色电量填充、电量区内的白色表盘与指针；
- 设置列表（`SettingsResources/icon*.png`）与 Sileo 包图标（`Icon:` 字段，512px）同步替换；
- 其余逻辑与 0.2.2 一致。

## 0.2.2-2 更新

- 图标定为「秒表 + 电量扇形」：白描边圆盘 + 橙色 72% 扇形 + 10:10 指针 + 顶部表冠；
- 试过「横置电池 + 内部指针」的四个变体，29pt 下都会读成信封图标，故改用圆盘方案；
- 其余逻辑与 0.2.2 一致。

## 0.2.2 更新

- 设置页改为 **1 秒刷新**，时长显示到秒（`时:分:秒（总秒数）`），并新增「本轮合计」一行；
- 计时器加入 `NSRunLoopCommonModes`，滑动列表时秒数不再停跳；
- 新增插件图标：设置入口显示 29pt 图标，包管理器通过 `Icon` 字段读取 512px 版本；
- 外推窗口收紧到 6 秒，心跳异常时不再补数。

## 0.2.1 修复（历史）

0.2.0 的两个症状（亮屏恒为 0、熄屏时长等于「拔线到现在」）来自同一个根因：屏幕状态只有 Darwin 通知这一个来源，且启动时继承持久化的 `lastTickScreenOn`，一旦写成 `NO` 就再也回不来，所有时间都进了熄屏桶。

0.2.1 起改为多源实测 + 5 秒周期校正 + 启动用实测值初始化 + 未知状态不记账 + 状态文件迁移到 `Preferences/BatteryCycleTime/state.plist`（自动回退旧路径）。

## 文件

| 文件 | 作用 |
|---|---|
| `Tweak.xm` | SpringBoard 侧采样与累计 |
| `SettingsController.m` | 设置页控制器（秒级刷新与外推） |
| `BatteryCycleTime.plist` | 注入过滤（仅 SpringBoard） |
| `SettingsResources/` | 设置包资源与多尺寸图标 |
| `icon/` | 512 / 1024 图标，供包管理器与仓库使用 |
| `layout/Library/PreferenceLoader/Preferences/` | 设置入口（含 `icon` 键） |
| `build-roothide.sh` | Rootless DEB → RootHide DEB 转换 |

## 构建

```bash
export THEOS=~/theos
make package THEOS_PACKAGE_SCHEME=rootless
./build-roothide.sh packages/*.deb packages/BatteryCycleTime_0.2.2-4+roothide.deb
```

GitHub Actions 会在 `battery-cycle-time` 分支收到 `BatteryCycleTime/**` 变更时自动构建两个包。

## 排查

- **亮屏一直是 0**：看「采样状态」那行。`来源 backlight` / `displayStatus` 正常；`lockstate` 属降级，锁屏亮屏会被算成熄屏；`unknown` 表示三路都没拿到，此时不会累计任何时间。
- **数字不跳**：确认「统计状态」为「正在统计」，且页面停留时未被系统挂起；滑动时秒数应继续跳动（已加入 common modes）。
- **数据对不上**：核对接入充电器的时间点，插电会结束本轮。
