# VPN切换 3.0 发布与核验

## 变更范围

- Debian `control` 增加 Sileo 的 `Icon:` 字段，指向本次独立发布分支上的 `Resources/IconSquare.png`。
- 使用现有 1024×1024 蓝底白色地球图标，文件与 `Artwork/SileoIcon-1024.png` 一致；控制中心所有 Icon、SettingsIcon 素材原样保留。
- 两种安装包 Debian Version 都是 `3.0`，CFBundleShortVersionString 为 `3.0`，内部 CFBundleVersion 为 `30`。隐根通过 Architecture 和包路径区分，不再给版本追加后缀。
- 所有 Objective-C Sources、私有头、Frameworks 及 Makefile 与 2.0.1-test2 完全一致；不在包图标修订中顺手改交互实现。

## 为什么使用 HTTPS 图标

Sileo 读取 Debian 包的 `Icon:` 字段，而不是因为 bundle 里存在 Icon.png 就自动找到它。公开 HTTPS URL 在安装预览阶段也能读取，不依赖模块已安装，且不硬编码 Rootless `/var/jb` 或 RootHide 随机映射路径。

```text
https://raw.githubusercontent.com/ytj291148207-design/VPNControlCenter/vpn-3.0-sileo-icon/VPNControlCenter/Resources/IconSquare.png
```

该图标同样随两个安装包一起放在 `BetterCCVPN.bundle/IconSquare.png`，但 Sileo 按上述 URL 获取。首次加载需要网络能访问 GitHub Raw；不能承诺未连网且无缓存时仍显示。未来发布到 APT 仓库时，Packages 索引须保留同一个 Icon 字段，避免仓库元信息覆盖。

## 构建及检查

- 本地及 CI 执行 `python3 Scripts/run_regression_checks.py`：22,271 项生产 C 策略断言、18 项源码接线检查；不是 UIKit 真机测试。
- CI 真正编译、签名 arm64/arm64e，分别打包 Rootless 和 RootHide。
- `Scripts/verify_test_packages.py` 从最终两个 .deb 检查精确 Version、Architecture、Icon URL、bundle 版本/路径、Mach-O 架构、代码签名结构、arm64e chained fixups、资源及图标文件逐字节一致性。
- 下载后再核对 CI SHA256、源码 ZIP 所有文件与提交清单的一致性，并匿名下载 Icon URL，与包内 IconSquare.png 比较 SHA256。
- 保留 main、旧 test1 和 test2 分支不变，在独立 `vpn-3.0-sileo-icon` 分支构建。

## 安装

按环境只安装 Rootless 或 RootHide 中的一份，版本应显示 3.0；安装后 respring。若 Sileo 仍显示旧缓存，完全退出后联网重开并重新进入包页面。图标实际显示、Sileo 缓存行为及控制中心交互仍需目标手机验收，不把 CI 通过描述成真机已通过。

## 三份交付

- `VPN-Switch_3.0_Rootless.deb`
- `VPN-Switch_3.0_RootHide.deb`
- `VPN-Switch_3.0_Source.zip`

完整旧交互验收条目见 `TESTING-2.0.1-test2.md`，该文件保留为历史证据。
