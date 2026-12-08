# Kết quả DE10-Lite tám MAC trên kit — 14/11/2026

Trạng thái: **PASS kiểm đúng và đo vật lý** cho bản tám MAC cây cũ và **PASS AUTO vật lý của ứng viên cây mới**: 1.185 job AUTO, thêm 576 job bốn policy và 1.440 job lặp window=2, tất cả C đúng. Cả sáu điều kiện nghiệm thu vật lý ứng viên đều đạt và đã được rà soát độc lập. Ứng viên giảm compute cycles test hỗn hợp **2,06493%** so với AUTO cũ; phần BERT thật chỉ giảm **0,336494%** trên 240 A/V thuộc bốn nhóm câu, và synthetic đóng góp **88,13%** số chu kỳ tiết kiệm. **So sánh toàn câu BERT mới đã PASS 48 lượt đo và 6 warmup**, với AUTO/window=2 giảm trung vị từ 0,691871 s xuống 0,634523 s (**8,29%**) so với một MAC. Bảng/biểu đồ chính dùng ứng viên; kết quả SOF cây cũ được lưu riêng. Chưa thay bản demo một MAC/GUI và chưa kết luận cây nào luôn chọn nhanh nhất.

Báo cáo này bổ sung kết quả trên kit cho nhánh thử nghiệm riêng. [Báo cáo offline đã chốt](D:/DATN_ver3/deliverables/reports/DE10_8MAC_EXPERIMENT_20261113/KET_QUA_8MAC.md) được giữ nguyên theo thời điểm lập báo cáo. Các baseline CPU, GUI, Word, draw.io và binding nguồn/demo không được đổi bởi việc lập báo cáo này. Chiến dịch paired ghi nhận đã nạp lại bản demo một MAC khi kết thúc; xem [proof khôi phục](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_candidate_paired_BERT_20261114_01/restore_one/PROGRAMMING_PROOF.json).

## Cấu hình và nhận dạng

Một PicoRV32 điều khiển kernel tám lane INT8 × INT8, tích lũy INT32. Dense, SpMM và SpGEMM dùng chung tám MAC. Policy 0/1/2/3 lần lượt là Dense/SpMM/SpGEMM/AUTO. Clock lõi 50 MHz; giao tiếp FT245 60 MHz. Bản tám MAC cây cũ dùng [native8_02](D:/DATN_ver3/hardware/de10_lite_ft232h/experiments/parallel_mac_20261113/work/native8_02/de10_lite_ft232h.qpf); ứng viên cây mới dùng [native8_auto_01](D:/DATN_ver3/hardware/de10_lite_ft232h/experiments/parallel_mac_20261113/work/native8_auto_01/de10_lite_ft232h.qpf). Hai image có cùng kernel tám MAC; chỉ `three_mode_load_stats.sv` đổi biểu thức cây ba lá đã đóng băng và chú thích nguồn, giữ guard/fallback.

| Artifact | SHA-256 |
|---|---|
| Kernel tám MAC | `624fa4965436c2197ee72d679de6fb5b826ade7012778fd74584d573847e5044` |
| SOF tám MAC cây cũ (`native8_02`, checksum `0x019CCA9C`) | `3b2ce8bb7c4d5d65c855ae2eb55517e5838ab4773cd33bf9d35dd043ecf67b11` |
| SOF tám MAC ứng viên (`native8_auto_01`, checksum `0x019200BE`) | `a67527fd51403d074a1869c15f5df5fba9b27b6c2d063e09fe5967d536d865da` |
| Selector ứng viên `three_mode_load_stats.sv` | `73aef3c00b51fe553be37da3347835bc9a551f03b2514995b58af246a73542f5` |
| SOF một MAC đóng băng | `701a388fd5b379ee952a07fdf82abd043bd3e9dd87872a8f78519b29d103f68a` |
| Checkpoint BERT | `184c4d04c848df75baa77f5e047fd8bcd8c752aac429f35bec2f0fadc9c115b8` |
| Toàn bộ A/V của câu gốc V60 | `ff0e4a95809b84da0382b3057ac9c33fa7f46c82cff541ad40aa734d27da3a31` |
| Toàn bộ C INT32 tham chiếu | `9ca960ee0a2f6dc96b000e13976d0da415ec517095d493342d951236fcf59ce9` |

V60 ở đây là cấu hình prune 60%; mỗi suy luận có 12 lớp × 12 head = 144 phép A×V, mỗi phép 64×64. Câu được cố định: “this one is definitely one to skip , even for horror movie fanatics .”. Các lần đo cùng checkpoint, câu, A/V, giao thức và clock. Không dùng một A/V nhân 144 để ước lượng toàn câu.

