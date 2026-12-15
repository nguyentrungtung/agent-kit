---
name: kit-task
description: Execute ONE task end-to-end with the agent-kit workflow — understand, clarify, design the solution, write tests first, implement in checkpointed steps, verify, document, finish with a PR (gitflow, restore points, active plugin gates). Use whenever writing or changing code.
---
# kit-task — implement one task the same way every time

Rules: `.agent/rules/core/workflow.md` (the 8 steps + ambiguity checklist). Every step writes into the task file.

## 0. Preconditions
- A task file exists (`.agent/scripts/kit-task new "<title>" --size S|M` / `kit-new task`). No task → `kit-plan` or ask.
  A broad request ("do all of it", a whole new data source, several screens) is **size L**: run `kit-plan` to split it into
  size-M tasks first — `kit-task start` refuses L. Size S = ≤ `size_loc_s` changed lines with one obvious approach; anything else is M (budgets: `.agent/project.yaml`).
- `depends_on` tasks are done. Check any linked change / spec from active plugins in `AGENTS.md §1b`.

## 1. Start
```bash
.agent/scripts/kit-task start TASK-NNN            # branch <type>/TASK-NNN-slug + restore point kit/TASK-NNN/base
.agent/scripts/kit-task start TASK-NNN --worktree # parallel: ../<repo>-TASK-NNN, open a NEW session there
```

## 2. Understand (task §1)
Read: the task, its linked source (requirement, spec, change, or issue), active plugin docs (`AGENTS.md §1b`), and the stack rules (`.agent/rules/stack/`).
Write the problem in your own words + links. Do NOT read archived tasks to learn the system.
**Measure before you assume**: what the code does today, what the API really returns, how many rows, which edge values exist —
write each fact with where it came from. A new data source / dataset: profile it first and link the report
(when the data module is installed: `kit-da`, `kit-analysis`). Facts found here usually answer half of §2.

## 3. Clarify (task §2)
Tick every item of the ambiguity checklist in §2 (write n/a when it does not apply); add task-specific items when needed. Ask the human in crisp batches (numbered questions with recommended answers); record Q | A | who/date.
A blocking question without an answer → stop the task (`kit-handoff`), don't guess. Low-risk unknown → `ASSUMPTION: …` line;
`kit-task verify` blocks until the human rewrites it as `CONFIRMED: …`. Never cite an id, file or API you have not seen.
A one-word "n/a" or a ticked box with no answer is not clarification: each ticked item says what is true and how you know it.

## 4. Solution (task §3)
Use installed code-intelligence / LSP / grep tools to inspect callers, reuse existing code, and know the blast radius.
Respect project folder layout (`ARCHITECTURE.md`) and module boundaries (`.agent/rules/project/modules.md`).
Fill every sub-section **in the task file** (a pointer to another doc is not a plan): **Approach** · **Alternatives considered**
(at least one real option and why it lost) · **Touches** (files, modules, tables, endpoints and who depends on them) · **Risks**
(what can break, how it is detected or rolled back) · **Slices** (ordered green steps, each ≤ `checkpoint_max_loc` lines).
Write the ACs now, as behaviour: `Given … When … Then …` (`Cho … Khi … Thì …`). Project-wide choice → `kit-new adr "<title>"` (`kit-adr`).
If the slices add up to more than one task (past `size_loc_m` in `.agent/project.yaml`), stop: split with `kit-plan` instead of
starting a big diff. Once the work has started, a task that grows past its budget is not split by you: finish the slice and ask the human.

## 4b. Plan review — STOP here (size M)
Create the test plan now (`.agent/scripts/kit-new testplan TASK-NNN`, one row per AC — step 5 fills the tests).
Then **end your turn** with a short plan brief for the human, in `docs_language`:
1. the problem and the facts you measured (with sources) · 2. answered questions, and each open `ASSUMPTION:` with your
recommended answer · 3. the approach, the alternatives you rejected and why · 4. risks · 5. the slices and the ACs.
End with the question "Approve this plan?" and **wait for their answer in the chat** (terminal, IDE or phone alike).
- They answer yes → run `.agent/scripts/kit-task plan-ok TASK-NNN --by "<their name>"` in your **next** turn. Claude Code
  asks them to confirm that command (a permission prompt, shown on the phone too with Remote Control): their **Allow is the
  approval**, recorded with who and when. They may also run it in a terminal themselves.
