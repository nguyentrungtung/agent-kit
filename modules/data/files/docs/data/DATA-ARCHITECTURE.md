---
title: Data architecture
status: draft
owner:
updated:
---
# Data architecture
<!-- Owned by the data engineer (kit-data). Living document. Decisions → docs/adr/. -->

## Clarifications Q&A
<!-- Question rounds: .agent/rules/core/questions.md — questions_per_round closed questions with a recommended
     answer each. Write a question down WHEN YOU ASK IT, not when it is answered: kit-questions reads this table,
     so the next session sees what is still owed. Later rounds continue the numbering (7, 8, …), fill the Round
     column, and never re-ask an answered row.
     No human available → "ASSUMPTION: <recommended>"; only a human rewrites it as "CONFIRMED: <answer> (who, date)". -->
| # | Round | Question (options) | Recommended | Answer | Who / date |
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
