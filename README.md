# Máy ảnh sạch

App iPhone (iOS 17 trở lên) chụp ảnh và quay video, tự xoá chấm hỏng cảm biến.

## Xuất IPA không cần máy Mac
1. Tạo repo riêng tư trên GitHub, tải toàn bộ thư mục này lên, kể cả thư mục `.github`.
2. Vào tab Actions, đợi "Build IPA" chạy xong.
3. Tải `MayAnhSach-ipa`, giải nén ra `MayAnhSach.ipa`. File này chưa ký.
4. Ký và cài bằng Sideloadly trên Windows với Apple ID của bạn. Apple ID miễn phí: phải ký lại sau 7 ngày.

## Có máy Mac
`brew install xcodegen && xcodegen generate`, mở `MayAnhSach.xcodeproj`, chọn Team rồi bấm Run.

## Nguồn mở
Xoá chấm trên ảnh dùng LaMa (github.com/advimman/lama), giấy phép Apache-2.0, xem `LICENSE-LaMa.txt`. Mô hình đã chuyển sang Core ML, đầu vào 256x256, trọng số 8 bit.
