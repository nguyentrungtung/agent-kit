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
