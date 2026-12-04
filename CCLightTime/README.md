# 自动锁定cc模块 0.1.27 (iOS 16–17.3.1)

- CCSupport module is a custom `NSObject <CCUIContentModule>`, not a `CCUIToggleModule`.
- Its collapsed controller presents a real UIButton; short press requests native CC expansion, press duration above 0.45s is ignored. Native context and transition callbacks log with `[CCLightTime]`.
- Package and module-list artwork uses the "clock + lock" mark: white→#D8E2F2 opaque base, #1F3E62 line art, sharp 90° corners (a true square) and **no hairline border**, so all four edges are pure gradient. Sileo and iOS apply their own mask.
- The Control Center tile is rendered straight from `art/cc-glyph-master.png` at 105/70/35, never upscaled from a screenshot; a 20 px moat around the lock leaves ~2.8 px clearance at 105 px so ring, hands and lock stay apart.
- Expanded picker contains the timeout presets and custom 30–3600-second selection.

Still needs on-device verification. Install without an automatic respring, then respring manually only when a jailbreak-manager recovery path is available. Remove the old Control Center tile, add the new tile again, test a short tap, then check device logs for `[CCLightTime] setContentModuleContext`, `compact tile UIButton tapped`, `requestExpandModule`, and transition messages. Do not use it to claim the prior UIKit keyboard-prewarm crash is fixed without a new `.ips` report.
