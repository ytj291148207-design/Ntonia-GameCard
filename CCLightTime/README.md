# 自动锁定cc模块 0.1.25 (iOS 16–17.3.1)

- CCSupport module is a custom `NSObject <CCUIContentModule>`, not a `CCUIToggleModule`.
- Its collapsed controller presents a real UIButton; short press requests native CC expansion, press duration above 0.45s is ignored. Native context and transition callbacks log with `[CCLightTime]`.
- Package and module-list artwork uses option E ("light mist"): white→#CED9E8 opaque base, #17324F line art, sharp 90° corners (a true square). Sileo and iOS apply their own mask.
- The Control Center tile ships the approved semi-transparent glyph verbatim as `CCModuleGlyph@3x.png` (105×105); @2x/@1x are clean downscales (70/35).
- Expanded picker contains the timeout presets and custom 30–3600-second selection.

Still needs on-device verification. Install without an automatic respring, then respring manually only when a jailbreak-manager recovery path is available. Remove the old Control Center tile, add the new tile again, test a short tap, then check device logs for `[CCLightTime] setContentModuleContext`, `compact tile UIButton tapped`, `requestExpandModule`, and transition messages. Do not use it to claim the prior UIKit keyboard-prewarm crash is fixed without a new `.ips` report.
