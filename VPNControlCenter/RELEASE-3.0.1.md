# VPN切换 3.0.1 修订记录

## 自定义 PNG 连上后变蓝

3.0 直接显示源 PNG 的原 RGB，连接态只修改隐藏的矢量地球，故自定义主体不变蓝。3.0.1 改为 PNG 的 alpha 模板：`_customGlobeMask.contents` 保存安全解码图像，遮住 `_customGlobeLayer` 的连接态填色。该层与矢量 `_globe` 共用同一个 `ink`、同一个 0.32 秒动画。

- 未连接白色，alpha 0.95；实际已连接蓝色 `(0.04, 0.40, 0.98, 1)`。
- 依赖实际 `_connected`，不依赖乐观 `_targetOn`；按原状态机处理忙碌、成功和失败。
- RGB 被忽略，PNG 的透明 / 半透明轮廓保留；无透明底的图片会显示成实心块，请使用透明 PNG。
- 已连接时热替换 PNG 使用当前蓝色；删除素材按现有后备链回矢量。
- mask 采用色层局部 bounds，非正方形 PNG 等比居中。状态切换不重读 / 重解码 PNG，不生成新的染色位图，不改用户文件。
- 外环、彗星、涟漪、按压 / 抖动仍由原图层承载。

## 彗星 / 涟漪再大一档

尺寸倍率由 1.20 调至 1.40，即比 3.0 再大约 16.7%，作用于彗星头部、核心、拖尾厚度、柔光目标与涟漪描边；涟漪扩散目标为 1.72×1.40 = 2.408×。紧凑磁贴仍受安全半径限制，已顶到边界的尺寸不继续扩大外径，而是通过加粗提高可见度。地球、磁贴、常驻外环及动画速度 / 时长不改。

## Sileo 详情

```text
控制中心 VPN 开关：轻点连接/断开，长按展开列表支持切换；自定义图标路径：Library/ControlCenter/Bundles/BetterCCVPN.bundle，文件命名为 CustomGlyph.png。
```

`Library/...` 是实际越狱根下的相对路径。Rootless 通常完整为 `/var/jb/Library/ControlCenter/Bundles/BetterCCVPN.bundle/CustomGlyph.png`；RootHide 以 Filza 实际安装根为准，不猜随机路径。原用户数据目录仍支持且优先：

```text
/var/mobile/Library/Preferences/com.brkr1.tweaks.betterccvpn/CustomGlyph.png
```

如果修改 bundle PNG 却仍显示旧图，检查并删除 / 改名优先级更高的外部 PNG，再关闭重开控制中心或 respring。Sileo 自身的蓝底白地球包图标不受主体模板配色影响。

## 检查与证据边界

- 22,271 项生产 C 策略断言，24 项源码接线检查，其中新增 6 项验证 mask 接线、局部 bounds、共享颜色、实际连接态、热替换 / 矢量后备及不在动画中读盘。
- `Tests/effect_geometry_test.py` 对源码公式做绑定核验，并检查 32–128pt、0.25pt 间隔共 385 种尺寸的特效半径算术。它不是 Core Animation 渲染。
- arm64 / arm64e 严格语法检查；CI 实际双架构编译签名和双包打包。最终包检查版本 3.0.1、bundle build 31、Description、Icon、资源与两架构中的 `_customGlobeMask`。
- 下载后核验精确源码 ZIP、CI SHA256 与报告一致；main 和所有旧发布分支不改。
- **没有在用户手机测试 UIKit / SpringBoard / VPN / Core Animation。** 真机应验收：初次加载、未连接→连接→断开、已连接时热换 PNG、长按收起 / 直接关闭重开、非正方形透明 PNG、删除回矢量、Reduce Motion 及彗星 / 涟漪边界。

## 交付

Rootless、RootHide 的 Debian 及显示版本均为 3.0.1，build 31。按环境只安装一份，安装后 respring，用户 PNG 无需重放。
