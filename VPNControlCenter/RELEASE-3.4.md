# VPN切换 3.4 · 布局收窄与隐根路径修复

版本：3.4 / build 35。最低部署 iOS 15.0，arm64 + arm64e。入口仍为「设置 → 控制中心 → VPN切换」。

## 本次改动

### 卡片收窄

3.3 真机反馈卡片偏宽。3.4 给每个 cell 的 `UIBackgroundConfiguration` 加 `backgroundInsets = (0, 10, 0, 10)`，背景左右各收 10pt，整张卡窄 20pt。分组圆角、分隔线仍由系统按 section 计算，内容边距保持 16pt。

### 滑块改到标题右侧

滑块行由「标题+数值一行、滑块下一行」改为一行三件：

```
主体大小  ──────●──────  150%
```

标题靠左，滑块占中间剩余宽度（最小 80pt），百分比贴最右、等宽数字。超大字体（Accessibility 字号）或卡片宽度小于 300pt 时自动退回三行，避免互相挤压。

### 脚注文字叠两份（根治）

3.3 截图里每条说明出现两份、错位重叠。原因不是高度，而是：同时实现了 `titleForFooterInSection` 与 `viewForFooterInSection`，UIKit 除了自定义页脚，又用 title 画了一份默认标题。

3.4 的处理：

- 删除数据源的 `titleForHeaderInSection` / `titleForFooterInSection`；
- 页眉页脚文字改由 `bcv_headerTextForSection` / `bcv_footerTextForSection` 提供，只交给自定义 `BCVAppearanceSectionView`；
- 高度仍用 `boundingRectWithSize` 显式计算，并由表格代理转发；
- 页眉、页脚继续使用不同复用 identifier。

### Filza 隐根路径

3.3 写死 `/var/mobile/Library/Preferences/...`，隐根环境下跳转位置不对。

3.4 改用运行中的 bundle 路径：

```objc
[NSBundle bundleForClass:[BCVAppearanceSettingsController class]].bundlePath
```

- 隐根：`/var/containers/Bundle/Application/.jbroot-XXXX/Library/ControlCenter/Bundles/BetterCCVPN.bundle`，`.jbroot-XXXX` 每次重启变化也会自动跟随；
- 无根：`/var/jb/Library/ControlCenter/Bundles/BetterCCVPN.bundle`；
- 有根：`/Library/ControlCenter/Bundles/BetterCCVPN.bundle`。

`filza://view` 打开失败回退 `filza://`；未检测到 Filza 时提示并复制当前真实路径。

「PNG 安装与使用说明」同时列出模块目录与固定的偏好目录（`/var/mobile/Library/Preferences/com.brkr1.tweaks.betterccvpn/CustomGlyph.png`），推荐长期使用固定目录。

## 兼容与保存

偏好域与十个键不变，升级不清空设置；图标主体仍同事务写入矢量与 PNG 两组键。

## 构建与核验范围

独立分支 `vpn-3.4-layout-fix`，产物分支 `dist-3.4`。本地已执行 22,271 条交互策略断言、464,213 条颜色/倍率断言、42 项源码接线检查（新增「无数据源标题」「行内滑块与窄卡片」两项）、38 种磁贴尺寸几何测试。

**未真机验证**：Filza 在隐根下的实际打开效果、超大字体行高、实际 VPN 连接与动效，需要安装后确认。

## 安装及建议验收

只安装与越狱匹配的一份 DEB，重启 SpringBoard。

1. 检查四组卡片是否比 3.3 窄、脚注只出现一份且完整；
2. 滑块行是否为「标题—滑块—百分比」；
3. 点「打开素材文件夹」，隐根下确认跳到当前 `.jbroot-XXXX/.../BetterCCVPN.bundle`，重启后再次点击仍正确；
4. 检查图标主体大小/颜色、彗星、涟漪与恢复默认。
