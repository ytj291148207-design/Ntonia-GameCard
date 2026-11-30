# 自动锁定cc模块 0.1.8

iOS 15+ Control Center Auto-Lock picker. Requires CCSupport.

- **Tap the module once** to open the timeout picker; long-press expansion is disabled.
- Select 30s, 1/2/3/4/5 min, or Never. Writes through the same ManagedConfiguration path as Display & Brightness Settings (`MCProfileConnection` / `MCFeatureAutoLockTime`), verifies both user and effective values, and keeps the v0.1.5 completion-block ABI crash fix.
- Tile and Settings → Control Center add-list use the supplied translucent icon.

## Replace the icon

Replace `Resources/icon@3x.png` with a **120×120 RGBA PNG**, then rebuild. The RootHide repack copies it to the installed bundle root `/Library/ControlCenter/Bundles/CCLightTimeModule.bundle/icon@3x.png` and generates standard-size aliases for the CC tile and the Settings → Control Center list.

Install with a RootHide-aware package manager, respring, remove the old tile if still listed, then add **自动锁定CC模块** again. This build has not yet been device-tested after the icon/tap changes; verify on iPhone 14 Pro Max / iOS 16.3.1 / Dopamine RootHide.