## Kiểm đúng trên kit: replay A/V đã lưu — SOF cây cũ

Các chiến dịch này thực sự truyền A/V qua FT232H, chạy FPGA và kiểm toàn bộ C bằng golden độc lập. Đây là **replay A/V**, chưa phải timer suy luận BERT từ văn bản. Replay wall bao gồm kiểm golden đầy đủ và ghi minh chứng.

| Chiến dịch | Job | C INT32 đã kiểm | C sai | CRC/JobID/status/độ dài | Replay wall (s) | Kết quả |
|---|---:|---:|---:|---|---:|---|
| Smoke: 1 A/V × 4 policy | 4 | 16.384 | 0 | Đạt | 0,017548 | PASS |
| 144 A/V × 4 policy | 576 | 2.359.296 | 0 | Đạt | 1,946800 | PASS |
| 10 vòng × 144 A/V × AUTO | 1.440 | 5.898.240 | 0 | Đạt | 4,765233 | PASS |

Cả ba chiến dịch dùng window=2, không retry, không purge giữa các job. Minh chứng: [smoke](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_20261114_smoke_01/report.json), [bốn policy](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_20261114_four_policy_01/report.json), [stability](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_20261114_stability_01/report.json).

Trong chiến dịch bốn policy, mỗi hàng dưới đây là tổng trên đúng 144 A/V, không phụ thuộc timer replay:

| Policy yêu cầu | Mode thực thi | Kernel cycles | Compute cycles | Kernel tổng (s) | Compute tổng dịch vụ (s) |
|---|---|---:|---:|---:|---:|
| Dense (0) | Dense, 144 job | 10.858.032 | 16.158.960 | 0,217161 | 0,323179 |
| SpMM (1) | SpMM, 144 job | 7.188.392 | 11.748.644 | 0,143768 | 0,234973 |
| SpGEMM (2) | SpGEMM, 144 job | 8.006.717 | 12.349.897 | 0,160134 | 0,246998 |
| AUTO (3) | SpMM, 144 job | 7.188.392 | 11.748.644 | 0,143768 | 0,234973 |

Nguồn: [rows bốn policy](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_20261114_four_policy_01/replay/rows.json). Cả 10 vòng stability đều có 144 job, 0 C sai, 7.188.392 kernel cycles và 11.748.644 compute cycles/vòng; AUTO chọn SpMM cho cả 1.440 job. Đây là 10 lần lặp của cùng 144 A/V, không phải 1.440 ma trận độc lập hay phép thử dài hạn.

## So sánh chính: 1 MAC và 8 MAC ứng viên bằng suy luận BERT thật

**PASS — chiến dịch mới dùng SOF ứng viên `a67527…65da`, checksum `0x019200BE`, project `native8_auto_01`.** Có **48 forward được tính giờ** = 2 image × 4 policy × 2 window × 3 lần; thêm 6 forward warmup `full` sau các lần nạp image, loại khỏi thống kê. Mỗi forward tính 144 A/V mới trong quá trình BERT và đưa C thực nhận từ FPGA trở lại mô hình; không dùng C phần mềm hoặc phát lại A/V đã lưu để ước lượng toàn câu. Phần BERT còn lại chạy trên host; không chạy toàn bộ mô hình trên PicoRV32.

Tất cả 54 forward gồm warmup đều PASS: **31.850.496 C INT32 được kiểm, 0 C sai**, A/V trùng bit và logits float32 trùng bit với tham chiếu (`0ef6e23fd011fdbf`). Các lượt tính giờ dùng kiểm `fast`: protocol/metadata trong timer, kiểm toàn bộ C/A/V/logits sau timer. Kiểm `full` còn tính golden INT64 từng job trong timer và chỉ dùng cho warmup ở chiến dịch này. Không retry. SOF một MAC đã được khôi phục khi kết thúc.

Timer toàn câu bao gồm tokenization, BERT trên host, chuẩn bị INT8, protocol, FT232H và kiểm trong timer. Nạp model/tokenizer, tham chiếu CPU, khởi tạo USB, nạp SOF, warmup, kiểm đầy đủ sau timer và ghi/hash/nén minh chứng nằm ngoài timer. Thứ tự hai image đảo giữa các vòng; thứ tự policy/window xoay theo kế hoạch đã chốt.

Mỗi ô thời gian là **trung vị [min; max]**, đơn vị giây, n=3 cho từng image/policy/window. Tỷ số = trung vị 1 MAC / trung vị 8 MAC ứng viên; >1 nghĩa là ứng viên nhanh hơn trong đúng phạm vi đo.

