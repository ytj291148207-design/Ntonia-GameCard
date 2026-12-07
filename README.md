# Ntonia 文件

简洁、离线优先的原生 iPhone / iPad 文件管理器。Swift + UIKit；最低部署版本 **iOS 15.0**，深浅色自动适配。

## 第一版功能

- 文件夹浏览、当前目录搜索，按名称 / 时间 / 大小排序，显示隐藏项目。
- 新建文件夹 / 文本、重命名，单项与多选复制、剪切、粘贴。
- 从系统“文件”导入副本，添加并记住获得授权的外部文件夹。
- ZIP 压缩与解压；拒绝危险路径和符号链接，并限制解压规模。
- 本地视频 / 音频播放、可缩放图片、纯文本查看编辑保存。
- PDF / Office 等格式使用系统 Quick Look；是否可预览取决于系统支持。
- 系统分享菜单、文件信息、回收站恢复 / 永久删除 / 清空。
- iOS“文件”App 中可见本 App 的 Documents 文件夹，支持文件共享。

## 权限与边界

这是**普通沙盒 App**，不是 Filza、越狱 root 文件浏览器，也没有私有提权 entitlement。可访问自己的 Documents，以及用户通过系统选择器授权且仍可访问的目录。系统和其他 App 的私有沙盒不可访问。

- 目前支持普通 **ZIP（存储 / Deflate）**，不支持 RAR、7z、加密 / 分卷 ZIP、ZIP64。安全限额：归档最大 512 MiB，单文件最大 512 MiB，总原始大小 / 解压总量 2 GiB，最多 10,000 项。
- 可编辑文本最大约 4 MiB；大文件交给系统预览（若支持）。
- 视频编解码能力取决于 AVPlayer 及设备，不能保证播放所有容器 / 编码。
- iCloud / 第三方文件提供商需要授权和联网下载；提供商可能拒绝移动 / 保存 / 持久授权。
- 普通“删除”移动到回收站，不自动清理；永久删除 / 清空需确认，无法撤销。
- 回收站位于 App 私有 Application Support。删除 App 会同时删除其本地文件及回收站；先导出重要内容。
- **最低版本设置不等于所有版本都经过实测**。iOS 27 等系统须以实机验证结果为准。

## 安装

Actions 产出 `NtoniaFiles_1.0.0_iOS15plus_unsigned.ipa`，是**未签名**安装包，不含开发者证书和描述文件，不能直接点开安装。请使用你自己的有效证书 / 描述文件及兼容的签名安装工具重新签名。证书有效期、设备限制和开发者模式要求取决于使用的签名方式。

仓库不包含 Apple / GitHub 密钥、描述文件、证书，也不在 App 内接入统计、广告或后台服务。

## 构建与验证

需 macOS + Xcode 16 或更新版本、XcodeGen：

```sh
brew install xcodegen
xcodegen generate
xcodebuild -project NtoniaFiles.xcodeproj -scheme NtoniaFiles \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath .build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
bash Scripts/package.sh
bash Scripts/test.sh
```

CI 包含设备 arm64 编译、IPA / plist 静态核验、文件操作与恶意 ZIP 回归测试、启动 / 标签页 / 新建目录 UI 冒烟测试。运行结果以对应 Actions 日志为准；模拟器通过不代表已在各型号、iOS 15–27 真机全部验证。

本项目源码托管于独立 `ntonia-files-ipa` 分支。经用户明确批准，仓库 main 仅新增专用 IPA 构建入口 `.github/workflows/ntonia-files-dispatch.yml`，原有 VPN 等项目源码未改动。

## 许可

本项目 MIT；ZIPFoundation 0.9.19（Thomas Zoechling）MIT。应用资源内附 `ZIPFoundation-LICENSE.txt`。
