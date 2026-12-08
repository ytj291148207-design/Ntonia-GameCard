# VPN切换 3.3 · 图标主体合并与设置页修复

版本：3.3 / build 34。最低部署 iOS 15.0，arm64 + arm64e。入口仍为「设置 → 控制中心 → VPN切换」。

## 本次改动

### 图标主体合并

原「矢量地球」与「透明 PNG」两组共六个控件合并为一组「图标主体」：

- 主体大小 50%–150%，每步 5%；
- 已连接颜色、未连接颜色各一项，支持透明度。

界面只改一处；保存时通过 `BCVAppearanceSetValues` 在同一个 CFPreferences 事务里同时写入矢量与 PNG 两组底层键，只同步一次、只发一次变更通知。模块端 `BCVTileView` 仍按原逻辑读取两组键，动画、外环、彗星与涟漪均不受影响。

旧版分别调过的值不会丢失：显示时若一侧仍是默认、另一侧已自定义，则展示已自定义的一侧；一旦在新界面调整，两侧即保持同步。

### 布局主体

设置页由五组改为四组：**图标主体、彗星、成功涟漪、素材与重置**。

滑块行改成参考图的样式：左侧标题、右侧 19pt 半粗蓝色百分比，下方一条整宽 6pt 圆角滑轨，去掉原先挤在滑块下方的范围小字（范围与步进移入分组脚注）。颜色行色块调整为 30pt，行内上下留白 12pt。

### 文字显示修复

3.2 截图中多行说明文字上下重叠，原因是自定义页脚使用自动高度时，首次布局宽度未确定，两行文字被压成一行高度。

修复方式：

- 实现 `heightForHeaderInSection` / `heightForFooterInSection`，用 `boundingRectWithSize` 按实际表格宽度显式计算多行高度；
- 页眉与页脚使用不同的复用 identifier，避免共享复用池导致角色与高度错乱；
- 脚注 `preferredMaxLayoutWidth` 在 `layoutSubviews` 中补齐。

### Filza 素材入口

「素材与重置」组新增 **打开素材文件夹**：

- 目录：`/var/mobile/Library/Preferences/com.brkr1.tweaks.betterccvpn/`；
- 优先用 `filza://view` 打开，失败时回退 `filza://`；
- 目录不存在时先创建，避免跳转到无效路径；
- 未检测到 Filza 或跳转失败时弹出说明，可一键复制路径；
- Info.plist 增加 `LSApplicationQueriesSchemes = filza`。

「PNG 安装与使用说明」保留，文案改为图标主体共用语义，路径与 Filza 入口保持一致。

## 兼容与保存

保留原偏好域 `com.brkr1.tweaks.betterccvpn.appearance` 与全部十个键；默认值不变，升级不清空旧设置。「恢复默认」仍恢复这十项，不删除素材、不连接或断开 VPN。

## 构建与核验范围

独立分支 `vpn-3.3-icon-body`，沿用固定 iPhoneOS16.5 SDK 与 arm64e 的 `-fno-ptrauth-objc-class-ro`，同时生成 Rootless 与 RootHide 包。工作流新增产物分支 `dist-3.3`，构建完成后可直接取包。

本地已执行：22,271 条交互策略断言、464,213 条颜色/倍率断言、40 项源码接线检查（新增 Filza 入口与脚注高度两项）、38 种磁贴尺寸的几何测试。

**未进行真机运行验证**：没有在 Preferences 中实际打开 Filza、验证不同 Filza 版本的 URL 处理、测试全部大字体行高，也没有实际连接 VPN 或渲染动效。编译与静态检查不能替代真机验收。

## 安装及建议验收

只安装与越狱匹配的一份 DEB，然后重启 SpringBoard；不要同时安装 Rootless 与 RootHide 版本。

1. 打开设置页，检查四组标题与脚注是否完整显示、无重叠；
2. 拖动「主体大小」，确认有 PNG 与无 PNG 时主体都同步缩放；调整已连接 / 未连接颜色并实际连接、断开验证；
3. 点「打开素材文件夹」，确认 Filza 跳到 `.../com.brkr1.tweaks.betterccvpn/`；卸载 Filza 的环境应出现复制路径提示；
4. 检查彗星、涟漪、恢复默认与深色模式显示。
