# 电池周期亮屏统计（0.2.1 修复计时版）

面向 iOS 15+、Dopamine RootHide/rootless 的独立越狱插件。SpringBoard 侧负责采样，Preferences 侧提供独立统计页（每 2 秒刷新）。

## 0.2.1 修复了什么

0.2.0 的两个症状（亮屏恒为 0、熄屏时长等于「拔线到现在」）是同一个根因：

- 屏幕亮/灭状态**只有** `com.apple.springboard.hasBlankedScreen` / `hasUnblankedScreen` 两个 Darwin 通知这一个来源；
- 启动时用持久化的 `lastTickScreenOn` 兜底，一旦写进去是 `NO` 就再也回不来；
- 记账按 `gScreenOn` 分桶，状态恒为「灭」→ 全部时间进熄屏桶，亮屏恒为 0，熄屏数值恰好等于 cycleStart 至今。

0.2.1 的处理：

1. **状态改为实测**：每次采样依次尝试 `SBBacklightController.screenIsOn` → `SBBacklightController.backlightLevel` → `com.apple.iokit.hid.displayStatus` 通知状态 → `SBLockScreenManager.isLocked`，任一路径可用即可判定。
2. **5 秒周期校正**：不再依赖「事件必须到达」，即使通知全部丢失，误差上限也只是采样间隔。
3. **事件只做触发**：`hasBlankedScreen` / `hasUnblankedScreen` 与 displayStatus 变更都只用来「立刻采样一次」，判定仍以探测结果为准，不会再被错误事件带偏。
4. **启动不再继承旧标志**：`BCStartTracker` 用实测值初始化屏幕状态。
5. **状态未知时不记账**：避免把无法判断的时间默认算成熄屏。
6. **状态文件迁移**到 `/var/mobile/Library/Preferences/BatteryCycleTime/state.plist`，避开 cfprefsd 对 Preferences 根目录的管理；读取时自动回退旧路径，升级不丢数据。
7. **插电不再清零**：本轮结束但保留数值（`cycleEnd` 可见），下一次拔线才重置并开始新一轮。
8. **空档保护**：进程重启造成的缺位超过 10 分钟不再补记，单次补记上限 1 小时。
9. 设置页新增「采样状态」与「本轮结束」两行，插件若停止上报会明确提示，不再无声外推。

## 计时约定

- 首次安装需观察到充满至 100% 后拔线才开始统计；安装前的历史无法还原。
- 统计期间接入充电器会结束本轮（数值保留），下一次拔线开始新一轮，不要求再次充满。
- 熄屏时长按实际屏幕熄灭时间累计，与是否锁屏、是否在后台播放音乐无关。

## 文件

| 文件 | 作用 |
|---|---|
| `Tweak.xm` | SpringBoard 侧采样与累计 |
| `SettingsController.m` | 设置页控制器 |
| `BatteryCycleTime.plist` | 注入过滤（仅 SpringBoard） |
| `layout/Library/PreferenceLoader/Preferences/` | 设置入口 |
| `build-roothide.sh` | Rootless DEB → RootHide DEB 转换 |

## 构建

```bash
export THEOS=~/theos
make package THEOS_PACKAGE_SCHEME=rootless
./build-roothide.sh packages/*.deb packages/BatteryCycleTime_0.2.1+roothide.deb
```

## 排查

装好后打开「设置 → 电池周期统计」，看「采样状态」一行：

- 显示「屏幕亮着/熄灭（来源 backlight）」：走 SpringBoard 背光控制器，最准。
- 来源 `displayStatus`：走 IOKit 显示状态，同样可靠。
- 来源 `lockstate`：仅锁屏管理器可用，锁屏亮屏会被算作熄屏，属于降级方案。
- 来源 `unknown`：三条路径都没拿到，此时不会累计任何时间；可 `log stream --predicate 'process == "SpringBoard"'` 观察。
