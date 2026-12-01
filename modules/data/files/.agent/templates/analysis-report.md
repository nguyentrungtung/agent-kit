---
title: {{TITLE}}
status: draft
created: {{DATE}}
queries: analysis/{{SLUG}}/
---
# {{TITLE}}
<!-- Playbook kit-analysis. Every bullet under "## Findings" cites the query that produced its numbers, e.g.
     "- Revenue fell 12% m/m in HN (`analysis/{{SLUG}}/01-revenue-by-month.sql`)". kit-dq cite (run by kit-task verify) refuses a
     finding without a query, a cited query that does not exist, was never run (kit-dq query), or changed after its result was saved.
     Numbers only — never row values or personal data. -->

## Làm rõ với người (Clarifications Q&A)
<!-- Vòng hỏi: .agent/rules/core/questions.md — mỗi vòng questions_per_round câu đóng + đáp án đề xuất.
     Ghi câu hỏi vào đây NGAY KHI HỎI (đừng đợi có đáp án): kit-questions đọc bảng này nên phiên sau biết còn nợ câu nào.
     Vòng sau đánh số tiếp (7, 8, …) và điền cột Vòng; không hỏi lại câu đã có đáp án.
     Không có người trả lời → "ASSUMPTION: <đáp án đề xuất>"; chỉ con người đổi thành "CONFIRMED: <đáp án> (ai, ngày)". -->
| # | Vòng | Câu hỏi (kèm lựa chọn) | Đề xuất | Trả lời | Người trả lời / Ngày |
|---|---|---|---|---|---|
| 1 | 1 | | | | |

## Question
<!-- The business question in the asker's words, who asked, which decision it supports, the period and population. -->

## Definitions
<!-- Every metric and filter used, linked to docs/data/catalog/metrics.md / rules.md (or added there). Grain, time zone, currency. -->

## Hypotheses
<!-- What could explain the answer; each one is either supported or rejected by a finding below. -->

## Findings
- 

## Caveats
<!-- Data quality issues met (kit-dq checks), missing days, sample size, what the data cannot tell. ASSUMPTION: lines wait for a human. -->

## Next steps