| Policy | Window | Toàn câu 1 MAC (s) | Toàn câu 8 MAC ứng viên (s) | Tỷ số toàn câu |
|---|---:|---|---|---:|
| Dense | 1 | 1,800374 [1,787992; 1,823022] | 1,120043 [1,118819; 1,126159] | 1,607× |
| Dense | 2 | 1,192335 [1,179744; 1,218611] | 0,715753 [0,680114; 0,731736] | 1,666× |
| SpMM | 1 | 1,151784 [1,144844; 1,161080] | 1,022896 [1,002710; 1,029206] | 1,126× |
| SpMM | 2 | 0,744993 [0,724836; 0,746518] | 0,661053 [0,616004; 0,677574] | 1,127× |
| SpGEMM | 1 | 1,546819 [1,414206; 1,559249] | 1,057764 [1,027929; 1,061029] | 1,462× |
| SpGEMM | 2 | 0,953179 [0,872679; 0,991351] | 0,582653 [0,580677; 0,655792] | 1,636× |
| AUTO | 1 | 1,168925 [1,108248; 1,195540] | 1,020804 [0,999612; 1,023484] | 1,145× |
| AUTO | 2 | 0,691871 [0,682513; 0,718271] | 0,634523 [0,598480; 0,663059] | 1,090× |

Ở AUTO/window=2, trung vị toàn câu giảm **0,691871 → 0,634523 s**, tương đương **8,29%** thời gian, tỷ số **1,090×**. Dense/window=2 giảm **1,192335 → 0,715753 s**, tỷ số **1,666×**. Đây là phép đo cùng chiến dịch của một MAC và tám MAC ứng viên; không phải phần trăm lợi ích riêng của việc đổi cây AUTO cũ sang cây mới.

Tổng bộ đếm FPGA ổn định giữa ba lần lặp và hai window trên cùng image/policy:

| Policy | Kernel 1 MAC (s) | Kernel 8 MAC ứng viên (s) | Tỷ số kernel | Compute 1 MAC (s) | Compute 8 MAC ứng viên (s) | Tỷ số compute |
|---|---:|---:|---:|---:|---:|---:|
| Dense | 0,890830 | 0,217161 | 4,102× | 0,996926 | 0,323179 | 3,085× |
| SpMM | 0,282891 | 0,143768 | 1,968× | 0,374098 | 0,234973 | 1,592× |
| SpGEMM | 0,656481 | 0,160134 | 4,100× | 0,743346 | 0,246998 | 3,010× |
| AUTO | 0,282891 | 0,143768 | 1,968× | 0,374098 | 0,234973 | 1,592× |

Ở window=2, SpGEMM có trung vị wall **0,582653 s**, thấp hơn AUTO **0,634523 s**, trong khi compute của SpMM/AUTO **0,234973 s** thấp hơn SpGEMM **0,246998 s**. AUTO tối ưu mục tiêu **compute dịch vụ từng job**, không bảo đảm tối ưu wall toàn câu hoặc throughput. Các khoảng min–max của SpGEMM và AUTO chồng nhau với n=3; phép đo này chưa xác định nguyên nhân của thứ tự wall quan sát được.

Trên 144 A/V của câu benchmark này, AUTO ứng viên và AUTO tám MAC cũ đều chọn SpMM, nên counter bằng nhau cho từng đầu vào. Các timer wall giữa hai chiến dịch cũ/mới chịu biến động host/USB; không lấy chênh lệch wall giữa hai chiến dịch để quy thành tác động của cây mới. Các số mới ở trên là so sánh chính; không chọn số cũ có tỷ số tốt hơn.

**Không cộng kernel + compute + USB + CPU.** Kernel nằm trong compute; prep/compute của các job có thể chồng giữa hai ngữ cảnh. Tổng compute là tổng thời gian dịch vụ từng job, không phải một đoạn wall độc lập. Các API send/read có thời gian chờ FPGA, không phải phép đo riêng thời gian truyền vật lý USB. Tăng tốc toàn câu phải đọc từ timer forward, không suy từ tỷ số kernel.

Nguồn: [PRECOMMIT ứng viên](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_candidate_paired_BERT_20261114_01/PRECOMMIT.json), [báo cáo kiểm đúng](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_candidate_paired_BERT_20261114_01/report.json), [48 lượt đo](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_candidate_paired_BERT_20261114_01/runs.json), [6 warmup](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_candidate_paired_BERT_20261114_01/warmups.json), [summary đầy đủ](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_candidate_paired_BERT_20261114_01/summary.json), [proof khôi phục một MAC](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_candidate_paired_BERT_20261114_01/restore_one/PROGRAMMING_PROOF.json).

