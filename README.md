# VietDub cho iPhone

VietDub là app chạy cùng YouTube chính thức. Khi bạn cấp quyền chia sẻ màn hình, app thử nhận luồng âm thanh hệ thống bằng ScreenCaptureKit, nhận dạng lời tiếng Anh theo đoạn khoảng 4,5 giây, dịch sang tiếng Việt và đọc bằng giọng có sẵn trên iPhone. Tiếng Việt phát cùng tiếng YouTube và sẽ trễ hơn lời gốc. Bản thử ưu tiên theo kịp video nên có thể bỏ qua đoạn cũ khi xử lý chậm hơn tốc độ phát.

App xử lý âm thanh trong bộ nhớ, dùng nhận dạng trên máy và dịch bằng các gói ngôn ngữ của Apple. App không lưu bản ghi và không yêu cầu API key. Có thể cần mạng để tải gói ngôn ngữ lần đầu. Khi chia sẻ toàn màn hình, luồng âm thanh có thể chứa cả âm thanh của app khác trên thiết bị.

## Build trên GitHub khi bạn chỉ có iPhone

1. Giải nén ZIP. Đưa nội dung bên trong thư mục `VietDub` vào gốc repo GitHub riêng tư, bao gồm `.github/workflows/build-ipa.yml`. Nếu trình quản lý tệp ẩn thư mục `.github`, hãy tạo file có đường dẫn `.github/workflows/build-ipa.yml` trên GitHub và dán nội dung từ bản sao `build-ipa.yml.txt` trong ZIP.
2. Mở **Actions → Build VietDub IPA → Run workflow** trên nhánh mặc định. Chờ build hoàn tất, mở lượt chạy đó và tải `VietDub-unsigned.ipa` ở mục **Artifacts**.
3. Mở IPA bằng công cụ ký trên iPhone và ký với chứng chỉ và provisioning profile của bạn. Workflow chỉ biên dịch và đóng gói, không sử dụng chứng chỉ hay private key.

## Build và ký

- Cần macOS, Xcode có iOS 27 SDK và iPhone chạy iOS 27 trở lên. Máy thật cần thiết để xác minh luồng âm thanh YouTube.
- Mở `VietDub.xcodeproj`, chọn target **VietDub**, vào **Signing & Capabilities**, chọn **Team** và thay Bundle Identifier theo provisioning profile. Sau đó chọn iPhone và bấm **Run**.
- Nếu muốn dùng app ký IPA riêng, chạy `./build-unsigned-ipa.sh com.tenban.vietdub` trên Mac. Thay Bundle ID theo profile, rồi nhập `VietDub-unsigned.ipa` vào công cụ ký của bạn. Giữ hai Background Modes **screen-capture** và **audio** khi ký. Chứng chỉ và private key ở trên thiết bị của bạn.
- Gói mã nguồn chưa được build bằng Xcode hay thử trên iPhone. Gói ZIP không chứa IPA.

## Thử khi xem YouTube

1. Mở VietDub và bấm **Kiểm tra thu âm**. Xác nhận chia sẻ toàn màn hình trong hộp thoại hệ thống.
2. Bấm **Mở YouTube**, rồi phát khoảng 15 giây của một video có lời thoại tiếng Anh rõ. Trở lại VietDub và xem **Thời lượng âm thanh nhận được** và **Đỉnh tín hiệu**. Bộ đếm tăng cho biết có gói âm thanh. Đỉnh cao hơn mức im lặng cho biết có tín hiệu, dù tín hiệu đó có thể đến từ bất kỳ âm thanh hệ thống nào.
3. Dừng phiên kiểm tra. Bấm **Chuẩn bị ngôn ngữ** và chấp nhận tải gói nếu được hỏi. Bấm **Nghe thử giọng Việt** để kiểm tra phần phát.
4. Bấm **Bắt đầu dịch**, cấp quyền nhận dạng giọng nói và xác nhận chia sẻ toàn màn hình. Mở lại YouTube. Nếu nghe lời Việt sau một vài giây, xem tiếp và thử tạm dừng hay tua để đánh giá độ trễ.
5. Để dừng, vào VietDub và bấm **Dừng phiên**, hoặc dừng chia sẻ qua điều khiển hệ thống của iOS.

Nếu bộ đếm vẫn bằng 0 hoặc tín hiệu im lặng sau khi mở YouTube, ghi lại phiên bản iOS và trạng thái hiển thị trong VietDub. Nếu có tín hiệu mà chưa nghe tiếng Việt, kiểm tra dòng lỗi và bản nhận dạng trên màn hình VietDub.

## Tài liệu Apple

- [ScreenCaptureKit trên iOS](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios)
- [Đầu ra âm thanh của ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit/scstreamoutputtype/audio)
- [Chuẩn bị gói ngôn ngữ](https://developer.apple.com/documentation/translation/translationsession/preparetranslation())
