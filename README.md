# Mã nguồn và sản phẩm đồ án DE10-Lite 8 MAC

Nhóm sinh viên: Mai Văn Hải, Nguyễn Duyên Huy

Bản demo: SoC PicoRV32 với bộ tăng tốc Attention×V tám MAC, ba chế độ Dense, SpMM và SpGEMM, bộ chọn AUTO ba lá và giao tiếp FT232H. Clock lõi 50 MHz, FT245 60 MHz.

| Thư mục | Nội dung |
| --- | --- |
| 01_Quartus_8MAC | Project Quartus của bản đã thử trên kit. Mở de10_lite_ft232h.qpf để xem thiết kế. |
| 02_Firmware | Bản liệt kê firmware điều khiển CFG/RUN/STAT. Hình ảnh ROM dùng để tổng hợp nằm ở 01_Quartus_8MAC/firmware_integrated.hex. |
| 03_Ma_nguon_Host | Mã GUI, xử lý kết quả FPGA và tiếp tục suy luận BERT, giao thức, truyền nhận FT232H và các phần xử lý Host của bản demo. |
| 04_San_pham | SOF đã thử trên DE10-Lite và thông tin định danh bản nạp. |
| 05_Minh_chung | Kết quả kiểm chứng trên kit, tài nguyên, định thời và ảnh GUI. |

## Phần nhóm triển khai

- Tích hợp SoC, firmware điều khiển và bộ tăng tốc dùng chung tám MAC INT8 với tích lũy INT32.
- Tổ chức bộ nhớ và đường tính toán, định dạng dữ liệu Dense/CSR/CSC, chọn chế độ AUTO, ghi và trả kết quả.
- Tích hợp luồng PC–FT232H–FPGA, kiểm tra giao thức và đối chiếu kết quả, xây dựng phần mềm máy chủ và GUI trình diễn.

## Thành phần kế thừa

Lõi PicoRV32 của Claire Xenia Wolf / YosysHQ đi kèm project để Quartus có đủ nguồn. Thông báo bản quyền và giấy phép nằm trong picorv32.sv. Nguồn: https://github.com/YosysHQ/picorv32. BERT-Base là mô hình nền, chạy bằng Python, PyTorch và Hugging Face Transformers trên máy chủ. Thiết kế FPGA dùng primitive MAX 10 của Quartus.

## Xem và chạy

Project Quartus dùng bản 18.1, chip 10M50DAF484. SOF trong 04_San_pham đã nạp thử, checksum Quartus 019200BE. Mở 05_Minh_chung để xem kết quả của đúng bản này.

Thư mục 03_Ma_nguon_Host phục vụ đọc và rà mã. Để chạy toàn bộ GUI trên máy khác, dùng bộ demo bàn giao riêng, có checkpoint, môi trường Python cần cài và các phụ thuộc mà bộ chạy kiểm tra. Bộ demo được cung cấp riêng khi cần thực hành trên kit.

Quyển PDF và báo cáo kiểm tra liêm chính học thuật là các tệp nộp riêng.
