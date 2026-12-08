# VPN切换 3.5 · Filza 跳转误报修复

版本：3.5 / build 36。其余功能与 3.4 相同。

## 问题

3.4 点「打开素材文件夹」，Filza 能跳过去，但设置页同时弹出「没有检测到可用 Filza」的提示。

## 原因

3.4 的兜底逻辑是：

```objc
dispatch_after(1.2 秒, ^{
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
        [self bcv_showFilzaMissing:folder];
    }
});
```

它假设「跳转成功 → 1.2 秒内设置 app 一定离开前台」。实际有两个问题：

1. 设置 → Filza 的切换动画、Filza 冷启动可能超过 1.2 秒，检查时设置仍是 Active；
2. Preferences 宿主进程的 `applicationState` 不一定按普通 App 的生命周期变化。

结果就是：URL 已经成功打开，兜底仍判定失败并弹窗。

## 修复

删除基于 `applicationState` 的时间兜底，只信 `openURL:options:completionHandler:` 的明确结果：

```objc
[application openURL:viewURL options:@{} completionHandler:^(BOOL success) {
    if (success) return;                       // 成功，不再提示
    // 失败才尝试 filza:// 回退
    [application openURL:fallbackURL options:@{} completionHandler:^(BOOL fallbackSuccess) {
        if (fallbackSuccess) return;
        [self bcv_showFilzaMissing:folder];    // 两次都明确失败才提示
    }];
}];
```

- Filza 已安装：第一个 URL 成功，completion 返回 YES，不弹任何窗；
- Filza 未安装：两次 `openURL` 都返回 NO，才提示并给出复制路径；
- completion 在后台线程回调，统一切回主线程再弹窗。

## 兼容

路径解析仍用 `[NSBundle bundleForClass:...].bundlePath`，隐根 `.jbroot-XXXX` 变化自动跟随。偏好域与十个键不变。

## 构建与核验

分支 `vpn-3.5-filza-callback`，产物分支 `dist-3.5`。本地回归 22,271 + 464,213 条断言、43 项源码接线检查（新增「只在 openURL 明确失败后提示」）全部通过。

**未真机验证**：本版修复依据 3.4 真机的误报现象与 API 契约，仍需安装后确认「跳转成功不弹窗、卸载 Filza 时能提示」。
