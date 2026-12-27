#!/bin/bash
# Chạy app trên máy giả lập iPhone Pro Max và chủ động tắt đột ngột để thử mất file
APP=vn.trung.mayanhsach
xcodebuild -project MayAnhSach.xcodeproj -scheme MayAnhSach -configuration Release -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath buildsim ARCHS=$(uname -m) CODE_SIGNING_ALLOWED=NO build > sim.log || { grep error: sim.log; exit 1; }
ID=$(xcrun simctl list devices available | grep -E "iPhone .*Pro Max" | tail -1 | grep -oE "[0-9A-F-]{36}")
xcrun simctl boot "$ID"; xcrun simctl bootstatus "$ID"
xcrun simctl install "$ID" buildsim/Build/Products/Release-iphonesimulator/MayAnhSach.app
allow() { for p in camera photos-add photos microphone; do xcrun simctl privacy "$ID" grant $p $APP || true; done; }
allow
: > run.log

# start <cờ>: mở app, ghi nhật ký vào part.log
start() {
  xcrun simctl terminate "$ID" $APP 2>/dev/null
  sleep 1
  : > part.log
  xcrun simctl launch --console-pty "$ID" $APP "$1" > part.log 2>&1 &
}
# waitfor <chữ> <giây>
waitfor() { for _ in $(seq "$2"); do grep -q "$1" part.log && return 0; sleep 1; done; echo "SELFTEST FAIL Hết giờ chờ: $1" >> run.log; tail -c 1500 part.log; return 1; }
finish() { waitfor "SELFTEST DONE" "$1"; cat part.log >> run.log; }
crash() { pkill -9 -x MayAnhSach; sleep 2; }

# Đếm thẳng trong cơ sở dữ liệu thư viện Ảnh của máy giả lập, không hỏi app
DB="$HOME/Library/Developer/CoreSimulator/Devices/$ID/data/Media/PhotoData/Photos.sqlite"
count() { sqlite3 "$DB" "select count(*) from ZASSET where ZKIND=$1 and ZTRASHEDSTATE=0"; }
mark() { P0=$(count 0); V0=$(count 1); }
# check <tên> <ảnh ít nhất> <ảnh nhiều nhất> <video>
check() {
  sleep 3; local p=$(($(count 0) - P0)) v=$(($(count 1) - V0)) r=FAIL
  [ $p -ge $2 ] && [ $p -le $3 ] && [ $v -eq $4 ] && r=OK
  echo "SELFTEST $r $1: thư viện nhận thêm $p ảnh, $v video (cần $2 ảnh, $4 video)" >> run.log
}

start --self-test; finish 300
mark; start --t-stress; finish 1200; check "Dồn liên tục" 100 100 20

mark; start --t-kill-video; waitfor "FILMED 8" 120; crash
start --t-recover-video; finish 120; check "Tắt khi đang quay" 0 0 1

mark; start --t-kill-photo; waitfor "ONE SAVED" 180; crash
start --t-recover-photo; finish 300; check "Tắt khi đang xử lý ảnh" 10 11 0

xcrun simctl terminate "$ID" $APP
xcrun simctl privacy "$ID" revoke photos-add $APP; xcrun simctl privacy "$ID" revoke photos $APP
start --t-denied; finish 120
xcrun simctl terminate "$ID" $APP; allow
mark; start --t-allowed; finish 120; check "Cho quyền lại" 3 3 0

for m in photo video settings; do
  xcrun simctl terminate "$ID" $APP
  xcrun simctl launch "$ID" $APP --demo-$m; sleep 6
  xcrun simctl io "$ID" screenshot screen-$m.png
done

grep -oE 'SELFTEST (OK|FAIL).*|KEPT.*' run.log
# Máy giả lập không có ống kính và chạy chậm hơn máy thật, nên bỏ qua các dòng đó
BAD=$(grep -oE "SELFTEST FAIL.*" run.log | grep -vE "ống kính|[0-9] ms")
OK=$(grep -c "SELFTEST OK" run.log)
echo "Đạt $OK mục"
[ -z "$BAD" ] && [ "$OK" -ge 20 ] || { echo "HỎNG:"; echo "$BAD"; exit 1; }
