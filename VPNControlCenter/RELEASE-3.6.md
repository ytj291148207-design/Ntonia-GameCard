# VPN切换 3.6 · 分屏 Filza 误报修复

版本：3.6 / build 37。包含 3.5 的彗星发光与 3.4 的全部布局改动。

## 一、iPad 分屏下仍然误报

### 现象

3.5 在 iPad 上点「打开素材文件夹」，Filza 以分屏 / Slide Over 打开，但设置页仍弹出「无法自动打开 Filza」。

### 原因

3.5 的判据是 `openURL:options:completionHandler:` 的 `success`。但在 iPad 分屏 / Slide Over 场景，系统把目标 App 放进另一个窗口，设置页仍留在前台，completion 可能返回 `NO`，尽管 Filza 已经打开。两次 URL 都返回 NO，于是触发提示。

### 修复

在 `openURL` 之前先做 `canOpenURL` 判断：

```objc
BOOL installed = [application canOpenURL:viewURL];
[application openURL:viewURL options:@{} completionHandler:^(BOOL success) {
    if (success || installed) return;   // 已安装就静默，分屏返回 NO 也不提示
    ...fallback...
}];
```

- `canOpenURL` 为 YES：Filza 已安装，无论 completion 返回什么，**不弹任何窗**；
- `canOpenURL` 为 NO：才尝试 `filza://view` → `filza://`，两次明确失败后提示。

提示文案同步改为「无法自动打开 Filza。若已安装，请在 Filza 里手动进入下面目录；也可以复制路径后粘贴到 Filza 地址栏。」不再断言「没有检测到 Filza」。

`Info.plist` 的 `LSApplicationQueriesSchemes = filza` 保留，保证 `canOpenURL` 能正确返回。

## 二、VPN 类型文案

展开列表此前按 `service-grade` 显示「个人 VPN / 企业 VPN / App VPN」。实际系统 specifier 对第三方 App 的 VPN 配置也可能返回 `0`（企业），于是 Shadowrocket、爱思这类 App VPN 全被标成「企业 VPN」。

这个字段不足以可靠区分，3.6 统一改为中性文案：

```objc
- (NSString *)kindTitle {
    return @"VPN 配置";
}
```

列表行显示「VPN 配置」「VPN 配置 · 当前配置」，不再做可能错误的类型断言。切换逻辑仍使用原 grade，不受影响。

## 三、移除无用素材

`Resources/GlobeGlyph@3x.png` 在源码中没有任何引用（不是图标、不是 UI 资源、也不在默认 PNG 素材路径），属于历史遗留，已从 Resources 删除。打包后的 bundle 中不再出现该文件。

> 注：`Artwork/Globe-1024.png` 是设计源稿，不参与打包，保留在 Artwork 目录。

## 构建与核验

分支 `vpn-3.6-windowed-filza`，产物分支 `dist-3.6`。本地 22,271 + 464,213 条断言、43 项源码接线检查（新增 `canOpenURL` 静默判断）、38 种尺寸几何测试全部通过。

**未真机验证**：iPad 分屏 / Slide Over 下不再弹窗、未安装 Filza 时的提示路径，需要装包确认。
