# VPN切换 3.8 · 切换拨号时序修复

版本：3.8 / build 39。包含 3.6 的全部改动；3.7 的等级对调已回滚。

## 3.7 错在哪

3.7 把 `service-grade` 的 0/1 对调，判断依据是「这些条目在列表里被标成企业 VPN」。但实测证明：**grade 0 的这批配置必须走 `setEnterpriseVPNActive:specifier:` 才能拨号**。对调后改调 `setPersonalVPNActive:`，单击和长按全部失效。

3.8 已恢复：

```objc
BCVVPNGradeEnterprise = 0,
BCVVPNGradePersonal   = 1,
BCVVPNGradeApp        = 2,
```

单击连接随之恢复。

## 长按切换连不上的真实原因

`activateEntry:` 原本是同步三步：

```objc
changeActiveVPN:];           // 切换当前配置
bcv_setEntry:connected:YES   // 立刻拨号
```

两个问题：

1. `changeActiveVPN:` 会重建 specifier 列表，旧 `entry.specifier` 失效；
2. 系统把新配置写成 current 有延迟，立即拨号可能仍打到上一条配置上。

表现就是「列表高亮切过去了，但一直连接中」。

## 3.8 的修法

切换后不立即拨号，延迟 0.35 秒重新加载列表，取当前 specifier 再拨：

```objc
NSUInteger token = ++_activationToken;
dispatch_after(0.35s, ^{
    if (store->_activationToken != token) return;   // 期间又切/断开，作废
    BCVVPNEntry *fresh = [store bcv_reloadedEntryForEntry:entry];
    if (fresh) [store bcv_setEntry:fresh connected:YES];
});
```

- `bcv_reloadedEntryForEntry:` 内部 `reloadEntries`，按 `serviceID + grade` 找到刷新后的对象；
- 递增 token 在 `disconnectAll` / `disconnectEntry:` 中也会 +1，保证用户手动断开后不会被迟到的拨号重新连上；
- 连续快速切换时，只有最后一次的延迟拨号生效。

App VPN（grade 2）分支不变，仍是直接 `connect`。

## 构建与核验

分支 `vpn-3.8-switch-timing`，产物分支 `dist-3.8`。本地 22,271 + 464,213 条断言、43 项源码接线检查、38 种尺寸几何测试全部通过。

**未真机验证**：切换延迟 0.35s 是否足够（不同设备/配置可能需要调到 0.5s），以及连续切换的 token 行为，需要装包确认。
