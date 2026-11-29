# 自动锁定cc模块 0.1.7

iOS 15+ Control Center Auto-Lock picker. Requires CCSupport.

- **Tap the module once** to open the timeout picker; long-press expansion is disabled.
- Select 30s, 1/2/3/4/5 min, or Never. Writes through the same ManagedConfiguration path as Display & Brightness Settings (`MCProfileConnection` / `MCFeatureAutoLockTime`), verifies both user and effective values, and keeps the v0.1.5 completion-block ABI crash fix.
- Tile and Settings → Control Center add-list use the supplied translucent icon.

## Replace the icon

Replace `Resources/icon@3x.png` with a **120×120 RGBA PNG**, then rebuild. It is the single source image; the macOS RootHide repack script generates `Icon.png`, `Icon@2x.png`, `Icon@3x.png`, `SettingsIcon@2x.png`, and `SettingsIcon@3x.png` aliases/resizes in the installed bundle at `/Library/ControlCenter/Bundles/CCLightTimeModule.bundle/`.

Install with a RootHide-aware package manager, respring, remove the old tile if still listed, then add **自动锁定CC模块** again. This build has not yet been device-tested after the icon/tap changes; verify on iPhone 14 Pro Max / iOS 16.3.1 / Dopamine RootHide.
