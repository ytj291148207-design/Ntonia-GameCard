# 自动锁定cc模块（RootHide）

- 目标：iOS 15+，iPhone arm64/arm64e；面向 Dopamine RootHide。
- 名称：**自动锁定cc模块**。
- 单击：点按控制中心模块展开时长选择面板；长按展开已取消。
- 时长：30秒、1、2、3、4、5分钟、永不。实际设置仍由 ManagedConfiguration 的 `MCFeatureAutoLockTime` 写入并回读验证。
- 图标：默认半透明图放在源码目录 `Resources/icon@3x.png`，120×120 RGBA；打包后会复制到 `/Library/ControlCenter/Bundles/CCLightTimeModule.bundle/icon@3x.png`，并为模块及“设置 → 控制中心”列表生成标准尺寸别名。
- 自定义：替换源码目录中的 `Resources/icon@3x.png` 后重新构建。
- 0.1.8 在 0.1.7 的基础上修正了 macOS 大小写不敏感克隆时 `icon@3x.png` 丢失的问题，并在 RootHide 重打包时从源码目录兜底复制，再生成设置列表图标。

## 安装

依赖 `com.opa334.ccsupport`。通过支持 RootHide 的包管理器安装；安装后重启 SpringBoard，在“设置 → 控制中心”移除旧模块（如仍存在）并重新添加 **自动锁定cc模块**。

## 验证范围

v0.1.8 仍需在 iPhone 14 Pro Max / iOS 16.3.1 / Dopamine RootHide 实机确认单击展开、长按不展开、两个列表都显示图标及实际自动锁定生效。
