# Lịch sử phiên bản — Teams Channel Manager

Ghi các thay đổi đáng chú ý của từng phiên bản, mới nhất ở trên. Phiên bản chương trình nằm trong `VERSION`; máy đã cài đặt chỉ phát hiện cập nhật sau khi phiên bản mới có trên GitHub `main`.

## 1.4.1 — 2026-12-22

- Dùng đường dự phòng đọc commit qua giao thức Git khi API GitHub không khả dụng hoặc bị giới hạn lượt gọi; không cần cài Git hay nhập token.
- Kết nối lại Microsoft Graph bằng phiên riêng của tiến trình và kiểm tra đủ quyền trước khi thao tác.
- Giảm truy vấn lặp trong một lượt thêm thành viên, cập nhật tiến độ theo kết quả và khôi phục quyền cũ nếu thêm lại thất bại.
- Cho phép tạo dự án khác với cấu hình vừa dùng; báo rõ lỗi giấy phép Microsoft 365 và dừng thử lại khi lỗi không thể tự phục hồi.

- Khôi phục channel tải quyền thực tế của nhân viên, mặc định giữ quyền từng kênh và Team cha; server giữ Owner ngay cả khi nhận nhầm Member từ giao diện nếu không có yêu cầu đổi quyền rõ ràng.

- Sửa nhận diện cổng do HTTP.sys đứng tên PID 4: tìm đúng PowerShell chạy tool theo đường dẫn và cổng, dừng server đó rồi kiểm tra lại URL của ứng dụng; không dừng tiến trình System.

- Launcher tự dừng tiến trình đang giữ cổng đã chọn, chờ cổng được giải phóng rồi tiếp tục cập nhật và mở ứng dụng; không còn dừng tại cảnh báo cổng bận.

## 1.4.0 — 2026-12-04

- Mỗi lần mở shortcut/launcher đều kiểm tra GitHub và tự cập nhật theo commit mới nhất, kể cả khi số phiên bản không đổi; tải gói cố định theo commit đã kiểm tra.
- Giữ bản hiện có khi không có mạng; chặn cập nhật lúc server đang chạy trên cổng đã chọn; sao lưu và khôi phục file nếu cài cập nhật thất bại.
- Setup kiểm tra đủ file, cài Microsoft.Graph.Authentication cho người dùng hiện tại nếu thiếu và tạo/sửa shortcut Desktop, hỗ trợ OneDrive và đường dẫn có dấu cách.
- Khi thêm thành viên, chọn quyền Member/Owner một lần ở Team cha; các channel con được chọn kế thừa quyền đó.
- Khôi phục chức năng tạo dự án theo Team/kênh mẫu: kiểm tra Owner, xác nhận, cây kết quả/quy trình, tiến độ và nhật ký từng bước.
- Theo dõi tạo dự án bất đồng bộ, chống gửi lặp và tiếp tục theo dõi trong cùng phiên server.
- Thêm tùy chọn sao chép thư mục cấp đầu tiên từ mẫu vào các channel được chọn; không sao chép file, thư mục con hoặc quyền riêng.
- Sửa các đoạn hướng dẫn và changelog bị lỗi tiếng Việt.

## 1.3.1 — 2026-11-11

### Cải tiến

- Tìm Team và người dùng theo đoạn tên/email bất kỳ, không phân biệt chữ hoa, dấu tiếng Việt hay dấu câu.

## 1.3.0 — 2026-10-31

### Cải tiến

- Sắp xếp lại thư mục chương trình, giao diện và tiện ích; bộ tải về chỉ gồm file chạy và tài liệu cần thiết.
- Nhấp đúp Setup để tự tạo icon trên Desktop, kể cả OneDrive; chạy lại để sửa shortcut bị lỗi mà không tạo bản trùng.
- Cập nhật tương thích cấu trúc mới, sao lưu file cũ và giữ dữ liệu, cấu hình cùng shortcut đã có.
- Rút gọn hướng dẫn cài đặt, sử dụng và cập nhật.

## 1.2.0 — 2026-10-31

