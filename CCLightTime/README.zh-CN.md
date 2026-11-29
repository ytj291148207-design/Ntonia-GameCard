# 亮屏时间控制中心模块（RootHide）

- 目标：iOS 15+，iPhone arm64/arm64e；面向 Dopamine RootHide。
- v0.1.4 修复：已改用 iOS“显示与亮度”实际调用的 `MCProfileConnection setValue:forSetting:` 写入 `MCFeatureAutoLockTime`；“永不”写入系统使用的 `INT_MAX`，待写入完成后同时回读 user/effective value。若系统不接受 Never，检查设备限制后使用 SpringBoard 的 `SBDontLockEver` 备用状态。
- 模块：在控制中心按住“亮屏时间”展开档位，可选 30 秒、1、2、3、4、5 分钟、永不。
- 短按：在“永不”和上次使用的非永不时长之间切换；如果从档位面板选择“永不”，之后短按会恢复上一次的有限时长。
- 写入：通过 ManagedConfiguration 的系统自动锁定接口设置秒数；切换永不时写入系统的最大值哨兵，并恢复上次的有限时长。

## 安装

DEB 依赖 `com.opa334.ccsupport`（CCSupport），用于在 iOS 16 的控制中心注册第三方模块。通过支持 RootHide 的包管理器安装 DEB；若提示缺少 CCSupport，先从可信软件源安装 CCSupport，再安装本包。安装后重启 SpringBoard（Respring），然后到“设置 → 控制中心”添加“亮屏时间”。

## 验证范围

0.1.4 根据用户实测反馈改用 Settings 自身所用的 ManagedConfiguration API，并等待 effective value 回读验证。此版本仍须在目标设备确认写入结果及实际锁屏计时行为。