[Rà soát byte độc lập chiến dịch BERT ứng viên](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_candidate_paired_audit_20261114_01/paired_audit.json) **PASS**: 7.776 job gồm warmup, 31.850.496 C đúng, mọi A/V/CRC/JobID/status/độ dài/counter đạt; tái tính đủ tám phép so sánh và xác minh proof khôi phục một MAC. Audit binding **324 tệp hiện tại**; SHA-256 audit `b27a36aeb4b03811e48131bcddbbdc49e827ffb7e457f27826382dee7203a62f`. Reviewer không mở USB/nạp FPGA hoặc chạy lại BERT; đối chiếu logits với float32 đã lưu. Hash sau chạy ràng buộc byte đã kiểm toán, không tạo xác thực bất biến tại thời điểm thu dữ liệu.

Biểu đồ toàn câu ở window=2: cột là trung vị, thanh sai số là min–max quan sát từ n=3, không phải khoảng tin cậy. Không có điểm ngoại suy.

![Thời gian BERT thật 1 MAC và 8 MAC ứng viên, window=2](D:/DATN_ver3/deliverables/reports/DE10_8MAC_BOARD_20261114/paired_BERT_candidate_wall_window2.png)

Biểu đồ counter tách kernel và compute sang hai ô; không cộng chiều cao các cột hoặc cộng với thời gian USB.

![Counter kernel và compute 1 MAC và 8 MAC ứng viên](D:/DATN_ver3/deliverables/reports/DE10_8MAC_BOARD_20261114/paired_BERT_candidate_FPGA_counters.png)

Bản vector để xuất báo cáo: [wall SVG ứng viên](D:/DATN_ver3/deliverables/reports/DE10_8MAC_BOARD_20261114/paired_BERT_candidate_wall_window2.svg), [counter SVG ứng viên](D:/DATN_ver3/deliverables/reports/DE10_8MAC_BOARD_20261114/paired_BERT_candidate_FPGA_counters.svg). [CSV số liệu ứng viên](D:/DATN_ver3/deliverables/reports/DE10_8MAC_BOARD_20261114/paired_BERT_candidate_plot_data.csv), [mã tái tạo](D:/DATN_ver3/deliverables/reports/DE10_8MAC_BOARD_20261114/make_plots_candidate.py) và [PLOTS_CANDIDATE.json](D:/DATN_ver3/deliverables/reports/DE10_8MAC_BOARD_20261114/PLOTS_CANDIDATE.json) binding SHA-256 `8ee8fde5cd4bc9b49dc591948f0c680bf861783c01bc61da91fa064f146c8d58` của summary mới.

Chiến dịch SOF cây cũ được giữ riêng tại [bảng/biểu đồ lưu trữ SOF cũ](D:/DATN_ver3/deliverables/reports/DE10_8MAC_BOARD_20261114/PAIRED_BERT_OLD_SOF.md); các hình `paired_BERT_wall_window2.*`, `paired_BERT_FPGA_counters.*`, CSV cũ, `make_plots.py` và `PLOTS.json` giữ nguyên byte. Hai chiến dịch có nhận dạng và minh chứng riêng.

## Tài nguyên và timing

| Chỉ tiêu toàn thiết kế | Một MAC đóng băng | Tám MAC cây cũ native8_02 | Tám MAC ứng viên native8_auto_01 |
|---|---:|---:|---:|
| LE | 21.719 | 35.534 | 34.826 |
| Thanh ghi | 10.581 | 17.149 | 16.682 |
| M9K | 123 | 119 | 119 |
| Bit bộ nhớ khối | 834.208 | 801.440 | 801.440 |
| Phần tử nhân 9 bit | 34 | 20 | 20 |
| PLL | 1 | 1 | 1 |

Bản tám MAC cây cũ dùng thêm khoảng 63,6% LE và 62,1% thanh ghi so với một MAC; ứng viên tương ứng thêm khoảng 60,3% LE và 57,7% thanh ghi. So với tám MAC cây cũ, ứng viên giảm 708 LE và 467 thanh ghi. Đây là phép so chức năng/hiệu năng ở cùng clock; **không phải cùng diện tích hay cùng ngân sách tài nguyên**. Số phần tử nhân 9 bit trong bảng là toàn thiết kế; kernel có tám MAC AV. Chênh lệch M9K và multiplier còn chịu ảnh hưởng của reader và logic địa chỉ.

STA sau route của tám MAC cây cũ, slack nhỏ nhất theo loại kiểm tra và corner, đơn vị ns:

| Corner | Setup | Hold | Recovery | Removal | Min pulse |
|---|---:|---:|---:|---:|---:|
| Slow 1200mV 85°C | +0,270 | +0,322 | +12,739 | +0,971 | +8,019 |
| Slow 1200mV 0°C | +0,580 | +0,288 | +12,977 | +0,890 | +8,028 |
| Fast 1200mV 0°C | +2,864 | +0,139 | +14,659 | +0,425 | +7,858 |

