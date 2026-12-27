#!/bin/bash
# Chạy nền: bật máy giả lập và biên dịch app cho nó cùng lúc
ID=$(xcrun simctl list devices available | grep -E "iPhone .*Pro Max" | tail -1 | grep -oE "[0-9A-F-]{36}")
echo "$ID" > simulator.id
{ xcrun simctl boot "$ID"; xcrun simctl bootstatus "$ID" > boot.log 2>&1; } &
BOOT=$!
if xcodebuild -project MayAnhSach.xcodeproj -scheme MayAnhSach -configuration Release -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath buildsim ARCHS=$(uname -m) CODE_SIGNING_ALLOWED=NO build > sim.log; then R=OK; else R=FAIL; grep error: sim.log; fi
wait $BOOT || { R=FAIL; tail -c 1000 boot.log; }
echo $R > prepared.tmp; mv prepared.tmp prepared
