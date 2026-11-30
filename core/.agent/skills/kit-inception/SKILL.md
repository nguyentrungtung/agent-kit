---
name: kit-inception
description: Start a NEW project from an idea — analyse the problem with the human (closed questions, as many rounds as it takes), then write the project charter (.agent/context/PROJECT.md), first glossary terms and the open questions, and hand off to BA / data / architecture playbooks or kit-plan. Use when .agent/context/PROJECT.md still has TODOs and the repo has no product code yet (kit.lock mode new), or the user says "new project", "start from scratch", "phân tích đề bài".
---
# kit-inception — from an idea to a charter every later task traces back to

Goal: after this, nobody (human or agent) has to guess what the project is for. Every later task links a goal `G<n>` of
`PROJECT.md`. Do NOT write product code here. Existing code instead → **kit-onboard** (and **kit-migrate** first if it has old agent rules).

## 0. Task
`.agent/scripts/kit-task new "Inception: <project>" --type docs` → `.agent/scripts/kit-task start <id>`
(docs tasks may start while `PROJECT.md` still has TODOs; feature/fix tasks may not — `require_project_context` in `.agent/project.yaml`).

## 1. Read before asking (never ask what you can read)
The human's request text, every document or link they gave, `.agent/kit.lock` (stack, components, modules already chosen) and
`.agent/project.yaml`. Write the problem in your own words in the task's §1, with `Source: <request, who, date>`.

## 2. Ask ONE round — then stop and wait (more rounds welcome)
`questions_per_round` numbered questions (`.agent/project.yaml`, default 6), **closed** where possible (options a/b/c or a number), each with **your recommended answer** and why in ≤ 1 line,
so the human can reply "1a 2 ok 3c". Highest risk of building the wrong thing first. Cover, unless the request already answers it:
| # | Dimension | Ask |
|---|---|---|
| A | Problem & outcome | Which problem, for whom, what changes when it is solved; how success is measured (number + target date) |
| B | Users & roles | Who uses it, which roles/permissions, who is explicitly not a user |
| C | Scope | The 3–5 capabilities of the first usable version; what is explicitly NOT in it |
| D | Data | Which data comes in and goes out, sources and owners, volumes, personal data (PII) involved |
| E | Constraints | Platform/stack already fixed, integrations, compliance, performance/scale numbers, budget, deadline |
| F | Risks | What would make the project fail; what is unknown today |
Data projects add: which decisions/dashboards/models consume the data, required freshness, history/backfill depth.
Record every Q and A in the task's §2 table (who, date) **as you ask it** — `kit-questions` reads that table, so the next session
knows what is still owed. Open the next round when the human says "hỏi tiếp" / "add more", when an answer opens a new unknown, or
when a dimension above is still untouched: continue the numbering and never re-ask an answered row (`.agent/rules/core/questions.md`).
No human available → each unknown becomes `ASSUMPTION: <recommended answer>`
in the task's §2; `kit-task verify` blocks the finish until a human rewrites it as `CONFIRMED: <answer> (who, date)`.

## 3. Write the charter (in `docs_language`, short, no invented facts)
- `.agent/context/PROJECT.md`: description, problem & why now, goals `G1…` with metric + target, non-goals, users/actors,
  constraints, stage + main risks. A fact nobody gave you is not written as a fact: put it under an **Open questions** heading
  (and in the task §2) instead. Remove every `TODO`.
- `docs/GLOSSARY.md`: the domain terms the human used, with their meaning in the human's words.
- `.agent/context/ARCHITECTURE.md`: only what is decided (stack/components from `kit.lock`); everything else "to be decided — <playbook>".
- A choice that is project-wide and hard to reverse (stack, hosting, data platform) → `.agent/scripts/kit-new adr "<title>"`.

## 4. Check, then hand off
- `grep -n TODO .agent/context/PROJECT.md` shows nothing; `.agent/scripts/kit-trace` has 0 errors; `.agent/scripts/kit-trace assumptions` is shown to the human.
- `.agent/memory/STATE.md`: "Next up" = the next playbook below; open questions listed for the human.
- `kit-task checkpoint "charter written"` → `kit-task verify` → `kit-task finish`.
- Next playbook, in this order, for the ones that are installed: **kit-ba** when the `ba` plugin is installed (requirements, stories, AC) →
  **kit-sa** when the `sa` plugin is installed (architecture) → **kit-data** when the `data` plugin is installed (data architecture, contracts) →
  **kit-plan** (walking skeleton first, then vertical slices with Given/When/Then AC).

## Never
- Invent users, numbers, deadlines, integrations or regulations — ask, or write an `ASSUMPTION:` the human must confirm.
- Start product code, scaffolding or dependency installs in this task.
- Mark your own `ASSUMPTION:` as `CONFIRMED:`.
