# BetterCCVPN App Tunnel Test (0.2.0-test2)

Experimental fork for iOS 16.0–17.3.1; package version `0.2.0~test2`; **not device-tested**.

The test2 UI fix keeps every VPN row inside a vertically scrollable Control Center panel. The earlier list could extend below its hit-test area, so the rows visible outside the dark panel were not reliably tappable.

## What changed

- Uses the VPN service UUID and `service-grade` from Settings' own VPN specifiers instead of matching profile display names.
- Includes App VPN rows (`cellType == 2`, grade 2) and requests that specific system `VPNConnection` object's `connect`/`disconnect` methods.
- Personal/Enterprise rows use `VPNController.changeActiveVPN:` and verify `activeVPNIDWithGrade:` before requesting the corresponding grade-specific connection setter.
- The compact tile reflects a live connection state, not the selected-profile checkmark.

## Important iOS limitation

App VPN (grade 2) has no global selected-profile slot: iOS's `VPNConnectionStore.setActiveVPNID:withGrade:` explicitly ignores grade 2. Starting an App VPN tunnel therefore does **not** make Settings display it as the one globally selected Personal/Enterprise VPN. This test build attempts a tunnel switch, not a fabricated Settings selection. Managed, on-demand, or provider-owned rules may override or reject the request. Do not use this build for a device where uninterrupted VPN protection is required.

## Test procedure

Install via Sileo, remove the old Control Center module and add it again, then test one App VPN row at a time. Confirm the actual VPN status in Settings and that traffic is routed as expected. If it fails, report iOS version, whether the row appeared, the tile color, and whether Settings shows Connected. CI checks package structure only; it cannot confirm runtime compatibility.

Rootless and RootHide packages are attached as GitHub Actions artifacts. The original author's repository and its `main` branch are untouched; this test project lives in a separate directory/branch in the user's repository.