Các ràng buộc giữ lõi 50 MHz và FT245 60 MHz; không suy slack thành tần số mới. Minh chứng: [Fitter native8_02](D:/DATN_ver3/hardware/de10_lite_ft232h/experiments/parallel_mac_20261113/work/native8_02/output_files/de10_lite_ft232h.fit.rpt), [rà soát STA/Fitter](D:/DATN_ver3/output/verification/parallel_mac_20261113/review/review_v2/NATIVE_REVIEW_V2.json), [binding/tài nguyên cả hai image](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_20261114_paired_BERT_01/PRECOMMIT.json). Cảnh báo công cụ và phạm vi kiểm STA được giữ trong báo cáo rà soát; không tuyên bố mọi cảnh báo đã biến mất.

## AUTO: đo dữ liệu theo nhóm và ứng viên hiệu chỉnh

Cây chọn mode của một MAC được giữ nguyên trong SOF tám MAC cây cũ. Trên đúng 144 A/V của câu V60 gốc, AUTO chọn SpMM 144/144 và SpMM nhanh nhất 144/144 theo cả kernel cycles lẫn compute cycles; regret bằng 0, không có tie. Tổng AUTO bằng forced SpMM: 7.188.392 kernel cycles và 11.748.644 compute cycles. Ứng viên cũng chọn SpMM cho cả 144 A/V này và đã tái kiểm trên kit. Đây là mô tả từ chi phí đã đo trên kit, **không phải bảo đảm chọn nhanh nhất cho mọi A/V**.

[Phân tích AUTO144](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_auto_original144_20261114_01/report.json) là hậu xử lý offline của các counter vật lý trong chiến dịch bốn policy; trường `physical_FPGA_executed=false` ở tệp phân tích thể hiện lần hậu xử lý không mở USB, không phủ nhận nguồn chi phí vật lý. [144 mẫu ghép](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_auto_original144_20261114_01/paired_samples.json) giữ đối chiếu từng A/V. Dữ liệu này không đủ điều kiện train/validation/test theo nhóm câu để fit cây mới.

Đợt dữ liệu theo [PRECOMMIT AUTO](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_auto_plan_20261114_01/PRECOMMIT.json), SHA-256 `280ef39fd964492308b3bb86f56707c57756ca60185b69a865b8390c6de33c61`, đã **PASS trên kit**: 1.185 A/V × 4 policy = 4.740 job, 19.415.040 C đúng, 0 C sai, CRC/JobID/status/độ dài đều đạt. SOF là bản tám MAC cây cũ có hash `3b2ce8…67b11`; chạy sequential/window=1, không retry, không purge giữa job. Replay wall 28,415329 s gồm golden và ghi minh chứng, không phải thời gian toàn câu. Xem [báo cáo vật lý](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_auto_dataset_20261114_01/replay/report.json) và [rows từng job](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_auto_dataset_20261114_01/replay/rows.json).

Bộ dữ liệu có 960 A/V lấy từ 16 nhóm câu BERT và 225 ca synthetic; chia train/validation/test lần lượt 555/315/315. Mọi head/mức V của cùng câu ở cùng split; RAW lặp không đi qua split. Đây là cách giữ riêng nhóm kiểm định cho chi phí tám MAC, **không phải một corpus mới chưa từng xuất hiện trong nghiên cứu một MAC**: danh sách câu và split được lấy từ dữ liệu lưu trước đó.

Mục tiêu chính là tổng **compute cycles = prep + kernel + CPU control** của mode được chọn; kernel báo riêng. Oracle lấy mode có compute cycles nhỏ nhất trong ba mode ép của từng A/V. Fastest hit nghĩa là chọn một mode đạt chi phí nhỏ nhất; regret là chi phí mode chọn trừ oracle. AUTO cây cũ thực đo khớp chi phí mode ép mà nó chọn cho cả 1.185 mẫu (chênh lệch tổng và từng mẫu bằng 0).

Ứng viên được fit trên train trong lưới depth={2,3}, min_leaf={16,32}, tối thiểu hai nhóm ở mỗi nhánh; validation chọn theo tổng regret, ưu tiên cây đơn giản khi hòa. Cây thắng đã đóng băng trước khi chấm test: depth=2, min_leaf=16, **3 lá**: `NA ≤ 1455` thì `NV ≤ 205 ? SpGEMM : SpMM`; `NA > 1455` thì Dense. `NA`/`NV` lần lượt là NNZ của A/V. [Artifact cây đóng băng](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_auto_candidate_20261114_01/CANDIDATE_FROZEN_BEFORE_TEST.json) có SHA-256 `9433a2411fa87b9bf2e26ad172aa66275551a9b927cf295fcfd72973cfd3a033`.

