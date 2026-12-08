# VPN切换 2.0.1-test1：修改与真机测试

## 为什么 2.0 连接后可能发黑

2.0 的 `BCVContentViewController` 继承普通 UIViewController，`providesOwnPlatter=NO` 仅请求宿主提供底板，不会自动把系统按钮切换为 selected。与此同时 `BCVTileView` 在连接后显示自行创建的 MTMaterialView（写死 recipe=8、configuration=2）。代码注释把这些数字认作“浅色开启态”，但并没有目标 iOS 的可靠 runtime 证据证明这个组合就是原生按钮选中背景。私有材质在不同系统 / trait / 配置下的具体外观不可凭数字保证。

参考 CCPerspective 的直接证据是：它继承 `CCUIButtonModuleViewController`，`providesOwnPlatter=NO`，用 `setSelected:` 同步真实状态。它的 `selectedGlyphColor` 是粉色 `#CE8A8A`，这是图形颜色，不是背景色；其放大镜 Metal / CABackdropLayer 不应挪作本 VPN 磁贴的背景实现。

本测试版改成同样的系统按钮架构：先 `[super viewDidLoad]` 创建原生 CCUIButtonModuleView，再保留原生容器，外面用透明 host 承载展开列表；BCVTileView 只是透明、不可抢触摸的 glyph overlay；真实 `anyConnected` 同步 `selected`，没有乐观改背景。原生按钮的 `buttonTapped:forEvent:` 是唯一 VPN 点击入口，不再叠第二个 tap recognizer。展开生命周期转发 super、展开时隐藏 compact 原生按钮，避免其选中色铺满展开列表。

**这是从静态源码确认的问题和架构修复，不等于已经在目标设备验证颜色。** 默认选中材质由 iOS / 控制中心管理，不写死 RGB，不承诺所有主题/系统都显示同一种纯白。需要测试是否符合你要求的原生观感。

## 精确改动

| 项目 | 2.0 | 2.0.1-test1 |
|---|---|---|
| 已连接行底绿色 alpha | .13 | .28 |
| 当前配置行底蓝色 alpha | .12 | .26 |
| 状态图标小底色 alpha | .12 | .20 |
| 展开宽度 | min(max(320,screen−44),400) | min(max(314,screen−50),394) |
| 磁贴图标 | 矢量 | 默认仍矢量，外圈含描边可见直径 +4pt |
| 可替换主体 | 无 | Resources/CustomGlyph.png；详见 Resources/CustomGlyph-README.md |
| 版本 | 2.0 / build18 | 2.0.1~test1 / build19 |

蓝色仍表示“当前/已选但未连接配置”，不是把所有未选中行也染蓝；这是保留原有状态语义。普通未选择行仍是中性玻璃。

只替换 PNG 地球时，外圈、彗星、拖尾、涟漪、忙碌、失败抖动与按压回弹保留；PNG 原色保留，不自动变蓝。默认无 CustomGlyph.png，因此这次测试包仍使用矢量。

## 验证边界

- 本地使用真实 iPhoneOS16.5 SDK 对所有 Objective-C 单元做 arm64 / iOS15 的语法校验。
- CI 在 macOS + Theos 上构建 arm64 与 arm64e、签名，生成 Rootless 和 RootHide 两包。
- `Scripts/verify_test_packages.py` 校验的是最终 deb，不只是 obj：包版本/架构、bundle路径、Info.plist、双架构MH_DYLIB、签名命令、arm64e chained fixups、最低部署版本、图标资源与自定义说明文件。
- 最终 macOS 编译 / 静态检查成功不等于真机运行无误。没有在此环境运行 SpringBoard、连接真实 VPN 或检验系统材质截图。
- `Sources/BCVVPNStore.m/.h` 未修改，连接 API、状态判断、上次选择和请求流程保留；列表滚动手势 / 业务状态机未重写。

## 建议真机测试顺序

1. 按环境选择 Rootless 或 RootHide，只装对应一份；保留旧 2.0 包以便回滚。
2. 安装后 respring，控制中心移除旧 VPN切换磁贴并重新添加，清除旧 bundle / 控制器缓存。
3. 未连接状态：检查原生未选中背景、白色矢量地球；轻点一次确认只发一个请求。
4. 连接完成：检查是否变原生选中背景而非黑块；图标蓝色、彗星 / 成功涟漪正常；系统设置里断开后颜色也应同步。
5. 长按展开：列表比 2.0 窄6pt，绿色/蓝色底更实；滚动、选配置、点已连接项断开、外部点击收起，均测试。
6. 快速点击取消、连接超时、断开失败反馈和按压回弹测试；开启“减少动态效果”确认不会持续旋转。
7. 素材测试：保持默认矢量先测，再按说明放外部 PNG，关开控制中心；检查只替换主体、其他动效仍在。删除 PNG 后关开控制中心应回到矢量；坏图也应回退。

如仍出现背景异常，请提供：iOS版本、越狱环境、未连接/连接后/展开三张截图，是否旧模块移除重加。若进安全模式，提供对应 SpringBoard ips；不要把 CI 成功当作已修好安全模式的依据。
