# 自动锁定cc模块 0.1.11

- CCSupport module is a custom `NSObject <CCUIContentModule>`, not a `CCUIToggleModule`.
- Its collapsed controller presents a real UIButton; short press requests native CC expansion, press duration above 0.45s is ignored. Native context and transition callbacks log with `[CCLightTime]`.
- Module glyph variants follow CCSupport recommendations: 35×48, 70×96, 105×144. `SettingsIcon` and `Icon` variants are 29/58/87px, derived from the uploaded transparent clock/lock artwork.
- Expanded picker contains the timeout presets and custom 30–3600-second selection.

Still needs on-device verification. Install without an automatic respring, then respring manually only when a jailbreak-manager recovery path is available. Remove the old Control Center tile, add the new tile again, test a short tap, then check device logs for `[CCLightTime] setContentModuleContext`, `compact tile UIButton tapped`, `requestExpandModule`, and transition messages. Do not use it to claim the prior UIKit keyboard-prewarm crash is fixed without a new `.ips` report.