Các số dưới đây đã được **xác nhận bằng AUTO chạy SOF ứng viên trên kit**, so với AUTO thực chạy SOF cây cũ trên cùng A/V. Counter compute thực của ứng viên trùng đúng chi phí mode ép đã dự báo cho từng mẫu và cả chín subset; không phát hiện chênh lệch overhead selector trong counter được trả về. Oracle/fastest hit vẫn lấy từ ba mode ép của SOF cây cũ, đã được đối chiếu metadata/counter tương ứng:

| Phạm vi | n A/V | Fastest hit: cây cũ → ứng viên | AUTO compute cycles thực: cây cũ → ứng viên | Giảm compute |
|---|---:|---|---|---:|
| Validation, tất cả | 315 | 276 → 295 | 25.240.157 → 24.814.848 | 1,6850% |
| Test, tất cả | 315 | 267 → 299 | 24.825.097 → 24.312.476 | 2,0649% |
| Test, BERT thật | 240 | 216 → 227 | 18.087.382 → 18.026.519 | 0,3365% |
| Test, synthetic | 75 | 51 → 72 | 6.737.715 → 6.285.957 | 6,7049% |

Trên test hỗn hợp, regret giảm 552.169 → 39.548 cycles; regret tương đối lớn nhất giảm 84,6696% → 5,7276%. Có 0 A/V test bị chậm hơn, nhưng **3 A/V validation bị chậm hơn**, gồm một A/V BERT thật. Synthetic đóng góp **88,13%** tổng 512.621 cycles tiết kiệm ở test; phần BERT thật chỉ tiết kiệm 60.863 cycles = 1,21726 ms tổng dịch vụ ở 50 MHz. 240 A/V BERT thật test thuộc **bốn nhóm câu**, không phải 240 câu độc lập. Không diễn giải 2,0649% thành mức cải thiện chung của BERT hay thời gian văn bản→kết quả.

[Báo cáo fit](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_auto_candidate_20261114_01/report.json) và [rà soát hậu fit độc lập](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_auto_review_20261114_01/POST_FIT_REVIEW.json) đều xác nhận đạt sáu điều kiện kỹ thuật đã chốt: validation giảm regret ≥5% và selected cycles ≥1%; test giảm selected cycles ≥1%, không tăng regret tổng/relative max; tổng chi phí test BERT thật không tăng. Rà soát đã giải mã độc lập đủ 4.740 cặp request/response, đối chiếu mọi C, CRC và counter; dựng lại bốn cây train, chọn validation và các metric khớp hoàn toàn, không chỉnh cây theo test.

Đợt fit ban đầu đạt **predictive engineering acceptance**; đợt AUTO ứng viên sau đó xác nhận **physical engineering acceptance** cho cùng cây đóng băng và tập A/V. Hai bước này chưa chứng minh ý nghĩa thống kê, tổng quát hóa sang corpus độc lập hoặc triển khai thay bản demo/GUI. Hash, thứ tự mã và timestamp filesystem hỗ trợ việc đóng băng trước chấm test; chưa có timestamp bất biến từ bên ngoài.

**PASS — AUTO trên SOF ứng viên.** [Báo cáo vật lý](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_auto_candidate_physical_20261114_01/report.json) ghi nhận 1.185 AUTO job, **4.853.760 C INT32 đúng**, 0 C sai, mọi CRC/JobID/status/độ dài đạt; window=1, không retry/purge trong job, replay wall 6,790122 s gồm golden và ghi minh chứng. [So sánh counter thực](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_auto_candidate_physical_20261114_01/comparison.json) xác nhận cả sáu điều kiện nghiệm thu vật lý đạt: validation giảm regret ≥5% và compute ≥1%; test giảm compute ≥1%, không tăng regret tổng/relative max; tổng compute test BERT thật không tăng. Không chỉnh ngưỡng sau test. [Rà soát vật lý độc lập](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_auto_review_20261114_01/PHYSICAL_REVIEW.json) đã giải mã request/response, kiểm RAW/INT64 C/CRC/metadata/counter, binding SOF/checksum và tái tạo các metric; reviewer không mở USB hoặc sửa nguồn.

Ứng viên cũng PASS hai chiến dịch replay window=2 trên 144 A/V gốc:

| Chiến dịch ứng viên | Job | C INT32 đúng | C sai | CRC/JobID/status/độ dài | Replay wall (s) |
|---|---:|---:|---:|---|---:|
| 144 A/V × 4 policy | 576 | 2.359.296 | 0 | Đạt | 1,753347 |
| 10 vòng × 144 A/V × AUTO | 1.440 | 5.898.240 | 0 | Đạt | 4,622586 |

