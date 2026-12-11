# VPN切换 3.7 · VPN 等级修复

版本：3.7 / build 38。包含 3.6 的全部改动。

## 现象

1. 长按展开卡片，点另一个 VPN：配置能切过去（列表高亮变了），但一直「连接中…」，连不上；
2. 单击模块反而能连；
3. 连上后模块显示已连接，进「设置 → VPN」却显示未连接，实际能上网。

## 根因

iOS 的 `service-grade` 取值：

| 值 | 含义 |
| --- | --- |
| 0 | 个人 VPN（第三方 App 安装的配置都在这里） |
| 1 | 企业 VPN（MDM / 描述文件） |
| 2 | App VPN |

源码里写反了：

```objc
// 3.6 及以前（错误）
BCVVPNGradeEnterprise = 0,
BCVVPNGradePersonal   = 1,
```

于是所有 App 的 VPN（grade 0）都被当成企业 VPN：

- **切换时**调用 `setEnterpriseVPNActive:specifier:`，对个人 VPN 的 specifier 只写当前配置、不拨号 → 能切换、连不上；
- **读状态时**用 `activeVPNIDWithGrade:1` / `connectionWithServiceID:withGrade:1` 查，永远查不到个人 VPN 的真实状态 → 模块与设置页不一致；
- 单击能连，是因为单击走的是「当前已选中的配置」，恰好落在仍能生效的路径上。

## 修复

1. 交换枚举值：

```objc
BCVVPNGradePersonal   = 0,
BCVVPNGradeEnterprise = 1,
BCVVPNGradeApp        = 2,
```

2. `activateEntry:` 调用 `changeActiveVPN:` 后重新 `reloadEntries`，按 `serviceID + grade` 取刷新后的 entry 再拨号：

```objc
BCVVPNEntry *fresh = [self bcv_reloadedEntryForEntry:entry];
if ([self bcv_setEntry:fresh connected:YES]) sent = YES;
```

`changeActiveVPN:` 会重建 specifier 列表，旧 `entry.specifier` 可能失效，直接用旧对象拨号也会导致连不上。

## 影响范围

- 长按列表切换、单击开关、状态刷新、当前配置判断都走同一套 grade，修正后一起恢复正常；
- `kindTitle` 仍是中性的「VPN 配置」，不受影响；
- 偏好域、外观十项键不变。

## 构建与核验

分支 `vpn-3.7-vpn-grade`，产物分支 `dist-3.7`。本地 22,271 + 464,213 条断言、43 项源码接线检查、38 种尺寸几何测试全部通过。

**未真机验证**：长按切换能否稳定连上、设置页状态是否同步，需要装包确认。
