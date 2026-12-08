# VPN切换 3.1 · 外观设置

版本：Debian/Bundle **3.1**，内部 build **32**，最低部署 iOS **15.0**。仅对安装了相应越狱环境 CCSupport 的设备提供模块，不保证所有 iOS 版本适配。

## 用户可见变更

入口为 **设置 → 控制中心 → VPN切换**，点击 VPN 模块这一行进入设置：

| 部分 | 大小倍率 | 颜色 |
| --- | --- | --- |
| 彗星 | 50%–200%，默认 100% | 头部、尾迹、高光与柔光的自定义颜色/透明度 |
| 涟漪 | 50%–200%，默认 100% | 成功反馈涟漪颜色/透明度 |
| PNG 素材主体 | 50%–150%，默认 100% | 实际已连接色、未连接色独立设置 |

系统颜色选择器支持透明度。默认配色不变；提供单项默认色及全部恢复默认。设置数值是相对 3.0.1 的视觉倍率，不是像素尺寸；受磁贴和外环边界限幅，因此极大设置下不一定呈线性增大。

- 大小滑块松手保存，避免滑动时逐帧写盘。颜色选择和恢复默认也以保存成功为准。
- 偏好存储采用独立域 `com.brkr1.tweaks.betterccvpn.appearance`，使用 CurrentUser/AnyHost 精确读写。大小和颜色均进行类型与格式校验，读入损坏数据使用默认或安全范围。
- Darwin 通知跨进程刷新；本进程通过主线程通知重建外观缓存。重新显示控制中心时再刷新，弥补休眠时合并/丢失通知。
- 图标开启色只跟随真实 `_connected`，连接中的乐观目标不会提前变成开启色。失败的红色反馈优先，结束后恢复当前自定义色。
- 自定义 PNG 仍取 alpha 作遮罩，原 RGB 不保留。仅调整 PNG 主体；矢量地球、外环和磁贴的原有尺寸不变。不放素材时不会自动启用示例图。
- 系统“减弱动态效果”仍受尊重，不因外观设置强制开启动画。

## 素材位置（沿用）

首选稳定用户路径：

`/var/mobile/Library/Preferences/com.brkr1.tweaks.betterccvpn/CustomGlyph.png`

也可放入实际越狱根下的：

`Library/ControlCenter/Bundles/BetterCCVPN.bundle/CustomGlyph.png`

用户目录的 PNG 优先；已存在用户 PNG 时，修改 bundle PNG 不会覆盖它。透明背景、静态 PNG，任一边不超过 2048 像素，文件不超过 4 MiB。详见 `Resources/CustomGlyph-README.md`。不写死 RootHide 的随机越狱根。

## 入口与构建合同

- `NSPrincipalClass` 仍为 `BCVModule`。
- 新增 `CCSPreferencesRootListController = BCVAppearanceSettingsController`。
- 控制器遵循 CCSupport 的 PSListController detail-controller 合同，同 bundle 显式链接系统 Preferences.framework，不依赖 Cephei 或新第三方设置框架。
- Settings 构建模块列表时即可能加载该 bundle，加载时不触发 VPN 操作。
- GitHub Actions/macOS 编译 arm64 + arm64e，固定使用含私有 Preferences stub 的 Theos iPhoneOS16.5 SDK，而非 Xcode latest 公共 SDK；最低部署仍为 iOS 15。保留 `-fno-ptrauth-objc-class-ro` 保护。
- Rootless 包位于 `/var/jb/Library/...`；RootHide 包位于 `Library/...`，二进制 ID 为 `@loader_path/.jbroot/...`，修改后重新签名。此重打包脚本不是通用的任意 DEB 转换器。
- `Scripts/verify_test_packages.py` 验证两个实际 DEB、版本/入口、架构、最低部署、类名、系统框架依赖、图标及 CodeDirectory 代码页哈希；这些验证不建立 Apple 证书信任。

## 本地与 CI 可执行检查

```sh
python3 Scripts/run_regression_checks.py dist/regression-checks.json
python3 Tests/effect_geometry_test.py > dist/effect-geometry.json
make package THEOS_PACKAGE_SCHEME=rootless FINALPACKAGE=1
bash roothide-repack.sh dist/VPN切换_3.1_Rootless.deb dist/VPN切换_3.1_RootHide.deb
python3 Scripts/verify_test_packages.py dist
```

生产策略 C 测试、生产颜色/倍率 C 辅助函数测试与几何扫描可在宿主执行。Objective-C 可做双架构语法/链接检查。**没有在目标设备运行设置页面、SpringBoard、UIKit/CoreAnimation 或真实 VPN 连接。** 不把静态接线、模型扫描或 CI 成功当成真机交互验收。

## 安装及设备验收清单

1. 备份已有自定义 PNG，只安装与你的越狱匹配的一份 DEB；不要同时安装 Rootless 与 RootHide。
2. 重启 SpringBoard；若控制中心仍缓存旧模块，先移除 VPN 磁贴，再重新添加。
3. 打开设置 → 控制中心，确认能进入 VPN切换。若无入口，确认 CCSupport 与当前越狱环境匹配。
4. 分别测试大小最小/默认/最大；选自定义色和透明度，返回控制中心观察，旋转、展开/收起和锁屏后再试。
5. 放入透明 PNG，测试连接确认前后颜色。未放 PNG 时仅 PNG 项不影响默认矢量地球。
6. 测试连接失败红色、成功涟漪及更改参数后状态不被意外切换。
7. 测试系统减弱动态效果、深浅色、较大字体和设置页离开/重新进入；恢复默认后应回到 3.0.1 的视觉基线。
