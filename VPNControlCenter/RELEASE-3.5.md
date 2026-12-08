# VPN切换 3.5 · Filza 跳转修复 + 彗星发光

版本：3.5 / build 36。包含 3.4 的全部布局改动。

## 一、Filza 跳转误报

### 问题

3.4 点「打开素材文件夹」，Filza 能跳过去，但设置页同时弹出「没有检测到可用 Filza」。

### 原因

3.4 用时间兜底判断失败：

```objc
dispatch_after(1.2 秒, ^{
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
        [self bcv_showFilzaMissing:folder];
    }
});
```

它假设「跳转成功 → 1.2 秒内设置一定离开前台」。实际切换动画或 Filza 冷启动可能超过 1.2 秒，Preferences 进程的状态也不一定按普通 App 的生命周期变化，于是已经跳成功仍被判失败。

### 修复

删除 `applicationState` 时间兜底，只信 `openURL:options:completionHandler:`：

```objc
[application openURL:viewURL options:@{} completionHandler:^(BOOL success) {
    if (success) return;
    [application openURL:fallbackURL options:@{} completionHandler:^(BOOL fallbackSuccess) {
        if (fallbackSuccess) return;
        [self bcv_showFilzaMissing:folder];
    }];
}];
```

Filza 已安装时第一个 URL 返回 YES，不再弹任何窗；两次都明确失败才提示并给出复制路径。completion 在后台线程，统一切回主线程再弹窗。

## 二、彗星发光

- 头部光晕尺寸 `side * 0.154` → `side * 0.22`，不透明度 0.58 → 0.86，中段 0.22 → 0.38；
- 头部圆点加同色 `shadow`：`shadowOpacity 0.95`、`shadowRadius 4`、`shadowOffset` 为零，并在布局时同步 `shadowPath`；
- 尾部渐变中段 0.34 → 0.46、近头 0.92 → 1.0；
- 自定义彗星颜色与失败红光都会同步 `shadowColor`；
- 光晕仍受 `cometRoom` 限幅，385 种磁贴尺寸几何测试通过；「减少动态效果」逻辑未改。

## 构建与核验

分支 `vpn-3.5-filza-callback`，产物分支 `dist-3.5`。本地 22,271 + 464,213 条断言、43 项源码接线检查、38 种尺寸几何测试全部通过。

**未真机验证**：发光强度与实际观感、Filza 跳转成功不弹窗、卸载 Filza 时的提示，需要装包确认。
