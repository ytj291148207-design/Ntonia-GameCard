#!/bin/bash
set -euo pipefail
mkdir -p build-logs test-results
xcrun simctl list devices available --json > test-results/simulators.json
UDID=$(python3 -c 'import json; d=json.load(open("test-results/simulators.json")); keys=sorted([k for k in d["devices"] if "iOS" in k],reverse=True); print(next(v["udid"] for k in keys for v in d["devices"][k] if v.get("isAvailable",True) and "iPhone" in v["name"]))')
echo "Simulator: $UDID"
xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 --batteryState charged --batteryLevel 100 || true
set +e
xcodebuild -project NtoniaFiles.xcodeproj -scheme NtoniaFiles -configuration Debug -sdk iphonesimulator -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath .build -resultBundlePath test-results/Tests.xcresult -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test 2>&1 | tee build-logs/simulator-tests.log
STATUS=${PIPESTATUS[0]}
set -e
xcrun simctl io "$UDID" screenshot test-results/simulator.png || true
if [ -d test-results/Tests.xcresult ]; then
  xcrun xcresulttool export attachments --path test-results/Tests.xcresult --output-path test-results/Screenshots || true
  xcrun xcresulttool get test-results summary --path test-results/Tests.xcresult > test-results/summary.json || true
fi
exit "$STATUS"
