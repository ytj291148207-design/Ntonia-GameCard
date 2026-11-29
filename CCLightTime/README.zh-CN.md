# 亮屏时间控制中心模块（RootHide）

- 目标：iOS 15+，iPhone arm64/arm64e；面向 Dopamine RootHide。
- v0.1.5 修复：更正 ManagedConfiguration 完成回调 ABI。v0.1.4 错把无参数完成回调声明成带 `NSError *` 的 block，回调参数错位导致 SpringBoard SIGSEGV。自动锁定仍通过 `MCProfileConnection setValue:forSetting:` 设置，并回读 user/effective value 验证。
- 模块：在控制中心按住“亮屏时间”展开档位，可选 30 秒、1、2、3、4、5 分钟、永不。
- 短按：在“永不”和上次使用的非永不时长之间切换；如果从档位面板选择“永不”，之后短按会恢复上一次的有限时长。
- 写入：通过 ManagedConfiguration 的系统自动锁定接口设置秒数；切换永不时写入系统的最大值哨兵，并恢复上次的有限时长。

## 安装

DEB 依赖 `com.opa334.ccsupport`（CCSupport），用于在 iOS 16 的控制中心注册第三方模块。通过支持 RootHide 的包管理器安装 DEB；若提示缺少 CCSupport，先从可信软件源安装 CCSupport，再安装本包。安装后重启 SpringBoard（Respring），然后到“设置 → 控制中心”添加“亮屏时间”。

## 验证范围

0.1.5 已修复与日志崩溃栈吻合的 ManagedConfiguration completion block 参数签名。新版需由 CI 原生重建，并在目标设备确认切换不再触发 SpringBoard 崩溃、系统设置值和实际自动锁定时长均正确更新。
