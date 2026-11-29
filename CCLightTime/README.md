# CCLightTime 0.1.5

Control Center Auto-Lock picker for iOS 15+. Requires CCSupport.

Version 0.1.5 fixes the ManagedConfiguration completion-block ABI used by the asynchronous Auto-Lock setter. Version 0.1.4 declared a no-argument completion as a block taking `NSError *`, causing SpringBoard to dereference an invalid callback argument when any option was selected.

Uses the same ManagedConfiguration setting path as Display & Brightness Settings (`MCProfileConnection` / `MCFeatureAutoLockTime`). The Never choice is submitted as `INT_MAX`; user/effective values are verified before success is shown. A SpringBoard `SBDontLockEver` fallback is used for Never only if ManagedConfiguration does not take it and no restrictions block the setting.

- Long-press the tile and choose 30s, 1/2/3/4/5 min, or Never.
- Short-press toggles Never and the last finite interval.
- This build is compiled on macOS with Theos and Apple's linker for arm64 + arm64e; the RootHide repack relocates the rootless payload and signs the module.

After installation, respring and add **亮屏时间** under Settings → Control Center. If the tile is already in the module list, remove it, install this build, respring, and add it again so Control Center refreshes its saved module configuration.

Build status and device validation are recorded per GitHub Actions run. Do not call it device-tested until verified on iPhone 14 Pro Max / iOS 16.3.1 / Dopamine RootHide.
