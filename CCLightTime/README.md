# CCLightTime 0.1.3

RootHide Control Center Auto-Lock picker for iOS 16+. Requires CCSupport.

- Long-press the tile and choose 30s, 1/2/3/4/5 min, or Never.
- Short-press toggles Never and the last finite interval.
- This build is compiled on macOS with Theos and Apple's linker for arm64 + arm64e; the RootHide repack relocates the rootless payload and signs the module.

After installation, respring and add **亮屏时间** under Settings → Control Center. If the tile is already in the module list, remove it, install this build, respring, and add it again so Control Center refreshes its saved module configuration.

Build status and device validation are recorded per GitHub Actions run. Do not call it device-tested until verified on iPhone 14 Pro Max / iOS 16.3.1 / Dopamine RootHide.