- Thêm màn hình reset mật khẩu Microsoft 365: tải sẵn toàn bộ danh sách nhân viên theo thứ tự tên, lọc và chọn nhiều người, xác nhận danh sách và xem kết quả từng người.
- Cho phép sửa mật khẩu tạm và bật/tắt yêu cầu đổi mật khẩu ở lần đăng nhập tiếp theo (mặc định tắt); giữ lại tài khoản chưa reset thành công để kiểm tra.
- Đồng bộ bố cục, checkbox và nút tìm kiếm/xóa lựa chọn giữa hai chức năng; giữ menu công cụ và chuông thông báo trên màn hình hẹp.
- Giữ đúng chức năng đang mở khi tải lại trang; thêm nút Làm lại cạnh menu để xóa lựa chọn và kết quả của màn hình hiện tại, giữ kết nối và lịch sử thông báo.
- Thông báo reset có báo cáo chi tiết từng người, tổng hợp thành công/lỗi và nhật ký Graph đã che mật khẩu; mở lại từ chuông thông báo hoặc nút Xem chi tiết kết quả.
- Mật khẩu mặc định chỉ lưu trong cấu hình cục bộ, không nằm trong mã nguồn hoặc gói cài; bản cài mới yêu cầu nhập mật khẩu trước khi reset.

## 1.1.1 — 2026-10-31

### Chức năng mới

- Thêm **Có gì mới** để xem lịch sử cập nhật, đọc được cả khi offline.

### Cải tiến giao diện

- Đồng bộ font Google Sans Flex, chia đều hai khung Team/người dùng và thu gọn bố cục.
- Làm rõ bộ lọc, checkbox, menu công cụ và các nút thông báo.
- Rút gọn nhãn thành viên; chuyển hướng dẫn vào nút thông tin cạnh tiêu đề.

### Cải tiến tải dữ liệu

- Giảm tải trùng danh sách thành viên khi chọn nhiều kênh.
- Rút gọn ghi chú cập nhật; đọc lại changelog mỗi lần mở Có gì mới.

## 1.1.0 — 2026-10-31

- Thêm gỡ thành viên và đổi quyền Member/Owner tại Team, private channel.
- Tải thành viên hiện có, hiển thị quyền theo từng Team/kênh.
- Chặn gỡ Owner cuối cùng và nâng Guest thành Owner.
- Bổ sung báo cáo kết quả, tiến độ và nhật ký xử lý từng người.
- Cải tiến giao diện chọn người dùng, thông báo và nút xóa lựa chọn.
- Thêm icon ứng dụng, favicon và lịch sử phiên bản trong gói cài đặt.

## 1.0.3 — 2026-10-29

- Cải tiến UX, menu công cụ và vị trí điều khiển kết nối/cập nhật.
- Chuông mở bảng lịch sử thông báo.

## 1.0.2 — 2026-10-26

- Điều chỉnh bố cục chọn Team/kênh, bộ lọc và nút chọn tất cả.
- Rút gọn tên Team/kênh dài, giữ tên đầy đủ trong tooltip; điều chỉnh trạng thái mở cây tóm tắt.

## 1.0.1 — 2026-10-26

- Sửa tương thích Windows PowerShell cho tham số mặc định của trình cập nhật và công cụ đóng gói.
- Bật TLS 1.2 cho bước kiểm tra/tải cập nhật.

## 1.0.0 — 2026-10-26

- Bản đóng gói đầu tiên: giao diện cục bộ quản lý thành viên Team/private channel qua Microsoft Graph.
- Phân công Member/Owner, kiểm tra Team cha và xác nhận trước khi thêm người còn thiếu.
- Tự cập nhật từ GitHub `main`, sao lưu trước cập nhật và cung cấp ZIP cài đặt.

## Cách ghi cho phiên bản tiếp theo

Khi chuẩn bị phát hành, thêm mục phiên bản mới ở trên, ghi ngày và chỉ những thay đổi người dùng cần biết. Có thể chia thành **Chức năng mới**, **Giao diện**, **Sửa lỗi**, **Bảo trì** khi phù hợp. Không sửa/xóa ghi chú phiên bản cũ để thay cho mục mới; không ghi dữ liệu tenant, người dùng hoặc thông tin xác thực vào lịch sử.

Các mục 1.0.0–1.0.3 được tổng hợp từ những commit phát hành trong repository; không bao gồm mọi thay đổi nhỏ của từng commit.
