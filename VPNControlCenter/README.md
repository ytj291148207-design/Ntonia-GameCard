# VPN切换 CC 模块 · 0.2.0-test3

- 插件包名称：`VPN切换cc模块`
- 作者：`Ntonia`
- 控制中心模块名称：`VPN切换`
- 图标采用你提供的地球环绕箭头 Logo，含模块 glyph、设置选择图标与方形预览。

## test3 改进

- 展开面板使用近乎不透明的深炭黑底，标题、VPN 行与空状态使用高对比浅色文字；连接状态为绿色，系统已选状态为蓝色。
- VPN 列表限制在展开面板内；自定义 UIScrollView 子类在列表可滚动时要求父级 pan 等待列表 pan。列表到达边缘时子级 pan 失败，让控制中心可以接管收起。
- 保留 test2 的 system service UUID/grade 识别和 App VPN 隧道切换。

App VPN（grade 2）没有 Personal/Enterprise 那样的 iOS 全局“当前配置”槽位。模块请求对应的 VPNConnection 隧道连接，但不会伪装为系统设置里的全局选中配置；按需连接、MDM 或客户端策略仍可能接管连接。

## 设备测试

Actions 构建 Rootless 和 RootHide arm64/arm64e 包并检查资源与二进制；这不能替代设备测试。安装后先从控制中心移除旧模块，再添加“VPN切换”。请检查文字对比、模块选择列表中的图标、从顶部/中部/底部滚动与点击，以及到达两端时是否可正常收起控制中心。
