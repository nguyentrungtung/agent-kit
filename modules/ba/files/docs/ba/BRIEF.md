# Project brief
<!-- kit-ba điền. Ngắn gọn, 1–2 trang. Mọi thứ khác dẫn chiếu về đây. -->

## Bối cảnh & vấn đề
## Mục tiêu kinh doanh (đo được)
## Người dùng & stakeholder (Personas & Roles)
## Phạm vi (in scope) / Ngoài phạm vi (out of scope)

## Làm rõ nghiệp vụ (Clarifications Q&A)
<!-- BẮT BUỘC trước khi viết yêu cầu (kit-ba §2). Luật chung: .agent/rules/core/questions.md
     Mỗi vòng questions_per_round câu đóng (a/b/c hoặc con số) + đáp án đề xuất; vòng đầu phủ ít nhất A, B, C.
     NHIỀU VÒNG là bình thường: người nói "hỏi tiếp" / câu trả lời mở ra ẩn số mới → mở vòng kế, ĐÁNH SỐ TIẾP (7, 8, …),
     ghi số vòng vào cột Vòng, KHÔNG hỏi lại câu đã có đáp án. Ghi câu hỏi vào bảng NGAY KHI HỎI, đừng đợi có đáp án —
     kit-questions đọc bảng này nên phiên sau biết còn nợ câu nào.
     Chiều: A Mục tiêu · B Người dùng & quyền · C Phạm vi · D Dữ liệu & quy tắc · E Quy mô & chất lượng · F Bối cảnh & ràng buộc.
     Không có người trả lời → ghi "ASSUMPTION: <đáp án đề xuất>"; chỉ con người đổi thành "CONFIRMED: <đáp án> (ai, ngày)". -->
| # | Vòng | Chiều | Câu hỏi (kèm lựa chọn) | Đề xuất | Trả lời | Người trả lời / Ngày |
|---|---|---|---|---|---|---|
| 1 | 1 | A | | | | |
| 2 | 1 | B | | | | |
| 3 | 1 | C | | | | |

## Giả định & ràng buộc
## Rủi ro chính

## Bàn giao kiến trúc cho SA (Hand-off to Solution Architect)
<!-- Đầu vào để Solution Architect (kit-sa) quyết định HOW, chọn công nghệ và vẽ Sequence Diagram -->
- **Nền tảng Client:** (Web SPA / Mobile App / Web SSR)
- **Tích hợp bên ngoài:** (Google/Apple OAuth, Payment Gateway, Legacy Systems)
- **Khối lượng dự kiến:** (RPS đỉnh, số lượng người dùng đồng thời)
- **3–5 quy tắc/tính toán khó nhất:** (vd. tính giá, xếp lịch, phân bổ, định tuyến phê duyệt — SA thiết kế thuật toán)
- **Câu hỏi kiến trúc mở cho SA:** (Cơ chế Auth: Session vs JWT vs OAuth2 PKCE? Chiến lược lưu trữ DB & Cache?)

## Câu hỏi mở (cần người trả lời)