Nguồn: [bốn policy ứng viên](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_candidate_four_policy_20261114_01/report.json), [stability ứng viên](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_candidate_stability_20261114_01/report.json), [rà soát window=2](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_auto_review_20261114_01/WINDOW2_REVIEW.json). Mọi metadata/counter khớp mode ép tương ứng; AUTO vẫn chọn SpMM trên cả 144 A/V gốc. Không retry hoặc purge trong job. Cả ba chiến dịch ứng viên đều có proof khôi phục SOF một MAC khi kết thúc; việc nạp ứng viên chỉ thuộc thử nghiệm riêng, không đổi GUI hay image demo đã chọn. Đây vẫn là thử hữu hạn một nhóm câu gốc; 10 vòng không bổ sung nhóm câu độc lập.

[Kiểm định offline/native](D:/DATN_ver3/hardware/de10_lite_ft232h/experiments/parallel_mac_20261113/auto_candidate_20261114/CANDIDATE_VALIDATION.json) xác nhận 15 ca biên selector, 49.152 C ở tích hợp RAW và 143.360 C ở full-link digital đều PASS; native fit/STA đạt ba corner. Slack nhỏ nhất của ứng viên, đơn vị ns:

| Corner | Setup | Hold | Recovery | Removal | Min pulse |
|---|---:|---:|---:|---:|---:|
| Slow 1200mV 85°C | +0,380 | +0,266 | +13,335 | +0,967 | +8,015 |
| Slow 1200mV 0°C | +0,759 | +0,262 | +13,555 | +0,861 | +8,027 |
| Fast 1200mV 0°C | +2,863 | +0,105 | +14,961 | +0,416 | +7,858 |

Image ứng viên có kernel SHA-256 trùng bản tám MAC cũ; chỉ cây ba lá trong `three_mode_load_stats.sv` thay đổi. Việc quy image trên kit dựa trên native programmer success/checksum và hash SOF; chưa thực hiện configuration readback. Các bảng/biểu đồ toàn câu chính dùng chiến dịch ứng viên mới; bảng cũ nằm trong tệp lưu trữ riêng. Kết quả replay ứng viên không phải thời gian suy luận toàn câu.

## Rà soát độc lập và đóng băng minh chứng

[INDEPENDENT_AUDIT_FREEZE.json](D:/DATN_ver3/output/verification/parallel_mac_20261113/board_audit_20261114_01/INDEPENDENT_AUDIT_FREEZE.json) ghi nhận **14.536 job vật lý đã lưu và 59.539.456 C đúng**, 0 C sai; ràng buộc SHA-256 của 333 artifact. Tổng này gồm smoke, bốn policy, stability, 48 forward tính giờ + 6 warmup và 4.740 job dữ liệu AUTO; đây là tổng kiểm toán các chiến dịch đã nêu, không phải các lượt chạy bổ sung. Rà soát không mở USB, không nạp FPGA, không sửa nguồn hay artifact đã binding.

Freeze chốt **byte hiện tại sau chiến dịch**, không tạo ra hash response có từ trước lần chạy. Việc quy đúng image vật lý dựa trên proof của native programmer; không có FPGA configuration readback trong kiểm toán này. Suy luận BERT thật vẫn chỉ so một câu/checkpoint cố định; replay giữ phạm vi timer riêng. Freeze 333 artifact này thuộc các chiến dịch cây cũ, **không bao gồm ứng viên**. Minh chứng ứng viên được binding riêng trong `PHYSICAL_REVIEW.json` và `WINDOW2_REVIEW.json`: tổng **3.201 job, 13.111.296 C đúng**, 0 C sai, cộng thêm ngoài tổng cũ; không sửa freeze cũ để đưa vào các phép đo mới.

Rà soát BERT ứng viên mới ở liên kết phía trên bổ sung **7.776 job, 31.850.496 C đúng**. Cộng đúng chín chiến dịch vật lý độc lập về lượt chạy đã lưu: **25.513 job và 104.501.248 C đúng, 0 C sai**. Tổng này gồm các workload lặp và warmup; không phải số A/V hoặc câu duy nhất. Không cộng lại các lượt hậu xử lý/rà soát vào số job vật lý.

[Guard tham chiếu cuối](D:/DATN_ver3/output/verification/parallel_mac_20261113/REFERENCE_AT_FINAL_20261114.json) **PASS 560 artifact**: binding nguồn, SOF một MAC và các manifest baseline CPU được giữ nguyên; guard không mở USB hoặc nạp FPGA.

## Chạy thử bản tám MAC đã chọn

