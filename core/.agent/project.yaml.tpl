# agent-kit project config — flat "key: value" (no nesting). Read by .agent/scripts/* and hooks.
name: {{NAME}}
description: {{DESCRIPTION}}
stack: {{STACK}}                # primary stack
components: {{COMPONENTS}}      # path=stack[+framework] … (kit init)
modules: {{MODULES}}
arch_style: modular         # layered | modular — decided by an ADR (kit-sa); used by kit-new module
base_package:               # Java/Kotlin base package, e.g. com.example.shop (kit-new module)
docs_language: vi            # language the agent writes docs/reports in (vi | en)
kit_version: {{KIT_VERSION}}

# --- Branching (gitflow) ---
main_branch: main            # production
develop_branch: develop      # integration + UAT (gitflow); set to "main" for trunk-based
staging_branch:              # optional long-lived pre-production branch (e.g. staging); empty = release/* is what STAGING runs
branch_types: feature feat bugfix fix hotfix release support refactor chore docs test ci perf build style revert
branch_max_len: 60           # <type>/<TASK-NNN>-<kebab-case-description>, checked by CI (kit-ci guard) and pre-push
gitflow_enforce: block       # block = CI fails on a bad branch name / merge direction · warn = CI only warns
branch_exempt_regex: ^(dependabot/|renovate/|snyk-|revert-[0-9a-f]+(-|$)|gh-readonly-queue/)   # tool-made branches, never checked
protected_extra: master release/* hotfix/*
protected_regex: ^(main|master|develop|release/.*|hotfix/.*)$
push_checkpoints: true       # push task branch to origin on every checkpoint (remote backup)

# --- Tasks & Git hosting ---
gitlab_url:                  # GitLab only, optional: https://gitlab.example.com (empty = taken from the git remote)
gitlab_project:              # GitLab only, optional: group/subgroup/project (empty = taken from the git remote)
git_provider:                # github | gitlab — where PRs/MRs are opened (empty = guess from the remote URL; set it for self-hosted GitLab)
gh_project:                  # optional GitHub Project for kit-task sync, as <owner>/<number> (e.g. @me/3 or my-org/7)

# --- Commands (verified by the kit-onboard playbook; empty = skipped) ---
# Steps: install format format_check lint typecheck arch test build audit docs up down logs
# Multi-component repos: each cmd runs per component as (cd <path> && …) joined with &&.
{{COMMANDS}}
cmd_dup: npx -y jscpd@4.0.5 --config .agent/config/jscpd.json .
cmd_lint_staged:             # optional fast lint for pre-commit (e.g. lint-staged, ruff on changed files)

# --- Docker Compose profiles (kit-compose; Spring-like base + dev/staging/prod overlays) ---
# Each environment runs as its own Compose project: dev keeps the bare name, staging/prod are suffixed
# (<project>-staging, <project>-prod), so they never reconcile dev's containers or share its named volumes.
compose_project:              # empty = slug of `name:` above, so renaming the project renames the stack; set to pin it
compose_dir:
compose_base:
compose_env_dir:
compose_default_env: dev
compose_override_dev:
compose_override_staging:
compose_override_prod:

# --- Gates ---
prepush_checks: lint test    # kit-run steps executed by the pre-push hook
finish_checks:               # kit-run steps executed by kit-task finish (empty = check with testcov when cmd_coverage is set, else check)
stop_checks: format_check lint test_fast   # Claude Code Stop hook: fast gates on uncommitted code before the agent ends a turn (none = off; empty cmd_test_fast = skipped)
test_tz: UTC                 # timezone exported as TZ when kit-run executes test, coverage, testcov, or test_fast
require_project_context: true   # kit-task start refuses feature/fix/… tasks while .agent/context/PROJECT.md has TODO (kit-inception / kit-onboard); docs & chore tasks always start
questions_per_round: 6          # questions a playbook asks the human in ONE round (.agent/rules/core/questions.md); it always may open further rounds
require_human_decisions: true   # kit-task verify fails when an ADR the task set to accepted/rejected has no decided_by: (only a human runs kit-adr accept|reject)
audit_log: true                 # .agent/local/audit.jsonl (git-ignored): blocked / asked commands, edits, gate refusals, task steps, decisions — read with kit-audit
stop_repeat_max: 3           # the same stop-gate failure this many turns in a row → stop patching: rollback or ask the human, write LESSONS.md
plan_gate: ask                  # Claude Code hook: editing code off a task branch, or before the plan is ready (§1–§3, ACs, test plan, plan-ok) asks the human (ask | off)
require_plan_approval: true     # template-3 feature/fix tasks of size M: the human approves the plan (kit-task plan-ok) before code; kit-task verify fails without it
checkpoint_max_loc: 500         # Stop hook: more changed code lines than this since the last restore point → checkpoint now (0 = off)
size_loc_s: 300                 # changed-line budget of a size-S task (template 3); past it the Stop hook stops the agent once per multiple (0 = off)
size_loc_m: 2000                # … of a size-M task (one vertical slice: DB + logic + API/UI + tests; raise to 3500-4000 for full-stack monorepos); size L tasks do not start — kit-plan splits them
size_files_m: 60                # max changed code files for a size-M task (kit ≥ 0.29 tasks; 0 = no limit)
require_independent_review: true   # size-M feature/fix tasks (kit ≥ 0.29) reject self-review / 'by agent'-only review entries
review_shard_loc: 2500          # diffs larger than this LOC (or > 30 files) note/require a sharded fresh-context review lens (0 = off)
max_manual_test_pct: 20         # max percentage of manual test rows in docs/qa/TASK-NNN.md (kit ≥ 0.29) unless waived by human CONFIRMED: (0 = off)
size_exclude_regex: (^|/)(vendor|node_modules|dist|build|target)/|\.(lock|csv|tsv|snap|svg|min\.js|min\.css)$|-lock\.json$|(^|/)go\.sum$   # not counted by the size gate (generated / data files)
size_test_pct: 50               # test files count at this percent of their changed lines (100 = like code, 0 = not counted)
size_test_regex: (^|/)(tests?|__tests__|specs?|e2e|testdata)/|(^|/)test_[^/]*\.py$|[._-](test|spec)\.[A-Za-z0-9]+$|_test\.go$|(Test|Tests|IT|Spec)\.[A-Za-z]+$   # what a test file is (ERE); files marked linguist-generated in .gitattributes are never counted
max_file_kb: 2048
commit_types: feat|fix|chore|docs|style|refactor|perf|test|build|ci|revert|sec
commit_subject_max: 100
coverage_min: 70             # target used by the QA playbook / CI (enforce in your test tool config)
parallel_test_jobs: 1        # max concurrent heavy steps (test/coverage/build/audit/dup/e2e) across local git worktrees of this repo (0 = unlimited; ignored in CI)
ci_docs_only_regex: ^(docs/|openspec/|\.agent/(tasks|memory|context|rules|skills|checklists)/|[^/]+\.md$)   # a PR changing only these skips install/lint/tests/build in CI (kit-ci scope); empty = always run everything — keep docs/ out if your build or tests read it (mkdocs, doctests)
ci_docs_code_regex: ^docs/api/   # … except these: they feed generated code (OpenAPI → client), so they count as code (empty = ^docs/api/; ^$ = no exception)

# --- Secrets / safety (perl regex) ---
secrets_forbidden_extra:
secrets_ignore_paths: (^|/)(docs/|.*test.*fixtures?/|.*\.lock$|package-lock\.json$)
ask_commands_extra:          # e.g. \bmake\s+deploy\b|\bansible-playbook\b
