# Teams Channel Manager

Công cụ Windows quản lý thành viên Team/private channel và reset mật khẩu Microsoft 365. Chạy cục bộ tại `http://127.0.0.1:8765`, kết nối Microsoft Graph bằng tài khoản của bạn.

## Cài đặt và mở ứng dụng

1. Tải ZIP tại [Releases](https://github.com/huynhnguyenday/tool-MS365/releases), giải nén vào thư mục cố định.
2. Nhấp đúp `Setup.cmd`: kiểm tra đủ file và tự cài `Microsoft.Graph.Authentication` cho tài khoản Windows hiện tại nếu chưa có (cần Internet).
3. Setup tạo hoặc sửa icon **Teams Channel Manager** trên Desktop. Từ lần sau, nhấp đúp icon đó để kiểm tra cập nhật và mở tool.

Chạy lại `Setup.cmd` để sửa shortcut tiêu chuẩn nếu bị lỗi hoặc sau khi chuyển thư mục ứng dụng; shortcut đã đổi tên được giữ nguyên. Hỗ trợ Desktop đồng bộ OneDrive. Giữ cửa sổ PowerShell trong khi dùng, nhấn `Ctrl+C` để dừng. Hỗ trợ Windows PowerShell 5.1 và PowerShell 7.

Đổi cổng: `powershell.exe -ExecutionPolicy Bypass -File .\app\Start-PrivateChannelMembersUI.ps1 -Port 8766`. Launcher `Open-PrivateChannelMembersUI.cmd` được giữ để shortcut cũ tiếp tục hoạt động.

## Sử dụng

- **Thêm thành viên:** chọn quyền Member/Owner một lần tại mỗi Team cha; tất cả người được thêm vào các channel con đã chọn dùng cùng quyền.
- **Thành viên:** kết nối Microsoft 365 → chọn Team/kênh → chọn thao tác và người dùng → kiểm tra tóm tắt → xác nhận.
- **Không chọn private channel:** thao tác tại cấp Team. **Có chọn kênh:** chỉ thao tác trên kênh; khi thêm người chưa thuộc Team cha, ứng dụng hỏi trước khi thêm họ vào Team với quyền Member.
- **Đổi quyền/gỡ:** chọn từ thành viên hiện có; chặn gỡ/hạ quyền Owner cuối cùng và nâng Guest thành Owner. Gỡ khỏi Team ảnh hưởng quyền truy cập Team và các kênh thuộc Team.
- **Reset mật khẩu:** mở từ menu, chọn tối đa 100 người, nhập mật khẩu và xác nhận. Yêu cầu đổi mật khẩu lần đăng nhập sau mặc định tắt. Quyền reset phụ thuộc vai trò quản trị và chính sách tenant.
- **Tìm kiếm:** nhập đoạn tên/email bất kỳ, không cần đúng chữ hoa, dấu tiếng Việt hay dấu câu. Tìm người để thêm thành viên cần ít nhất 2 chữ/số; danh bạ lớn có thể mất thêm thời gian tải.
- **Kết quả:** xem báo cáo từng người hoặc mở lại từ chuông thông báo. **Làm lại** xóa lựa chọn/kết quả của chức năng hiện tại, giữ kết nối và lịch sử.

## Quyền Microsoft Graph

Quản trị viên cần chấp thuận các quyền delegated:

- Đọc: `Team.ReadBasic.All`, `Channel.ReadBasic.All`, `User.ReadBasic.All`.
- Thành viên: `ChannelMember.Read.All`, `ChannelMember.ReadWrite.All`, `TeamMember.Read.All`, `TeamMember.ReadWriteNonOwnerRole.All`, `TeamMember.ReadWrite.All`.
- Reset mật khẩu: `User-PasswordProfile.ReadWrite.All`, kèm vai trò quản trị phù hợp.

## Cập nhật

Nếu API GitHub bị giới hạn lượt gọi, trình cập nhật tự kiểm tra commit qua giao thức Git công khai, không cần cài Git hay nhập token. Mỗi lần mở shortcut hoặc launcher, ứng dụng kiểm tra commit mới nhất trên GitHub `main` và tự cập nhật, kể cả khi số phiên bản không đổi. Lần đầu sau khi nâng cấp sẽ đồng bộ một lần để ghi nhận commit đã cài. Nếu mất mạng, ứng dụng báo lỗi và mở bản hiện có. Nếu cổng đang được sử dụng, launcher tự dừng tiến trình giữ cổng, chờ giải phóng cổng rồi cập nhật và mở lại ứng dụng. Việc mở lại sẽ ngắt phiên đang chạy trên cổng đó. Có thể kiểm tra thủ công qua **Phiên bản** trong menu → kiểm tra → xác nhận. Chương trình tải từ GitHub `main`, sao lưu vào `.update-backup/` và khởi động lại. Xem [lịch sử thay đổi](CHANGELOG.md).

Thủ công: `powershell.exe -File .\Update-TeamsChannelManager.ps1 -CheckOnly`; thay `-CheckOnly` bằng `-Apply -Restart` để cài. CSV và `.local/` không bị ghi đè. Khi chuyển cấu trúc, file chương trình cũ được sao lưu rồi dọn; icon gốc được giữ cho shortcut cũ.

## Cấu trúc

```text
app/           Server và giao diện, icon, font trong web/
scripts/       Tạo shortcut và công cụ CSV truyền thống
Setup.cmd      Tự tạo/sửa shortcut trên Desktop
Update-*.ps1   Kiểm tra và cài cập nhật
```

`VERSION`, manifest, tài liệu và CSV mẫu nằm ở gốc. GitHub/ZIP chỉ chứa bộ chạy và tài liệu/giấy phép cần thiết. Tests, công cụ bảo trì và ảnh nguồn giữ trong `.dev/` trên máy phát triển, không đưa vào Git/ZIP.

Luồng CSV: `scripts/Add-PrivateChannelMembers.ps1`; xem tham số bằng `Get-Help .\scripts\Add-PrivateChannelMembers.ps1 -Full`. `bulk-channel-members.csv` là mẫu email, không phải file gán Team/kênh đầy đủ.

## Dữ liệu

Chức năng **Tạo dự án** có tùy chọn **Sao chép thư mục cấp đầu tiên** (mặc định bật): tạo folder cha rỗng cùng tên trong từng channel được chọn, kể cả kênh chung mặc định. Không sao chép folder con, file hoặc quyền riêng của folder mẫu. Bỏ chọn nếu chỉ muốn tạo Team và channel.

Sau khi cập nhật, đóng cửa sổ server PowerShell cũ, mở lại ứng dụng và kết nối lại Microsoft 365 để chấp thuận quyền `Files.ReadWrite.All`. Ứng dụng đọc danh sách folder mẫu trước khi tạo Team; nếu không đọc được, quy trình dừng trước khi tạo. Kho tệp của channel mới có thể cần thời gian khởi tạo; ứng dụng chờ và thử lại, sau đó ghi kết quả từng folder vào báo cáo. Folder trùng tên sẽ báo lỗi, không tự đổi tên hoặc ghi đè.

Server chỉ lắng nghe `127.0.0.1`. Không chia sẻ token, mật khẩu, CSV thật, báo cáo hoặc `.local/`. Bản cài mới không có mật khẩu mặc định; cấu hình riêng chỉ lưu tại `.local/password-reset.json`, không tự lưu mật khẩu đã dùng. Font chữ có thể tải từ Google Fonts; icon Font Awesome đi kèm giấy phép trong `app/web/FONT-AWESOME-LICENSE.txt`.

## Tạo dự án Team theo mẫu

Mở **Tạo dự án** trong menu, chọn Team mẫu và các kênh cần sao chép. Chọn người dùng với quyền Member/Owner, nhập tên, mô tả tiếng Việt và chọn ít nhất một Owner trước khi xác nhận.

Ứng dụng tạo Team riêng tư mới, giữ tên, loại và mô tả của các kênh được chọn. Kênh mặc định luôn được tạo. Không sao chép thành viên của Team mẫu. Guest không được làm Owner hoặc tham gia shared channel. Quyền và chính sách Microsoft 365 vẫn áp dụng.

Cây **Kết quả** xem trước cấu trúc; chuyển sang **Quy trình** để xem tiến độ và các nhánh đã tạo. Báo cáo giữ lỗi từng bước và cấu trúc đã tạo. Sau khi tải lại trang, dùng **Tiếp tục theo dõi** trong cùng phiên server. Không tự gửi lại yêu cầu tạo khi mất kết nối; nếu server đã khởi động lại, kiểm tra Teams trước khi tạo lại để tránh trùng.

Kết nối lại Microsoft 365 để chấp thuận các quyền tạo Team/kênh và đọc người dùng: `Team.Create`, `Channel.Create`, `User.Read.All`, cùng các quyền quản lý thành viên hiện có.
