# Task workflow (every task, every stack)

Every task traces back to an explicit source (requirement, spec/change, issue, or human request). If none is linked, stop and ask.

| # | Step | Output (where) | Gate |
|---|---|---|---|
| 1 | **Understand** — read the task (including `tags`), its linked source/spec (if plugins active), check topic lessons in `.agent/memory/LESSONS.md` (`kit-context --topic <tag>`), relevant rules | Task §1 in your own words | §1 not empty + source linked |
| 2 | **Clarify** — tick every item of the ambiguity checklist below (ticked + "n/a: why" when it does not apply); ask the human one round (`core/questions.md` — further rounds are normal); never guess a business fact | Task §2 checklist + Q&A table | every checklist item ticked (8 standard dimensions; missing ones only warn), every question answered |
| 3 | **Solution** — check existing code first (code intelligence / grep); fill Approach · Alternatives considered · Touches · Risks · Slices in the task file; ACs as When … Then … | Task §3; ADR for project-wide choices | every §3 sub-section filled (size S, docs/chore tasks: Approach) |
| 3b | **Plan review (size M)** — create the test plan, then STOP: brief the human (facts, answers + open assumptions, approach + rejected options, risks, slices, ACs) | the human says yes → the agent runs `kit-task plan-ok TASK-NNN --by <name>`, the human Allows the prompt (or runs it) → `plan_approved:` | code edits ask the human until then (plan gate hook); `verify` fails without it |
| 4 | **Tests first** — test cases from every AC (`kit-new testplan`), write them, see them FAIL for the right reason | `docs/qa/TASK-NNN.md` + test code | every AC in the test plan |
| 5 | **Implement** — smallest change that passes; follow `.agent/rules/`; checkpoint each green step | code + `kit-task checkpoint` | `kit-run check` green; ≤ `checkpoint_max_loc` lines between restore points, task within its size budget (Stop hook) |
| 6 | **Verify** — all tests pass, review in a fresh context (`kit-review` → `kit-task review "…"`), security (`kit-security`) when relevant, DoD checklist | ticked ACs, review line in Progress log | `kit-task verify` (also run by CI on the PR) |
| 7 | **Document** — re-read the diff, walk the **Docs impact** table in §7: module doc (`docs/modules/<module>.md`), data model, API, security, glossary, architecture, lessons, ADR — each row names the file changed in this branch or `n/a — <why>` (size S may leave the whole table blank); a review BLOCKER/MAJOR becomes a `LESSONS.md` line; fill Result | Task §7 | §7 not empty, every Docs impact row filled and true (template 4), lesson for each BLOCKER/MAJOR |
| 8 | **Finish** — `kit-task finish` (gates + checks + plugin archive + PR) → human merges; if unexpected issues occurred, add 1 lesson to `.agent/memory/LESSONS.md` (`- YYYY-MM-DD [topic] what went wrong → what to do instead`) | PR | CI green, human approval |

## Task size
| Size | Changed lines (code; tests count `size_test_pct` %; docs, lock, data and generated files not counted) | Plan approval | Test plan |
|---|---|---|---|
| **S** | ≤ `size_loc_s` — one obvious approach | not needed (§3 Approach only) | before verify, not before code |
| **M** | ≤ `size_loc_m`, aim at half to most of it — one vertical slice, often 2–3 related stories | human approves (`kit-task plan-ok`) | `docs/qa/TASK-NNN.md` before code |
| **L** | more — several slices | `kit-task start` refuses: `kit-plan` splits it into M tasks | — |
The numbers are this project's: `.agent/project.yaml` (`size_loc_s`, `size_loc_m`, `checkpoint_max_loc`; `kit-context` prints them).
A task that grows past its budget is stopped by the Stop hook (once per multiple of the budget): finish the slice and ask the
human — they raise the budget or move the slices left into a new task; never split on your own. Task files from before template 3 have no size and no budget.

## Ambiguity checklist (step 2)
- Who exactly: actor, role, permission? What if unauthorized?
- Which data: fields, types, required/optional, validation, uniqueness, limits, defaults?
- Edge cases: empty, max size, duplicates, concurrent edits, partial failure, retries/idempotency?
- Errors: what does the user/caller see for each failure? Status codes / messages?
- Numbers: volumes, latency, timeouts, page sizes, retention?
- State: which states can the object be in; what transitions are allowed?
- Integrations: who calls whom, contract owner, what if the other side is down?
- Scope: what is explicitly NOT part of this task?
Unclear and blocking → ask. Unclear but low-risk → `ASSUMPTION: <your best answer>` line and continue.
Only a human turns it into `CONFIRMED: <answer> (who, date)`; `kit-task verify` blocks while one is open in the task or active plugin docs
(task files from before the 0.11 upgrade keep the old rules). When the human answers in chat you may write their answer as the
`CONFIRMED:` line (with who + date) — the hooks ask them to approve that edit; never confirm an answer they did not give.
ADRs work the same way: the agent proposes, the human decides (`.agent/scripts/kit-adr accept|reject <NNNN>`).
Everything waiting for the human — unanswered questions, open assumptions, proposed ADRs — is listed by `.agent/scripts/kit-questions`.

## Anti-drift guards (what stops an agent from building the wrong thing)
| Guard | Catches | Where |
|---|---|---|
| `kit-trace` | referenced ids that do not exist; module folders not in modules.md | `kit-run check`, CI guard job |
| `kit-task verify` | no source, checklist not walked, unanswered questions, open assumptions, §3 sub-section empty, plan not approved, AC not in When/Then form or without real tests, no code review recorded / open BLOCKER-MAJOR, feature code without living doc change, Docs impact row empty or naming a file the branch did not change, review BLOCKER/MAJOR without a LESSONS.md line (template 4); warns when tests or the plan approval came after the code | `kit-task finish`, CI on every task PR |
| plan gate (`kit-task plan-check`) | code edited off a task branch, or before §1–§3, the ACs, the test plan and the human's plan-ok exist; a task made smaller (`size:`), older (`template:`) or a non-feature `type:` to drop gates — from Edit/Write or the shell | Claude Code PreToolUse hook on Edit/Write (asks the human; `plan_gate: off` disables). Code written from the shell is not seen here — the size gate still counts it |
| size gate (`kit-task size`) | a big unreviewable diff: too many lines since the last checkpoint, a task past its size budget | Claude Code Stop hook |
| arch test (`kit-run arch`) | forbidden dependencies between modules/layers (from `.agent/rules/project/modules.md`) | `kit-run check`, CI |
| human-decision guard | the agent writing `CONFIRMED:` or accepting / rejecting an ADR itself; an ADR accepted in a task without `decided_by:` | hooks (ask the human), `kit-task verify` (`require_human_decisions`) |
| audit trail (`kit-audit`) | — records blocked / asked commands, git-hook refusals, edits, task steps and decisions, so the human can see what happened | `.agent/local/audit.jsonl` (per machine) |

## Never
- Start coding before steps 1–3 are written down (and, size M, approved by the human), or write tests after the code "to make coverage".
- Grow one task past its size: a broad request is several tasks (`kit-plan`), not one long diff.
- Split tasks horizontally into micro-tasks (entity-only, DTO-only); always deliver vertical slices (Size M) using `kit-task checkpoint` for intermediate progress.
- Change behaviour without updating matching living docs/specs in the same PR.
- Cite an id, a file, a function or a library API you have not seen — look it up (code intelligence / grep / docs) or ask.
- Mark your own `ASSUMPTION:` as `CONFIRMED:` — only the human confirms.
- Read old task files / archived records to learn how the system works — read living docs (`docs/README.md` / active specs) instead.
