# 2.0.1-test2 回归测试与证据范围

## 本轮明确修复的源码问题

1. test1 在系统按钮 `viewDidLoad` 后替换 `self.view`，破坏私有基类对自己根视图的布局假设；收起时还把纯展示的 `_tileView.userInteractionEnabled` 改成 YES。现在使用标准 UIKit 子控制器 containment；系统按钮永远保留自己的 root；透明图标永远不接管触摸。UIControl 只保留一个显式 TouchUpInside 切换入口，原有同事件/PrimaryAction 的旧绑定移除，其他按压/手势保留。不能凭静态材料断言用户第一次点击失效的唯一原因，但上述接线与状态恢复缺陷已修正。
2. test1 每轮 layout 都让图标跟随 expanded button bounds，且在 will-collapse 就把它淡入。现在紧凑尺寸只在稳定、合理的 1×1 bounds 中更新；expanding/expanded/collapsing 都隐藏按钮。即使 did-collapse 先于几何恢复，也等真正 compact bounds 再显示。没有用固定 0.5 秒猜测系统转场完成。
3. test1 右侧只留 3pt，不足容纳指示器。现在 scroll viewport 向右延伸，专门留 12pt 通道，行卡左右各 16pt，content width 与 frame width 显式一致；关闭自动指示器 safe-area 调整。
4. 自定义 PNG 不再只给源码相对路径。手机首选完整路径：
   `/var/mobile/Library/Preferences/com.brkr1.tweaks.betterccvpn/CustomGlyph.png`
   首次实际显示磁贴时按需创建目录、`README-CustomGlyph.txt` 和 `CustomGlyph-status.txt`。后者写本进程的候选路径、实际选用 PNG / 矢量及失败原因。若沙盒不允许所有用户路径，不能保证目录创建成功；以状态/说明和实际环境为准，不猜隐藏 jbroot。素材限制普通静态 PNG、4MiB、每边≤2048px；坏图、伪装扩展名和符号链接不会卡住或启用。
5. 用户追加彗星/涟漪放大：头部直径、核心、拖尾厚度、柔光目标 +20%；涟漪描边 +20%，最大扩散目标 2.064×，小尺寸自动限幅，预留抖动/回弹。地球主体和常驻外环未再次放大。
6. 初始化与展开/收起中间帧均使用安全 panel 尺寸：host 即使只有 64/76pt，也不把固定 88pt 头部和 footer 的约束压成负滚动高度。最终有效展开 bounds 才驱动 panel 大小；外层负责裁剪。
7. dismiss/inactive 作废待完成系统转场；did 在写入任何呈现状态前检查可见和 pending，并只消费一次。隐藏期间、重开但未有新 will、重复完成不能把面板重新打开。系统回调本身不携带 generation；若旧 did 与重开后的全新 will 真正在运行时交错，单靠这两个参数不能完全区分，仍需真机观察，不能声称已验证所有系统乱序。

## 已能在构建环境自检的范围

运行：

```sh
python3 Scripts/run_regression_checks.py
```

- 编译并执行**实现真正使用的** `BCVPresentationPolicy.h`，不是另写一套模型替代生产策略；本轮合计 22,271 项策略断言、18 项源码接线检查。
- 1,200 轮展开—收起逻辑循环，10 种紧凑尺寸 × 6 种展开尺寸，各组合重复 20 次；并非 UIKit 手势循环。
- 各 phase 下校验 compact / expanded / 无效 host 与 preferred 尺寸，按真实头尾约束算式和 1×/2×/3× 屏幕 scale 检查滚动高度为正；另测 pending 完成门控的 dismiss、重开、无 will 和重复 did 路径。
- 验证收起开始、完成但 frame 仍大、取消/反向、控制中心关闭重开、NaN/无效/provisional bounds：不能露出巨型 glyph，不能在非 compact 态切 VPN。
- 405 种面板宽度核对行卡居中与 12pt 独立通道；系统指示器实际绘制形状仍需真机验证。
- 检查 containment、单一点击接线、永不交互的 overlay、无提前淡入/定时器、最终模式同步、关闭清理、无永久手势依赖、真实 selected 和矢量动画保留。
- Objective-C 每个 TU 用真实 iOS SDK 做 arm64/arm64e 编译检查；Actions 构建并检查最终双包签名、chained fixups、版本、资源、包路径。
- 包检查与测试报告都明确 `device_tested: false`。Linux/CI 不能实际触发用户手机的 SpringBoard 私有控件、VPN 隧道或 RootHide 沙盒映射。

## 安装与真机验收

只安装对应环境的一份 `2.0.1~test2` 包，respring，移除旧磁贴后重新添加，避免旧 controller 实例残留。Bundle build 为 20（test1 为 19）。

1. **尚未长按时第一次轻点**：未连接→连接；连接后轻点→断开；一次轻点只能触发一次请求。
2. 连接中再次轻点应取消；断开中重复点不应重复发送。长按松手不能误切一次 VPN。
3. 连续展开/收起至少 10 次，收起途中与完成后均不能露出大地球；完成后的第一次轻点应正常。
4. 展开时直接关闭整个控制中心，再打开：磁贴可点击，无残留列表/透明挡触摸层；快速反向转场同样测试。
5. 列表超过 5 项，上下滚动和惯性保持；右侧指示器位于独立空隙，不压行卡；点卡片外仍能收起。
6. 打开上述用户目录，先确认两份文本。放一张自己的 512/1024 透明 PNG 后重开控制中心，状态文件明确显示选用路径；只有地球被替换。删除全部候选 PNG 后回矢量。
7. 测坏 PNG、JPEG 改名、超大文件、无读取权限、PNG 符号链接，不闪退、不阻塞；诊断说明原因。
8. 测连接成功涟漪、失败抖动、彗星慢速/忙碌旋转及减少动态效果；小尺寸无裁切。

以上第 1–8 项需要用户目标手机执行；不得把静态检查、逻辑循环或 CI success 描述成这些项目已真机通过。
