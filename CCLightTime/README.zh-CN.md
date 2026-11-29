# 亮屏时间控制中心模块（RootHide）

- 目标：iOS 15+，iPhone arm64/arm64e；面向 Dopamine RootHide。
- v0.1.3 修复：同步更新 `com.apple.springboard` 的 CFPreferences，并原子写入 SpringBoard plist 中的 `SBAutoLockTime`/`SBAutoDimTime`；再对两项分别发送 GraphicsServices 偏好变更通知，面板从 plist 回读校验写入结果。
- 模块：在控制中心按住“亮屏时间”展开档位，可选 30 秒、1、2、3、4、5 分钟、永不。
- 短按：在“永不”和上次使用的非永不时长之间切换；如果从档位面板选择“永不”，之后短按会恢复上一次的有限时长。
- 写入：SpringBoard 的 `com.apple.springboard` 偏好 `SBAutoLockTime`，并通知 GraphicsServices；切换永不时暂存/恢复 `SBAutoDimTime`，避免改变用户原有调暗配置。

## 安装

DEB 依赖 `com.opa334.ccsupport`（CCSupport），用于在 iOS 16 的控制中心注册第三方模块。通过支持 RootHide 的包管理器安装 DEB；若提示缺少 CCSupport，先从可信软件源安装 CCSupport，再安装本包。安装后重启 SpringBoard（Respring），然后到“设置 → 控制中心”添加“亮屏时间”。

## 验证范围

0.1.3 已加入偏好文件回读校验和写入失败提示。旧版用户反馈面板状态会更新、系统设置值不会变，说明仅本地模块状态刷新不足；新版写入实现经过源码检查和构建测试，仍需在目标 iPhone 上确认 RootHide 权限、SpringBoard 应用时机及“设置”缓存刷新行为。


本包已在本地编译并通过 DEB 元信息、plist 及 fat Mach-O arm64/arm64e 静态检查；未在 iPhone 14 Pro Max / iOS 16.3.1 实机安装测试。修改系统私有 SpringBoard 偏好，系统小版本差异可能影响即时生效；如无效果，请在设置中重新选择“自动锁定”档位。
