---
name: kit-parallel
description: Orchestrate multiple agents in parallel (read-only sharded explore/review and write-isolated worktree swarms) without file conflicts or context bloat. Use when a goal spans multiple independent tasks, modules, or large diffs.
---
# kit-parallel — safe parallel agent orchestration

## 1. When to parallelize vs stay single-agent
- **Parallelize:** independent vertical tasks (`kit-board --ready --json`), multi-module codebase exploration, large diffs (`> 10` files or cross-layer review), independent test suites/shards.
- **Stay sequential:** Size S changes (`1–2` files), tasks coupled by `depends_on`, or tasks that must edit the same shared core files (`kit`, DB schema, shared configs).

## 2. Four invariants (no merge conflicts or blind spots)
1. **Isolate writers:** Read-only workers (`explore`, `review`, `audit`) may share the main working tree (`inherit`). **Writers** must work in separate branches/worktrees (`kit-task start TASK-NNN --worktree` → `../<repo>-TASK-NNN`, or isolated agent workspaces).
2. **File Ownership Matrix first:** Before launching writers, assign disjoint target files/directories per worker. If two ready tasks must edit the same file, link one via `depends_on` and run them sequentially.
3. **Structured, bounded output:** Require each worker to return a compact result (severity findings `[BLOCKER|MAJOR|MINOR|NIT]`, file paths with line numbers, or checkpoint SHA) — never whole-file dumps.
4. **Per-task PR & Coordinator integration:** Workers run per-task `kit-run check`, `kit-task checkpoint`, `kit-task verify`, and `kit-task finish` on their own task branch/worktree (one PR per task). On one machine, `parallel_test_jobs` in `.agent/project.yaml` queues heavy test/build steps across worktrees so concurrent agents do not saturate CPU. The coordinator sequences PR merges onto `develop`, rebases remaining task branches if needed, runs final integration checks, and runs `kit-task merged TASK-NNN` + `kit-task cleanup TASK-NNN` from the main checkout after merge.

## 3. Parallel workflow
1. Find runnable work:
   ```bash
   .agent/scripts/kit-board --ready --json
   ```
2. Check overlap: confirm candidate `TASK-NNN` slices touch disjoint modules/files (and obey `.agent/rules/project/modules.md` when present, e.g. with module `sa`).
3. Provision worktrees for writers:
   ```bash
   .agent/scripts/kit-task start TASK-007 --worktree
   .agent/scripts/kit-task start TASK-008 --worktree
   ```
4. Launch workers (map to your active harness):
   - **Antigravity:** `run_workflow` (`parallel(items, fn)`) or parallel `invoke_subagent` calls (`Workspace: "share"|"branch"` for writers, `"inherit"` with fast tier `Model: "flash"` for read-only survey), or `/teamwork`.
   - **Claude Code:** parallel sub-agents (`explorer`, `code-reviewer`, `security-reviewer`) for read-only shards; separate sessions in each `--worktree` for writers.
   - **Codex / Gemini CLI / others:** separate sessions per worktree (`../<repo>-TASK-NNN`), monitoring progress from `.agent/scripts/kit-board`.
5. Verify & close: each task runs `kit-task verify` and `kit-task finish` on its own task branch; once PRs merge into `develop`, run `kit-task merged TASK-NNN` and `kit-task cleanup TASK-NNN` from the main checkout.

## 4. Merge-order evaluation & state-transition protocol

When multiple parallel worktree tasks finish around the same time, integrate them sequentially into `develop` — **one PR per task**, never bundled into a mega-PR (so per-task `kit-ci task-gates`, revert tags, and OpenSpec archives remain intact).

1. **Order pending PRs / finished worktrees** before merging:
   1. **Kit / CI / build / test-infra (`chore`, `ci`, `build`)** first (e.g. `kit` updates, CI gate fixes, test runners) so every subsequent task inherits green gates.
   2. **Planning & living docs (`docs`)** next (`ROADMAP`, `RTM`, user stories) so follow-on feature tasks sync updated traceability cleanly.
   3. **Independent infrastructure (`infra`, `deploy`)** with zero application-code overlap.
   4. **Feature / bugfix vertical slices**, ordered by: (a) `depends_on` graph first, (b) smallest shared-file blast radius first (leave tasks touching shared hubs like `modules.md`, `openapi.yaml`, facades, `router.tsx`, or `i18n` for last so they absorb upstream additions cleanly).
2. **Sync & re-verify before each merge:**
   - Merge `origin/develop` into the next task branch (`git -C ../<repo>-TASK-NNN fetch origin develop && git -C ../<repo>-TASK-NNN merge origin/develop --no-edit`).
   - Reconcile shared files keeping **both** upstream and current task changes (`modules.md`, `docs/daily/YYYY-MM/YYYY-MM-DD.md` via `.agent/scripts/kit-daily`, `docs/ba/RTM.md`, `docs/api/openapi.yaml`).
   - If `docs/api/openapi.yaml` changed, run `.agent/scripts/kit-run api && .agent/scripts/kit-run apigen`.
   - For code tasks, re-run `.agent/scripts/kit-run testcov` (and `.agent/scripts/kit-run check` / `ops` as applicable), refresh `.agent/scripts/kit-task review "<summary>"` if code changed vs base, then run `.agent/scripts/kit-task finish` (which archives previously merged `status: review` tasks via `sync_done` before marking the current task `review`).
3. **Merge commit & cleanup (never squash task PRs/MRs):**
   - Wait for required CI checks (`kit-forge ci-watch <branch>` — GitHub: `gh run watch <id> --exit-status`, GitLab: `glab ci status --branch <branch> --wait`), then merge with a merge commit (never `--squash`, so `kit-task merged` tags the merge commit and per-task branch ancestry stays intact for `is_merged()` and `kit-task revert`).
   - Avoid interactive CLI prompts (`gh pr merge` local delete prompt or GitLab UI squash checkbox) in automated agents; prefer `kit-forge mr-merge <id-or-branch>` (GitHub: `gh pr merge --merge --delete-branch=false`, GitLab: `glab mr merge <iid> --auto-merge --yes` without `--squash`, or REST API v4 `PUT /merge_requests/:iid/merge` with `squash=false`).
   - From the main checkout on `develop`:
     ```bash
     git fetch origin && git merge --ff-only origin/develop
     .agent/scripts/kit-task merged TASK-NNN
     .agent/scripts/kit-task cleanup TASK-NNN
     ```
   - Note: a single task becomes `status: done` and moves to `.agent/tasks/archive/YYYY-MM/` automatically via `sync_done` on the next `kit-task start`, `kit-task start --worktree`, or `kit-task finish`.
