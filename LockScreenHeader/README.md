# 锁屏信息隐藏 0.1.3

## 0.1.3 日期副标题修复
iOS 16 的活动副标题存放于 `SBFLockScreenDateView` 的 `_activeSubtitleView`，而非始终使用 `_dateSubtitleView`。0.1.3 优先隐藏当前活动副标题，并在 `_updateActiveSubtitleView`、`setCustomSubtitleView:` 和内联组件更新后重新应用；仍不隐藏整个日期视图或大号时钟。0.1.2 仅处理静态 `_dateSubtitleView` 等组件，因此用户实测日期仍可见。

## 0.1.1 修复说明
上一版只通过日期视图的 `subtitleHidden` 和 `inlineComplicationView` 属性隐藏系统副标题，未覆盖天气插件直接添加到 `SBFLockScreenDateView` 的温度/天气图标子视图。0.1.1 增加对日期视图非时钟直接子视图的跟踪，并拦截它们之后重新显示的操作；时钟由 `_timeLabel` 识别并明确保留。

## 功能
在 SpringBoard 的 `SBFLockScreenDateView` 上隐藏系统副标题（`subtitleHidden`）及可用的 `inlineComplicationView`，保留大号时间与锁屏布局；设置页有一键开关，默认启用。偏好变更通过 Darwin notification 刷新当前可见锁屏视图，无需为开关本身重启 SpringBoard。

## 系统范围
按用户要求将运行时功能限制在 iOS/iPadOS 15.0–17.3.1；其它系统版本不会启用 hook 逻辑。构建 deployment target 为 15.0。目标设备/越狱环境须支持 arm64/arm64e、Substrate 注入与对应的 Rootless 或 RootHide 包。

## GitHub Actions
分支：`lockscreen-header-info`。Workflow: Actions → Build LockScreenHeader DEBs，可运行 workflow_dispatch；产物含 Rootless 与 RootHide 两种 DEB。

## 重要兼容性说明
`SBFLockScreenDateView` 与 `subtitleHidden` 是 Apple 私有接口。公开 iOS 17 runtime headers 显示该日期视图提供 subtitleHidden、inlineComplicationView 与对应 setter；这不等于已验证所有 15.0–17.3.1 小版本和设备上天气卡片都走同一私有视图。系统天气展示如果是另一个自定义 subtitle view/远程小组件，可能需后续按真机层级继续适配。本项目仅 CI/静态构建通过不代表真机行为或无 SpringBoard 安全模式风险；先测试设备与系统小版本，安装前备份并准备卸载/救援方法。关闭开关后副标题恢复为系统期望状态；更改只在支持版本内生效。

## 核心依据
- iOS 17 runtime headers: https://github.com/MTACS/iOS-17-Runtime-Headers/blob/d1d960dfaa4107765dd7fcf891e4967c0930d5fd/PrivateFrameworks/SpringBoardFoundation.framework/SBFLockScreenDateView.h
- 其中可见 `subtitleHidden` 属性、`setSubtitleHidden:`、`inlineComplicationView` 属性；锁屏应用天气组件是否恰好走这些槽位需实机核验。
