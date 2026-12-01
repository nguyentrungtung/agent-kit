---
name: kit-analysis
description: Answer a business question with data — question and definitions first, hypotheses, read-only SQL queries saved in analysis/<topic>/ and run with kit-dq query, then a report in docs/data/analysis/ where every finding cites the query behind its numbers (kit-dq cite, enforced by kit-task verify). Use for "why did X change", "how many / how much", ad-hoc or recurring analysis, before a dashboard, or when numbers must be explained to the business.
---
# kit-analysis — every number comes from a query you can re-run

The rule that stops invented numbers: **a number the report states was printed by a saved query, and the report cites it.**
`kit-dq cite` (run by `kit-task verify` on the reports a task changes) refuses a finding without a query, a query that does not exist,
was never run, or was edited after its result was saved. Rules: `.agent/rules/data/`. Data quality of the inputs: **kit-da**.

## Safety (same as kit-da)
Read-only: `cmd_sql` is a read-only database user, credentials stay in the human's environment (never `.env*`). Aggregates only —
`kit-dq query` refuses results longer than `analysis_max_rows`. No row values or personal data in reports, tasks, commits or chat.
Production only with the human's go-ahead for that environment.

## 1. Question → ask before querying
`.agent/scripts/kit-new analysis "<question>"` creates the report and `analysis/<slug>/`. Fill **Question** in the asker's words, then ask
ONE round of closed questions with your recommended answers for what is not written anywhere: which decision it supports, the period,
population and filters, the metric definition (from `docs/data/catalog/metrics.md`), comparison baseline, accuracy needed. Unknown and
low-risk → an `ASSUMPTION:` line under Caveats; only a human confirms it.
Record every Q and A in the task's `## 2. Clarifications` table as you ask it (not in the report: a report is never archived, so an unanswered row there would be listed for ever) — `kit-questions` reads it, so the next session knows what is still owed; further rounds continue the numbering (`.agent/rules/core/questions.md`).

## 2. Definitions before numbers
Read `docs/data/catalog/` (tables, metrics, mandatory filters). A metric or filter that is not in the catalog is added there first
(**kit-catalog**), with grain, time zone and currency. Two people must compute the same number from the definition alone.

## 3. Hypotheses
List what could explain the answer (mix, seasonality, data issue, a release, a source outage…). Each one gets a query that can reject it.

## 4. Query, run, save
One question per query: `analysis/<slug>/NN-<name>.sql`, a single `SELECT` / `WITH … SELECT`, with a `-- why:` line. Run it:
`.agent/scripts/kit-dq query analysis/<slug>/NN-<name>.sql` → result saved as `NN-<name>.result.txt` with the query's sha256 and run time.
Check the inputs first: freshness and completeness of the period (`kit-dq run <dataset>`); a failing check goes under Caveats.
Reconcile one total with an independent source (finance figure, source system count) before slicing it.

## 5. Report
Each finding is one bullet under **Findings**: the number, the comparison, and the query in backticks — e.g.
``- Orders −12 % m/m in HN, flat elsewhere (`analysis/<slug>/02-orders-by-region.sql`)``. Rejected hypotheses are findings too.
Say what the data cannot tell. Then `.agent/scripts/kit-dq cite docs/data/analysis/<report>.md` must pass.

## 6. Make it stick
A recurring question → a dbt model / mart (hand off to **kit-data**) instead of a copied query. A rule discovered (filter, exclusion) →
`docs/data/catalog/rules.md`. A data defect → a `kit-dq` check (**kit-da**) and a fix task.

## Never
- State a number that no saved, re-runnable query printed — or round, add or derive it without a query that does the arithmetic.
- Edit a query after its result was used without re-running it (`kit-dq cite` catches it).
- Paste row-level data or personal data anywhere.
