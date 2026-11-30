# 自动锁定cc模块 0.1.10

iOS 15+ Control Center Auto-Lock picker. Requires CCSupport.

- **Tap the module once** to open the timeout picker; long-press expansion is disabled.
- Select 30s, 1/2/3/4/5 min, or Never. Writes through the same ManagedConfiguration path as Display & Brightness Settings (`MCProfileConnection` / `MCFeatureAutoLockTime`), verifies both user and effective values, and keeps the v0.1.5 completion-block ABI crash fix.
- Tile and Settings → Control Center add-list use the supplied translucent icon.

This revision uses the supplied transparent clock-and-lock art for both the compact tile and Settings → Control Center gallery. Tap requests the native expanded CC card with a two-column picker; it never substitutes a separate modal sheet. Long-press is intentionally not an expansion gesture. This package has not yet been tested on device; after installing, add the module again and verify respring behavior before using it normally.