- Never run it without that yes, never in the turn that shows the brief, never write `plan_approved:` by hand.
- Harness without a permission prompt (Codex, Gemini, …): the human runs the command in a terminal.
Until it is approved, Claude Code asks the human before every code edit (plan gate); refused → finish the plan.
Feedback → update the task file and show the changed parts again. Size S skips the approval, not the thinking.

## 5. Tests first (task §4)
`.agent/scripts/kit-new testplan TASK-NNN` → one row per AC; add edge/negative/security cases (`kit-testcases`).
Write the tests, run them, **see them fail** for the expected reason (one vertical slice at a time, testing public behaviour).
Bug fix (`type: fix|hotfix`): reproduce with a failing loop first, minimise, then fix + regression test. Checkpoint: `kit-task checkpoint "tests for AC1-AC3 (red)"`.

## 6. Implement (task §5)
Small steps: minimal code to turn tests green → `.agent/scripts/kit-run check` → `kit-task checkpoint "<what works>"`.
Same error 3× or the approach no longer fits → STOP, `kit-task rollback`, add to `LESSONS.md`, re-plan.

## 6b. UI hat (task tag `ui`, or the slice has a screen)
Implement contract/backend + tests → generated client/types (if enabled) → UI components covering all 4 states (empty/loading/error/success), design tokens, keyboard/labels/contrast (a11y), component tests per state, and an e2e journey test.

## 7. Verify
All tests green, `kit-review` (in a fresh context against `kit/TASK-NNN/base`; fix BLOCKER/MAJOR), `kit-security` if input/auth/data/files/network/deps/config changed,
record it: `.agent/scripts/kit-task review "BLOCKER 0 · MAJOR 1 fixed · MINOR 2 → TASK-031 — by code-reviewer"` (verify blocks
without it, and on any BLOCKER/MAJOR marked open), walk `.agent/checklists/definition-of-done.md`, tick each AC proven by a test.
Then `.agent/scripts/kit-task verify`.

## 8. Document (task §7)
Re-read the whole diff (`git diff --stat kit/TASK-NNN/base`) and walk the **Docs impact** table in §7 row by row:
module doc `docs/modules/<module>.md` (create it with `kit-new module-doc <name>`; write the business rules decided in §2 there —
the task file is archived, the module doc is not), data model, API contract, security / personal data, glossary, architecture,
lessons, ADR. Each row names the file you changed in this branch, or `n/a — <why>`; prefer extending a doc to creating a new one.
Every BLOCKER/MAJOR in the review line → one `.agent/memory/LESSONS.md` line (`- YYYY-MM-DD [topic] what went wrong → what to do instead`).
`kit-task verify` checks all of it (template 4; a size-S task may leave the whole table blank). Then fill **Result**: what changed, how verified (commands/tests), follow-up tasks
created (keep PR summary concise with before/after evidence).

## 9. Finish
```bash
.agent/scripts/kit-task finish   # verify gates → kit-run check → plugin archive (if any) → push → PR
```
`finish` writes today's daily report (and any missing day, `kit-daily --missing`) into the PR — fill its Summary. Update `STATE.md`. After merge (merge commit): `kit-task merged TASK-NNN`; worktree: `kit-task cleanup TASK-NNN`. That closes the task: the next
`kit-task start` marks it done and archives it in its first commit — do **not** open a separate PR just to close or archive it
(it re-runs the whole CI for a status change).

## Fast checks, plan gate & Stop gate
Run `.agent/scripts/kit-run format_check lint test_fast` (or `.agent/scripts/kit-run check`) before every checkpoint across all harnesses.
On Claude Code, the `PostToolUse` hook also checks each edited file immediately (`check_file_<ext>`) and the `Stop` hook blocks ending a turn once while `stop_checks` fail on uncommitted code.
The same failure `stop_repeat_max` turns in a row means you are patching in circles: roll back to the last green checkpoint or ask, and write `LESSONS.md`.
**Plan gate** (`PreToolUse`): editing code off a task branch, or before the plan is ready, asks the human — see what is missing
with `.agent/scripts/kit-task plan-check <path>`. **Size gate** (`Stop`): more than `checkpoint_max_loc` changed lines since the
last restore point → checkpoint now; past the task's size budget → stop adding scope and ask the human (`kit-task size`).
Other harnesses have no hooks: run `kit-task plan-check <path>` before the first code edit and `kit-task size` at each checkpoint.
`kit init --local` installs: `checkpoint` and `finish` never push — `finish` prints the push command under your team's branch name.

## Never
Commit on protected branches · skip/disable/weaken tests or lint · touch secrets · change unrelated code · merge your own PR ·
bypass plugin archive/verify gates.