Bản `native8_auto_01` được chọn làm **image ưu tiên của nhánh thử nghiệm tám MAC**, theo binding `APPROVED_EXPERIMENTAL_8MAC_AUTO_AFTER_PHYSICAL_VALIDATION`. Bản demo một MAC, GUI, release pointer và SOF tám MAC cây cũ được giữ riêng. Các hash nguồn/binding phần mềm:

| Artifact | SHA-256 |
|---|---|
| [APPROVED_8MAC_AUTO.json](D:/DATN_ver3/hardware/de10_lite_ft232h/experiments/parallel_mac_20261113/board/APPROVED_8MAC_AUTO.json) | `bddf870a4d86593bab86b0e4ca3a08f5501c06c79bb3084a64854d131367ae7e` |
| [approved_8mac.py](D:/DATN_ver3/hardware/de10_lite_ft232h/experiments/parallel_mac_20261113/board/approved_8mac.py) | `a2d923f245f38d903a93f9c95d143b9a874f51e8171b024dd2897e065fd8d0be` |
| [CHAY_THU_8MAC_DA_CHOT.md](D:/DATN_ver3/hardware/de10_lite_ft232h/experiments/parallel_mac_20261113/board/CHAY_THU_8MAC_DA_CHOT.md) | `58df815b8add5d6ca5596e3d41322cc01c90c39c559078d00bd2189a8bd83107` |

Từ `D:\DATN_ver3`, kiểm tệp và binding trước khi chạy:

```powershell
.\.venv\Scripts\python.exe hardware\de10_lite_ft232h\experiments\parallel_mac_20261113\board\approved_8mac.py check
```

Đã chạy lại lệnh `check`: **PASS**, không mở USB hoặc nạp FPGA; [kết quả check](D:/DATN_ver3/deliverables/reports/DE10_8MAC_BOARD_20261114/APPROVED_READ_ONLY_CHECK.json). Khi cần chạy kit, lệnh `run` yêu cầu campaign và thư mục output mới; ví dụ:

```powershell
.\.venv\Scripts\python.exe hardware\de10_lite_ft232h\experiments\parallel_mac_20261113\board\approved_8mac.py run --campaign smoke --window 2 --output output\verification\parallel_mac_20261113\thu_8mac_smoke_moi
```

`--campaign four-policy` chạy 576 job; `--campaign stability` chạy 1.440 job AUTO. Bộ chạy kiểm C INT64, CRC/metadata và image/checksum; sau campaign thành công khôi phục SOF một MAC. Lập báo cáo và lệnh check trên không chạy thêm campaign vật lý. Hướng dẫn được binding trong bảng có chi tiết đo BERT mới qua `auto_candidate_20261114/compare_candidate.py`.

## Phạm vi kết luận

- Kiểm đúng vật lý và 10 vòng lặp đã đạt trong tập thử nêu trên. Kiểm thử hữu hạn không chứng minh đúng vét cạn, ổn định dài hạn hoặc qua mọi board/nhiệt độ/host.
- Đo toàn câu chỉ có **một câu benchmark** với ba lần lặp/mỗi cấu hình. Khoảng min–max thể hiện biến động host/USB; chưa có khoảng tin cậy hay đánh giá nhiều câu. Không suy ra tăng tốc 8×, một tỷ số chung cho cả ba mode, hoặc cải thiện độ chính xác mô hình.
- Tám MAC còn thay reader/logic điều khiển so với bản một MAC đóng băng; kết quả là hiệu năng của hai hệ thống được binding, không tách riêng tác động số MAC. Chưa đo công suất, năng lượng hay hiệu năng trên mỗi LE.
- Các bảng replay, tổng chu kỳ dịch vụ và toàn câu có phạm vi khác nhau. Không dùng replay wall làm thời gian văn bản→kết quả và không cộng các đại lượng chồng lấp.
- AUTO ứng viên đã đạt kiểm đúng và nghiệm thu vật lý trong phạm vi replay đã nêu; lợi ích test chủ yếu từ synthetic và mức giảm BERT thật chỉ 0,336494% trên bốn nhóm câu. Không bảo đảm tối ưu mọi A/V. Ngoài miền số của selector, fallback SpMM không mang cam kết nhanh nhất. So sánh toàn câu chính thuộc ứng viên đã PASS; toàn bộ benchmark vẫn chỉ có một câu/checkpoint và n=3 mỗi cấu hình. Số cũ được lưu riêng theo SOF cũ.

Bản máy đọc và SHA-256 của các nguồn đã dùng: [BOARD_RESULTS.json](D:/DATN_ver3/deliverables/reports/DE10_8MAC_BOARD_20261114/BOARD_RESULTS.json).
