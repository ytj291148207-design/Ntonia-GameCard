# 自动锁定cc模块（RootHide）

- 目标：iOS 15+，iPhone arm64/arm64e；面向 Dopamine RootHide。
- 名称：**自动锁定cc模块**。
- 单击：点按控制中心模块展开时长选择面板；长按展开已取消。
- 时长：30秒、1、2、3、4、5分钟、永不。实际设置仍由 ManagedConfiguration 的 `MCFeatureAutoLockTime` 写入并回读验证。
- 图标：默认半透明图放在源码目录 `Resources/icon@3x.png`，120×120 RGBA；打包后路径为 `/Library/ControlCenter/Bundles/CCLightTimeModule.bundle/icon@3x.png`。CC 模块 glyph 和设置添加列表均引用此文件。
- 自定义：替换源码目录 `Resources/icon@3x.png` 后重新构建；RootHide 重打包步骤会复制/生成 `Icon@3x.png`、`SettingsIcon@3x.png` 及兼容尺寸别名。
- 0.1.7 保留 0.1.5 的 ManagedConfiguration completion block ABI 崩溃修复。

## 安装

依赖 `com.opa334.ccsupport`。通过支持 RootHide 的包管理器安装；安装后重启 SpringBoard，在“设置 → 控制中心”移除旧模块（如仍存在）并重新添加 **自动锁定cc模块**。

## 验证范围

v0.1.7 为图标、名称及单击展开改动构建；须在 iPhone 14 Pro Max / iOS 16.3.1 / Dopamine RootHide 实机确认普通单击展开、长按不展开、两个列表位置都显示自定义图标，以及选定的时长实际生效。图标源文件路径为 `Resources/icon@3x.png`；可替换此图片后再次构建。
