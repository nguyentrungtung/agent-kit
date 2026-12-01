---
title: Data architecture
status: draft
owner:
updated:
---
# Data architecture
<!-- Owned by the data engineer (kit-data). Living document. Decisions → docs/adr/. -->

## Làm rõ với người (Clarifications Q&A)
<!-- Vòng hỏi: .agent/rules/core/questions.md — mỗi vòng questions_per_round câu đóng + đáp án đề xuất.
     Ghi câu hỏi vào đây NGAY KHI HỎI (đừng đợi có đáp án): kit-questions đọc bảng này nên phiên sau biết còn nợ câu nào.
     Vòng sau đánh số tiếp (7, 8, …) và điền cột Vòng; không hỏi lại câu đã có đáp án.
     Không có người trả lời → "ASSUMPTION: <đáp án đề xuất>"; chỉ con người đổi thành "CONFIRMED: <đáp án> (ai, ngày)". -->
| # | Vòng | Câu hỏi (kèm lựa chọn) | Đề xuất | Trả lời | Người trả lời / Ngày |
|---|---|---|---|---|---|
| 1 | 1 | | | | |

## 1. Consumers & questions
| Consumer (dashboard / model / report / team) | Questions answered | Freshness needed | Owner |
|---|---|---|---|

## 2. Sources
See `SOURCES.md`.

## 3. Architecture
<!-- batch vs streaming, warehouse vs lakehouse, ingestion tool, orchestration — each an ADR. -->
```mermaid
flowchart LR
  subgraph sources[Sources]
    app[(App DB)]
    ext[[SaaS API]]
  end
  subgraph raw[Raw / bronze]
    r1[raw.app_orders]
  end
  subgraph staging[Staging / silver]
    s1[stg_app__orders]
  end
  subgraph marts[Marts / gold]
    f1[fct_orders]
    d1[dim_customers]
  end
  bi[Dashboard]
  app -- CDC / batch --> r1 --> s1 --> f1 --> bi
  s1 --> d1 --> bi
```

## 4. Marts
| Mart | Grain | Keys | Incremental? | Contract | Consumers |
|---|---|---|---|---|---|

## 5. Orchestration & SLAs
| Pipeline / DAG | Schedule | Upstream | SLA | Alert → runbook |
|---|---|---|---|---|

## 6. Quality monitoring
<!-- test coverage per layer, freshness alerts, anomaly checks. -->

## 7. Governance
<!-- PII handling, masking, retention, access roles. Links docs/security/PII-REGISTER.md when the security plugin is installed. -->

## 8. Cost
| Item | Estimate / month | Guardrail |
|---|---|---|
