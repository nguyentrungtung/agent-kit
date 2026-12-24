---
name: kit-plan
description: Plan requirements into executable work — group deliverables (and spec changes when enabled) into vertical slices, split into one-session kit tasks with acceptance criteria and dependencies, and maintain docs/plan/ROADMAP.md. Use when planning a feature or milestone.
---
# kit-plan — from goals/stories to executable tasks

## 1. Read
`PROJECT.md` (goals), existing architecture/spec docs (`AGENTS.md §1b`, `docs/README.md`) + ADRs,
`kit-task list`, `STATE.md`. Run any installed upstream analysis plugins first if requirements/architecture have open gaps.
Gate before planning: `.agent/context/PROJECT.md` has no `TODO` (else **kit-inception** for a new project, **kit-onboard** for existing code),
`.agent/scripts/kit-trace` has 0 errors, and `kit-trace assumptions` is shown to the human — every
assumption that changes scope is CONFIRMED first (plans built on guesses multiply the error into every task).

## 2. Milestones
2–5 usable increments; first a **walking skeleton** (thin end-to-end slice through every layer), then features, then hardening.

## 3. Spec changes (when spec/OpenSpec plugin is installed)
For each cohesive feature group: `.agent/scripts/kit-new change <kebab-name> "<one line>"`, author proposal → specs → design → tasks, and validate `--strict`. Without a spec plugin, capture scope and AC directly in the roadmap + tasks.

## 4. Kit tasks & Sizing Guide (Sweet Spot)
Avoid splitting by horizontal layers (e.g. do NOT create separate tasks for Entity, DTO, Service, Controller — this creates micro-tasks and high overhead).
Split by **vertical slices** (a cohesive slice through all layers: DB + logic + API/UI + tests).

### Task Sizing Matrix
The budgets are **this project's** values in `.agent/project.yaml` — read them first (`grep -E '^(size_|checkpoint_max_loc)' .agent/project.yaml`,
also printed by `kit-context`). Never plan against numbers remembered from another project or an older kit.

| Size | Scope (changed lines) | Granularity | Execution Strategy |
|---|---|---|---|
| **S** | ≤ `size_loc_s` | Bugfix, standalone utility, schema migration | Single session, no plan approval, direct verify & finish |
| **M** | aim at **half to most** of `size_loc_m` | **SWEET SPOT**: one complete vertical feature — often 2–3 related stories on the same aggregate / screen | Single session; human approves the plan (`kit-task plan-ok`); **internal checkpoints** every ≤ `checkpoint_max_loc` lines; finish once |
| **L** | > `size_loc_m`, or unrelated slices | **TOO BIG**: spans unrelated aggregates or screens | **Split** into vertical slices before coding — `kit-task start` refuses L |

**Prefer fewer, fuller tasks.** Every task costs a branch, a plan approval, a review and a PR; a plan of many tiny tasks
spends more on that overhead than on the feature, and the human ends up merging them back. Before you write the tasks:
- **Merge** stories that touch the same aggregate, table or screen and ship together (create + list + edit of one entity; a
  feature and its admin settings) into one task while the estimate stays within `size_loc_m`.
- Estimate with the project's real numbers: look at what earlier tasks changed (`git diff --stat <start>..<ready>` of a
  finished task, or `kit-task size` on one in flight) instead of guessing small.
- Split only on a real seam: a different aggregate, an independent screen, a dependency another task waits for, or a
  piece that needs a human answer first.
- Never split a task **while it is being built** just because it got bigger than planned: finish the green slice and ask
  the human (the Stop hook says the same) — they raise the budget or move the slices left into a new task.

Create tasks: `.agent/scripts/kit-task new "<group title>" --type feature --priority P1|P2|P3 --size S|M` (with `--change <name>` when using a spec plugin), set `depends_on`, and copy clear Given/When/Then ACs into each task.
Failure-path scenarios listed in the architecture docs (timeout, retry, circuit open, …) become ACs of the task that owns the call.
The size is enforced: `kit-task start` refuses `size: L`, and the Claude Code Stop hook stops a task once it passes its budget
(`size_loc_s` / `size_loc_m` changed lines in `.agent/project.yaml`: per file the larger of added / removed; test files count
`size_test_pct` percent; lock files, data files, docs and files marked `linguist-generated` in `.gitattributes` are not counted).
Example — a new data source is not one task: engine + raw/Bronze load · cleaning/Silver + data-quality tests · marts/Gold +
serving, each one size-M task with its own ACs, depending on the previous one.
Order: foundations (schema, contracts, skeleton) → features → hardening (security, performance, observability).

### Parallel Execution (Boost Velocity)
Tasks with no shared dependencies (`depends_on: []`) can run **in parallel** by separate agents using worktrees:
```bash
.agent/scripts/kit-task start TASK-001 --worktree   # Agent A in ../<repo>-TASK-001
.agent/scripts/kit-task start TASK-002 --worktree   # Agent B in ../<repo>-TASK-002
```

## 5. Roadmap
`docs/plan/ROADMAP.md`: milestones, task table, mermaid dependency graph, risks & mitigations (update any active traceability matrix too). Optional: `kit-task sync --all` (asks first).

## 6. Self-check, then ask for approval
Every goal/requirement is covered; every task has AC + `depends_on`; no cycles; first task runnable today.
Update `STATE.md` "Next up" with the first 3 tasks. Present the plan; wait for the human OK before executing.
