#!/usr/bin/env bash
# Regression tests for kit behaviours that broke once (no network, no tool installs).
#   1. kit upgrade from < 0.11 keeps a customised shared skeleton when skeletons/<framework>/ is created
#   2. project CI "Task workflow gates": verifies tasks a PR finishes, skips tasks already finished on the base branch
# Usage: tests/regressions.sh [--jobs N | --shard i/N] [workdir]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; KIT="$ROOT/kit"
SHARD_IDX=0; SHARD_TOTAL=0; JOBS="${KIT_TEST_JOBS:-4}"; WORK_ARG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --jobs) [ $# -ge 2 ] || { echo "--jobs requires a value" >&2; exit 2; }; JOBS="$2"; shift 2 ;;
    --shard)
      [ $# -ge 2 ] || { echo "--shard requires i/N" >&2; exit 2; }
      case "$2" in
        [1-9]*/[1-9]*)
          SHARD_IDX="${2%%/*}"; SHARD_TOTAL="${2##*/}"
          case "$SHARD_IDX" in ''|*[!0-9]*) echo "invalid --shard '$2'" >&2; exit 2 ;; esac
          case "$SHARD_TOTAL" in ''|*[!0-9]*) echo "invalid --shard '$2'" >&2; exit 2 ;; esac
          [ "$SHARD_IDX" -ge 1 ] && [ "$SHARD_IDX" -le "$SHARD_TOTAL" ] || { echo "invalid --shard '$2' (expected 1<=i<=N)" >&2; exit 2; } ;;
        *) echo "invalid --shard '$2' (expected i/N)" >&2; exit 2 ;;
      esac
      shift 2 ;;
    -h|--help) sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) WORK_ARG="$1"; shift ;;
  esac
done
WORK="${WORK_ARG:-$(mktemp -d)}"; mkdir -p "$WORK"; WORK="$(cd "$WORK" && pwd -P)"   # absolute and resolved (macOS /var → /private/var): cases cd around, tools print real paths

if [ "$SHARD_TOTAL" -eq 0 ]; then
  case "$JOBS" in ''|*[!0-9]*) JOBS=4 ;; esac
  [ "$JOBS" -le 7 ] || JOBS=7
  if [ "$JOBS" -gt 1 ]; then
    pids=(); total_fail=0
    for s in $(seq 1 "$JOBS"); do
      rm -f "$WORK/.shard-$s/.fail" "$WORK/.shard-$s.log"
      "$0" --shard "$s/$JOBS" "$WORK/.shard-$s" >"$WORK/.shard-$s.log" 2>&1 &
      pids+=($!)
    done
    wrc=()
    for i in "${!pids[@]}"; do
      prc=0; wait "${pids[$i]}" || prc=$?
      wrc[$i]=$prc
    done
    for i in "${!pids[@]}"; do
      s=$((i + 1))
      [ -f "$WORK/.shard-$s.log" ] && cat "$WORK/.shard-$s.log"
      if [ -f "$WORK/.shard-$s/.fail" ]; then
        sf="$(cat "$WORK/.shard-$s/.fail")"
        total_fail=$((total_fail + sf))
        if [ "${wrc[$i]}" -ne 0 ] && [ "${sf:-0}" -eq 0 ]; then total_fail=$((total_fail + 1)); fi
      else
        total_fail=$((total_fail + 1))
      fi
    done
    printf '\n%d failure(s) — workdir %s\n' "$total_fail" "$WORK"
    [ "$total_fail" -eq 0 ]
    exit $?
  fi
fi
in_shard() { local n="$1"; [ "$SHARD_TOTAL" -le 1 ] && return 0; [ $(( (n - 1) % SHARD_TOTAL + 1 )) -eq "$SHARD_IDX" ]; }

export GIT_AUTHOR_NAME=kit GIT_AUTHOR_EMAIL=kit@example.invalid GIT_COMMITTER_NAME=kit GIT_COMMITTER_EMAIL=kit@example.invalid
export KIT_HARNESS_DETECT=repo   # --harness auto must not depend on which agent CLIs this machine has
export GIT_CONFIG_GLOBAL=/dev/null   # the developer's global git config (excludesFile, hooks…) must not hide or cause failures
unset CI GITHUB_ACTIONS GITHUB_EVENT_NAME GITHUB_HEAD_REF GITHUB_BASE_REF GITHUB_REF_NAME GITLAB_CI CI_MERGE_REQUEST_IID CI_MERGE_REQUEST_SOURCE_BRANCH_NAME CI_MERGE_REQUEST_TARGET_BRANCH_NAME CI_COMMIT_BRANCH 2>/dev/null || true
fail=0
# A check asserts what the output IS, not that every stage of its pipeline exited 0. With pipefail on, the very common
# `printf … | grep -q x` fails intermittently: grep -q exits at the first match and printf is killed by SIGPIPE (141),
# which pipefail then reports as the pipeline status. That raced and flaked on CI, so pipefail is off inside a check.
check() {
  local rc=0
  set +o pipefail; eval "$2" || rc=$?; set -o pipefail
  if [ $rc -eq 0 ]; then printf '  ok   %s\n' "$1"; else printf '  FAIL %s\n' "$1"; fail=$((fail+1)); fi
}
fresh() { rm -rf "$1" "$1".*; mkdir -p "$1"; }   # every case starts clean, so the script can re-run in the same workdir
sha() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1; else sha256sum "$1" | cut -d' ' -f1; fi; }
ad() { # ad <dir> "<setup shell>" [kit init args…] — an existing git repo (main), then kit init (no modules unless asked); log in <dir>.log
  local dir="$1" setup="$2"; shift 2; fresh "$dir"
  (cd "$dir" && git init -q -b main && eval "$setup")
  "$KIT" init "$dir" --yes --no-deps --no-setup --no-tools --modules none "$@" >"$dir.log" 2>&1 || true
}
commit_all() { (cd "$1" && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: base" --no-verify); }
yv() { sed -n "s/^$2:[[:space:]]*\([^ #]*\).*/\1/p" "$1/.agent/project.yaml" | head -n1; }
pv() { sed -n "s/^$2:[[:space:]]*//p" "$1/.agent/project.yaml" | head -n1; }   # whole value (yv stops at the first space)
hp() { git -C "$1" config --get core.hooksPath 2>/dev/null || true; }
fill_project() { perl -0pi -e 's/(<!--.*?-->)|\bTODO\b/defined $1 ? $1 : "x"/gse' "$1/.agent/context/PROJECT.md"; }   # what kit-inception / kit-onboard leave (the template comment, which says "TODO", stays)

# ---------------------------------------------------------------- 1. upgrade keeps customised skeletons
if in_shard 1; then
old_layout() { # turn a fresh Laravel install into the < 0.11 layout: framework skeleton in the shared folder, recorded in the manifest
  local d="$1" sk=".agent/stack/php/skeletons" f
  rm -rf "$d/$sk/laravel"
  for f in modular.txt layered.txt deptrac-modular.yaml; do cp "$ROOT/stacks/php/frameworks/laravel/skeletons/$f" "$d/$sk/$f"; done
  { grep -v " $sk/" "$d/.agent/kit.manifest"
    for f in modular.txt layered.txt deptrac-modular.yaml; do printf '%s  %s\n' "$(sha "$d/$sk/$f")" "$sk/$f"; done; } > "$d/m.tmp"
  mv "$d/m.tmp" "$d/.agent/kit.manifest"
}
laravel_project() { # laravel_project <dir> <customise:0|1>
  local d="$1"; fresh "$d"
  (cd "$d" && git init -q && printf '{"require":{"laravel/framework":"^11"}}\n' > composer.json && touch artisan)
  "$KIT" init "$d" --preset app --yes --no-deps --no-setup --no-tools >"$d.log" 2>&1
  old_layout "$d"
  [ "$2" = 1 ] && echo 'app/Custom/{{Module}}/   # USER EDIT' >> "$d/.agent/stack/php/skeletons/modular.txt"
  (cd "$d" && git add -A && git commit -qm "chore: kit 0.10 layout" --no-verify)
}
printf '\n== upgrade from < 0.11 keeps a customised skeleton\n'
d="$WORK/up-custom"; laravel_project "$d" 1
"$KIT" upgrade "$d" --allow-dirty >"$d.up1.log" 2>&1
sub="$d/.agent/stack/php/skeletons/laravel/modular.txt"
check "user edit carried into skeletons/laravel/"   "grep -q 'USER EDIT' '$sub'"
check "kit version offered as .kit-new"            "[ -f '$sub.kit-new' ]"
out="$(cd "$d" && .agent/scripts/kit-new module billing)"
check "kit-new module uses the customised skeleton" "printf '%s\n' \"\$out\" | grep -q 'app/Custom/Billing/'"
(cd "$d" && git add -A && git commit -qm "chore: upgrade" --no-verify)
"$KIT" upgrade "$d" --allow-dirty >"$d.up2.log" 2>&1
check "second upgrade keeps the edit"               "grep -q 'USER EDIT' '$sub'"
check "shared slot given back to the php skeleton"  "cmp -s '$d/.agent/stack/php/skeletons/modular.txt' '$ROOT/stacks/php/skeletons/modular.txt'"
check "no lingering conflict on the shared file"    "[ ! -e '$d/.agent/stack/php/skeletons/modular.txt.kit-new' ]"

printf '\n== upgrade from an OLDER framework skeleton version (hash only in stacks/skeleton-hashes.txt)\n'
d="$WORK/up-oldver"; laravel_project "$d" 1
sk=".agent/stack/php/skeletons/modular.txt"; oldh="$(printf 'an older laravel skeleton\n' | { shasum -a 256 2>/dev/null || sha256sum; } | cut -d' ' -f1)"
{ grep -v " $sk\$" "$d/.agent/kit.manifest"; printf '%s  %s\n' "$oldh" "$sk"; } > "$d/m.tmp" && mv "$d/m.tmp" "$d/.agent/kit.manifest"
{ cat "$ROOT/stacks/skeleton-hashes.txt"; printf '%s  php/laravel/modular.txt\n' "$oldh"; } > "$WORK/hashes.txt"
KIT_SKELETON_HASHES="$WORK/hashes.txt" "$KIT" upgrade "$d" --allow-dirty >"$d.up1.log" 2>&1
check "edit migrated although kit's file changed since" "grep -q 'USER EDIT' '$d/.agent/stack/php/skeletons/laravel/modular.txt'"

printf '\n== inherited framework (java-gradle + spring from java-maven): older version found under the owning stack\n'
d="$WORK/up-gradle"; fresh "$d"
(cd "$d" && git init -q && printf 'plugins { java }\n' > build.gradle.kts)
"$KIT" init "$d" --stack java-gradle::spring --yes --no-deps --no-setup --no-tools >"$d.log" 2>&1
sk=".agent/stack/java-gradle/skeletons"; rm -rf "$d/$sk/spring"
cp "$ROOT/stacks/java-maven/frameworks/spring/skeletons/modular.txt" "$d/$sk/modular.txt"; echo 'x/{{module}}/   # USER EDIT' >> "$d/$sk/modular.txt"
oldh="$(printf 'an older spring skeleton\n' | { shasum -a 256 2>/dev/null || sha256sum; } | cut -d' ' -f1)"
{ grep -v " $sk/" "$d/.agent/kit.manifest"; printf '%s  %s\n' "$oldh" "$sk/modular.txt"; } > "$d/m.tmp" && mv "$d/m.tmp" "$d/.agent/kit.manifest"
(cd "$d" && git add -A && git commit -qm "chore: 0.10 layout" --no-verify)
{ cat "$ROOT/stacks/skeleton-hashes.txt"; printf '%s  java-maven/spring/modular.txt\n' "$oldh"; } > "$WORK/hashes-gradle.txt"
KIT_SKELETON_HASHES="$WORK/hashes-gradle.txt" "$KIT" upgrade "$d" --allow-dirty >"$d.up1.log" 2>&1
check "gradle+spring edit migrated"                 "grep -q 'USER EDIT' '$d/$sk/spring/modular.txt'"

printf '\n== two frameworks on one stack (nestjs + react): the edited shared file was react'"'"'s → migrated once, no stale conflict\n'
d="$WORK/up-mono"; fresh "$d"
(cd "$d" && git init -q && mkdir -p backend frontend && printf '{"dependencies":{"@nestjs/core":"^10"}}\n' > backend/package.json \
  && printf '{"dependencies":{"react":"^18"}}\n' > frontend/package.json)
"$KIT" init "$d" --stack node:backend:nestjs,node:frontend:react --yes --no-deps --no-setup --no-tools >"$d.log" 2>&1
sk=".agent/stack/node/skeletons"; rm -rf "$d/$sk/nestjs" "$d/$sk/react"
for n in modular.txt layered.txt; do cp "$ROOT/stacks/node/frameworks/react/skeletons/$n" "$d/$sk/$n"; done   # 0.10: last framework won the slot
{ grep -v " $sk/" "$d/.agent/kit.manifest"; for n in modular.txt layered.txt; do printf '%s  %s\n' "$(sha "$d/$sk/$n")" "$sk/$n"; done; } > "$d/m.tmp" && mv "$d/m.tmp" "$d/.agent/kit.manifest"
echo 'src/features/{{module}}/extra/   # USER EDIT' >> "$d/$sk/modular.txt"
(cd "$d" && git add -A && git commit -qm "chore: 0.10 layout" --no-verify)
"$KIT" upgrade "$d" --allow-dirty >"$d.up1.log" 2>&1
check "react got the user's edit"                   "grep -q 'USER EDIT' '$d/$sk/react/modular.txt'"
check "nestjs got its own shipped skeleton"         "cmp -s '$d/$sk/nestjs/modular.txt' '$ROOT/stacks/node/frameworks/nestjs/skeletons/modular.txt'"
check "shared slot is node's, no stale .kit-new"    "cmp -s '$d/$sk/modular.txt' '$ROOT/stacks/node/skeletons/modular.txt' && [ ! -e '$d/$sk/modular.txt.kit-new' ]"

printf '\n== stacks/skeleton-hashes.txt lists every current framework skeleton\n'
missing=""; for p in "$ROOT"/stacks/*/frameworks/*/skeletons/*; do
  [ -f "$p" ] || continue; key="$(printf '%s' "$p" | sed -E 's#^.*/stacks/([^/]+)/frameworks/([^/]+)/skeletons/#\1/\2/#')"
  grep -qx "$(sha "$p")  $key" "$ROOT/stacks/skeleton-hashes.txt" || missing="$missing $key"; done
check "no missing hash (run scripts/skeleton-hashes.sh)${missing:+ —$missing}" "[ -z '$missing' ]"

printf '\n== upgrade from < 0.11 without edits takes the shipped skeleton\n'
d="$WORK/up-clean"; laravel_project "$d" 0
"$KIT" upgrade "$d" --allow-dirty >"$d.up1.log" 2>&1
sub="$d/.agent/stack/php/skeletons/laravel/modular.txt"
check "skeletons/laravel/ is kit's file"            "cmp -s '$sub' '$ROOT/stacks/php/frameworks/laravel/skeletons/modular.txt'"
check "no .kit-new"                                 "[ ! -e '$sub.kit-new' ]"

printf '\n== upgrade from < 0.11: an edited STACK skeleton is not copied into a framework folder (react had none before)\n'
d="$WORK/up-react"; fresh "$d"
(cd "$d" && git init -q && printf '{"dependencies":{"react":"^18"}}\n' > package.json)
"$KIT" init "$d" --preset app --yes --no-deps --no-setup --no-tools >"$d.log" 2>&1
rm -rf "$d/.agent/stack/node/skeletons/react"                 # 0.10: no react skeletons; shared = node's own, recorded in the manifest
grep -v ' .agent/stack/node/skeletons/react/' "$d/.agent/kit.manifest" > "$d/m.tmp" && mv "$d/m.tmp" "$d/.agent/kit.manifest"
echo 'src/edited/{{module}}/   # USER EDIT' >> "$d/.agent/stack/node/skeletons/modular.txt"
(cd "$d" && git add -A && git commit -qm "chore: 0.10 layout" --no-verify)
up="$("$KIT" upgrade "$d" --allow-dirty 2>&1)"
sub="$d/.agent/stack/node/skeletons/react/modular.txt"
check "react gets its own shipped skeleton"         "cmp -s '$sub' '$ROOT/stacks/node/frameworks/react/skeletons/modular.txt'"
check "the user is told the edit is not react's"    "printf '%s\n' \"\$up\" | grep -q \"is not react's skeleton\""
check "the edited shared skeleton is kept"          "grep -q 'USER EDIT' '$d/.agent/stack/node/skeletons/modular.txt'"
fi

# ---------------------------------------------------------------- legacy task files
if in_shard 2; then
printf '\n== a task file from an older template is not blocked by the new checklist / review gates\n'
d="$WORK/legacy"; fresh "$d"
(cd "$d" && git init -q && printf '{"name":"x","version":"1.0.0"}\n' > package.json)
"$KIT" init "$d" --stack node --modules none --yes --no-deps --no-setup --no-tools >"$d.log" 2>&1
perl -pi -e 's/^kit_version:.*/kit_version: 0.10.0/' "$d/.agent/project.yaml"   # the project was installed with 0.10 …
perl -ni -e 'print unless /^require_project_context:/' "$d/.agent/project.yaml"   # … so it has no require_project_context key either
out="$(cd "$d" && git add -A && git commit -qm "chore: init" --no-verify && git branch develop && git checkout -q develop \
  && .agent/scripts/kit-task new "Old task" >/dev/null && f="$(ls .agent/tasks/TASK-001-*.md)" \
  && perl -0pi -e 's/^template: [0-9]+\n//m; s/^- \[ \] [A-Z][^\n]*\n//mg; s/(## 2\. Clarifications\n)/$1None\n/' "$f" \
  && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1 \
  && perl -pi -e 's/^kit_version:.*/kit_version: 0.11.0/' .agent/project.yaml && git commit -qam "chore: upgrade kit to 0.11" --no-verify \
  && mkdir -p docs/notes && echo 'See US-99 (dangling id elsewhere in the repo).' > docs/notes/x.md \
  && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "legacy §2 accepted without the checklist"    "printf '%s\n' \"\$out\" | grep -q 'legacy task file without checklist'"
check "legacy task not asked for a review record"   "! printf '%s\n' \"\$out\" | grep -q 'no code review recorded'"
check "legacy task not asked for a source link"     "! printf '%s\n' \"\$out\" | grep -q 'links no source'"
check "legacy task not blocked by assumption/docs"  "! printf '%s\n' \"\$out\" | grep -qE 'unconfirmed assumptions|no spec / living doc'"
check "legacy task not blocked by repo-wide trace"  "! printf '%s\n' \"\$out\" | grep -q 'traceability errors'"
out="$(cd "$d" && f="$(ls .agent/tasks/TASK-001-*.md)" && perl -0pi -e 's/^(tags: .*\n)/$1template: 2\n/m' "$f" && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "template 2 enforces the checklist"           "printf '%s\n' \"\$out\" | grep -q 'tick every item of the checklist'"
check "template 2 asks for a review record"         "printf '%s\n' \"\$out\" | grep -q 'no code review recorded'"
rc=0; (cd "$d" && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 1 — oops" >/dev/null 2>&1) || rc=$?
check "review summary needs fixed/open for non-zero" "[ $rc -ne 0 ]"
out="$(cd "$d" && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 — fixed openspec delta, reopened nothing" >/dev/null \
  && .agent/scripts/kit-task checkpoint "Review: MAJOR 1 open (just a commit message)" >/dev/null 2>&1; { .agent/scripts/kit-task verify 2>&1 || true; })"
check "'openspec'/'reopen' words are not 'open'"     "printf '%s\n' \"\$out\" | grep -q '6 code review recorded'"
out="$(cd "$d" && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 2 open — later" >/dev/null; { .agent/scripts/kit-task verify 2>&1 || true; })"
check "an open MAJOR in the latest review blocks"   "printf '%s\n' \"\$out\" | grep -q 'open BLOCKER/MAJOR'"
out="$(cd "$d" && f="$(ls .agent/tasks/TASK-001-*.md)" && perl -0pi -e 's/^(## Progress log\n(?:<!--.*?-->\n)?)/$1- 2026-01-01 10:00 — Review: BLOCKER 0 · MAJOR 0 — looks good\n/ms' "$f" \
  && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "hand-written review line is not accepted"    "printf '%s\n' \"\$out\" | grep -q \"not written by 'kit-task review'\""

printf '\n== template 2 cannot be switched off by deleting the line; a customised _TEMPLATE.md still yields template 2\n'
out="$(cd "$d" && .agent/scripts/kit-task new "After the upgrade" >/dev/null && f="$(ls .agent/tasks/TASK-002-*.md)" \
  && perl -0pi -e 's/^template: [0-9]+\n//m' "$f" && { .agent/scripts/kit-task verify TASK-002 2>&1 || true; })"
check "deleted template line still enforces gates"  "printf '%s\n' \"\$out\" | grep -q 'tick every item of the checklist'"
out="$(cd "$d" && perl -0pi -e 's/^template: [0-9]+\n//m' .agent/tasks/_TEMPLATE.md && .agent/scripts/kit-task new "From custom template" >/dev/null \
  && grep -h '^template:' .agent/tasks/TASK-003-*.md)"
check "new task from a customised template is 2"    "[ \"\$out\" = 'template: 2' ]"
out="$(cd "$d" && perl -0pi -e 's/^- \[ \] [A-Z][^\n]*\n//mg' .agent/tasks/_TEMPLATE.md && .agent/scripts/kit-task new "Older template body" 2>&1 >/dev/null; grep -c '^- \[ \] ' .agent/tasks/TASK-004-*.md)"
check "checklist added when the template lacks it"  "printf '%s\n' \"\$out\" | tail -n1 | grep -qx 8"

printf '\n== a review goes stale when code changes after it; "Docs: none" accepts Markdown emphasis\n'
out="$(cd "$d" && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 — by test" >/dev/null && mkdir -p src && echo 'export const x = 1;' > src/later.js \
  && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "code after the review → stale"               "printf '%s\n' \"\$out\" | grep -q 'code changed after the last review'"
out="$(cd "$d" && git add -A && git commit -qm wip --no-verify && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 — before unicode" >/dev/null && echo 'export const y = 2;' > 'src/tài-khoản.js' \
  && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "a non-ASCII file name also makes it stale"   "printf '%s\n' \"\$out\" | grep -q 'code changed after the last review'"
rc=0; (cd "$d" && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 — uncommitted" >/dev/null 2>&1) || rc=$?
check "review refused while code is uncommitted"   "[ $rc -ne 0 ]"
out="$(cd "$d" && git add -A && git commit -qm wip --no-verify && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 — re-reviewed" >/dev/null && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "re-recorded review is current"               "printf '%s\n' \"\$out\" | grep -q '6 code review recorded'"
out="$(cd "$d" && f="$(ls .agent/tasks/TASK-001-*.md)" && perl -0pi -e 's/(## 7\. Result\n(?:<!--.*?-->\n)?)/$1- **Docs:** none — internal helper\n/s' "$f" \
  && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "'- **Docs:** none' accepted"                 "printf '%s\n' \"\$out\" | grep -q 'living docs updated with the code'"

printf '\n== the checklist gate: every box ticked (any number); a missing standard dimension only warns\n'
out="$(cd "$d" && f="$(ls .agent/tasks/TASK-002-*.md)" && perl -pi -e 's/^- \[ \] /- [x] /' "$f" && { .agent/scripts/kit-task verify TASK-002 2>&1 || true; })"
check "all boxes ticked → done"                    "printf '%s\n' \"\$out\" | grep -q '2 clarification checklist done'"
out="$(cd "$d" && f="$(ls .agent/tasks/TASK-002-*.md)" && perl -pi -e 's/^- \[x\] Numbers.*$/- [x] Something unrelated/' "$f" && { .agent/scripts/kit-task verify TASK-002 2>&1 || true; })"
check "a replaced dimension only warns"            "printf '%s\n' \"\$out\" | grep -q 'not in the checklist: Numbers' && printf '%s\n' \"\$out\" | grep -q '2 clarification checklist done'"
out="$(cd "$d" && f="$(ls .agent/tasks/TASK-002-*.md)" && perl -0pi -e 's/(- \[x\] Something unrelated\n)/$1- [ ] Task-specific: export format\n/' "$f" && { .agent/scripts/kit-task verify TASK-002 2>&1 || true; })"
check "an unticked task-specific item blocks"     "printf '%s\n' \"\$out\" | grep -q 'tick every item of the checklist'"
out="$(cd "$d" && f="$(ls .agent/tasks/TASK-002-*.md)" && perl -0pi -e 's/(- \[ \] Task-specific: export format\n)/$1* [ ] star bullet left open\n/' "$f" && perl -0pi -e 's/- \[ \] Task-specific: export format\n/- [x] Task-specific: export format\n/' "$f" && { .agent/scripts/kit-task verify TASK-002 2>&1 || true; })"
check "an unticked '*' item blocks too"             "printf '%s\n' \"\$out\" | grep -q 'tick every item of the checklist'"
out="$(cd "$d" && f="$(ls .agent/tasks/TASK-002-*.md)" && perl -0pi -e 's/\* \[ \] star bullet left open\n/1. [x] numbered item done\n+ [x] plus item done\n/' "$f" && { .agent/scripts/kit-task verify TASK-002 2>&1 || true; })"
check "ticked '1.' and '+' items pass"              "printf '%s\n' \"\$out\" | grep -q '2 clarification checklist done'"
fi

if in_shard 3; then
printf '\n== kit add fills an empty key in a CRLF project.yaml and keeps the CRLF ending\n'
c="$WORK/crlf"; fresh "$c"
(cd "$c" && git init -q && printf '{"name":"x","version":"1.0.0"}\n' > package.json)
"$KIT" init "$c" --stack node --modules none --yes --no-deps --no-setup --no-tools >"$c.log" 2>&1
perl -pi -e 's/^cmd_api:.*\n//; s/^(cmd_audit:.*)$/$1\ncmd_api:/' "$c/.agent/project.yaml" && perl -pi -e 's/\r?\n/\r\n/g' "$c/.agent/project.yaml"
"$KIT" add api --dir "$c" --yes >>"$c.log" 2>&1 || true
check "empty CRLF key filled"                        "grep -q \$'^cmd_api: npx .*\\r\$' \"\$c/.agent/project.yaml\""
check "key not duplicated"                           "[ \"\$(grep -c '^cmd_api:' \"\$c/.agent/project.yaml\")\" = 1 ]"

printf '\n== kit-trace: placeholder rows, real rows with < and ..., ids outside docs/ba, negative-path wording\n'
t="$WORK/trace"; fresh "$t"; mkdir -p "$t/.agent/scripts" "$t/docs/ba/stories" "$t/docs/architecture"
cp "$ROOT/core/.agent/scripts/lib.sh" "$ROOT/core/.agent/scripts/kit-trace" "$t/.agent/scripts/"
cp "$ROOT/modules/ba/files/docs/ba/REQUIREMENTS.md" "$t/docs/ba/"
printf '| BR-07 | Quantity must be > 0 and < 100 (inclusive ...) |\n| BR-08 | Returns List<Order> sorted |\n' >> "$t/docs/ba/REQUIREMENTS.md"
printf '| FR-05 | WHEN a user submits an order, the system SHALL email a receipt. | Event-driven | Must | G1 | `<US-NN>` |\n' >> "$t/docs/ba/REQUIREMENTS.md"
printf 'See BR-07, BR-08, FR-05. Uses BR-01 and NFR-02.\n' > "$t/docs/ba/notes.md"
printf '| NFR-09 | Redis cache |\n' > "$t/docs/architecture/SOLUTION.md"
story() { printf -- '---\nuse_case:\n---\n# %s\n## Acceptance criteria\n- AC1 — %s\n' "$1" "$2" > "$t/docs/ba/stories/$1-x.md"; }
story US-01 "Given a card When paying Then the payment failed message is shown"
story US-02 "If the card is declined Then an error banner shows"
story US-03 "Given a user When opening Then the dashboard shows if data exists"
story US-04 "Given a viewer
- AC2 — If the user lacks permission Then a 403 page shows"
printf '```text\r\nUS-71 inside a CRLF fence\r\n```\r\nUS-72 after the closed fence\r\n' > "$t/docs/ba/crlf.md"
printf 'See US-73 before.\n~~~\nUS-74 in a fence that is never closed\n' > "$t/docs/ba/unclosed.md"
printf '```x``` is inline code, not a fence\nUS-75 after an inline span\n' > "$t/docs/ba/inline.md"
out="$(cd "$t" && git init -q && { .agent/scripts/kit-trace 2>&1 || true; })"
check "id inside a CRLF fence is ignored"           "! printf '%s\n' \"\$out\" | grep -q 'US-71 is referenced'"
check "id after a closed CRLF fence is checked"     "printf '%s\n' \"\$out\" | grep -q 'US-72 is referenced'"
check "an inline code span is not a fence"   "printf '%s\n' \"\$out\" | grep -q 'US-75 is referenced'"
check "unclosed fence masks to end of file"         "! printf '%s\n' \"\$out\" | grep -q 'US-74 is referenced' && printf '%s\n' \"\$out\" | grep -q 'US-73 is referenced'"
check "real rows with < and ... define their ids"   "! printf '%s\n' \"\$out\" | grep -qE 'BR-0[78] is referenced'"
check "a filled row with a placeholder Stories cell" "! printf '%s\n' \"\$out\" | grep -q 'FR-05 is referenced'"
check "template placeholder rows define nothing"    "printf '%s\n' \"\$out\" | grep -q 'BR-01 is referenced' && printf '%s\n' \"\$out\" | grep -q 'NFR-02 is referenced'"
check "first-column id outside docs/ba is checked"  "printf '%s\n' \"\$out\" | grep -q 'NFR-09 is referenced'"
check "'failed' / 'If …' count as negative paths"   "! printf '%s\n' \"\$out\" | grep -qE 'US-0[124]-x.md +story has no negative'"
check "a lone lower-case 'if' does not"             "printf '%s\n' \"\$out\" | grep -qE 'US-03-x.md +story has no negative'"

# ---------------------------------------------------------------- CodeRabbit switch + git provider
printf '\n== kit-review-bot: on/off edits only reviews.auto_review.enabled; GitLab remotes are recognised\n'
b="$WORK/bot"; fresh "$b"; mkdir -p "$b/.agent/scripts"
cp "$ROOT/core/.agent/scripts/lib.sh" "$ROOT/core/.agent/scripts/kit-review-bot" "$b/.agent/scripts/"
BOT="$b/.agent/scripts/kit-review-bot"
(cd "$b" && git init -q)
out="$(cd "$b" && "$BOT" status 2>&1)"
check "no file → not set here"                       "printf '%s\n' \"\$out\" | grep -q 'not set here'"
(cd "$b" && "$BOT" off >/dev/null 2>&1)
check "off creates the file with enabled: false"     "grep -q 'enabled: false' \"\$b/.coderabbit.yaml\""
out="$(cd "$b" && "$BOT" status 2>&1)"
check "status says off"                              "printf '%s\n' \"\$out\" | grep -q 'automatic review: off'"
(cd "$b" && "$BOT" on >/dev/null 2>&1)
out="$(cd "$b" && "$BOT" status 2>&1)"
check "on flips it back"                             "printf '%s\n' \"\$out\" | grep -q 'automatic review: on' && grep -q 'enabled: true' \"\$b/.coderabbit.yaml\""
printf '# my config\nlanguage: vi-VN\nreviews:\n  profile: chill\n  auto_review:\n    drafts: false\n    enabled: true   # keep\n  path_filters:\n    - "!dist/**"\nchat:\n  enabled: true\n' > "$b/.coderabbit.yaml"
(cd "$b" && "$BOT" off >/dev/null 2>&1)
check "other keys and comments are kept"             "grep -q 'language: vi-VN' \"\$b/.coderabbit.yaml\" && grep -q 'profile: chill' \"\$b/.coderabbit.yaml\" && grep -q '# my config' \"\$b/.coderabbit.yaml\" && grep -q 'drafts: false' \"\$b/.coderabbit.yaml\""
check "only auto_review.enabled changed"             "grep -q '^    enabled: false' \"\$b/.coderabbit.yaml\" && grep -q '^  enabled: true' \"\$b/.coderabbit.yaml\""
printf 'reviews:\n  profile: chill\n' > "$b/.coderabbit.yaml"; before="$(cat "$b/.coderabbit.yaml")"
rc=0; (cd "$b" && "$BOT" off >/dev/null 2>&1) || rc=$?
check "reviews: without auto_review is not rewritten" "[ $rc -ne 0 ] && [ \"\$(cat \"\$b/.coderabbit.yaml\")\" = \"\$before\" ]"
printf 'language: en\n' > "$b/.coderabbit.yaml"; (cd "$b" && "$BOT" off >/dev/null 2>&1)
check "no reviews: block → appended"                 "grep -q 'language: en' \"\$b/.coderabbit.yaml\" && grep -q '^    enabled: false' \"\$b/.coderabbit.yaml\""
prov() { (cd "$b" && git remote remove origin 2>/dev/null; git remote add origin "$1"; . .agent/scripts/lib.sh; git_provider); }
check "gitlab.com remote → gitlab"                   "[ \"\$(prov https://gitlab.com/acme/app.git)\" = gitlab ]"
check "github.com remote → github"                   "[ \"\$(prov git@github.com:acme/app.git)\" = github ]"
printf 'git_provider: gitlab   # self-hosted\n' > "$b/.agent/project.yaml"
check "git_provider in project.yaml wins"            "[ \"\$(prov https://git.corp.example/acme/app.git)\" = gitlab ]"

# ---------------------------------------------------------------- hook managers (Husky / lefthook / …) coexist
printf '\n== kit init --hooks: an existing hook manager keeps ownership and calls the kit through kit-hook\n'
hk() { # hk <dir> [init args…] — a git repo with package.json, then kit init; log in <dir>.log
  local dir="$1"; shift; fresh "$dir"
  (cd "$dir" && git init -q -b main && printf '{"name":"x","version":"1.0.0"}\n' > package.json)
  [ -z "${PRE:-}" ] || (cd "$dir" && eval "$PRE")
  "$KIT" init "$dir" --stack node --modules none --yes --no-deps --no-setup --no-tools "$@" >"$dir.log" 2>&1 || true
}
H="$WORK/hk-husky"
PRE='mkdir -p .husky && printf "echo existing-hook-ran >> hook-ran.log" > .husky/pre-commit' hk "$H"
check "husky found → core.hooksPath left unset"     "[ -z \"\$(hp \"\$H\")\" ]"
check "your husky command is kept"                  "grep -q 'existing-hook-ran' \"\$H/.husky/pre-commit\""
check "kit call appended to an existing hook"       "[ \"\$(grep -c 'kit-hook pre-commit' \"\$H/.husky/pre-commit\")\" = 1 ]"
check "commit-msg / pre-push hook files created"    "grep -q 'kit-hook commit-msg \"\$1\"' \"\$H/.husky/commit-msg\" && grep -q 'kit-hook pre-push \"\$@\"' \"\$H/.husky/pre-push\" && [ -x \"\$H/.husky/pre-push\" ]"
"$KIT" init "$H" --stack node --modules none --yes --no-deps --no-setup --no-tools >/dev/null 2>&1 || true
check "running init again does not duplicate"       "[ \"\$(grep -c 'kit-hook' \"\$H/.husky/pre-commit\")\" = 1 ]"
# simulate Husky being active, then prove the whole chain: protected branch, commit message, and the user's own hook
(cd "$H" && git config core.hooksPath .husky && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: base" && git branch develop)
rc=0; (cd "$H" && git commit -q --allow-empty -m "chore: on main" >/dev/null 2>&1) || rc=$?
check "chain blocks a commit on a protected branch" "[ $rc -ne 0 ]"
(cd "$H" && git checkout -q -b feature/TASK-001-x)
rc=0; out="$(cd "$H" && git commit -q --allow-empty -m "bad message" 2>&1)" || rc=$?
check "chain enforces Conventional Commits"         "[ $rc -ne 0 ] && printf '%s\n' \"\$out\" | grep -q 'Conventional Commits'"
rc=0; (cd "$H" && rm -f hook-ran.log && git commit -q --allow-empty -m "chore(TASK-001): fine" >/dev/null 2>&1) || rc=$?
check "good commit passes and your hook also ran"   "[ $rc -eq 0 ] && grep -q existing-hook-ran \"\$H/hook-ran.log\""
out="$(cd "$H" && .agent/scripts/kit-doctor 2>&1 || true)"
check "kit-doctor accepts the chained hooks"        "printf '%s\n' \"\$out\" | grep -q 'chained through your hook manager'"
rc=0; (cd "$H" && .agent/scripts/kit-hook nonsense >/dev/null 2>&1) || rc=$?
check "kit-hook rejects an unknown hook name"       "[ $rc -eq 2 ]"

H="$WORK/hk-lefthook"; PRE='printf "pre-commit:\n  commands: {}\n" > lefthook.yml' hk "$H"
check "lefthook found → hooksPath unset, howto shown" "[ -z \"\$(hp \"\$H\")\" ] && grep -q 'lefthook.yml' \"\$H.log\" && grep -q 'kit-hook pre-push' \"\$H.log\""
H="$WORK/hk-husky-kit"; PRE='mkdir -p .husky' hk "$H" --hooks kit
check "--hooks kit overrides (with a warning)"      "[ \"\$(hp \"\$H\")\" = .agent/githooks ] && grep -q 'stop running' \"\$H.log\""
H="$WORK/hk-plain"; hk "$H"
check "no manager → kit owns hooks as before"       "[ \"\$(hp \"\$H\")\" = .agent/githooks ]"
H="$WORK/hk-keep"; hk "$H" --hooks keep
check "--hooks keep on a plain repo prints the lines" "[ -z \"\$(hp \"\$H\")\" ] && grep -q 'kit-hook commit-msg' \"\$H.log\""
rc=0; "$KIT" init "$WORK/hk-bad" --hooks nonsense >/dev/null 2>&1 || rc=$?
check "--hooks rejects other values"                "[ $rc -ne 0 ]"
fi

# ---------------------------------------------------------------- adopting an existing repo cleanly (lessons from a real GitLab data repo)
if in_shard 4; then
printf '\n== kit init in an existing repo: Git host, flow, hooks, configs and files the repo already has\n'

# --- Git host: a self-hosted GitLab whose URL does not say "gitlab", recognised by its pipeline file
A="$WORK/ad-gitlab"
ad "$A" 'printf "stages: [test]\nt:\n  script: [echo]\n" > .gitlab-ci.yml && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify && git remote add origin https://git.example.cloud/data/lakehouse.git && printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node --ci auto
check "pipeline file → git_provider: gitlab"        "[ \"\$(yv \"\$A\" git_provider)\" = gitlab ]"
check "no .github/ in a GitLab repo"                "[ ! -e \"\$A/.github\" ]"
check "MR + issue templates installed"              "[ -f \"\$A/.gitlab/merge_request_templates/Default.md\" ] && [ -f \"\$A/.gitlab/issue_templates/task.md\" ]"
check "your .gitlab-ci.yml is untouched"            "git -C \"\$A\" diff --quiet HEAD -- .gitlab-ci.yml && [ -z \"\$(git -C \"\$A\" status --porcelain .gitlab-ci.yml)\" ]"
check "runtime provider agrees"                     "[ \"\$(cd \"\$A\" && . .agent/scripts/lib.sh && git_provider)\" = gitlab ]"
A="$WORK/ad-github"; ad "$A" 'git remote add origin git@github.com:acme/app.git && printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node --ci auto
check "github remote → github files only"           "[ \"\$(yv \"\$A\" git_provider)\" = github ] && [ -f \"\$A/.github/workflows/ci.yml\" ] && [ ! -e \"\$A/.gitlab\" ]"
A="$WORK/ad-ci-default"
ad "$A" 'printf "stages: [test]\nt:\n  script: [echo]\n" > .gitlab-ci.yml && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify && git remote add origin https://git.example.cloud/data/lakehouse.git && printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node
check "default --ci none sets git_provider without creating CI templates" "[ \"\$(yv \"\$A\" git_provider)\" = gitlab ] && [ ! -e \"\$A/.gitlab\" ] && [ ! -e \"\$A/.gitlab-ci.kit.yml\" ] && [ ! -e \"\$A/.github\" ]"
commit_all "$A"; "$KIT" upgrade "$A" >"$A.up.log" 2>&1
check "upgrade preserves --ci none without adding CI templates" "[ ! -e \"\$A/.gitlab\" ] && [ ! -e \"\$A/.gitlab-ci.kit.yml\" ] && [ ! -e \"\$A/.github\" ]"
A="$WORK/ad-ci-multi"; ad "$A" 'mkdir -p api web && printf "[project]\nname=\"a\"\n" > api/pyproject.toml && printf "{\"name\":\"w\",\"version\":\"1\"}\n" > web/package.json' --stack python:api,node:web --provider gitlab
check "multi-stack GitLab with --ci none emits no kit-quality image note" "! grep -q 'need another image' \"\$A.log\""
A="$WORK/ad-none"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node --provider none
check "--provider none installs no host files"      "[ \"\$(yv \"\$A\" git_provider)\" = none ] && [ ! -e \"\$A/.github\" ] && [ ! -e \"\$A/.gitlab\" ]"
rc=0; "$KIT" init "$WORK/ad-bad" --provider svn >/dev/null 2>&1 || rc=$?
check "--provider rejects other values"             "[ $rc -ne 0 ]"

# --- flow: trunk-based when an existing repo has no develop; gitflow when it has one or is brand new
A="$WORK/ad-trunk"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack node
check "existing repo without develop → trunk"       "[ \"\$(yv \"\$A\" develop_branch)\" = main ] && ! git -C \"\$A\" show-ref -q --verify refs/heads/develop"
fill_project "$A"; commit_all "$A"; tip="$(git -C "$A" rev-parse main)"
(cd "$A" && .agent/scripts/kit-task new "Trunk task" >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
check "kit-task start branches from main"           "[ \"\$(git -C \"\$A\" rev-parse --abbrev-ref HEAD)\" = feature/TASK-001-trunk-task ] && [ \"\$(git -C \"\$A\" merge-base HEAD main)\" = \"$tip\" ]"
A="$WORK/ad-flow-develop"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify && git branch develop' --stack node
check "a develop branch → gitflow as before"        "[ \"\$(yv \"\$A\" develop_branch)\" = develop ]"
fill_project "$A"; commit_all "$A"; (cd "$A" && git checkout -q develop && git merge -q --ff-only main); dtip="$(git -C "$A" rev-parse develop)"
(cd "$A" && .agent/scripts/kit-task new "Null ngay tiep nhan" --type bug >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
(cd "$A" && .agent/scripts/kit-task new "测试任务" >/dev/null 2>&1)
check "a title with no Latin letters still gives a valid slug" "ls \"\$A\"/.agent/tasks/TASK-002-task.md >/dev/null 2>&1"
check "gitflow: --type bug → bugfix/TASK-… from develop" "case \"\$(git -C \"\$A\" rev-parse --abbrev-ref HEAD)\" in bugfix/TASK-001-null-ngay-tiep-nhan) true ;; *) false ;; esac && [ \"\$(git -C \"\$A\" merge-base HEAD develop)\" = \"$dtip\" ]"
A="$WORK/ad-flow-new"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node
check "brand-new repo → gitflow"                    "[ \"\$(yv \"\$A\" develop_branch)\" = develop ]"
A="$WORK/ad-flow-force"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack node --flow gitflow
check "--flow gitflow creates develop"              "git -C \"\$A\" show-ref -q --verify refs/heads/develop && [ \"\$(yv \"\$A\" develop_branch)\" = develop ]"

# --- hooks: a hand-written hook in .git/hooks is a hook setup too
A="$WORK/ad-rawhook"
ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && printf "#!/bin/sh\nexit 0\n" > .git/hooks/commit-msg && chmod +x .git/hooks/commit-msg' --stack node
check "hand-written .git/hooks kept (hooksPath unset)" "[ -z \"\$(hp \"\$A\")\" ] && grep -q 'keeping your' \"\$A.log\" && [ -x \"\$A/.git/hooks/commit-msg\" ]"

# --- configs and files the repo already has are not duplicated
A="$WORK/ad-dup"
ad "$A" 'mkdir -p ingestion/docker platform/compose && printf "[project]\nname=\"i\"\n" > ingestion/pyproject.toml && printf "line-length = 99\n" > ruff.toml && printf "FROM python:3.12\n" > ingestion/docker/Dockerfile && printf "services:\n  app: {}\n" > platform/compose/core.yml' --stack python:ingestion --modules devops
check "root ruff.toml → no second ruff.toml in ingestion/" "[ ! -e \"\$A/ingestion/ruff.toml\" ] && grep -q 'not adding a second' \"\$A.log\""
check "own Dockerfile kept, no generic one added"    "[ ! -e \"\$A/ingestion/Dockerfile\" ] && grep -q 'generic Dockerfile is not added' \"\$A.log\""
check "own compose file (core.yml in compose/) → no compose.yaml generated" "[ ! -e \"\$A/compose.yaml\" ] && grep -q 'not generating a second compose.yaml' \"\$A.log\" && [ \"\$(yv \"\$A\" compose_dir)\" = 'platform/compose' ] && [ \"\$(yv \"\$A\" compose_base)\" = 'core.yml' ]"
check "cmd_up / down / logs left empty"              "[ -z \"\$(yv \"\$A\" cmd_up)\" ] && [ -z \"\$(yv \"\$A\" cmd_down)\" ]"
A="$WORK/ad-nodup"; ad "$A" 'mkdir -p ingestion && printf "[project]\nname=\"i\"\n" > ingestion/pyproject.toml' --stack python:ingestion --modules devops
check "without them the kit's own files are added (base + dev/staging/prod compose)" "[ -f \"\$A/ingestion/ruff.toml\" ] && [ -f \"\$A/ingestion/Dockerfile\" ] && [ -f \"\$A/compose.yaml\" ] && [ -f \"\$A/compose/compose.dev.yaml\" ] && [ -f \"\$A/compose/compose.prod.yaml\" ] && [ -f \"\$A/compose/.env.prod.example\" ] && grep -q 'kit-compose' \"\$A/.agent/project.yaml\""
check "gitignore keeps .env.*.example while ignoring .env.dev/.env.prod" "git -C \"\$A\" check-ignore -q compose/.env.dev && git -C \"\$A\" check-ignore -q compose/.env.prod && ! git -C \"\$A\" check-ignore -q compose/.env.dev.example && ! git -C \"\$A\" check-ignore -q compose/.env.prod.example"
f_dev="$(cd "$A" && .agent/scripts/kit-compose --env dev files | tr '\n' ' ')"
f_prd="$(cd "$A" && .agent/scripts/kit-compose --env prod files | tr '\n' ' ')"
# dev gets a real compose/.env.dev at init (so `kit-run up` works); prod has only its template, which `config` accepts
check "kit-compose resolves base + profile overlay + the dev env file / the prod .example" "printf '%s' \"\$f_dev\" | grep -q -- '-f compose.yaml -f compose/compose.dev.yaml --env-file compose/.env.dev ' && printf '%s' \"\$f_prd\" | grep -q -- '-f compose.yaml -f compose/compose.prod.yaml --env-file compose/.env.prod.example'"
up_prd_rc=0; (cd "$A" && .agent/scripts/kit-compose --env prod up >/dev/null 2>&1) || up_prd_rc=$?
check "kit-compose refuses up when real .env.prod is absent" "[ $up_prd_rc -ne 0 ]"
ops_ok_rc=0; ops_ok_out="$(cd "$A" && PATH="/nonexistent:/usr/bin:/bin" .agent/scripts/kit-ops-lint 2>&1)" || ops_ok_rc=$?
printf '%s\n' 'DEV_ONLY_VAR=1' >> "$A/compose/.env.dev.example"
ops_fail_rc=0; ops_fail_out="$(cd "$A" && PATH="/nonexistent:/usr/bin:/bin" .agent/scripts/kit-ops-lint 2>&1)" || ops_fail_rc=$?
check "kit-ops-lint enforces .env.*.example parity across profiles" "[ $ops_ok_rc -eq 0 ] && printf '%s\n' \"\$ops_ok_out\" | grep -q 'env parity (compose/.env.prod.example)' && [ $ops_fail_rc -ne 0 ] && printf '%s\n' \"\$ops_fail_out\" | grep -q 'DEV_ONLY_VAR'"

# Symfony config/services.yaml must NOT be misdetected as Docker Compose
A_SYM="$WORK/sym-services"; fresh "$A_SYM"
(cd "$A_SYM" && git init -q -b main && mkdir -p config && printf '{"require":{"symfony/framework-bundle":"^7"}}\n' > composer.json && touch symfony.lock && printf "services:\n  _defaults:\n    autowire: true\n    autoconfigure: true\n" > config/services.yaml && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify)
"$KIT" init "$A_SYM" --preset app --yes --no-deps --no-setup --no-tools >"$A_SYM.log" 2>&1
check "Symfony config/services.yaml not misdetected as Docker Compose" "[ -f \"\$A_SYM/compose.yaml\" ] && [ \"\$(yv \"\$A_SYM\" compose_base)\" = 'compose.yaml' ]"

# DE multi-base compose + secrets-scan .env.*.sample/.template
A_DE="$WORK/de-compose"; fresh "$A_DE"
(cd "$A_DE" && git init -q -b main && mkdir -p platform/compose ingestion && printf "[project]\nname=\"i\"\n" > ingestion/pyproject.toml \
  && printf "services:\n  minio:\n    image: minio/minio:latest\n" > platform/compose/core.yml && printf "services:\n  spark:\n    image: spark:3.5\n" > platform/compose/spark.yml \
  && printf "services:\n  pg-local:\n    image: postgres:15\n" > platform/compose/local-serving.override.yml && printf "ENV=1\n" > platform/.env.example \
  && printf "ENV=dev\n" > platform/.env.dev.sample \
  && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify)
"$KIT" init "$A_DE" --preset data --harness codex --yes --no-deps --no-setup --no-tools >"$A_DE.log" 2>&1
de_files="$(cd "$A_DE" && .agent/scripts/kit-compose --env dev files | tr '\n' ' ')"
check "DE repo auto-wires multi-base compose_base + local-serving override without devops module" "printf '%s' \"\$de_files\" | grep -q -- '-f platform/compose/core.yml -f platform/compose/spark.yml -f platform/compose/local-serving.override.yml --env-file platform/.env.example'"
sec_de_rc=0; (cd "$A_DE" && .agent/scripts/kit-secrets-scan --all >/dev/null 2>&1) || sec_de_rc=$?
check "kit-secrets-scan permits .env.*.sample/.example templates" "[ $sec_de_rc -eq 0 ]"
for pr in data app; do   # presets pick modules, so these two run kit init without --modules none
  A="$WORK/ad-perf-$pr"; fresh "$A"; (cd "$A" && git init -q -b main && printf '{"name":"x","version":"1"}\n' > package.json)
  "$KIT" init "$A" --yes --no-deps --no-setup --no-tools --stack node --preset "$pr" >"$A.log" 2>&1 || true
done
check "app preset: k6 perf smoke + cmd_perf"         "[ -f \"\$WORK/ad-perf-app/perf/smoke.js\" ] && grep -q '^cmd_perf:[[:space:]]*if ' \"\$WORK/ad-perf-app/.agent/project.yaml\""
check "data preset: lean DE modules only (no perf/ba/sa/security)" "[ ! -e \"\$WORK/ad-perf-data/perf\" ] && ! grep -q '^cmd_perf:[[:space:]]*if ' \"\$WORK/ad-perf-data/.agent/project.yaml\" && [ -d \"\$WORK/ad-perf-data/.agent/plugins/data\" ] && [ ! -d \"\$WORK/ad-perf-data/.agent/plugins/ba\" ] && [ ! -d \"\$WORK/ad-perf-data/.agent/plugins/sa\" ] && [ ! -d \"\$WORK/ad-perf-data/.agent/plugins/security\" ]"

# --- the repo's own .gitignore may hide kit files: say so
A="$WORK/ad-ignored"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && printf "AGENTS.md\n.claude/\n" > .gitignore' --stack node --harness claude
check "ignored kit files are reported at install"    "grep -q 'ignores kit files' \"\$A.log\""
out="$(cd "$A" && .agent/scripts/kit-doctor 2>&1 || true)"
check "kit-doctor reports them too"                  "printf '%s\n' \"\$out\" | grep -q 'ignores kit files'"

# --- kit-doctor: `uv run <tool>` is fine when uv exists; dbt --target ci needs a ci target
UB="$WORK/uvbin"; rm -rf "$UB"; mkdir -p "$UB"; printf '#!/bin/sh\nexit 0\n' > "$UB/uv"; chmod +x "$UB/uv"
A="$WORK/ad-doctor"; ad "$A" 'mkdir -p ingestion transform && printf "[project]\nname=\"i\"\n" > ingestion/pyproject.toml && touch ingestion/uv.lock && printf "name: t\n" > transform/dbt_project.yml && printf "t:\n  outputs:\n    prod:\n      type: trino\n" > transform/profiles.yml' --stack python:ingestion,dbt:transform
out="$(cd "$A" && PATH="$UB:$PATH" .agent/scripts/kit-doctor 2>&1 || true)"
check "uv run <tool>: only uv is checked"            "! printf '%s\n' \"\$out\" | grep -q \"'ruff'\""
check "init leaves --target ci gates empty without a ci target" "! grep -q -- '--target ci' \"\$A/.agent/project.yaml\""
sed -i.bak 's#^cmd_build:.*#cmd_build: (cd transform \&\& dbt docs generate --target ci)#' "$A/.agent/project.yaml" && rm -f "$A/.agent/project.yaml.bak"
out="$(cd "$A" && PATH="$UB:$PATH" .agent/scripts/kit-doctor 2>&1 || true)"
check "a hand-set --target ci without the target is flagged" "printf '%s\n' \"\$out\" | grep -q \"no 'ci' target in profiles.yml\""
printf "t:\n  outputs:\n    ci:\n      type: duckdb\n" > "$A/transform/profiles.yml"
out="$(cd "$A" && PATH="$UB:$PATH" .agent/scripts/kit-doctor 2>&1 || true)"
check "with a ci target it is not"                   "! printf '%s\n' \"\$out\" | grep -q \"no 'ci' target in profiles.yml\""
check "a new project keeps every gate (mypy + its config)" "grep -q '^cmd_typecheck:.*mypy' \"\$WORK/ad-nodup/.agent/project.yaml\" && [ -f \"\$WORK/ad-nodup/ingestion/mypy.ini\" ]"

# --- existing repo (has commits): the repo is the reference — gates only for tools it uses, commands from its CI
printf '\n== kit init --mode existing: gates for the tools the repo uses, commands from its CI, no duplicate ignores\n'
EX_SETUP='mkdir -p ingestion transform platform tools && touch ingestion/uv.lock \
  && printf "[project]\nname = \"i\"\ndependencies = [\n  \"dbt-core>=1.8\",\n]\n[project.optional-dependencies]\ndev = [\n  \"pytest>=8\",\n  \"ruff>=0.5\",\n]\n" > ingestion/pyproject.toml \
  && printf "name: t\nprofile: t\n" > transform/dbt_project.yml && printf "t:\n  outputs:\n    prod:\n      type: trino\n" > transform/profiles.yml \
  && printf "packages:\n  - package: dbt-labs/dbt_utils\n    version: 1.1.1\n" > transform/packages.yml \
  && printf "stages: [lint, test]\npytest:\n  stage: test\n  script:\n    - cd ingestion\n    - uv run pytest -q --ignore=tests/live\n" > .gitlab-ci.yml \
  && printf "**/.venv/\n**/__pycache__/\n.env\n.env.*\n**/.env\n!**/.env.example\ndocs/\n" > .gitignore && printf "A=1\n" > platform/.env.example \
  && printf "repos:\n  - repo: local\n    hooks: []\n" > .pre-commit-config.yaml \
  && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify'
A="$WORK/ex-data"; ad "$A" "$EX_SETUP" --stack python:ingestion,dbt:transform
check "project.yaml: no trailing spaces (trailing-whitespace hooks)" "! grep -nE ' +\$' \"\$A/.agent/project.yaml\" \"\$A/.agent/kit.cmds\""
check "stack .gitignore lines live inside the kit block" "sed -n '/^# >>> agent-kit/,/^# <<< agent-kit/p' \"\$A/.gitignore\" | grep -qx 'dbt_packages/' && [ \"\$(grep -c '^# >>> agent-kit' \"\$A/.gitignore\")\" = 1 ]"
check "a repo with commits is adopted as existing"   "grep -q 'mode:       existing repo' \"\$A.log\""
check "mypy / pip-audit not used → gates empty, no mypy.ini" "[ -z \"\$(yv \"\$A\" cmd_typecheck)\" ] && [ -z \"\$(yv \"\$A\" cmd_audit)\" ] && [ ! -e \"\$A/ingestion/mypy.ini\" ] && grep -q 'does not use: mypy pip-audit' \"\$A.log\""
check "sqlfluff not used → no lint gate, no .sqlfluff" "! grep -q sqlfluff \"\$A/.agent/project.yaml\" && [ ! -e \"\$A/transform/.sqlfluff\" ]"
check "tools the repo uses keep their gates"        "grep -q '^cmd_lint:.*uv run ruff check' \"\$A/.agent/project.yaml\""
check "dev extra installed: uv sync --extra dev"     "grep -q '^cmd_install: (cd ingestion && uv sync --extra dev)' \"\$A/.agent/project.yaml\""
check "pytest gets the CI's --ignore flags"         "grep -q '^cmd_test:.*pytest -q --ignore=tests/live' \"\$A/.agent/project.yaml\""
check "dbt runs from the uv project that has dbt-core" "grep -q 'cd transform && uv run --project ../ingestion dbt deps' \"\$A/.agent/project.yaml\""
check "no ci target → no --target ci gates, said so" "! grep -q -- '--target ci' \"\$A/.agent/project.yaml\" && grep -q \"has no 'ci' target\" \"\$A.log\""
check "no evaluator package → cmd_arch empty"        "[ -z \"\$(yv \"\$A\" cmd_arch)\" ] && grep -q 'dbt_project_evaluator is not in packages.yml' \"\$A.log\""
check "env template elsewhere → no root .env.example" "[ ! -e \"\$A/.env.example\" ]"
check ".gitignore: covered patterns not repeated"     "! grep -qx '.venv/' \"\$A/.gitignore\" && ! grep -qx '__pycache__/' \"\$A/.gitignore\" && [ \"\$(grep -cx '.env' \"\$A/.gitignore\")\" = 1 ] && grep -qx '.agent/local/' \"\$A/.gitignore\""
check "the whole ignored docs/ is reported"          "grep 'ignores kit files' \"\$A.log\" | grep -q ' docs/'"
check "pre-commit howto installs commit-msg too"     "grep -q 'default_install_hook_types: \[pre-commit, commit-msg\]' \"\$A.log\" && grep -q 'stages: \[commit-msg\]' \"\$A.log\""
out="$(cd "$A" && .agent/scripts/kit-doctor 2>&1 || true)"
check "doctor points at the hook manager"           "printf '%s\n' \"\$out\" | grep -q 'hook manager does not call the kit'"
check "next steps: own branch, MR into main, no develop" "grep -q 'git switch -c chore/agent-kit-setup' \"\$A.log\" && grep -q 'MR into main' \"\$A.log\" && grep -q 'protect main (' \"\$A.log\""
mkdir -p "$A/ingestion/.venv/bin" && printf '#!/bin/sh\n' > "$A/ingestion/.venv/bin/ruff" && chmod +x "$A/ingestion/.venv/bin/ruff"
sed -i.bak 's#^cmd_typecheck:.*#cmd_typecheck: (cd ingestion \&\& uv run mypy .)#' "$A/.agent/project.yaml" && rm -f "$A/.agent/project.yaml.bak"
out="$(cd "$A" && PATH="$UB:$PATH" .agent/scripts/kit-doctor 2>&1 || true)"
check "doctor: uv run <tool> missing from .venv is flagged" "printf '%s\n' \"\$out\" | grep -q \"'mypy' is not in the uv environment of ingestion\" && ! printf '%s\n' \"\$out\" | grep -q \"'ruff' is not in\""
rm -rf "$A/ingestion/.venv"
(cd "$A" && git add -A && git reset -q -- '*.kit-new' && git -c core.hooksPath=/dev/null commit -qm "chore: add agent-kit" --no-verify && rm -f ./*.kit-new docs/*.kit-new)
"$KIT" upgrade "$A" --allow-dirty >"$A.up1.log" 2>&1 || true; "$KIT" upgrade "$A" --allow-dirty >"$A.up2.log" 2>&1 || true
check "kit upgrade (twice) does not bring skipped configs back" "[ ! -e \"\$A/ingestion/mypy.ini\" ] && [ ! -e \"\$A/transform/.sqlfluff\" ]"

# --- .claude/settings.json: the first backup is the user's original and survives later merges
A="$WORK/ex-settings"; ad "$A" 'mkdir -p .claude && printf "{\"permissions\":{\"allow\":[\"Bash(make ORIGINAL)\"]}}\n" > .claude/settings.json && printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack node --harness claude
jq '.permissions.allow += ["Bash(make mine)"]' "$A/.claude/settings.json" > "$A/s.tmp" && mv "$A/s.tmp" "$A/.claude/settings.json"
"$KIT" upgrade "$A" --allow-dirty >/dev/null 2>&1 || true
check "settings.json.bak-kit still holds the original" "jq -e '.permissions.allow == [\"Bash(make ORIGINAL)\"]' \"\$A/.claude/settings.json.bak-kit\" >/dev/null && grep -q 'make mine' \"\$A/.claude/settings.json\""
"$KIT" upgrade "$A" --allow-dirty >"$A.up2.log" 2>&1 || true
check "settings already merged: next upgrade writes and says nothing" "! grep -q 'merged hooks/permissions' \"\$A.up2.log\""
# a file of the user that got a .kit-new at init: once merged (.kit-new deleted), the same kit does not offer it again
A="$WORK/ex-kitnew"; ad "$A" 'printf "# my own rules\n" > AGENTS.md && printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack node
check "init: own AGENTS.md kept, kit version in .kit-new" "[ -f \"\$A/AGENTS.md.kit-new\" ] && grep -q 'my own rules' \"\$A/AGENTS.md\""
rm -f "$A/AGENTS.md.kit-new"; commit_all "$A"; "$KIT" upgrade "$A" >"$A.up.log" 2>&1 || true
check "merged .kit-new is not offered again by the same kit" "[ ! -e \"\$A/AGENTS.md.kit-new\" ] && grep -q ' AGENTS.md\$' \"\$A/.agent/kit.manifest\""
sed -i.bak 's/^[0-9a-f]*  AGENTS.md$/0000000000000000000000000000000000000000000000000000000000000000  AGENTS.md/' "$A/.agent/kit.manifest" && rm -f "$A/.agent/kit.manifest.bak"
commit_all "$A"; "$KIT" upgrade "$A" >"$A.up2.log" 2>&1 || true
check "…but is offered again when the kit's version changes" "[ -f \"\$A/AGENTS.md.kit-new\" ] && grep -q 'my own rules' \"\$A/AGENTS.md\""

# --- kit-migrate: kit-adopt-scan inventories old agent rules, links into them, secrets in docs, hidden files, own CI checks
printf '\n== kit-adopt-scan: inventory for kit-migrate (read-only, values never printed)\n'
A="$WORK/ex-migrate"
ad "$A" 'mkdir -p agent docs/nghiep-vu docs/tham-chieu docs/conventions tools/checks \
  && printf "# Rules\nSee agent/rules-security.md and agent/project.md\n" > AGENTS.md && printf "# Security\nnever log tokens\n" > agent/rules-security.md \
  && printf "# Project\n" > agent/project.md && printf "Read agent/rules-security.md first\n" > docs/nghiep-vu/flow.md \
  && printf "{\"client_secret\": \"Zq8vK2mN4pR7sT1w\"}\n" > docs/tham-chieu/api.postman_collection.json \
  && printf "db: postgres://etl:S3cretPw@db:5432/x\n" > docs/nghiep-vu/conn.md \
  && printf "volumes:\n  - ./config/.htpasswd:/etc/nginx/.htpasswd:ro\n" > docs/nghiep-vu/gateway.md \
  && printf "{\n  \"applicant_name\": \"Tran Thi Real\",\n  \"applicant_name\": \"Nguyen Van A (an danh) anonymous\",\n  \"automobile\": \"Toyota Camry\",\n  \"phone\": 0912345678\n}\n" > docs/nghiep-vu/api-sample.md \
  && printf "print(1)\n" > tools/checks/check_registry.py \
  && printf "stages: [test]\nchecks:\n  stage: test\n  script:\n    - python3 tools/checks/check_registry.py --token glpat-SeCrEt0123456789\n" > .gitlab-ci.yml \
  && printf "AGENTS.md\nagent/\ndocs/\n" > .gitignore && printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json \
  && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack node --ci auto --harness claude
before="$(git -C "$A" status --porcelain | sort)"
scan="$(cd "$A" && .agent/scripts/kit-adopt-scan 2>/dev/null || true)"
sec() { printf '%s\n' "$scan" | awk -v h="## $1." 'index($0, h) == 1 {f=1; next} /^## / {f=0} f'; }
check "§1 own AGENTS.md and agent/ found"             "sec 1 | grep -q '\`AGENTS.md\` .*your own' && sec 1 | grep -q '\`agent/\`.*2 files' && sec 1 | grep -q 'agent/rules-security.md'"
check "§2 every link into agent/ listed"             "sec 2 | grep -q 'AGENTS.md:2 → agent/rules-security.md' && sec 2 | grep -q 'docs/nghiep-vu/flow.md:1 → agent/rules-security.md'"
check "§3 own docs folders kept, not kit slots"      "sec 3 | grep -q 'docs/nghiep-vu/.*yours'"
check "§4 Postman export + secret-like values found" "sec 4 | grep -q 'api.postman_collection.json — file type' && sec 4 | grep -q 'conn.md:1 — password in URL'"
check "§4 a .htpasswd mount path is not a password"  "! sec 4 | grep -q 'gateway.md'"
check "§4 personal data in API samples is found"    "sec 4 | grep -q 'api-sample.md:2 — personal data (applicant_name)' && ! sec 4 | grep -q 'api-sample.md:3'"
check "§4 unquoted phone found, 'automobile' is not a phone" "sec 4 | grep -q 'api-sample.md:5 — personal data (phone)' && ! sec 4 | grep -q 'api-sample.md:4'"
check "§4 a risky file already out of Git is marked ok, not a to-do" "sec 4 | grep -q '^- docs/tham-chieu/api.postman_collection.json — file type, already kept out of Git (ok)'"
check "§4 never prints the values"                   "! printf '%s\n' \"\$scan\" | grep -q 'S3cretPw' && ! printf '%s\n' \"\$scan\" | grep -q 'Zq8vK2mN4pR7sT1w' && ! printf '%s\n' \"\$scan\" | grep -q 'Tran Thi Real'"
check "§5 the .gitignore lines that hide them"       "sec 5 | grep -q '.gitignore:1 .AGENTS.md.' && sec 5 | grep -q '.gitignore:3 .docs/.'"
check "§6 .kit-new left to merge"                    "sec 6 | grep -q 'AGENTS.md.kit-new'"
check "§7 kit pipeline not included yet"             "sec 7 | grep -q 'NOT included'"
check "§8 CI check no cmd_* covers"                  "sec 8 | grep -q 'tools/checks/check_registry.py'"
check "§8 never prints the CI command (tokens)"       "! printf '%s\n' \"\$scan\" | grep -q 'glpat-SeCrEt'"
check "§10 detects overlapping conventions folder"     "sec 10 | grep -q 'docs/conventions.*Overwrite/Keep'"
check "report saved in .agent/local (ignored)"       "[ -f \"\$A/.agent/local/adopt-scan.md\" ] && git -C \"\$A\" check-ignore -q .agent/local/adopt-scan.md"
check "read-only: git status unchanged"              "[ \"\$(git -C \"\$A\" status --porcelain | sort)\" = \"\$before\" ]"
check "kit-migrate skill installed for every harness" "[ -f \"\$A/.agent/skills/kit-migrate/SKILL.md\" ] && [ -L \"\$A/.claude/skills/kit-migrate\" ] && grep -q '\`kit-migrate\`' \"\$A/AGENTS.md.kit-new\""
out="$(cd "$A" && .agent/scripts/kit-doctor 2>&1 || true)"
check "doctor points at kit-migrate"                 "printf '%s\n' \"\$out\" | grep -q 'old agent rules next to the kit.s: agent/ AGENTS.md.kit-new — run the kit-migrate'"
check "init next steps name kit-migrate"             "grep -q 'run kit-migrate, then kit-onboard' \"\$A.log\""
A="$WORK/ex-clean"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack node
scan="$(cd "$A" && .agent/scripts/kit-adopt-scan 2>/dev/null || true)"
check "clean repo: nothing to migrate (including §10)"   "sec 1 | grep -q 'None found' && sec 2 | grep -q '^None' && sec 4 | grep -q 'Nothing found' && sec 10 | grep -q 'No overlapping'"
# §10 freshness audit flags stale docs dir & survives unborn HEAD (0 commits)
A_STALE="$WORK/ex-stale"; fresh "$A_STALE"
(cd "$A_STALE" && git init -q -b main && mkdir -p docs/legacy src && echo "old" > docs/legacy/a.md && git add -A && GIT_AUTHOR_DATE="2024-01-01T00:00:00Z" GIT_COMMITTER_DATE="2024-01-01T00:00:00Z" git -c core.hooksPath=/dev/null commit -qm "docs: old" --no-verify && echo "code" > src/app.py && git add -A && git -c core.hooksPath=/dev/null commit -qm "feat: code" --no-verify)
"$KIT" init "$A_STALE" --stack python --modules none --yes --no-deps --no-setup --no-tools >"$A_STALE.log" 2>&1
scan_stale="$(cd "$A_STALE" && .agent/scripts/kit-adopt-scan 2>/dev/null || true)"
check "§10 flags doc dirs older than codebase changes"    "printf '%s\n' \"\$scan_stale\" | awk '/^## 10\\./{f=1;next}/^## /{f=0}f' | grep -q 'docs/legacy/.*2024-01-01'"
A_UNBORN="$WORK/ex-unborn"; fresh "$A_UNBORN"; (cd "$A_UNBORN" && git init -q -b main && mkdir -p docs/old && echo "x" > docs/old/a.md)
"$KIT" init "$A_UNBORN" --stack python --modules none --yes --no-deps --no-setup --no-tools >"$A_UNBORN.log" 2>&1
unborn_rc=0; (cd "$A_UNBORN" && .agent/scripts/kit-adopt-scan >/dev/null 2>&1) || unborn_rc=$?
check "kit-adopt-scan survives unborn HEAD (0 commits)" "[ $unborn_rc -eq 0 ]"

A="$WORK/ex-new"; ad "$A" "$EX_SETUP" --stack python:ingestion,dbt:transform --mode new
check "--mode new: full set-up in an existing repo"  "grep -q '^cmd_typecheck:.*mypy' \"\$A/.agent/project.yaml\" && [ -f \"\$A/ingestion/mypy.ini\" ]"

# --- upgrading an install made by an older kit (the real case: a repo adopted before 0.13 got the full set-up)
printf '\n== kit upgrade of an existing repo: untouched cmd_* follow the kit, --mode existing re-adopts an old install\n'
A="$WORK/up-old"; ad "$A" "$EX_SETUP" --stack python:ingestion,dbt:transform --mode new
sed -i.bak '/^mode:/d' "$A/.agent/kit.lock" && rm -f "$A/.agent/kit.lock.bak" "$A/.agent/kit.cmds"          # = installed before 0.13
sed -i.bak -e 's#^cmd_lint:.*#cmd_lint: make lint#' \
  -e 's#^cmd_install:.*#cmd_install: (cd ingestion \&\& uv sync) \&\& (cd transform \&\& dbt deps)#' \
  -e 's#^cmd_test:.*#cmd_test: (cd ingestion \&\& uv run pytest -q) \&\& (cd transform \&\& dbt build --target ci --exclude package:dbt_project_evaluator)#' \
  "$A/.agent/project.yaml" && rm -f "$A/.agent/project.yaml.bak"   # what kit 0.12 generated, plus one user edit (make lint)
(cd "$A" && rm -f ./*.kit-new && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: add agent-kit" --no-verify)
"$KIT" upgrade "$A" >"$A.up1.log" 2>&1 || true
check "no mode in kit.lock: upgrade as new, say how to re-adopt" "grep -q 'kit upgrade --mode existing' \"\$A.up1.log\" && grep -q '^cmd_typecheck:.*mypy' \"\$A/.agent/project.yaml\""
check "old install: differing cmd_* only suggested"   "grep -q 'would set these commands differently' \"\$A.up1.log\" && grep -q '^cmd_install: (cd ingestion && uv sync) ' \"\$A/.agent/project.yaml\""
check "no baseline guessed for them in kit.cmds"     "! grep -q '^cmd_install:' \"\$A/.agent/kit.cmds\""
(cd "$A" && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: upgrade kit" --no-verify)
awk '/^# <<< agent-kit/ { print "my-own-dir/" } { print }' "$A/.gitignore" > "$A/gi.tmp" && mv "$A/gi.tmp" "$A/.gitignore"
(cd "$A" && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: own ignore" --no-verify)
"$KIT" upgrade "$A" --mode existing >"$A.up2.log" 2>&1 || true
check "--mode existing: kit's untouched mypy.ini / .sqlfluff removed" "[ ! -e \"\$A/ingestion/mypy.ini\" ] && [ ! -e \"\$A/transform/.sqlfluff\" ] && grep -q 'removed ingestion/mypy.ini' \"\$A.up2.log\""
check "--mode existing: commands as an existing-repo init" "[ -z \"\$(yv \"\$A\" cmd_typecheck)\" ] && grep -q '^cmd_test: (cd ingestion && uv run pytest -q --ignore=tests/live)\$' \"\$A/.agent/project.yaml\" && grep -q 'uv run --project ../ingestion dbt deps' \"\$A/.agent/project.yaml\""
check "a user-edited cmd_* is never replaced"         "grep -q '^cmd_lint: make lint\$' \"\$A/.agent/project.yaml\""
check "a line the user put in the kit block survives"  "grep -qx 'my-own-dir/' \"\$A/.gitignore\""
check "backup kept, mode stored in kit.lock"          "[ -f \"\$A/.agent/project.yaml.bak-kit\" ] && grep -q '^mode: existing' \"\$A/.agent/kit.lock\""
check ".gitignore kit block trimmed to what is not covered" "! sed -n '/>>> agent-kit/,/<<< agent-kit/p' \"\$A/.gitignore\" | grep -qx '.env' && grep -qx '.agent/local/' \"\$A/.gitignore\""
cp "$A/.agent/project.yaml" "$A.before"; "$KIT" upgrade "$A" --allow-dirty >"$A.up3.log" 2>&1 || true
check "next upgrade changes nothing more"             "cmp -s \"\$A/.agent/project.yaml\" \"\$A.before\" && [ ! -e \"\$A/ingestion/mypy.ini\" ] && ! grep -q 'removed ' \"\$A.up3.log\""
# kit.cmds: a value the user never edited follows the kit; an edited one stays
A="$WORK/up-cmds"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\",\"scripts\":{\"test\":\"x\"}}\n" > package.json' --stack node
check "init remembers generated commands (kit.cmds)" "grep -q '^cmd_test:' \"\$A/.agent/kit.cmds\" && grep -q '^mode: new' \"\$A/.agent/kit.lock\""
for k in cmd_test cmd_lint; do sed -i.bak "s#^$k:.*#$k: old-kit-$k#" "$A/.agent/project.yaml" "$A/.agent/kit.cmds"; done
sed -i.bak 's#^cmd_lint:.*#cmd_lint: my-own-lint#' "$A/.agent/project.yaml"; rm -f "$A"/.agent/*.bak
(cd "$A" && rm -f ./*.kit-new && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: base" --no-verify)
"$KIT" upgrade "$A" >"$A.up.log" 2>&1 || true
check "untouched cmd_* updated to the new kit's"     "! grep -q 'old-kit-cmd_test' \"\$A/.agent/project.yaml\" && grep -q '^cmd_test: ' \"\$A/.agent/project.yaml\""
check "edited cmd_* kept"                             "grep -q '^cmd_lint: my-own-lint\$' \"\$A/.agent/project.yaml\""

# ---------------------------------------------------------------- kit-dq (module data, playbook kit-da): read-only SQL checks
printf '\n== kit-dq: data checks correct / complete / fresh / clean, read-only, counts only\n'
if command -v sqlite3 >/dev/null 2>&1; then
  A="$WORK/dq"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node --modules data
  check "data module: kit-da skill, kit-dq, templates, cmd_sql key" "[ -x \"\$A/.agent/scripts/kit-dq\" ] && [ -f \"\$A/.agent/skills/kit-da/SKILL.md\" ] && [ -f \"\$A/.agent/templates/dq/fresh.sql\" ] && grep -q '^cmd_sql:' \"\$A/.agent/project.yaml\" && grep -q '^dq_dir: dq' \"\$A/.agent/project.yaml\""
  rc=0; out="$(cd "$A" && .agent/scripts/kit-dq run 2>&1)" || rc=$?
  check "no cmd_sql → clear error"                    "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'cmd_sql is empty'"
  sqlite3 "$A/dq.sqlite" "CREATE TABLE hs(ma TEXT, ten TEXT, so INT); INSERT INTO hs VALUES ('A1','NGUYEN SECRET',5),('A1','x',3),('B2','y',-1);"
  sed -i.bak 's#^cmd_sql:.*#cmd_sql: sqlite3 dq.sqlite#' "$A/.agent/project.yaml" && rm -f "$A/.agent/project.yaml.bak"
  (cd "$A" && .agent/scripts/kit-dq new hs clean dup-ma >/dev/null)
  check "kit-dq new: check from the dimension template" "grep -q 'dimension: clean (sạch) · dataset: hs' \"\$A/dq/hs/clean-dup-ma.sql\""
  printf -- '-- severity: error\n-- why: one row per ma\nSELECT ma, COUNT(*) FROM hs GROUP BY ma HAVING COUNT(*) > 1\n' > "$A/dq/hs/clean-dup-ma.sql"
  printf -- '-- severity: warn\n-- why: so is never negative\nSELECT ma FROM hs WHERE so < 0;\n' > "$A/dq/hs/correct-so.sql"
  printf -- '-- why: every row has a name\nSELECT ma FROM hs WHERE ten IS NULL\n' > "$A/dq/hs/complete-ten.sql"
  printf 'DELETE FROM hs\n' > "$A/dq/hs/clean-evil.sql"; printf 'SELECT 1; DROP TABLE hs\n' > "$A/dq/hs/clean-evil2.sql"
  printf 'SELECT 1 AS x \\! touch pwned\n' > "$A/dq/hs/clean-evil3.sql"
  printf -- "-- severity: warn\nSELECT ma FROM hs WHERE ten IN ('INSERT', 'DELETE') AND ma <> '--'\n" > "$A/dq/hs/correct-literals.sql"
  rc=0; out="$(cd "$A" && .agent/scripts/kit-dq run --report 2>&1)" || rc=$?
  check "duplicate key fails, warn only warns, pass is ok" "printf '%s\n' \"\$out\" | grep -q '^FAIL .*clean-dup-ma' && printf '%s\n' \"\$out\" | grep -q '^WARN .*correct-so' && printf '%s\n' \"\$out\" | grep -q '^ok .*complete-ten'"
  check "writes refused, table intact"                "printf '%s\n' \"\$out\" | grep -q '^REFUSED .*clean-evil.sql' && printf '%s\n' \"\$out\" | grep -q '^REFUSED .*clean-evil2.sql' && [ \"\$(sqlite3 \"\$A/dq.sqlite\" 'select count(*) from hs')\" = 3 ]"
  check "exit 1 on an error-severity failure"         "[ $rc -eq 1 ]"
  check "psql meta-command (backslash) refused"        "printf '%s\n' \"\$out\" | grep -q '^REFUSED .*clean-evil3.sql' && [ ! -e \"\$A/pwned\" ]"
  check "write keywords inside string literals are fine" "printf '%s\n' \"\$out\" | grep -q '^ok .*correct-literals.sql'"
  check "report has counts, never row values"         "grep -q 'clean-dup-ma.sql. | 1 |' \"\$A\"/docs/data/quality/*.md && ! grep -rq 'SECRET' \"\$A/docs/data/quality\" && ! printf '%s' \"\$out\" | grep -q SECRET"
  rc=0; out="$(cd "$A" && .agent/scripts/kit-dq run hs/complete-ten.sql 2>&1)" || rc=$?
  check "one check by path (the last file not matching is fine)" "[ $rc -eq 0 ] && printf '%s\n' \"\$out\" | grep -q '1 check(s): 0 failed'"
else printf '  skip kit-dq (sqlite3 not installed)\n'; fi

# ---------------------------------------------------------------- ui-design: vendored skill, optional module
printf '\n== ui-design: optional module, licence kept, no Apple guideline pages\n'
A="$WORK/ui-design"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node --modules ui-design --harness claude
check "ui-design: skill, licence and source are installed and linked" "[ -L \"\$A/.claude/skills/apple-design\" ] && grep -q '^name: apple-design' \"\$A/.claude/skills/apple-design/SKILL.md\" && grep -q 'MIT License' \"\$A/.agent/skills/apple-design/LICENSE\" && grep -q 'commit [0-9a-f]\{7\}' \"\$A/.agent/skills/apple-design/VENDORED.md\""
check "ui-design: AGENTS.md of the project names the module" "grep -q 'UI/UX design (\`ui-design\`)' \"\$A/AGENTS.md\""
check "ui-design: ships only the curated guide, not Apple's own pages" "[ \"\$(cd \"\$ROOT/modules/ui-design/files/.agent/skills/apple-design\" && find . -type f | LC_ALL=C sort | tr '\\n' ' ')\" = './LICENSE ./SKILL.md ./VENDORED.md ./references/code-audit.md ./references/cross-platform.md ./references/heritage.md ./references/hig/liquid-glass.md ./references/pt-br-copy.md ./references/tokens.md ./references/web-build.md ' ]"
check "ui-design: not in any preset" "grep -q '^default: false' \"\$ROOT/modules/ui-design/module.yaml\" && ! grep -E '^ +(app|data|platform|minimal)\\)' \"\$ROOT/kit\" | grep -q ui-design"

# ---------------------------------------------------------------- kit-catalog + kit-doc-coverage (module data)
printf '\n== kit-catalog / kit-doc-coverage: which data to use, and how much of it is documented\n'
A="$WORK/catalog"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node --modules data --harness claude
check "lakehouse decisions + failure modes shipped"   "[ -f \"\$A/.agent/rules/data/lakehouse.md\" ] && grep -q 'lakehouse.md' \"\$A/.agent/skills/kit-data/SKILL.md\""
check "catalog templates + kit-catalog skill installed" "for f in README entities metrics rules; do [ -f \"\$A/docs/data/catalog/\$f.md\" ] || exit 1; done && [ -L \"\$A/.claude/skills/kit-catalog\" ] && grep -q 'docs/data/catalog' \"\$A/.agent/skills/kit-da/SKILL.md\""
mkdir -p "$A/transform/target"; printf 'name: "lake"\nprofile: lake\n' > "$A/transform/dbt_project.yml"
cat > "$A/transform/target/manifest.json" <<'JSON'
{"nodes": {
  "model.lake.mart_a": {"resource_type": "model", "package_name": "lake", "name": "mart_a", "unique_id": "model.lake.mart_a",
    "original_file_path": "models/gold/mart_a.sql", "description": "Schools per day",
    "columns": {"ma_truong": {"description": "School code"}, "so_hs": {"description": "  "}}},
  "model.lake.silver_b": {"resource_type": "model", "package_name": "lake", "name": "silver_b", "unique_id": "model.lake.silver_b",
    "original_file_path": "models/silver/silver_b.sql", "description": "", "columns": {}},
  "model.dbt_utils.x": {"resource_type": "model", "package_name": "dbt_utils", "name": "x", "unique_id": "model.dbt_utils.x",
    "original_file_path": "models/x.sql", "description": "", "columns": {"c": {"description": ""}}},
  "test.lake.t": {"resource_type": "test", "package_name": "lake", "name": "t", "unique_id": "test.lake.t", "original_file_path": "tests/t.sql", "description": ""}},
 "sources": {"source.lake.raw.hs": {"package_name": "lake", "source_name": "raw", "name": "hs", "unique_id": "source.lake.raw.hs",
    "original_file_path": "models/bronze/sources.yml", "description": "Students from the provider", "columns": {}}}}
JSON
out="$(cd "$A" && .agent/scripts/kit-doc-coverage transform --list 2>&1 || true)"
check "per layer: objects and columns documented"     "printf '%s\n' \"\$out\" | grep -Eq '^gold +1 +1 \(100%\) +1/2 +\( 50%\)' && printf '%s\n' \"\$out\" | grep -Eq '^silver +1 +0 \(  0%\)'"
check "other packages and tests are not counted"      "printf '%s\n' \"\$out\" | grep -Eq '^TOTAL +3 +2 '"
check "--list names the gaps (blank description = missing)" "printf '%s\n' \"\$out\" | grep -q 'silver_b — no description' && printf '%s\n' \"\$out\" | grep -q 'mart_a — columns: so_hs'"
printf '{"nodes": {"model.lake.mart_a": {"columns": {"ma_truong": {}, "so_hs": {}, "nam_hoc": {}}}}, "sources": {}}\n' > "$A/transform/target/catalog.json"
out="$(cd "$A" && .agent/scripts/kit-doc-coverage transform --list 2>&1 || true)"
check "catalog.json: warehouse columns missing from .yml count too" "printf '%s\n' \"\$out\" | grep -Eq '^gold .* 1/3 ' && printf '%s\n' \"\$out\" | grep -q 'columns: nam_hoc,so_hs'"
rc=0; (cd "$A" && .agent/scripts/kit-doc-coverage transform --min 80 >/dev/null 2>&1) || rc=$?
check "--min fails below the threshold"               "[ $rc -eq 1 ]"
rc=0; (cd "$A" && .agent/scripts/kit-doc-coverage transform --min 30 >/dev/null 2>&1) || rc=$?
check "--min passes at or above it"                   "[ $rc -eq 0 ]"
fi

# ---------------------------------------------------------------- issue sync: GitLab (REST) and GitHub (gh) behind one interface
if in_shard 5; then
printf '\n== kit-task sync / pull: GitLab through its REST API (fake server), GitHub through gh (fake gh)\n'
issue_project() { # issue_project <dir> <provider> <remote-url> → a kit project on develop with git_provider set
  local dir="$1"; fresh "$dir"
  (cd "$dir" && git init -q -b main && printf '{"name":"x","version":"1.0.0"}\n' > package.json)
  "$KIT" init "$dir" --stack node --modules none --yes --no-deps --no-setup --no-tools >"$dir.log" 2>&1
  perl -pi -e "s/^git_provider:.*/git_provider: $2/" "$dir/.agent/project.yaml"
  (cd "$dir" && git add -A && git commit -qm "chore: init" --no-verify && git branch develop && git checkout -q develop && git remote add origin "$3")
}
rm -f "$WORK/gl.log" "$WORK/gl.port"
# output redirected: a server that kept the script's stdout open would hang `bash regressions.sh | grep …` forever if the script died early
python3 "$ROOT/tests/lib/fake-gitlab.py" "$WORK/gl.log" "$WORK/gl.port" >/dev/null 2>&1 & GLPID=$!
trap 'kill "$GLPID" 2>/dev/null || true' EXIT
for _ in $(seq 1 50); do [ -s "$WORK/gl.port" ] && break; sleep 0.1; done
GLP="$(cat "$WORK/gl.port" 2>/dev/null || echo 0)"
g="$WORK/glsync"; issue_project "$g" gitlab "http://127.0.0.1:$GLP/acme/app.git"
(cd "$g" && .agent/scripts/kit-task new "Alpha feature" --priority P1 >/dev/null)
gls() { (cd "$g" && GITLAB_TOKEN="${GLT:-secret-token}" .agent/scripts/kit-task "$@" 2>&1); }
gl() { jq -s -r "$1" "$WORK/gl.log"; }
rc=0; out="$(cd "$g" && env -u GITLAB_TOKEN -u GITLAB_PRIVATE_TOKEN .agent/scripts/kit-task sync 2>&1)" || rc=$?
check "no token → clear error, nothing sent"        "[ $rc -ne 0 ] && printf '%s\n' \"\$out\" | grep -q GITLAB_TOKEN && [ ! -s \"$WORK/gl.log\" ]"
gh2="$WORK/glhttp"; issue_project "$gh2" gitlab "http://gitlab.example.test/acme/app.git"
rc=0; out="$(cd "$gh2" && GITLAB_TOKEN=tok .agent/scripts/kit-task sync 2>&1)" || rc=$?
check "token never sent over plain http to a remote host" "[ $rc -ne 0 ] && printf '%s\n' \"\$out\" | grep -q 'refusing to send GITLAB_TOKEN over plain http'"
out="$(GLT=wrong gls sync TASK-001 || true)"
check "a rejected token is reported"                "printf '%s\n' \"\$out\" | grep -q 'HTTP 401'"
: > "$WORK/gl.log"; gls sync TASK-001 >/dev/null
check "issue created in the encoded project path"   "[ \"\$(gl '[.[]|select(.m==\"POST\" and (.p|endswith(\"/issues\")))|.p]|first')\" = '/api/v4/projects/acme%2Fapp/issues' ]"
check "title and labels sent"                       "[ \"\$(gl '[.[]|select(.m==\"POST\" and (.p|endswith(\"/issues\")))|.form]|first|[.title, (.labels|contains(\"status:todo\") and contains(\"priority:P1\"))]|@csv')\" = '\"[TASK-001] Alpha feature\",true' ]"
check "every request carried the token"             "[ \"\$(gl 'all(.[]; .token==\"secret-token\")')\" = true ]"
check "labels are created first"                    "[ \"\$(gl '[.[]|select(.p|endswith(\"/labels\"))]|length')\" -ge 15 ]"
check "the bugfix / ci / perf type labels exist too"  "grep -q 'type:bugfix' \"$WORK/gl.log\" && grep -q 'type:perf' \"$WORK/gl.log\""
check "number saved in .agent/tasks/.issues"        "grep -qx 'TASK-001=41' \"\$g/.agent/tasks/.issues\""
: > "$WORK/gl.log"; gls sync TASK-001 >/dev/null
check "second sync updates, adding/removing status" "[ \"\$(gl '[.[]|select(.m==\"PUT\")|.form]|first|[(.add_labels|contains(\"status:todo\")), (.remove_labels|contains(\"status:done\")), (.remove_labels|contains(\"status:todo\"))]|@csv')\" = 'true,true,false' ]"
perl -pi -e 's/^status: todo/status: done/' "$g"/.agent/tasks/TASK-001-*.md; : > "$WORK/gl.log"; gls sync TASK-001 >/dev/null
check "done → the GitLab issue is closed"           "[ \"\$(gl '[.[]|select(.form.state_event==\"close\")]|length')\" = 1 ]"
perl -pi -e 's/^status: done/status: todo/' "$g"/.agent/tasks/TASK-001-*.md; : > "$WORK/gl.log"; gls sync TASK-001 >/dev/null
check "back to todo → it is reopened"               "[ \"\$(gl '[.[]|select(.form.state_event==\"reopen\")]|length')\" = 1 ]"
out="$(gls pull 7)"
check "pull creates a task from the issue"          "ls \"\$g\"/.agent/tasks/TASK-002-*.md >/dev/null 2>&1 && grep -q '^type: bugfix' \"\$g\"/.agent/tasks/TASK-002-*.md && grep -q '^priority: P1' \"\$g\"/.agent/tasks/TASK-002-*.md && grep -q '^issue: 7' \"\$g\"/.agent/tasks/TASK-002-*.md && grep -q 'Users cannot log in' \"\$g\"/.agent/tasks/TASK-002-*.md && grep -q '^Source: gitlab issue #7' \"\$g\"/.agent/tasks/TASK-002-*.md"
out="$(gls pull 7 || true)"
check "pulling the same issue twice is refused"     "printf '%s\n' \"\$out\" | grep -q 'already linked'"
kill "$GLPID" 2>/dev/null || true; wait "$GLPID" 2>/dev/null || true

# GitHub keeps working through gh: the calls are the ones kit-task made before the provider refactor
FB="$WORK/fakebin"; rm -rf "$FB"; mkdir -p "$FB"
cat > "$FB/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
case "$1 $2" in
  "issue create") echo "https://github.com/acme/app/issues/12" ;;
  "issue view") if printf '%s' "$*" | grep -q 'json state'; then echo CLOSED; else printf '{"title":"T","body":"b","labels":[{"name":"bug"}]}\n'; fi ;;
esac
exit 0
GH
chmod +x "$FB/gh"
gh_="$WORK/ghsync"; issue_project "$gh_" github "https://github.com/acme/app.git"
(cd "$gh_" && .agent/scripts/kit-task new "Beta fix" --type fix >/dev/null)
export GH_LOG="$WORK/gh.log"; : > "$GH_LOG"
(cd "$gh_" && PATH="$FB:$PATH" .agent/scripts/kit-task sync TASK-001 >/dev/null 2>&1)
check "github create: same flags as before"         "grep -qx 'issue create --title \[TASK-001\] Beta fix --body-file .* --label status:todo --label type:fix --label priority:P2' \"\$GH_LOG\""
: > "$GH_LOG"; (cd "$gh_" && PATH="$FB:$PATH" .agent/scripts/kit-task sync-gh TASK-001 >/dev/null 2>&1)
check "github update: add/remove labels as before"  "grep -q 'issue edit 12 --title \[TASK-001\] Beta fix --body-file .* --add-label status:todo,type:fix,priority:P2 --remove-label status:in-progress,status:review,status:done,status:abandoned' \"\$GH_LOG\""
check "github: a closed issue is reopened (old name sync-gh works)" "grep -qx 'issue reopen 12' \"\$GH_LOG\""
unset GH_LOG

# ---------------------------------------------------------------- 2. CI gates (kit-ci) — one script behind GitHub Actions and GitLab CI
printf '\n== kit-ci task-gates: verify tasks this PR finishes, skip tasks finished on the base branch\n'
r="$WORK/ci"; rm -rf "$r" "$r.git"; mkdir -p "$r/.agent/tasks" "$r/.agent/scripts"
cp "$ROOT/core/.agent/scripts/kit-ci" "$ROOT/core/.agent/scripts/lib.sh" "$r/.agent/scripts/"
printf '#!/usr/bin/env bash\necho "VERIFY $2"\n' > "$r/.agent/scripts/kit-task"; chmod +x "$r/.agent/scripts/kit-task"
kci() { (cd "$r" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD="$1" .agent/scripts/kit-ci "$2" 2>&1); }
(
  cd "$r" && git init -q -b develop
  printf -- '---\nstatus: review\n---\n' > .agent/tasks/TASK-001-old.md
  printf -- '---\nstatus: todo\n---\n'   > .agent/tasks/TASK-002-new.md
  git add -A && git commit -qm init
  git clone -q --bare . "$r.git" && git remote add origin "$r.git" && git fetch -q
  git checkout -q -b chore/plan
  mkdir -p .agent/tasks/archive/2026-11 && git mv .agent/tasks/TASK-001-old.md .agent/tasks/archive/2026-11/
  sed -i.bak 's/review/done/' .agent/tasks/archive/2026-11/TASK-001-old.md && sed -i.bak 's/todo/review/' .agent/tasks/TASK-002-new.md
  rm -f .agent/tasks/*.bak .agent/tasks/archive/2026-11/*.bak && git commit -qam "chore: move"
)
out="$(kci chore/plan task-gates || true)"
check "task finished by this PR is verified"        "printf '%s\n' \"\$out\" | grep -q 'VERIFY TASK-002'"
check "task archived after its own PR is skipped"   "! printf '%s\n' \"\$out\" | grep -q 'VERIFY TASK-001'"
rc=0; out="$(kci feature/no-task task-gates)" || rc=$?
check "code branch without TASK-NNN fails"          "[ $rc -ne 0 ] && printf '%s\n' \"\$out\" | grep -q 'has no TASK-NNN'"
out="$(kci release/1.0 task-gates || true)"
check "release branch verifies nothing"            "! printf '%s\n' \"\$out\" | grep -q 'VERIFY'"
out="$(cd "$r" && KIT_CI_EVENT=push .agent/scripts/kit-ci task-gates 2>&1 || true)"
check "a plain push has no task gates"              "printf '%s\n' \"\$out\" | grep -q 'merge requests only\|pull / merge requests only'"

# a docs branch named after a task already finished on the base (docs/TASK-NNN-close) does not re-verify it (0.28)
(cd "$r" && git checkout -q develop && printf -- '---\nstatus: review\n---\n' > .agent/tasks/TASK-003-done.md && git add -A && git commit -qm "chore: t3" \
  && git -C "$r.git" fetch -q "$r" +develop:develop \
  && git checkout -q -b docs/TASK-003-close && sed -i.bak 's/review/done/' .agent/tasks/TASK-003-done.md && rm -f .agent/tasks/*.bak && git commit -qam "docs: close")
out="$(kci docs/TASK-003-close task-gates || true)"
check "a docs branch naming a task finished on the base does not re-verify it" "! printf '%s\n' \"\$out\" | grep -q 'VERIFY TASK-003' && printf '%s\n' \"\$out\" | grep -q 'already finished on develop'"

printf '\n== kit-ci scope: a docs-only PR skips install, lint, tests and build\n'
printf 'ci_docs_only_regex: ^(docs/|openspec/|\\.agent/(tasks|memory|context|rules|skills|checklists)/|[^/]+\\.md$)   # x\nci_docs_code_regex: ^docs/api/\n' > "$r/.agent/project.yaml"
sc() { # sc <branch> <file> — a branch off develop that changes only <file>; prints kit-ci scope for it as a PR
  (cd "$r" && git checkout -q develop && git checkout -q -B "$1" && mkdir -p "$(dirname "$2")" && echo "$RANDOM" >> "$2" && git add -A "$2" && git commit -qm "docs: x" \
    && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD="$1" .agent/scripts/kit-ci scope 2>/dev/null | tail -n1)
}
check "scope: docs/, task files and a root .md are docs-only" "[ \"\$(sc docs/a docs/guide.md)\" = code=false ] && [ \"\$(sc docs/b .agent/tasks/TASK-009-x.md)\" = code=false ] && [ \"\$(sc docs/c README.md)\" = code=false ]"
check "scope: docs/api/ (generated client) and code count as code" "[ \"\$(sc docs/d docs/api/openapi.yaml)\" = code=true ] && [ \"\$(sc feature/TASK-009-e src/a.js)\" = code=true ] && [ \"\$(sc docs/f frontend/README.md)\" = code=true ]"
out="$(cd "$r" && git checkout -q docs/a && KIT_CI_EVENT=push .agent/scripts/kit-ci scope 2>/dev/null | tail -n1)"
check "scope: a push to develop/main always runs everything" "[ \"\$out\" = code=true ]"
go="$WORK/ci.ghout"; : > "$go"
(cd "$r" && git checkout -q docs/a && GITHUB_OUTPUT="$go" KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=docs/a .agent/scripts/kit-ci scope >/dev/null 2>&1) || true
check "scope: the answer reaches \$GITHUB_OUTPUT (steps.scope.outputs.code)" "grep -qx 'code=false' \"\$go\""
printf 'ci_docs_only_regex:\n' > "$r/.agent/project.yaml"
check "scope: an empty ci_docs_only_regex turns it off" "[ \"\$(sc docs/g docs/other.md)\" = code=true ]"
printf 'ci_docs_only_regex: ^(docs/|[^/]+\\.md$)\n' > "$r/.agent/project.yaml"
(cd "$r" && git checkout -q develop && mkdir -p src && echo x > src/m.js && git add -A src && git commit -qm "chore: m" && git -C "$r.git" fetch -q "$r" +develop:develop \
  && git checkout -q -b docs/move && mkdir -p docs && git mv src/m.js docs/m.js && git commit -qm "docs: move")
out="$(cd "$r" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=docs/move .agent/scripts/kit-ci scope 2>/dev/null | tail -n1)"
check "scope: moving code into docs/ is a code change (review finding: renames)" "[ \"\$out\" = code=true ]"
rm -f "$r/.agent/project.yaml"; (cd "$r" && git checkout -q develop)

printf '\n== kit-ci guard: branch name and Conventional Commits (GitHub and GitLab variables are understood)\n'
printf '#!/usr/bin/env bash\nexit 0\n' > "$r/.agent/scripts/kit-secrets-scan"; cp "$r/.agent/scripts/kit-secrets-scan" "$r/.agent/scripts/kit-trace"; chmod +x "$r/.agent/scripts/kit-secrets-scan" "$r/.agent/scripts/kit-trace"
(cd "$r" && git checkout -q develop && git checkout -q -b feature/TASK-009-x && echo a > a.txt && git add -A && git commit -qm "bad subject here" --no-verify)
out="$(kci feature/TASK-009-x guard || true)"
check "a bad commit subject fails the guard"        "printf '%s\n' \"\$out\" | grep -q 'bad commit subject: bad subject here'"
out="$(kci wip/foo guard || true)"
check "a branch name outside <type>/ fails"         "printf '%s\n' \"\$out\" | grep -q \"type 'wip' is not one of\""
out="$(kci feature/Bad_Name guard || true)"
check "gitflow: description must be lowercase kebab-case" "printf '%s\n' \"\$out\" | grep -q 'lowercase-kebab-case'"
out="$(cd "$r" && KIT_CI_EVENT=pr KIT_CI_BASE=main KIT_CI_HEAD=feature/TASK-009-x .agent/scripts/kit-ci guard 2>&1 || true)"
check "gitflow: a feature cannot merge into main"   "printf '%s\n' \"\$out\" | grep -q 'only release/\* or hotfix/\* merge into main'"
(cd "$r" && git commit -q --amend -m "feat(TASK-009): add a thing" --no-verify)
rc=0; out="$(kci feature/TASK-009-x guard)" || rc=$?
check "good branch + subject pass"                  "[ $rc -eq 0 ]"
printf 'gitflow_enforce: warn\n' > "$r/.agent/project.yaml"
rc=0; out="$(kci wip/foo guard)" || rc=$?
check "gitflow_enforce: warn → CI warns, does not fail" "[ $rc -eq 0 ] && printf '%s\n' \"\$out\" | grep -q \"WARNING: branch 'wip/foo'\""
rm -f "$r/.agent/project.yaml"
rc=0; out="$(kci feat/bronze-all-string guard)" || rc=$?
check "gitflow: feat/ and bugfix/ are accepted"      "[ $rc -eq 0 ] && kci bugfix/TASK-010-null-date guard >/dev/null"
rc=0; out="$(cd "$r" && KIT_CI_EVENT=pr KIT_CI_BASE=main KIT_CI_HEAD=release/v1.2.0 .agent/scripts/kit-ci guard 2>&1)" || rc=$?
check "gitflow: release/* into main passes the name and direction checks" "! printf '%s\n' \"\$out\" | grep -q 'gitflow:' && ! printf '%s\n' \"\$out\" | grep -q \"branch 'release\""
rc=0; out="$(cd "$r" && GITLAB_CI=true CI_MERGE_REQUEST_IID=7 CI_MERGE_REQUEST_SOURCE_BRANCH_NAME=wip/gl CI_MERGE_REQUEST_TARGET_BRANCH_NAME=develop .agent/scripts/kit-ci guard 2>&1)" || rc=$?
check "GitLab MR variables are read"                "[ $rc -ne 0 ] && printf '%s\n' \"\$out\" | grep -q \"branch 'wip/gl'\""
rc=0; out="$(cd "$r" && GITHUB_ACTIONS=true GITHUB_EVENT_NAME=pull_request GITHUB_HEAD_REF=wip/gh GITHUB_BASE_REF=develop .agent/scripts/kit-ci guard 2>&1)" || rc=$?
check "GitHub PR variables are read"                "[ $rc -ne 0 ] && printf '%s\n' \"\$out\" | grep -q \"branch 'wip/gh'\""

printf '\n== GitLab pipeline: installed with the stack image and setup; your own .gitlab-ci.yml is never edited\n'
A="$WORK/gl-new"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node --provider gitlab --ci auto
check "no pipeline yet → .gitlab-ci.yml is installed" "[ -f \"\$A/.gitlab-ci.yml\" ] && [ ! -e \"\$A/.gitlab-ci.kit.yml\" ]"
check "image and setup are filled in, no placeholder left" "grep -q 'image: node:22' \"\$A/.gitlab-ci.yml\" && grep -q -- '- corepack enable' \"\$A/.gitlab-ci.yml\" && ! grep -q '@@' \"\$A/.gitlab-ci.yml\""
check "all four jobs are defined (valid YAML)"      "ruby -ryaml -e 'd = YAML.load_file(ARGV[0]); exit(%w[kit-guard kit-quality kit-sast kit-deps].all? { |j| d.key?(j) } ? 0 : 1)' \"\$A/.gitlab-ci.yml\""
check "every gate goes through kit-ci"              "grep -q 'kit-ci guard' \"\$A/.gitlab-ci.yml\" && grep -q 'kit-ci task-gates' \"\$A/.gitlab-ci.yml\" && grep -q 'kit-ci api' \"\$A/.gitlab-ci.yml\""
commit_all "$A"; (cd "$A" && "$KIT" upgrade . --allow-dirty >"$A.up.log" 2>&1 || true)
check "upgrade keeps the pipeline stable"           "[ -z \"\$(git -C \"\$A\" status --porcelain)\" ] && [ ! -e \"\$A/.gitlab-ci.yml.kit-new\" ]"
A="$WORK/gl-own"; ad "$A" 'printf "stages: [test]\nmine:\n  script: [echo mine]\n" > .gitlab-ci.yml && printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node --ci auto
check "own pipeline untouched, kit's written beside it" "grep -q 'echo mine' \"\$A/.gitlab-ci.yml\" && ! grep -q kit-guard \"\$A/.gitlab-ci.yml\" && grep -q 'kit-guard' \"\$A/.gitlab-ci.kit.yml\" && grep -q 'local: .gitlab-ci.kit.yml' \"\$A.log\""
for stk in python go; do   # every stack resolves to a real image
  B="$WORK/gl-$stk"; ad "$B" 'printf "[project]\nname=\"x\"\n" > pyproject.toml; printf "module x\n" > go.mod' --stack $stk --provider gitlab --ci auto
  check "$stk stack image in the pipeline"          "grep -qE '^  image: (python:3.12|golang:1.23)\$' \"\$B/.gitlab-ci.yml\""
done


# ---------------------------------------------------------------- review findings (fresh-context review of the multi-host branch)
printf '\n== review findings: global excludes, anchored ignores, multi-stack GitLab, build plugins, TypeScript, dbt evaluator, http token\n'
GX="$WORK/gx"; rm -rf "$GX"; mkdir -p "$GX"; printf '.env\n' > "$GX/excludes"; printf '[core]\n\texcludesFile = %s\n' "$GX/excludes" > "$GX/config"
A="$WORK/rv-global"; fresh "$A"; (cd "$A" && git init -q -b main && printf '{"name":"x","version":"1"}\n' > package.json)
GIT_CONFIG_GLOBAL="$GX/config" "$KIT" init "$A" --yes --no-deps --no-setup --no-tools --modules none --stack node >"$A.log" 2>&1 || true
check "a global excludesFile does not drop .env from the repo" "sed -n '/^# >>> agent-kit/,/^# <<< agent-kit/p' \"\$A/.gitignore\" | grep -qx '.env'"
A="$WORK/rv-anchored"; ad "$A" 'printf "/.env\n/secrets/\n" > .gitignore && printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node
check "root-anchored /.env does not stand in for .env at any depth" "git -C \"\$A\" check-ignore -q svc/.env && git -C \"\$A\" check-ignore -q svc/secrets/x"
A="$WORK/rv-glmulti"; ad "$A" 'mkdir -p api web && printf "[project]\nname=\"a\"\n" > api/pyproject.toml && printf "{\"name\":\"w\",\"version\":\"1\"}\n" > web/package.json' --stack python:api,node:web --provider gitlab --ci auto
check "GitLab multi-component: separate per-component jobs, guard has no stack setup, node setup only in node job" "ruby -ryaml -e 'd = YAML.load_file(ARGV[0]); exit(%w[kit-guard kit-quality-api kit-quality-web kit-quality-gates kit-sast kit-deps].all? { |j| d.key?(j) } && d[\"kit-quality-api\"][\"image\"] =~ /^python:/ && d[\"kit-quality-web\"][\"image\"] =~ /^node:/ ? 0 : 1)' \"\$A/.gitlab-ci.yml\" && ! awk '/^kit-guard:/,/^kit-quality-api:/' \"\$A/.gitlab-ci.yml\" | grep -q 'pip install' && ! awk '/^kit-quality-api:/,/^kit-quality-web:/' \"\$A/.gitlab-ci.yml\" | grep -q 'corepack enable' && awk '/^kit-quality-web:/,/^kit-quality-gates:/' \"\$A/.gitlab-ci.yml\" | grep -q 'corepack enable'"
A="$WORK/rv-gradle"; ad "$A" 'printf "plugins { id \"java\" }\n" > build.gradle && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack java-gradle
check "existing Gradle repo: no gates for plugins it lacks" "[ -z \"\$(yv \"\$A\" cmd_format_check)\" ] && [ -z \"\$(yv \"\$A\" cmd_lint)\" ] && [ -z \"\$(yv \"\$A\" cmd_audit)\" ] && [ -z \"\$(yv \"\$A\" cmd_arch)\" ] && grep -qE '^cmd_test: (./gradlew|gradle) ' \"\$A/.agent/project.yaml\" && grep -q 'does not use: spotless' \"\$A.log\""
A="$WORK/rv-gradle2"; ad "$A" 'printf "plugins { id \"java\"\n id \"com.diffplug.spotless\" version \"6.25.0\" }\n" > build.gradle && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack java-gradle
check "…and keeps the ones it has (spotless)"       "grep -qE '^cmd_format_check: (./gradlew|gradle) --no-daemon spotlessCheck' \"\$A/.agent/project.yaml\""
A="$WORK/rv-ts"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\",\"devDependencies\":{\"typescript\":\"5.6.0\"}}\n" > package.json && printf "{}\n" > tsconfig.json && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack node
check "existing TypeScript repo keeps its typecheck gate" "grep -q '^cmd_typecheck: npx --no-install tsc --noEmit' \"\$A/.agent/project.yaml\""
A="$WORK/rv-dbt"; ad "$A" 'printf "name: t\nprofile: t\n" > dbt_project.yml && printf "t:\n  outputs:\n    ci:\n      type: duckdb\n" > profiles.yml && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack dbt
check "existing dbt repo without packages.yml: no evaluator gate" "[ -z \"\$(yv \"\$A\" cmd_arch)\" ] && grep -q 'dbt_project_evaluator is not in packages.yml' \"\$A.log\""
A="$WORK/rv-hint"; ad "$A" 'printf "stages: [test]\nmine:\n  script: [echo mine]\n" > .gitlab-ci.yml && printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node --provider gitlab --ci auto
check "new project: gitflow_enforce: block"          "grep -q '^gitflow_enforce: block' \"\$A/.agent/project.yaml\""
sed -i.bak '/^gitflow_enforce:/d; /^branch_exempt_regex:/d' "$A/.agent/project.yaml" && rm -f "$A/.agent/project.yaml.bak"   # = installed by 0.13
commit_all "$A"; "$KIT" upgrade "$A" >"$A.up.log" 2>&1 || true
check "upgrade repeats the GitLab include hint"     "grep -q 'local: .gitlab-ci.kit.yml' \"\$A.up.log\""
check "upgraded project: gitflow_enforce: warn (CI warns, does not block)" "grep -q '^gitflow_enforce: warn' \"\$A/.agent/project.yaml\""
A="$WORK/rv-husky4"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\",\"husky\":{\"hooks\":{\"pre-commit\":\"echo\"}}}\n" > package.json' --stack node
check "Husky v4 (package.json hooks): how-to, no .husky/ written" "[ ! -e \"\$A/.husky\" ] && grep -q 'kit-hook pre-commit' \"\$A.log\""


# ---------------------------------------------------------------- gitflow rules (lib.sh) under different configurations
printf '\n== gitflow rules: names, merge directions, staging, trunk, tool branches, protection\n'
G="$WORK/gf"; fresh "$G"; (cd "$G" && git init -q && mkdir -p .agent/scripts release/x && cp "$ROOT/core/.agent/scripts/lib.sh" .agent/scripts/)
gf() { (cd "$G" && bash -c 'source .agent/scripts/lib.sh; "$@"' _ "$@"); }   # gf <function> <args…>
printf 'main_branch: main\ndevelop_branch: develop\n' > "$G/.agent/project.yaml"
check "tool branches are exempt (dependabot, renovate, GitHub revert)" "[ -z \"\$(gf branch_name_problem dependabot/npm_and_yarn/lodash-4.17.21)\" ] && [ -z \"\$(gf branch_name_problem revert-123-feature/x)\" ] && [ -z \"\$(gf merge_target_problem revert-12-release/v1 main)\" ]"
check "versions only for release/hotfix; back-merge-v1.2.0 is fine" "[ -n \"\$(gf branch_name_problem feature/1.2)\" ] && [ -z \"\$(gf branch_name_problem chore/back-merge-v1.2.0)\" ] && [ -z \"\$(gf branch_name_problem hotfix/v1.4.1)\" ]"
check "names longer than branch_max_len are refused" "gf branch_name_problem feature/TASK-001-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa | grep -q 'longer than 60'"
check "hotfix → main and main → develop (back-merge) are allowed" "[ -z \"\$(gf merge_target_problem hotfix/v1.4.1 main)\" ] && [ -z \"\$(gf merge_target_problem main develop)\" ]"
check "develop → main is told to go through a release" "gf merge_target_problem develop main | grep -q 'cut a release'"
check "release/* stays protected even with a release/ folder in the repo" "gf is_protected release/v1 && ! gf is_protected staging"
printf 'main_branch: main\ndevelop_branch: develop\nstaging_branch: staging\n' > "$G/.agent/project.yaml"
check "staging: only develop / release / hotfix go there; staging → main ok" "gf merge_target_problem feature/x staging | grep -q 'only develop' && [ -z \"\$(gf merge_target_problem develop staging)\" ] && [ -z \"\$(gf merge_target_problem release/v1.0.0 staging)\" ] && [ -z \"\$(gf merge_target_problem staging main)\" ] && gf is_protected staging"
printf 'main_branch: main\ndevelop_branch: main\n' > "$G/.agent/project.yaml"
check "trunk-based: feature → main is fine"          "[ -z \"\$(gf merge_target_problem feature/TASK-1-x main)\" ]"

# ---------------------------------------------------------------- safe deploys (0.15): data-deploy checklist, runbook prerequisites + stop criteria
printf '\n== safe deploys: data checklist installed and linked, runbook asks for prerequisites and rollback triggers\n'
A="$WORK/dd-data"; fresh "$A"; (cd "$A" && git init -q -b main)
"$KIT" init "$A" --yes --no-deps --no-setup --no-tools --modules data,devops --stack python >"$A.log" 2>&1
check "module data installs the data-deploy checklist" "[ -s \"\$A/.agent/checklists/data-deploy.md\" ]"
check "release.md and kit-data point to it"           "grep -q 'checklists/data-deploy.md' \"\$A/.agent/checklists/release.md\" && grep -q 'checklists/data-deploy.md' \"\$A/.agent/skills/kit-data/SKILL.md\""
(cd "$A" && .agent/scripts/kit-new runbook "Deploy gold" >/dev/null)
rb="$A/docs/platform/runbooks/deploy-gold.md"
check "new runbook has prerequisites and stop criteria before the steps" "[ \"\$(grep -E '^## (Prerequisites and access|Stop and roll back when|Diagnose)\$' \"\$rb\" | tr '\n' '|')\" = '## Prerequisites and access|## Stop and roll back when|## Diagnose|' ]"
A="$WORK/dd-nodata"; fresh "$A"; (cd "$A" && git init -q -b main)
"$KIT" init "$A" --yes --no-deps --no-setup --no-tools --modules devops --stack python >"$A.log" 2>&1
check "point of no return stays visible once comments are stripped" "(cd \"\$A\" && .agent/scripts/kit-new runbook \"Visible\" >/dev/null) && perl -0pe 's/<!--.*?-->//gs' \"\$A/docs/platform/runbooks/visible.md\" | grep -q 'Point of no return.*who approves'"
B="$WORK/dd-dataonly"; fresh "$B"; (cd "$B" && git init -q -b main)
"$KIT" init "$B" --yes --no-deps --no-setup --no-tools --modules data --stack python >"$B.log" 2>&1
check "data without devops: the checklist gives a way to create the runbook that works" "grep -q 'kit-new doc docs/platform/runbooks/' \"\$B/.agent/checklists/data-deploy.md\" && (cd \"\$B\" && .agent/scripts/kit-new doc docs/platform/runbooks/deploy.md Deploy >/dev/null) && [ -f \"\$B/docs/platform/runbooks/deploy.md\" ]"
check "data checklist: catch-up before freshness, and a rollback section" "grep -q 'catch-up load first' \"\$B/.agent/checklists/data-deploy.md\" && grep -q '^## 6. If a trigger fires' \"\$B/.agent/checklists/data-deploy.md\""
check "without module data there is no data checklist; release.md says it is module data" "[ ! -e \"\$A/.agent/checklists/data-deploy.md\" ] && grep -q 'module data' \"\$A/.agent/checklists/release.md\""
fi

# ---------------------------------------------------------------- inner loop (0.16): per-file check, repeated stop failures, test_fast, --help
if in_shard 6; then
printf '\n== inner loop: file check after each edit, same failure 3 turns, test_fast, kit-task new --help\n'
A="$WORK/il-new"; fresh "$A"; (cd "$A" && git init -q -b main)
"$KIT" init "$A" --yes --no-deps --no-setup --no-tools --modules none --stack python --harness claude >"$A.log" 2>&1
check "new python project: per-file check and PostToolUse hook installed" "[ \"\$(pv \"\$A\" check_file_py)\" = 'ruff format --check --force-exclude -q {file} && ruff check --force-exclude -q {file}' ] && [ -x \"\$A/.agent/hooks/post-edit.sh\" ] && jq -e '.hooks.PostToolUse[0].matcher == \"Edit|Write|MultiEdit\"' \"\$A/.claude/settings.json\" >/dev/null"
check "new project: Stop gate runs test_fast; empty cmd_test_fast is skipped" "grep -q '^stop_checks: format_check lint test_fast' \"\$A/.agent/project.yaml\" && printf '%s' \"\$(cd \"\$A\" && .agent/scripts/kit-run test_fast 2>&1)\" | grep -q 'skip.*test_fast'"
A="$WORK/il-uv"; fresh "$A"; (cd "$A" && git init -q -b main && printf '[project]\nname="x"\n' > pyproject.toml && : > uv.lock)
"$KIT" init "$A" --yes --no-deps --no-setup --no-tools --modules none --stack python --mode new >"$A.log" 2>&1
check "uv project: every chained python tool runs through uv" "[ \"\$(pv \"\$A\" check_file_py)\" = 'uv run ruff format --check --force-exclude -q {file} && uv run ruff check --force-exclude -q {file}' ] && [ \"\$(pv \"\$A\" cmd_audit)\" = 'uv run pip-audit' ]"

# the hook itself, on a two-component project: the check runs in the file's component with the path relative to it
H="$WORK/il-hook"; fresh "$H"; mkdir -p "$H/.agent/hooks" "$H/api" "$H/.agent/tasks"
cp "$ROOT"/core/.agent/hooks/{_hooklib.sh,post-edit.sh,stop-gate.sh} "$H/.agent/hooks/"
printf 'components: api=python web=node\ncheck_file_py: test -f {file} && grep -q GOOD {file} || { echo "bad file {file}"; exit 1; }\ncheck_file_sh: no-such-tool-xyz {file}\n' > "$H/.agent/project.yaml"
pe() { printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$1" | CLAUDE_PROJECT_DIR="$H" "$H/.agent/hooks/post-edit.sh"; }
echo 'x = 1' > "$H/api/bad.py"; echo 'GOOD = 1' > "$H/api/good.py"; echo 'echo' > "$H/api/t.sh"; echo 'x' > "$H/.agent/tasks/n.py"
check "PostToolUse: a failing file is handed back, path relative to its component" "pe \"\$H/api/bad.py\" | jq -e '.decision == \"block\" and (.reason | test(\"api/bad.py fails\") and test(\"bad file bad.py\"))' >/dev/null"
check "PostToolUse: passing file, kit files, missing tool, no key → silent" "[ -z \"\$(pe \"\$H/api/good.py\")\" ] && [ -z \"\$(pe \"\$H/.agent/tasks/n.py\")\" ] && [ -z \"\$(pe \"\$H/api/t.sh\")\" ] && echo x > \"\$H/api/a.md\" && [ -z \"\$(pe \"\$H/api/a.md\")\" ]"
check "PostToolUse: a path with spaces is quoted" "mkdir -p \"\$H/api/sub dir\" && echo GOOD > \"\$H/api/sub dir/o k.py\" && [ -z \"\$(pe \"\$H/api/sub dir/o k.py\")\" ]"

# review findings: a hanging chain is killed as a whole, wrapper "not installed" is not a finding, & in a name, per-component keys
printf 'components: api=python web=node\ncheck_file_timeout: 1\ncheck_file_py: sleep 8 && echo late\ncheck_file_js: for i in 1 2 3 4 5 6 7; do echo "npm warn Unknown project config key$i"; done; echo "npm error npx canceled due to missing packages"; exit 1\ncheck_file_ts: test -f {file} && ! grep -q BAD {file} || { echo "shared rule {file}"; exit 1; }\ncheck_file_mjs: echo "Error [ERR_MODULE_NOT_FOUND]: Cannot find module ./rules"; exit 1\ncheck_file_cjs: echo " ERR_PNPM_RECURSIVE_EXEC_FIRST_FAIL  Command \\"eslint\\" not found"; exit 1\ncheck_file_go: nogofmt-xyz -l {file} >/dev/null || { nogofmt-xyz -d {file}; exit 1; }\ncheck_file_jsx: printf "\\n/p/x.jsx\\n  0:0  warning  File ignored because of a matching ignore pattern\\n\\n✖ 1 problem (0 errors, 1 warning)\\n\\nESLint found too many warnings (maximum: 0).\\n"; exit 1\ncheck_file_tsx: printf "\\n/p/y.tsx\\n  0:0  warning  File ignored because of a matching ignore pattern\\n  3:7  error  x is unused  no-unused-vars\\n"; exit 1\n' > "$H/.agent/project.yaml"
mkdir -p "$H/web"; echo x > "$H/web/a.js"; echo x > "$H/web/b.ts"; echo x > "$H/api/c.ts"; echo x > "$H/api/a&b.ts"
t0=$SECONDS; o="$(pe "$H/api/good.py")"; dt=$((SECONDS - t0))
check "PostToolUse: timeout kills the whole chain (returns in seconds, silent)" "[ -z \"\$o\" ] && [ \$dt -le 4 ]"
echo x > "$H/api/a.js"; echo x > "$H/web/m.mjs"; echo x > "$H/web/c.cjs"; echo x > "$H/root.ts"
check "PostToolUse: a tool missing behind npx / pnpm is not reported as a lint error" "[ -z \"\$(pe \"\$H/api/a.js\")\" ] && [ -z \"\$(pe \"\$H/web/c.cjs\")\" ]"
check "PostToolUse: a real error that mentions a missing module IS reported" "pe \"\$H/web/m.mjs\" | grep -q 'Cannot find module'"
echo x > "$H/api/g.go"; echo x > "$H/web/i.jsx"; echo x > "$H/web/j.tsx"
check "PostToolUse: a tool missing in a chain (bash: command not found) is not a finding" "[ -z \"\$(pe \"\$H/api/g.go\")\" ]"
check "PostToolUse: ESLint's ignored-file warning alone is skipped; with a real error it is reported" "[ -z \"\$(pe \"\$H/web/i.jsx\")\" ] && pe \"\$H/web/j.tsx\" | grep -q 'x is unused'"
check "PostToolUse: '&' in a file name stays part of the name" "[ -z \"\$(pe \"\$H/api/a&b.ts\")\" ]"

mkdir -p "$H/scripts"; echo BAD > "$H/scripts/x.ts"
check "PostToolUse: a file outside every component is not checked with a guessed config" "[ -z \"\$(pe \"\$H/scripts/x.ts\")\" ]"
printf 'components: api=python\ncheck_file_py: grep -q "#TODO" {file} || { echo "no marker {file}"; exit 1; }   # comment\n' > "$H/.agent/project.yaml"
echo '#TODO' > "$H/api/mark.py"
check "PostToolUse: a # inside the command is kept, the trailing comment dropped" "[ -z \"\$(pe \"\$H/api/mark.py\")\" ] && echo x > \"\$H/api/nomark.py\" && pe \"\$H/api/nomark.py\" | grep -q 'no marker nomark.py'"
check "Laravel: the per-file check uses Pint like format_check" "grep -q '^check_file: php -l {file} >/dev/null && vendor/bin/pint --test {file}' \"\$ROOT/stacks/php/frameworks/laravel/framework.yaml\""

# the stacks' own check_file commands, with stub tools on PATH
F="$WORK/il-stubs"; fresh "$F"; mkdir -p "$F/bin" "$F/p"
cat > "$F/bin/gofmt" <<'EOS'
#!/bin/sh
for a; do f=$a; done; grep -q SYNTAXERR "$f" && { echo "$f:1:1: expected '}'" >&2; exit 2; }; exit 0
EOS
cat > "$F/bin/ruff" <<'EOS'
#!/bin/sh
echo "$@" >> "$STUB_LOG"; case " $* " in *" --force-exclude "*) exit 0 ;; esac; echo "E999 excluded.py would be checked"; exit 1
EOS
chmod +x "$F/bin/"*
sv() { sed -n "s/^check_file: //p" "$ROOT/stacks/$1/stack.yaml"; }
runc() { (cd "$F/p" && PATH="$F/bin:$PATH" STUB_LOG="$F/log" bash -c "${1//\{file\}/$2}") >/dev/null 2>&1; }
echo 'package main SYNTAXERR' > "$F/p/m.go"
check "go: a file that does not parse fails the check" "! runc \"\$(sv go)\" m.go"
echo 'x=1' > "$F/p/excluded.py"; : > "$F/log"
check "python: files the project excludes stay excluded" "runc \"\$(sv python)\" excluded.py"
check "node: unknown file types and warnings handled by flags" "sv node | grep -q -- '--ignore-unknown' && sv node | grep -q -- '--max-warnings=0'"

G="$WORK/il-stop"; fresh "$G"; mkdir -p "$G/.agent/hooks" "$G/.agent/scripts"
cp "$ROOT"/core/.agent/hooks/{_hooklib.sh,stop-gate.sh} "$G/.agent/hooks/"; cp "$ROOT"/core/.agent/scripts/{kit-run,lib.sh} "$G/.agent/scripts/"
(cd "$G" && git init -q -b main && printf 'stop_checks: lint\ncmd_lint: echo "lint error at line 12"; false\n' > .agent/project.yaml && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify && git checkout -q -b feature/TASK-001-x && echo 'x' > app.py)
sg() { printf '{"stop_hook_active":false}' | CLAUDE_PROJECT_DIR="$G" "$G/.agent/hooks/stop-gate.sh"; }
o1="$(sg)"; o2="$(cd "$G" && sed -i.bak 's/line 12/line 40/' .agent/project.yaml && rm -f .agent/project.yaml.bak; sg)"; o3="$(sg)"
check "Stop gate: same failure (line numbers aside) on turn 3 → stop patching" "printf '%s' \"\$o1\" | jq -e '.decision == \"block\"' >/dev/null && ! printf '%s' \"\$o2\" | grep -q 'SAME FAILURE' && printf '%s' \"\$o3\" | grep -q 'SAME FAILURE 3 turns'"
(cd "$G" && printf 'stop_checks: lint\ncmd_lint: echo "another problem"; false\n' > .agent/project.yaml); o4="$(sg)"
check "Stop gate: a new failure starts counting again" "printf '%s' \"\$o4\" | jq -e '.decision == \"block\"' >/dev/null && ! printf '%s' \"\$o4\" | grep -q 'SAME FAILURE'"

(cd "$G" && printf 'stop_checks: lint\ncmd_lint: echo "same again"; false\n' > .agent/project.yaml); sg >/dev/null; sg >/dev/null
(cd "$G" && git add app.py && git -c core.hooksPath=/dev/null commit -qm checkpoint --no-verify && echo y > app2.py); o5="$(sg)"
check "Stop gate: a checkpoint commit does not reset the count (3rd turn still flagged)" "printf '%s' \"\$o5\" | grep -q 'SAME FAILURE 3 turns'"
(cd "$G" && git add -A && git -c core.hooksPath=/dev/null commit -qm done --no-verify); sg >/dev/null; (cd "$G" && echo z > app3.py); o6="$(sg)"
check "Stop gate: nothing left to check clears the count" "! printf '%s' \"\$o6\" | grep -q 'SAME FAILURE'"

# kit init: components of one stack that need different commands get their own keys; an existing repo keeps only tools it uses
A="$WORK/il-two"; fresh "$A"; (cd "$A" && git init -q -b main && mkdir -p api worker && printf '[project]\nname="a"\n' > api/pyproject.toml && : > api/uv.lock && printf 'x\n' > worker/requirements.txt)
"$KIT" init "$A" --yes --no-deps --no-setup --no-tools --modules none --stack python:api,python:worker --mode new >"$A.log" 2>&1
check "two python components (uv / pip): key left empty with a note, no per-component keys" "grep -qx 'check_file_py:' \"\$A/.agent/project.yaml\" && ! grep -q '^check_file_py__' \"\$A/.agent/project.yaml\" && grep -q 'check_file_py left empty' \"\$A.log\""
commit_all "$A"; sed -i.bak '/^check_file_py:/d' "$A/.agent/project.yaml" && rm -f "$A/.agent/project.yaml.bak"; commit_all "$A"; "$KIT" upgrade "$A" >"$A.up.log" 2>&1 || true
check "upgrade tells why check_file_py stays empty" "grep -qx 'check_file_py:' \"\$A/.agent/project.yaml\" && grep -q 'check_file_py left empty' \"\$A.up.log\""
A="$WORK/il-biome"; ad "$A" 'printf "{\"name\":\"x\",\"version\":\"1\",\"devDependencies\":{\"prettier\":\"3\",\"@biomejs/biome\":\"1\"}}\n" > package.json && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack node
check "existing repo with prettier but no eslint: no per-file check that would call eslint" "! grep -E '^check_file_ts:' \"\$A/.agent/project.yaml\" | grep -q eslint"

A="$WORK/il-up"; fresh "$A"; (cd "$A" && git init -q -b main)
"$KIT" init "$A" --yes --no-deps --no-setup --no-tools --modules none --stack python --harness claude >"$A.log" 2>&1
sed -i.bak '/^check_file_/d; /^# Checked right after/d; /^cmd_test_fast:/d' "$A/.agent/project.yaml" && rm -f "$A/.agent/project.yaml.bak"
jq 'del(.hooks.PostToolUse)' "$A/.claude/settings.json" > "$A/s.tmp" && mv "$A/s.tmp" "$A/.claude/settings.json"; rm -f "$A/.agent/hooks/post-edit.sh"; grep -v ' .agent/hooks/post-edit.sh$' "$A/.agent/kit.manifest" > "$A/m.tmp" && mv "$A/m.tmp" "$A/.agent/kit.manifest"   # = a 0.15 install
commit_all "$A"; "$KIT" upgrade "$A" >"$A.up.log" 2>&1 || true
check "upgrade: check_file_py added EMPTY, suggestion printed" "grep -qx 'check_file_py:' \"\$A/.agent/project.yaml\" && grep -q 'check_file_py: ruff format --check --force-exclude' \"\$A.up.log\""
check "upgrade: PostToolUse hook merged into the project's settings" "jq -e '.hooks.PostToolUse' \"\$A/.claude/settings.json\" >/dev/null && [ -x \"\$A/.agent/hooks/post-edit.sh\" ]"
n0="$(ls "$A/.agent/tasks" | wc -l)"; ho="$(cd "$A" && .agent/scripts/kit-task new --help 2>&1 || true)"; n1="$(ls "$A/.agent/tasks" | wc -l)"
check "kit-task new --help prints usage and creates no task" "[ \"\$n0\" = \"\$n1\" ] && printf '%s' \"\$ho\" | grep -q 'usage: kit-task new'"
check "kit-task new: a ' - ' inside an unquoted title is title text" "(cd \"\$A\" && .agent/scripts/kit-task new Fix login - SSO timeout >/dev/null 2>&1) && ls \"\$A/.agent/tasks\" | grep -q 'fix-login-sso-timeout'"
check "kit-doctor and the Stop gate fallback know test_fast" "grep -q 'arch test test_fast build' \"\$A/.agent/scripts/kit-doctor\" && grep -q 'format_check lint test_fast}' \"\$A/.agent/hooks/stop-gate.sh\""
check "kit-task new rejects an unknown option" "printf '%s' \"\$(cd \"\$A\" && .agent/scripts/kit-task new --typo x 2>&1 || true)\" | grep -q \"unknown option '--typo'\""
check "a tracker title starting with '-' still makes a task (kit-task pull passes it after --)" "(cd \"\$A\" && .agent/scripts/kit-task new -- '--force flag is ignored' >/dev/null 2>&1) && ls \"\$A/.agent/tasks\" | grep -q 'force-flag-is-ignored'"
check "reviewers use the session's model" "grep -qx 'model: inherit' \"\$A/.claude/agents/code-reviewer.md\""

# ---------------------------------------------------------------- clean root migration (0.17): .githooks, .agents/skills, CLAUDE.md, GLOSSARY.md, configs into .agent/
printf '\n== clean root layout: kit upgrade relocates old root directories to .agent/ and .claude/\n'
A="$WORK/up-root"; fresh "$A"; (cd "$A" && git init -q -b main)
"$KIT" init "$A" --yes --no-deps --no-setup --no-tools --modules data,api,devops --stack node --harness claude,antigravity >"$A.log" 2>&1
# Simulate pre-0.17 install layout:
mkdir -p "$A/.githooks" "$A/.agents"
mv "$A/.agent/githooks"/* "$A/.githooks/" && rmdir "$A/.agent/githooks"
git -C "$A" config core.hooksPath .githooks
rm -f "$A/.agents/skills" && mv "$A/.agent/skills" "$A/.agents/skills"
# Simulate true untouched pre-0.17 CLAUDE.md + pre-0.17 cmd_dup / cmd_api + harnesses=claude
printf '@AGENTS.md\n\n<!-- Claude Code reads CLAUDE.md; all rules live in AGENTS.md so every agent shares one source. -->\n<!-- Personal, uncommitted notes: CLAUDE.local.md (git-ignored). -->\n' > "$A/CLAUDE.md"
rm -f "$A/.claude/CLAUDE.md"
old_csha="$(sha "$A/CLAUDE.md")"
sed -i.bak -e "s#^[0-9a-f]*  \.claude/CLAUDE\.md\$#${old_csha}  .claude/CLAUDE.md#" "$A/.agent/kit.manifest" && rm -f "$A/.agent/kit.manifest.bak"
sed -i.bak -e 's/^harnesses:.*/harnesses: claude/' "$A/.agent/kit.lock" && rm -f "$A/.agent/kit.lock.bak"
sed -i.bak \
  -e 's#--config \.agent/config/jscpd\.json#--config .jscpd.json#' \
  -e 's# --ruleset \.agent/config/spectral\.yaml##' \
  "$A/.agent/project.yaml" && rm -f "$A/.agent/project.yaml.bak"
mv "$A/docs/GLOSSARY.md" "$A/GLOSSARY.md"
[ -f "$A/.agent/config/jscpd.json" ] && mv "$A/.agent/config/jscpd.json" "$A/.jscpd.json"
[ -f "$A/.agent/config/hadolint.yaml" ] && mv "$A/.agent/config/hadolint.yaml" "$A/.hadolint.yaml"
[ -f "$A/.agent/config/spectral.yaml" ] && mv "$A/.agent/config/spectral.yaml" "$A/.spectral.yaml"
# Revert manifest to old paths
sed -i.bak \
  -e 's# \.agent/githooks/# \.githooks/#g' \
  -e 's# \.agent/skills/# \.agents/skills/#g' \
  -e 's# \.claude/CLAUDE\.md$# CLAUDE\.md#g' \
  -e 's# docs/GLOSSARY\.md$# GLOSSARY\.md#g' \
  -e 's# \.agent/config/jscpd\.json$# \.jscpd\.json#g' \
  -e 's# \.agent/config/hadolint\.yaml$# \.hadolint\.yaml#g' \
  -e 's# \.agent/config/spectral\.yaml$# \.spectral\.yaml#g' \
  "$A/.agent/kit.manifest" && rm -f "$A/.agent/kit.manifest.bak"
commit_all "$A"

# Now run kit upgrade (assert exit 0):
up_rc=0; "$KIT" upgrade "$A" >"$A.up.log" 2>&1 || up_rc=$?
check "upgrade exits 0 cleanly" "[ $up_rc -eq 0 ]"
check "upgrade migrated .githooks to .agent/githooks" "[ -d \"\$A/.agent/githooks\" ] && [ ! -e \"\$A/.githooks\" ]"
check "upgrade updated core.hooksPath" "[ \"\$(git -C \"\$A\" config core.hooksPath)\" = .agent/githooks ]"
check "upgrade migrated .agents/skills to .agent/skills" "[ -d \"\$A/.agent/skills\" ] && [ ! -e \"\$A/.agents\" ]"
check "upgrade removed untouched .agents/rules/stack-node.md" "[ ! -e \"\$A/.agents/rules\" ] && ! grep -q '\.agents/rules' \"\$A/.agent/kit.manifest\""
check "upgrade migrated untouched CLAUDE.md without false .kit-new" "[ -f \"\$A/.claude/CLAUDE.md\" ] && [ ! -e \"\$A/CLAUDE.md\" ] && [ ! -e \"\$A/.claude/CLAUDE.md.kit-new\" ]"
check "upgrade updated @AGENTS.md to @../AGENTS.md in .claude/CLAUDE.md" "grep -q '^@\.\./AGENTS\.md' \"\$A/.claude/CLAUDE.md\""
check "upgrade updated pre-0.17 cmd_dup and cmd_api config paths" "grep -q -- '--config \.agent/config/jscpd\.json' \"\$A/.agent/project.yaml\" && grep -q -- '--ruleset \.agent/config/spectral\.yaml' \"\$A/.agent/project.yaml\""
check "upgrade migrated GLOSSARY.md to docs/GLOSSARY.md" "[ -f \"\$A/docs/GLOSSARY.md\" ] && [ ! -e \"\$A/GLOSSARY.md\" ]"
check "upgrade migrated config files to .agent/config" "[ -f \"\$A/.agent/config/jscpd.json\" ] && [ ! -e \"\$A/.jscpd.json\" ]"
check "upgrade symlinks in .claude/skills point to .agent/skills" "[ -L \"\$A/.claude/skills/kit-task\" ] && [ \"\$(readlink \"\$A/.claude/skills/kit-task\")\" = '../../.agent/skills/kit-task' ]"
check "upgrade leaves root clean" "[ ! -e \"\$A/.agents\" ] && [ ! -e \"\$A/.githooks\" ] && [ ! -e \"\$A/CLAUDE.md\" ] && [ ! -e \"\$A/GLOSSARY.md\" ]"

# Conflicting custom files on upgrade are preserved (never silently deleted)
UP3="$WORK/up-conflict"; fresh "$UP3"; (cd "$UP3" && git init -q -b main)
"$KIT" init "$UP3" --yes --no-deps --no-setup --no-tools --modules none --stack node --harness claude >"$UP3.log" 2>&1
printf '@AGENTS.md\n# USER CUSTOM ROOT\n' > "$UP3/CLAUDE.md"
printf '{"threshold": 5}\n' > "$UP3/.jscpd.json"
commit_all "$UP3"
"$KIT" upgrade "$UP3" >"$UP3.up.log" 2>&1
check "upgrade preserves differing root CLAUDE.md & .jscpd.json in .bak-kit" "[ -f \"\$UP3/.claude/CLAUDE.md.bak-kit\" ] && grep -q 'USER CUSTOM ROOT' \"\$UP3/.claude/CLAUDE.md.bak-kit\" && [ -f \"\$UP3/.agent/config/jscpd.json.bak-kit\" ] && grep -q 'threshold' \"\$UP3/.agent/config/jscpd.json.bak-kit\""
fi

# ---------------------------------------------------------------- hardening & slim root (0.17.1): hook bypasses, tag parsing, feat gate, openspec setup, unused_config, docs/agents
if in_shard 7; then
printf '\n== hardening & slim root: hook path/redirection bypasses, tags, feat gate, clean applied repo\n'
G2="$WORK/guard-hard"; fresh "$G2"; (cd "$G2" && git init -q -b main && mkdir -p .agent/hooks .agent/githooks .agent/scripts .claude src)
cp "$ROOT"/core/.agent/hooks/{_hooklib.sh,guard-bash.sh,guard-files.sh} "$G2/.agent/hooks/"
touch "$G2/.agent/hooks/guard-bash.sh" "$G2/.claude/settings.json" "$G2/.env" "$G2/src/app.ts" "$G2/.agent/scripts/kit-task"
mkdir -p "$G2/secrets" "$G2/.ssh"
ln -s .agent/hooks/evil.sh "$G2/dlink"
(cd "$G2" && git add -A && git -c core.hooksPath=/dev/null commit -qm init --no-verify)
gf() { local rc=0; jq -cn --arg t "$1" --arg p "$2" '{tool_name:$t,tool_input:{file_path:$p}}' | CLAUDE_PROJECT_DIR="$G2" "$G2/.agent/hooks/guard-files.sh" >/dev/null 2>&1 || rc=$?; echo "$rc"; }
gf_path() { local rc=0; jq -cn --arg t "$1" --arg p "$2" '{tool_name:$t,tool_input:{path:$p}}' | CLAUDE_PROJECT_DIR="$G2" "$G2/.agent/hooks/guard-files.sh" >/dev/null 2>&1 || rc=$?; echo "$rc"; }
gf_out() { jq -cn --arg t "$1" --arg p "$2" '{tool_name:$t,tool_input:{file_path:$p}}' | CLAUDE_PROJECT_DIR="$G2" "$G2/.agent/hooks/guard-files.sh" 2>&1 || true; }
gb() { local rc=0; jq -cn --arg cmd "$1" '{tool_name:"Bash",tool_input:{command:$cmd}}' | CLAUDE_PROJECT_DIR="$G2" "$G2/.agent/hooks/guard-bash.sh" >/dev/null 2>&1 || rc=$?; echo "$rc"; }

check "guard-files blocks relative ./ path to guardrail"       "[ \"\$(gf Edit './.agent/hooks/guard-bash.sh')\" = 2 ]"
check "guard-files blocks traversal .. path to guardrail"      "[ \"\$(gf Edit '.agent/../.agent/hooks/guard-bash.sh')\" = 2 ] && [ \"\$(gf Write '$G2/src/../.claude/settings.json')\" = 2 ]"
check "guard-files blocks new file inside ./ .agent/hooks/"    "[ \"\$(gf Write './.agent/hooks/new-evil.sh')\" = 2 ]"
check "guard-files blocks dangling symlink to guardrail"       "[ \"\$(gf Write './dlink')\" = 2 ]"
check "guard-files blocks macOS case-variant secret/guardrail" "[ \"\$(gf Read '.Env')\" = 2 ] && [ \"\$(gf Edit '.Agent/hooks/guard-bash.sh')\" = 2 ] && [ \"\$(gf Edit '.Claude/settings.json')\" = 2 ]"
check "guard-files blocks Grep/Glob on secrets/ and .ssh/"     "[ \"\$(gf_path Grep 'secrets/')\" = 2 ] && [ \"\$(gf_path Glob 'secrets')\" = 2 ] && [ \"\$(gf_path Grep '.ssh/')\" = 2 ] && [ \"\$(gf_path Grep '.ssh')\" = 2 ]"
check "guard-files asks on case-variant CI workflow Write"     "gf_out Write '.GitHub/workflows/evil.yml' | grep -q 'editing CI workflow'"
check "guard-files blocks Read of traversal .env"              "[ \"\$(gf Read 'src/../.env')\" = 2 ]"
check "guard-files allows .env.*.example templates while blocking .env.prod/.env.dev" "[ \"\$(gf Read 'compose/.env.dev.example')\" = 0 ] && [ \"\$(gf Read 'compose/.env.prod.example')\" = 0 ] && [ \"\$(gf Read 'compose/.env.dev')\" = 2 ] && [ \"\$(gf Read 'compose/.env.prod')\" = 2 ]"
check "guard-files allows normal source file Edit"             "[ \"\$(gf Edit './src/app.ts')\" = 0 ]"

check "guard-bash blocks kit-* multiline injection"            "[ \"\$(gb \$'.agent/scripts/kit-task status\\ncat .env')\" = 2 ]"
cmd_esc_dq='.agent/scripts/kit-task status \" ; cat .env ; echo ""'
cmd_esc_sq=$'.agent/scripts/kit-task status \\\' ; cat .env ; echo \\\''
cmd_unclosed='.agent/scripts/kit-task status "unclosed ; cat .env'
cmd_q_redir1='echo evil > ".agent/hooks/guard-bash.sh"'
cmd_q_redir2="echo evil>>'.agent/githooks/pre-commit'"
check "guard-bash blocks kit-* escaped-quote bypass"           "[ \"\$(gb \"\$cmd_esc_dq\")\" = 2 ] && [ \"\$(gb \"\$cmd_esc_sq\")\" = 2 ] && [ \"\$(gb \"\$cmd_unclosed\")\" = 2 ]"
check "guard-bash blocks kit-* redirect to settings.json"      "[ \"\$(gb '.agent/scripts/kit-task status > .claude/settings.json')\" = 2 ]"
check "guard-bash blocks kit-* append to guard-bash.sh"        "[ \"\$(gb '.agent/scripts/kit-task status >> .agent/hooks/guard-bash.sh')\" = 2 ]"
check "guard-bash blocks quoted guardrail redirect target"     "[ \"\$(gb \"\$cmd_q_redir1\")\" = 2 ] && [ \"\$(gb \"\$cmd_q_redir2\")\" = 2 ]"
check "guard-bash blocks '->.agent/...' unquoted redirect"     "[ \"\$(gb 'echo evil->.agent/hooks/guard-bash.sh')\" = 2 ] && [ \"\$(gb 'printf {} ->.claude/settings.json')\" = 2 ]"
check "guard-bash blocks git global flags (-c quoted, --git-dir, -C.) on main" "[ \"\$(gb 'git -c \"user.name=John Doe\" commit -m x')\" = 2 ] && [ \"\$(gb 'git --git-dir .git commit -m x')\" = 2 ] && [ \"\$(gb 'git -C. commit -m x')\" = 2 ] && [ \"\$(gb 'git -C . push --force')\" = 2 ] && [ \"\$(gb 'git -C . reset --hard')\" = 2 ] && [ \"\$(gb 'git -C . -C . commit -m x')\" = 2 ]"
check "guard-bash blocks wrapped/subshell/nested git commands" "[ \"\$(gb 'env git push --force')\" = 2 ] && [ \"\$(gb 'command git commit -m x')\" = 2 ] && [ \"\$(gb '(git reset --hard)')\" = 2 ] && [ \"\$(gb 'bash -c \"git push --force\"')\" = 2 ] && [ \"\$(gb 'echo \$(git reset --hard)')\" = 2 ] && [ \"\$(gb 'echo \`git commit -m x\`')\" = 2 ]"
check "guard-bash allows prefixed ./ kit-task & checkpoint with '->' + prod" "[ \"\$(gb './.agent/scripts/kit-task checkpoint \"docs: prod -> staging\"')\" = 0 ] && [ \"\$(gb '.agent/scripts/kit-task checkpoint \"vercel --prod\"')\" = 0 ]"
gb_out() { jq -cn --arg cmd "$1" '{tool_name:"Bash",tool_input:{command:$cmd}}' | CLAUDE_PROJECT_DIR="$G2" "$G2/.agent/hooks/guard-bash.sh" 2>&1 || true; }
check "guard-bash allows .env.*.example + dev/config compose while blocking .env.prod and asking on prod up" "[ \"\$(gb 'cat compose/.env.prod.example')\" = 0 ] && [ \"\$(gb 'cat compose/.env.prod')\" = 2 ] && [ \"\$(gb '.agent/scripts/kit-compose --env prod config')\" = 0 ] && [ -z \"\$(gb_out '.agent/scripts/kit-compose --env prod config')\" ] && printf '%s' \"\$(gb_out '.agent/scripts/kit-compose --env prod up -d')\" | grep -q 'staging/production' && printf '%s' \"\$(gb_out '.agent/scripts/kit-compose --env \"staging\" down')\" | grep -q 'staging/production' && printf '%s' \"\$(gb_out '.agent/scripts/kit-compose down -v')\" | grep -q 'destroys local Docker'"

T="$WORK/db-auth-project"; fresh "$T"; (cd "$T" && git init -q -b main)
"$KIT" init "$T" --yes --no-deps --no-setup --no-tools --modules none --stack node >"$T.log" 2>&1
mkdir -p "$T/docs/adr"
echo '# 0001' > "$T/docs/adr/0001-unrelated.md"
echo '# 0002' > "$T/docs/adr/0002-auth-flow.md"
fill_project "$T"
(cd "$T" && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify && git checkout -qb develop)
# Clean LESSONS.md: kit-task start must NOT echo HTML comment tags as relevant lessons
t0id="$(cd "$T" && .agent/scripts/kit-task new "Clean start check" --type feat --tags '[auth]' | tail -n1)"
start_out="$(cd "$T" && .agent/scripts/kit-task start "$t0id" 2>&1)"
check "kit-task start ignores HTML comments in LESSONS.md" "! printf '%s' \"\$start_out\" | grep -q 'Relevant lessons'"
cat > "$T/.agent/memory/LESSONS.md" <<'EOF'
# Lessons learned
- 2026-11-20 [auth] always HttpOnly cookies
- 2026-11-20 [db] index foreign keys (see [])
- 2026-11-20 [node.js] pin engines field
EOF
(cd "$T" && git add -A && git -c core.hooksPath=/dev/null commit -qm lessons --no-verify)
tid="$(cd "$T" && .agent/scripts/kit-task new "Quoted tags task" --type feat --tags '"auth", "api"' | tail -n1)"
tfile="$(ls "$T/.agent/tasks/$tid-"*.md)"
co="$(cd "$T" && .agent/scripts/kit-context --brief "$tid")"
check "kit-context matches YAML quoted tags" "printf '%s\n' \"\$co\" | grep -q 'always HttpOnly'"
co2="$(cd "$T" && .agent/scripts/kit-context --topic auth,db)"
td2="$(printf '%s\n' "$co2" | sed -n '/^### TOPIC DECISIONS/,/^### /p')"
check "kit-context --topic auth,db matches both & avoids parent dir ADR match" "printf '%s\n' \"\$co2\" | grep -q 'always HttpOnly' && printf '%s\n' \"\$td2\" | grep -q '0002-auth-flow.md' && ! printf '%s\n' \"\$td2\" | grep -q '0001-unrelated.md'"
co_esc="$(cd "$T" && .agent/scripts/kit-context --brief --topic node.js)"
check "kit-context display header does not leak backslash escapes" "printf '%s\n' \"\$co_esc\" | grep -q 'TOPIC LESSONS (tags: \[node\.js\]' || printf '%s\n' \"\$co_esc\" | grep -q '\[node.js\]'"
printf 'tags: [auth, api]\r\n' | grep . >/dev/null
check "norm_tags_re strips CRLF cleanly" "bash -c 'source \"\$0\"; [ \"\$(norm_tags_re \$'\''[auth, api]\\r'\'')\" = \"auth|api\" ] && [ -z \"\$(norm_tags_re \$'\''[]\\r'\'')\" ]' \"$T/.agent/scripts/lib.sh\""
sed -i.bak 's/^tags:.*/tags: [auth,]/' "$tfile" && rm -f "$tfile.bak"
co3="$(cd "$T" && .agent/scripts/kit-context --brief "$tid")"
check "kit-context trailing comma does not match unrelated [db]" "! printf '%s\n' \"\$co3\" | grep -q 'index foreign keys'"
(cd "$T" && .agent/scripts/kit-task start "$tid" >/dev/null 2>&1)
mkdir -p "$T/tests" "$T/src"
cat > "$T/tests/feat.test.js" <<'EOF'
function test_feat() { return true; }
EOF
echo 'export const x = 1;' > "$T/src/feat.js"
(cd "$T" && .agent/scripts/kit-new testplan "$tid" >/dev/null)
qa="$T/docs/qa/$tid.md"
sed -i.bak 's/| unit | | | | | todo |/| unit | | | tests\/feat.test.js::test_feat | pass |/' "$qa" && rm -f "$qa.bak"
sed -i.bak -e '/^## 1\. Understand/a\
Source: human request' -e 's/^- \[ \] /- [x] /g' -e '/^## 3\. Solution/a\
Implement feat' -e '/^## 7\. Result/a\
Done without doc note' "$tfile" && rm -f "$tfile.bak"
(cd "$T" && git add -A && git -c core.hooksPath=/dev/null commit -qm "feat($tid): code" --no-verify && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0" >/dev/null)
rc=0; out="$(cd "$T" && .agent/scripts/kit-task verify 2>&1)" || rc=$?
check "verify rejects --type feat code change without living docs" "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'no spec / living doc did'"

N="$WORK/ex-node-slim"; ad "$N" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack node
check "existing node without depcruise skips .dependency-cruiser.cjs" "[ ! -e \"\$N/.dependency-cruiser.cjs\" ]"
R="$WORK/ex-rust-slim"; ad "$R" 'printf "[package]\nname=\"x\"\nversion=\"0.1.0\"\n" > Cargo.toml && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack rust
check "existing rust without cargo-deny skips deny.toml" "[ ! -e \"\$R/deny.toml\" ]"
# a plain rust project (no framework) must have its own skeletons, and Rust module paths must be snake_case
check "plain rust ships both skeletons" "[ -f \"\$R/.agent/stack/rust/skeletons/modular.txt\" ] && [ -f \"\$R/.agent/stack/rust/skeletons/layered.txt\" ]"
check "kit-new module renders {{module_snake}} for rust" "(cd \"\$R\" && .agent/scripts/kit-new module 'order items' --style layered | grep -qx 'src/domain/order_items/')"
check "kit-new module keeps crate folders kebab-case" "(cd \"\$R\" && .agent/scripts/kit-new module 'order items' --style modular | grep -qx 'crates/modules/order-items/src/')"
check "rust modular skeleton stays kebab-case (crate names)" "! grep -rl '{{module_snake}}' \"\$R\"/.agent/stack/rust/skeletons/modular.txt >/dev/null"
# arch-layers.sh: a forbidden entry is a MATCH pattern, not a path. It used to undergo pathname
# expansion, so a repo file named tower-notes.md replaced the `tower*` rule and the gate passed SILENTLY.
AL="$WORK/arch-layers"; fresh "$AL"; mkdir -p "$AL/bin"
cat > "$AL/bin/cargo" <<'EOS'
#!/bin/sh
echo '{"workspace_root":"/w","packages":[{"name":"shared-kernel","manifest_path":"/w/crates/shared-kernel/Cargo.toml","dependencies":[{"name":"tower-http","kind":null}]}]}'
EOS
chmod +x "$AL/bin/cargo"; touch "$AL/tower-notes.md"
alrc=0; alout="$(cd "$AL" && PATH="$AL/bin:$PATH" bash "$ROOT/stacks/rust/snippets/arch-layers.sh" 2>&1)" || alrc=$?
check "arch-layers: a repo file matching a forbidden glob does not disable the rule" \
  "[ $alrc -eq 1 ] && printf '%s' \"\$alout\" | grep -q 'must not depend on tower-http'"
# A skeleton line with no module placeholder is a folder every module shares. Its README used to say
# "Part of module <X>" — naming whichever module ran kit-new first, which is exactly backwards for
# crates/shared-kernel and apps/api, and wrong for spring's db/migration too.
SH="$WORK/shared-readme"; ad "$SH" 'printf "[package]\nname=\"x\"\nversion=\"0.1.0\"\n\n[dependencies]\naxum = \"0.8\"\n" > Cargo.toml && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack rust::axum
(cd "$SH" && .agent/scripts/kit-new module "order items" --style modular >/dev/null 2>&1) || true
check "a shared skeleton folder is not labelled as part of one module" \
  "grep -q 'Shared by every module' \"\$SH/crates/shared-kernel/src/README.md\" && ! grep -q 'Part of module' \"\$SH/crates/shared-kernel/src/README.md\" && grep -q 'Part of module' \"\$SH/crates/modules/order-items/src/domain/README.md\""
G0="$WORK/ex-go-slim"; ad "$G0" 'printf "module example.com/x\n\ngo 1.23\n" > go.mod && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack go
check "existing go without golangci-lint skips .golangci.yml" "[ ! -e \"\$G0/.golangci.yml\" ]"

OS="$WORK/os-clean"; fresh "$OS"; mkdir -p "$OS/bin"; (cd "$OS" && git init -q -b main && echo '{}' > package.json)
cat > "$OS/bin/openspec" <<'EOS'
#!/usr/bin/env bash
[ "${1:-}" = "--version" ] && { echo "2.1.1"; exit 0; }
if [ "${1:-}" = "init" ]; then
  mkdir -p openspec/specs openspec/changes/archive
  if printf '%s\n' "$*" | grep -qE -- '--tools (all|[^ ]*(claude|codex|gemini|antigravity|dsh))'; then
    mkdir -p .agents/skills/openspec-propose
    printf -- "---\nname: openspec-propose\ndescription: propose\n---\n" > .agents/skills/openspec-propose/SKILL.md
    printf '{"target":"shared"}' > .agents/skills/.openspec-target
    if printf '%s\n' "$*" | grep -qE -- '--tools (all|[^ ]*claude)'; then
      mkdir -p .claude/skills
      ln -sfn ../../.agents/skills/openspec-propose .claude/skills/openspec-propose
    fi
  fi
  exit 0
fi
exit 0
EOS
chmod +x "$OS/bin/openspec"
"$KIT" init "$OS" --preset app --harness claude --yes --no-deps --no-setup --no-tools >"$OS.log" 2>&1
(cd "$OS" && PATH="$OS/bin:$PATH" "$ROOT/modules/openspec/setup.sh" >/dev/null 2>&1)
check "openspec setup with harnesses=claude keeps .agents absent at root" "[ ! -e \"\$OS/.agents\" ]"
check "openspec setup relocates openspec skills into .agent/skills & removes .openspec-target" "[ -f \"\$OS/.agent/skills/openspec-propose/SKILL.md\" ] && [ ! -e \"\$OS/.agent/skills/.openspec-target\" ]"
check "openspec setup points .claude/skills/openspec-* to ../../.agent/skills/" "[ -L \"\$OS/.claude/skills/openspec-propose\" ] && [ \"\$(readlink \"\$OS/.claude/skills/openspec-propose\")\" = '../../.agent/skills/openspec-propose' ]"
check "docs/agents is moved into .agent/context/agents" "[ ! -e \"\$OS/docs/agents\" ] && [ -f \"\$OS/.agent/context/agents/issue-tracker.md\" ]"
check "LESSONS.md starts clean without dummy bullets" "! grep -qE '^- [0-9]{4}-' \"\$OS/.agent/memory/LESSONS.md\""

OS2="$WORK/os-codex"; fresh "$OS2"; mkdir -p "$OS2/bin"; (cd "$OS2" && git init -q -b main && echo '{}' > package.json)
cp "$OS/bin/openspec" "$OS2/bin/openspec"
"$KIT" init "$OS2" --preset app --harness codex --yes --no-deps --no-setup --no-tools >"$OS2.log" 2>&1
(cd "$OS2" && PATH="$OS2/bin:$PATH" "$ROOT/modules/openspec/setup.sh" >/dev/null 2>&1)
check "openspec setup with codex removes .openspec-target & keeps .agents/skills symlink" "[ ! -e \"\$OS2/.agent/skills/.openspec-target\" ] && [ -L \"\$OS2/.agents/skills\" ]"

# migrate_root_layout also moves legacy docs/agents/ into .agent/context/agents/
UP2="$WORK/up-agents"; fresh "$UP2"; (cd "$UP2" && git init -q -b main)
"$KIT" init "$UP2" --preset app --harness all --yes --no-deps --no-setup --no-tools >"$UP2.log" 2>&1
mkdir -p "$UP2/docs/agents"
mv "$UP2/.agent/context/agents"/* "$UP2/docs/agents/" && rmdir "$UP2/.agent/context/agents"
sed -i.bak 's# \.agent/context/agents/# docs/agents/#g' "$UP2/.agent/kit.manifest" && rm -f "$UP2/.agent/kit.manifest.bak"
commit_all "$UP2"
"$KIT" upgrade "$UP2" >"$UP2.up.log" 2>&1
check "upgrade migrates legacy docs/agents/ into .agent/context/agents/" "[ ! -e \"\$UP2/docs/agents\" ] && [ -f \"\$UP2/.agent/context/agents/issue-tracker.md\" ]"
# Exercise kit-adopt-scan line 65 directly (manifest entry removed so kit_unchanged does not short-circuit)
grep -v ' \.claude/CLAUDE\.md$' "$UP2/.agent/kit.manifest" > "$UP2/m.tmp" && mv "$UP2/m.tmp" "$UP2/.agent/kit.manifest"
(cd "$UP2" && git add -A && git -c core.hooksPath=/dev/null commit -qm 'chore: up' --no-verify)
check "kit-adopt-scan accepts .claude/CLAUDE.md with comments + @../AGENTS.md" "! (cd \"\$UP2\" && .agent/scripts/kit-adopt-scan 2>/dev/null | grep -q 'should become')"
echo "extra text" >> "$UP2/.claude/CLAUDE.md"
scan_up2="$(cd "$UP2" && .agent/scripts/kit-adopt-scan 2>/dev/null || true)"
check "kit-adopt-scan flags modified .claude/CLAUDE.md" "printf '%s\n' \"\$scan_up2\" | grep -q 'should become just @../AGENTS.md'"

# kit-doctor openspec hint handles missing harnesses: and harnesses: all
rm -rf "$UP2/openspec"
sed -i.bak '/^harnesses:/d' "$UP2/.agent/kit.lock" && rm -f "$UP2/.agent/kit.lock.bak"
doc_miss="$(cd "$UP2" && .agent/scripts/kit-doctor 2>&1 || true)"
check "kit-doctor openspec hint falls back to --tools claude" "printf '%s\n' \"\$doc_miss\" | grep -q -- '--tools claude --profile'"
echo "harnesses: all" >> "$UP2/.agent/kit.lock"
doc_all="$(cd "$UP2" && .agent/scripts/kit-doctor 2>&1 || true)"
check "kit-doctor openspec hint expands harnesses: all" "printf '%s\n' \"\$doc_all\" | grep -q -- '--tools claude,codex,gemini,antigravity,dsh --profile'"

# kit upgrade removes stale .agents/skills symlink when harnesses=claude & migrates CRLF/comment pre-0.17 cmd_dup
mkdir -p "$UP2/.agents"
ln -s ../.agent/skills "$UP2/.agents/skills"
sed -i.bak 's/^harnesses:.*/harnesses: claude/' "$UP2/.agent/kit.lock" && rm -f "$UP2/.agent/kit.lock.bak"
perl -i -pe 's{^cmd_dup:.*}{cmd_dup: npx -y jscpd\@4.0.5 --config .jscpd.json . # dup\r}' "$UP2/.agent/project.yaml"
commit_all "$UP2"
"$KIT" upgrade "$UP2" >"$UP2.up2.log" 2>&1
check "upgrade removes stale .agents/skills symlink when harnesses=claude" "[ ! -e \"\$UP2/.agents\" ] && [ ! -L \"\$UP2/.agents/skills\" ]"
check "upgrade migrates pre-0.17 cmd_dup with comment & CRLF" "grep -qF -- '--config .agent/config/jscpd.json .' \"\$UP2/.agent/project.yaml\""

# ---------------------------------------------------------------- Core-Plugin decoupling & Unified MCP (0.18.0)
printf '\n== core-plugin decoupling, dynamic AGENTS.md, and unified MCP registry (0.18)\n'
P0="$WORK/core-only"; fresh "$P0"; (cd "$P0" && git init -q -b main && printf '{"name":"p0","version":"1.0.0"}\n' > package.json)
"$KIT" init "$P0" --stack node --modules none --harness claude --yes --no-deps --no-setup --no-tools >"$P0.log" 2>&1
check "core-only install has no plugins dir content" "[ ! -d \"\$P0/.agent/plugins\" ] || [ -z \"\$(ls -A \"\$P0/.agent/plugins\")\" ]"
check "core-only AGENTS.md has no ghost kit-ba/openspec/mp- refs" "grep -q 'Core-only install' \"\$P0/AGENTS.md\" && ! grep -qE 'kit-ba|kit-sa|openspec/specs|mp-code-review' \"\$P0/AGENTS.md\""
check "core-only settings.json excludes module scripts" "! grep -qE 'kit-openspec|kit-diagrams|kit-ops-lint|kit-sec-scan' \"\$P0/.claude/settings.json\""
tools0="$(cd "$P0" && .agent/scripts/kit-tools status 2>&1 || true)"
doc0="$(cd "$P0" && .agent/scripts/kit-doctor 2>&1 || true)"
ci0="$(cd "$P0" && .agent/scripts/kit-ci api 2>&1 || true)"
new0_rc=0; new0="$(cd "$P0" && .agent/scripts/kit-new change x 2>&1)" || new0_rc=$?
gf_nospec="$(jq -cn '{tool_name:"Write",tool_input:{file_path:"openspec/specs/a/spec.md"}}' | CLAUDE_PROJECT_DIR="$P0" "$P0/.agent/hooks/guard-files.sh" 2>&1 || true)"
check "core-only kit-tools omits openspec/codegraph/mmdc" "! printf '%s\n' \"\$tools0\" | grep -qE '^(openspec|codegraph|mmdc|uvx) '"
check "core-only kit-doctor reports no module plugins" "printf '%s\n' \"\$doc0\" | grep -q 'no module tool plugins installed' && ! printf '%s\n' \"\$doc0\" | grep -q 'openspec/ missing'"
check "core-only kit-ci api skips cleanly without api plugin" "printf '%s\n' \"\$ci0\" | grep -q 'no plugin handles'"
check "core-only kit-new rejects change without openspec plugin" "[ $new0_rc -ne 0 ] && printf '%s\n' \"\$new0\" | grep -q 'unknown document kind'"
check "core-only guard-files has no OpenSpec ask without plugin" "! printf '%s\n' \"\$gf_nospec\" | grep -q 'editing a living spec'"

"$KIT" add openspec --dir "$P0" --yes >"$P0.add.log" 2>&1 || true
gf_spec="$(jq -cn '{tool_name:"Write",tool_input:{file_path:"openspec/specs/a/spec.md"}}' | CLAUDE_PROJECT_DIR="$P0" "$P0/.agent/hooks/guard-files.sh" 2>&1 || true)"
tools1="$(cd "$P0" && .agent/scripts/kit-tools status 2>&1 || true)"
doc1="$(cd "$P0" && .agent/scripts/kit-doctor 2>&1 || true)"
check "kit add openspec installs plugin & merges settings without .bak-kit" "[ -f \"\$P0/.agent/plugins/openspec/task.sh\" ] && grep -q 'kit-openspec' \"\$P0/.claude/settings.json\" && [ ! -e \"\$P0/.claude/settings.json.bak-kit\" ]"
check "openspec plugin activates guard-files living-spec prompt" "printf '%s\n' \"\$gf_spec\" | grep -q 'editing a living spec'"
check "openspec plugin populates kit-tools, kit-doctor & AGENTS.md" "printf '%s\n' \"\$tools1\" | grep -q '^openspec ' && printf '%s\n' \"\$doc1\" | grep -qE 'openspec/ (initialised|missing)' && grep -q 'openspec/specs/' \"\$P0/AGENTS.md\""

# Custom 3rd-party plugin discovery + Unified MCP sync (codegraph + serena + gemini + claude)
mkdir -p "$P0/.agent/plugins/acme"
cat > "$P0/.agent/plugins/acme/tools.tsv" <<'EOF'
acme-cli|echo 1.0||||plugin acme|0
EOF
cat > "$P0/.agent/plugins/acme/doctor.sh" <<'EOF'
ok "acme custom plugin loaded"
return 0
EOF
cat > "$P0/.agent/plugins/acme/ci-custom.sh" <<'EOF'
echo "ACME CI CUSTOM OK"
EOF
doc_acme="$(cd "$P0" && .agent/scripts/kit-doctor 2>&1 || true)"
tools_acme="$(cd "$P0" && .agent/scripts/kit-tools status 2>&1 || true)"
ci_acme="$(cd "$P0" && .agent/scripts/kit-ci custom 2>&1 || true)"
check "custom plugin discovered automatically by doctor/tools/ci" "printf '%s\n' \"\$doc_acme\" | grep -q 'acme custom plugin loaded' && printf '%s\n' \"\$tools_acme\" | grep -q '^acme-cli ' && printf '%s\n' \"\$ci_acme\" | grep -q 'ACME CI CUSTOM OK'"

M1="$WORK/mcp-sync"; fresh "$M1"; (cd "$M1" && git init -q -b main && touch app.py)
"$KIT" init "$M1" --stack python --modules codegraph,serena --harness claude,gemini --yes --no-deps --no-setup --no-tools >"$M1.log" 2>&1
check "canonical .agent/mcp.json, claude .mcp.json & gemini mcpServers wired on init" "[ -f \"\$M1/.agent/mcp.json\" ] && jq -e '.mcpServers.codegraph and .mcpServers.serena' \"\$M1/.agent/mcp.json\" >/dev/null && jq -e '.mcpServers.codegraph and .mcpServers.serena' \"\$M1/.mcp.json\" >/dev/null && jq -e '.mcpServers.serena' \"\$M1/.gemini/settings.json\" >/dev/null"
printf '{"mcpServers":{"user-custom":{"command":"echo"}}}\n' > "$M1/.mcp.json"
(cd "$M1" && .agent/scripts/kit-mcp sync >/dev/null 2>&1)
check "kit-mcp sync merges plugin servers into .mcp.json keeping user entries" "jq -e '.mcpServers[\"user-custom\"] and .mcpServers.codegraph and .mcpServers.serena' \"\$M1/.mcp.json\" >/dev/null"
# Upgrade keeps user plugin .agent/plugins/acme and removes unused kit plugins cleanly
(cd "$P0" && git add -A && git -c core.hooksPath=/dev/null commit -qm 'chore: custom plugin' --no-verify)
sed -i.bak 's/^modules:.*/modules: ba/' "$P0/.agent/project.yaml" "$P0/.agent/kit.lock" && rm -f "$P0/.agent/project.yaml.bak" "$P0/.agent/kit.lock.bak"
commit_all "$P0"
"$KIT" upgrade "$P0" >"$P0.up.log" 2>&1
check "upgrade cleans removed kit plugin, installs new module plugin, keeps custom plugin" "[ ! -d \"\$P0/.agent/plugins/openspec\" ] && [ -d \"\$P0/.agent/plugins/ba\" ] && [ -d \"\$P0/.agent/plugins/acme\" ]"
check "cmd_add tracked AGENTS.md so removing openspec updates AGENTS.md cleanly without .kit-new" "[ ! -e \"\$P0/AGENTS.md.kit-new\" ] && ! grep -q 'openspec/specs/' \"\$P0/AGENTS.md\" && grep -q 'kit-ba' \"\$P0/AGENTS.md\""

# Removing last MCP plugin cleans stale .agent/mcp.json
sed -i.bak 's/^modules:.*/modules:/' "$M1/.agent/project.yaml" "$M1/.agent/kit.lock" && rm -f "$M1/.agent/project.yaml.bak" "$M1/.agent/kit.lock.bak"
(cd "$M1" && git add -A && git -c core.hooksPath=/dev/null commit -qm 'chore: drop mcp modules' --no-verify)
"$KIT" upgrade "$M1" >"$M1.up.log" 2>&1
check "upgrade removes stale .agent/mcp.json when last MCP plugin is removed" "[ ! -e \"\$M1/.agent/mcp.json\" ] && (cd \"\$M1\" && .agent/scripts/kit-mcp status 2>&1 | grep -q 'no MCP plugins installed')"

# Security/edge-case hardening from 0.18 review
check "settings.json gates kit-mcp sync with ask while allowing status only" "! jq -e '.permissions.allow[] | select(. == \"Bash(.agent/scripts/kit-mcp:*)\")' \"\$P0/.claude/settings.json\" >/dev/null && jq -e '.permissions.allow[] | select(. == \"Bash(.agent/scripts/kit-mcp status)\")' \"\$P0/.claude/settings.json\" >/dev/null && jq -e '.permissions.ask[] | select(. == \"Bash(.agent/scripts/kit-mcp sync)\")' \"\$P0/.claude/settings.json\" >/dev/null"
kit_force_rc=0; (cd "$P0" && "$KIT" init "$P0" --stack node --modules ba --harness claude --force --yes --no-deps --no-setup --no-tools >/dev/null 2>&1) || kit_force_rc=$?
check "kit init --force retains .claude/settings.json in kit.manifest" "[ $kit_force_rc -eq 0 ] && grep -q '  \.claude/settings\.json$' \"\$P0/.agent/kit.manifest\""

# openspec doctor.sh survives broken openspec shim (non-zero --version) under set -e
P_OS="$WORK/os-shim"; fresh "$P_OS"; (cd "$P_OS" && git init -q -b main && printf '{"name":"p","version":"1.0.0"}\n' > package.json)
"$KIT" init "$P_OS" --stack node --modules openspec --yes --no-deps --no-setup --no-tools >/dev/null 2>&1
mkdir -p "$WORK/badbin"; printf '#!/bin/sh\nexit 1\n' > "$WORK/badbin/openspec"; chmod +x "$WORK/badbin/openspec"
os_doc_rc=0; os_doc_out="$(cd "$P_OS" && PATH="$WORK/badbin:$PATH" .agent/scripts/kit-doctor 2>&1)" || os_doc_rc=$?
check "kit-doctor survives non-zero openspec --version shim" "[ $os_doc_rc -le 1 ] && printf '%s\n' \"\$os_doc_out\" | grep -q 'failed to report version' && printf '%s\n' \"\$os_doc_out\" | grep -qE 'all .* checks ok|warning\(s\)|problem\(s\)'"

# guard-files.rules edge cases: no trailing newline, empty pattern skipped, CRLF, & expansion, .agent/plugins/ ask
mkdir -p "$P_OS/.agent/plugins/r"; perl -pi -e 's/^plan_gate:.*/plan_gate: off/' "$P_OS/.agent/project.yaml"   # this case is about rules files only
printf 'ask\t\tshould_not_match\r\n  # comment\r\nask\t^docs/foo/\tedit $rel' > "$P_OS/.agent/plugins/r/guard-files.rules"
gf_other="$(jq -cn '{tool_name:"Edit",tool_input:{file_path:"src/app.js"}}' | CLAUDE_PROJECT_DIR="$P_OS" "$P_OS/.agent/hooks/guard-files.sh" 2>&1 || true)"
gf_nonl="$(jq -cn '{tool_name:"Edit",tool_input:{file_path:"docs/foo/a&b.md"}}' | CLAUDE_PROJECT_DIR="$P_OS" "$P_OS/.agent/hooks/guard-files.sh" 2>&1 || true)"
gf_plug="$(jq -cn '{tool_name:"Edit",tool_input:{file_path:".agent/plugins/r/guard-files.rules"}}' | CLAUDE_PROJECT_DIR="$P_OS" "$P_OS/.agent/hooks/guard-files.sh" 2>&1 || true)"
check "guard-files.rules handles empty-pattern, EOF no-newline, CRLF, & path, and .agent/plugins ask" "[ -z \"\$gf_other\" ] && printf '%s' \"\$gf_nonl\" | grep -q 'edit docs/foo/a&b.md' && printf '%s' \"\$gf_plug\" | grep -q 'editing plugin definition'"

# kit-tools CRLF tools.tsv + literal metachar ensure + kit-mcp bad flags/invalid JSON cleanup
mkdir -p "$P_OS/.agent/plugins/aa"
printf 'crlf-tool|echo ok||||plugin r|1\r\nfoo.bar|echo ok||||plugin r|0\r\n' > "$P_OS/.agent/plugins/r/tools.tsv"
printf -- '- **aa** — no newline' > "$P_OS/.agent/plugins/aa/agent-summary.md"
"$KIT" init "$P_OS" --stack node --modules openspec --force --yes --no-deps --no-setup --no-tools >/dev/null 2>&1
check "kit-tools handles CRLF required flag and render_playbooks no-newline summary" "(cd \"\$P_OS\" && .agent/scripts/kit-tools status 2>&1 | grep -E 'crlf-tool .*required') >/dev/null && grep -qE '^- \*\*Specs \(.openspec.\)' \"\$P_OS/AGENTS.md\""
ensure_dot_rc=0; (cd "$P_OS" && .agent/scripts/kit-tools ensure 'foo+bar' --yes >/dev/null 2>&1) || ensure_dot_rc=$?
check "kit-tools ensure matches tool name literally (not regex)" "[ $ensure_dot_rc -ne 0 ]"
bad_mcp_rc=0; (cd "$P_OS" && .agent/scripts/kit-mcp sync --target bogus >/dev/null 2>&1) || bad_mcp_rc=$?
bad_flag_rc=0; (cd "$P_OS" && .agent/scripts/kit-mcp sync --target >/dev/null 2>&1) || bad_flag_rc=$?
check "kit-mcp sync rejects invalid target and missing flag value" "[ $bad_mcp_rc -ne 0 ] && [ $bad_flag_rc -ne 0 ]"
printf '{broken json' > "$P_OS/.mcp.json"
mkdir -p "$P_OS/.agent/plugins/r" && printf '{"mcpServers":{"x":{"command":"echo"}}}\n' > "$P_OS/.agent/plugins/r/mcp.json"
(cd "$P_OS" && .agent/scripts/kit-mcp sync --target claude >/dev/null 2>&1 || true)
check "kit-mcp cleans up temp files when destination JSON is invalid" "[ ! -e \"\$P_OS/.mcp.json.tmp\" ]"

# kit-board --ready filters to runnable todo tasks + kit-parallel skill installed
B_RDY="$WORK/board-ready"; fresh "$B_RDY"; (cd "$B_RDY" && git init -q -b main && touch app.py)
"$KIT" init "$B_RDY" --stack python --modules none --harness claude --yes --no-deps --no-setup --no-tools >/dev/null 2>&1
(cd "$B_RDY" && git add -A && git -c core.hooksPath=/dev/null commit -qm 'chore: init' --no-verify && git branch develop && git checkout -q develop \
  && .agent/scripts/kit-task new "Ready A" --priority P1 >/dev/null \
  && .agent/scripts/kit-task new "Blocked B" --priority P1 >/dev/null \
  && .agent/scripts/kit-task new "Done Dep" --priority P2 >/dev/null \
  && .agent/scripts/kit-task new "Ready After Done" --priority P2 >/dev/null)
perl -pi -e 's/^depends_on: \[\]/depends_on: ["TASK-001"]/' "$B_RDY"/.agent/tasks/TASK-002-*.md
perl -pi -e 's/^status: todo/status: done/' "$B_RDY"/.agent/tasks/TASK-003-*.md
perl -pi -e 's/^depends_on: \[\]/depends_on: ["TASK-003"] # ready after done\r/' "$B_RDY"/.agent/tasks/TASK-004-*.md
b_json="$(cd "$B_RDY" && .agent/scripts/kit-board --ready --json 2>&1 || true)"
b_txt="$(cd "$B_RDY" && .agent/scripts/kit-board --ready 2>&1 || true)"
b_html_rc=0; (cd "$B_RDY" && .agent/scripts/kit-board --ready --html >/dev/null 2>&1) || b_html_rc=$?
check "kit-board --ready handles quoted/commented/CRLF deps and excludes done/blocked tasks" "printf '%s' \"\$b_json\" | jq -e '(.tasks | map(.id) | sort) == [\"TASK-001\",\"TASK-004\"]' >/dev/null && printf '%s\n' \"\$b_txt\" | grep -q 'READY TODO (2)' && printf '%s\n' \"\$b_txt\" | grep -q 'TASK-001' && ! printf '%s\n' \"\$b_txt\" | grep -q 'TASK-002'"
check "kit-board rejects --ready with --html and keeps --help clean" "[ $b_html_rc -ne 0 ] && ! (cd \"\$B_RDY\" && .agent/scripts/kit-board --help | grep -q 'lib\.sh')"
check "kit-parallel skill wired into AGENTS.md and .claude/skills" "[ -f \"\$B_RDY/.agent/skills/kit-parallel/SKILL.md\" ] && [ -L \"\$B_RDY/.claude/skills/kit-parallel\" ] && grep -q 'kit-parallel' \"\$B_RDY/AGENTS.md\""

# Clean 1-folder (.agent/) default + explicit --harness all + upgrade --harness none cleanup
H_DEF="$WORK/harness-def"; fresh "$H_DEF"; (cd "$H_DEF" && git init -q -b main && touch app.py)
"$KIT" init "$H_DEF" --stack python --preset data --yes --no-deps --no-setup --no-tools >"$H_DEF.log" 2>&1
check "default kit init keeps clean root (.agent/ + AGENTS.md only, no harness/openspec/codegraph dirs)" "grep -q '^harnesses: none\$' \"\$H_DEF/.agent/kit.lock\" && [ -d \"\$H_DEF/.agent\" ] && [ -f \"\$H_DEF/AGENTS.md\" ] && [ ! -e \"\$H_DEF/.claude\" ] && [ ! -e \"\$H_DEF/.agents\" ] && [ ! -e \"\$H_DEF/.gemini\" ] && [ ! -e \"\$H_DEF/.mcp.json\" ] && [ ! -e \"\$H_DEF/openspec\" ] && [ ! -e \"\$H_DEF/.codegraph\" ]"

H_ALL="$WORK/harness-all"; fresh "$H_ALL"; (cd "$H_ALL" && git init -q -b main && touch app.py)
"$KIT" init "$H_ALL" --stack python --harness all --yes --no-deps --no-setup --no-tools >"$H_ALL.log" 2>&1
check "explicit --harness all wires claude/gemini/codex/antigravity" "grep -q '^harnesses: all\$' \"\$H_ALL/.agent/kit.lock\" && [ -L \"\$H_ALL/.claude/skills/kit-task\" ] && [ -L \"\$H_ALL/.agents/skills\" ] && grep -q AGENTS.md \"\$H_ALL/.gemini/settings.json\""
commit_all "$H_ALL"
"$KIT" upgrade "$H_ALL" --harness none >"$H_ALL.clean.log" 2>&1
check "kit upgrade --harness none cleans removed .claude/.agents/.gemini back to .agent/" "grep -q '^harnesses: none\$' \"\$H_ALL/.agent/kit.lock\" && [ ! -e \"\$H_ALL/.claude\" ] && [ ! -e \"\$H_ALL/.agents\" ] && [ ! -e \"\$H_ALL/.gemini\" ]"

H_CDX="$WORK/harness-codex"; fresh "$H_CDX"; (cd "$H_CDX" && git init -q -b main && touch app.py)
"$KIT" init "$H_CDX" --stack python --preset app --harness codex --yes --no-deps --no-setup --no-tools >"$H_CDX.log" 2>&1
"$KIT" add serena --dir "$H_CDX" --yes >"$H_CDX.add.log" 2>&1
check "codex-only init (with ba/sa/devops/security) & kit add omit .claude/ completely" "[ ! -e \"\$H_CDX/.claude\" ] && [ -L \"\$H_CDX/.agents/skills\" ] && [ -f \"\$H_CDX/.agent/skills/kit-ba/SKILL.md\" ]"

H_NONE="$WORK/harness-none"; fresh "$H_NONE"; mkdir -p "$H_NONE/bin"; cp "$OS/bin/openspec" "$H_NONE/bin/openspec"; (cd "$H_NONE" && git init -q -b main && echo '{}' > package.json)
"$KIT" init "$H_NONE" --preset app --harness none --yes --no-deps --no-setup --no-tools >"$H_NONE.log" 2>&1
(cd "$H_NONE" && PATH="$H_NONE/bin:$PATH" "$ROOT/modules/openspec/setup.sh" >/dev/null 2>&1)
check "harness=none keeps .claude/.agents/.gemini absent even after openspec setup" "grep -q '^harnesses: none\$' \"\$H_NONE/.agent/kit.lock\" && [ ! -e \"\$H_NONE/.claude\" ] && [ ! -e \"\$H_NONE/.agents\" ] && [ ! -e \"\$H_NONE/.gemini\" ]"

bad_h_rc=0; "$KIT" init "$H_NONE" --harness claud --yes --no-deps --no-setup --no-tools >/dev/null 2>&1 || bad_h_rc=$?
check "unknown --harness token fails cleanly" "[ $bad_h_rc -ne 0 ]"

# Legacy install without harnesses: in kit.lock falls back to claude on kit upgrade & kit add
H_LEG="$WORK/harness-legacy"; fresh "$H_LEG"; (cd "$H_LEG" && git init -q -b main && touch app.py)
"$KIT" init "$H_LEG" --stack python --harness claude --yes --no-deps --no-setup --no-tools >"$H_LEG.log" 2>&1
sed -i.bak '/^harnesses:/d' "$H_LEG/.agent/kit.lock" && rm -f "$H_LEG/.agent/kit.lock.bak"
commit_all "$H_LEG"
"$KIT" upgrade "$H_LEG" >"$H_LEG.up.log" 2>&1
check "upgrade without harnesses: in kit.lock falls back to claude cleanly" "grep -q '^harnesses: claude\$' \"\$H_LEG/.agent/kit.lock\" && [ ! -e \"\$H_LEG/.agents\" ] && [ ! -e \"\$H_LEG/.gemini\" ]"

# --- STACK-DATA real-world adoption fixes (kit-doctor compound cmds, --local, docs/ hygiene, adopt-scan, stale develop, compose profiles)
printf '\n== STACK-DATA adoption lessons: doctor compound cmd, --local, docs/ cleanup, scan FP, stale develop, compose profiles\n'
SD="$WORK/sd-adopt"; fresh "$SD"
( cd "$SD" && git init -q -b main && mkdir -p ingestion transform docs/data docs/daily platform/compose tools/checks \
  && printf "[project]\nname=\"i\"\n" > ingestion/pyproject.toml && touch ingestion/uv.lock \
  && printf "name: t\n" > transform/dbt_project.yml \
  && printf "# Repo README\n" > docs/README.md \
  && printf "# Sources\n" > docs/data/SOURCES.md \
  && printf "def find_by_email(self, email: str) -> None:\n    pass\n| email | string | desc |\nphone: \"example_placeholder\" # kit:allow-secret\n" > docs/skeleton.md \
  && printf "print(1)\n" > tools/checks/check_serving.py \
  && printf "stages: [lint, test]\ncheck:\n  stage: lint\n  script:\n    - uv run --no-project python tools/checks/check_serving.py --token glpat-SeCrEt999\n" > .gitlab-ci.yml \
  && printf "services:\n  core:\n    image: postgres:16\n" > platform/compose/core.yml \
  && printf "A=1\n" > platform/.env && printf "A=example\n" > platform/.env.example \
  && printf "*.pyc\n.env\n" > .gitignore \
  && printf "repos:\n  - repo: local\n    hooks: []\n" > .pre-commit-config.yaml \
  && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify \
  && git branch develop \
  && echo "c2" > c.txt && git add c.txt && git -c core.hooksPath=/dev/null commit -qm c2 --no-verify \
  && echo "c3" > c2.txt && git add c2.txt && git -c core.hooksPath=/dev/null commit -qm c3 --no-verify )
"$KIT" init "$SD" --preset data --local --yes --no-deps --no-setup --no-tools >"$SD.log" 2>&1
check "--local keeps git status clean (no modified .gitignore or untracked kit files)" "[ -z \"\$(git -C \"\$SD\" status --porcelain)\" ] && [ \"\$(git -C \"\$SD\" diff --name-only)\" = '' ] && grep -q '^local_only: true\$' \"\$SD/.agent/kit.lock\""
# --local keeps .agent/ in .git/info/exclude, so kit-task finish must not die on `git add` of the ignored task file
LF="$WORK/local-finish"; fresh "$LF"
( cd "$LF" && git init -q -b main && git config user.name T && git config user.email t@example.com \
  && printf '{"name":"x","version":"1.0.0"}\n' > package.json && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: init" )
"$KIT" init "$LF" --stack node --modules none --harness none --local --yes --no-deps --no-setup --no-tools >"$LF.log" 2>&1 || true
perl -pi -e 's/^cmd_test:.*/cmd_test:/' "$LF/.agent/project.yaml" 2>/dev/null || true   # finish runs kit-run check: no npm needed here
lf_rc=0; lf_out="$(cd "$LF" && git checkout -q -b develop && .agent/scripts/kit-task new "Tidy readme" --type chore >/dev/null 2>&1 \
  && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1 && f="$(ls .agent/tasks/TASK-001-*.md)" \
  && perl -0pi -e 's/(## 1\. Understand\n(?:<!--.*?-->\n)?)/$1Source: readme request (T, 2026-11-30)\n/s; s/^- \[ \] (.*)$/- [x] $1 — n\/a: chore/mg; s/(## 3\. Solution\n(?:<!--.*?-->\n)?)/$1Edit README only.\n/s; s/(## 7\. Result\n(?:<!--.*?-->\n)?)/$1README tidied.\n/s' "$f" \
  && .agent/scripts/kit-task finish 2>&1)" || lf_rc=$?
check "--local: kit-task finish completes although .agent/ is git-ignored" "[ $lf_rc -eq 0 ] && printf '%s' \"\$lf_out\" | grep -q 'nothing pushed and no PR opened'"
check "existing docs kept without *.kit-new or unrequested docs/qa/TEST-PLAN.md" "[ ! -e \"\$SD/docs/README.md.kit-new\" ] && [ ! -e \"\$SD/docs/data/SOURCES.md.kit-new\" ] && [ ! -e \"\$SD/docs/qa/TEST-PLAN.md\" ] && grep -q 'Repo README' \"\$SD/docs/README.md\""
check "stale local develop behind main picks trunk-based flow" "[ \"\$(yv \"\$SD\" develop_branch)\" = main ] && grep -q \"stale 'develop'\" \"\$SD.log\""
# …but a --no-ff release merge into main (with a commit made on the release branch) is gitflow working as intended
GF="$WORK/gf-release"; fresh "$GF"
( cd "$GF" && git init -q -b main && git config user.name T && git config user.email t@example.com \
  && printf '{"name":"x","version":"1.0.0"}\n' > package.json && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: init" \
  && git branch develop && git checkout -q -b release/1.0 develop && echo 1.0 > VERSION && git add -A \
  && git -c core.hooksPath=/dev/null commit -qm "chore: bump 1.0" && git checkout -q main && git -c core.hooksPath=/dev/null merge -q --no-ff --no-edit release/1.0 )
"$KIT" init "$GF" --stack node --modules none --harness none --yes --no-deps --no-setup --no-tools >"$GF.log" 2>&1 || true
check "local develop behind main only by a --no-ff release merge keeps gitflow" "[ \"\$(yv \"\$GF\" develop_branch)\" = develop ] && ! grep -q \"stale 'develop'\" \"\$GF.log\""
check "init surfaces uncovered CI check script path without printing token" "grep -q 'tools/checks/check_serving.py' \"\$SD.log\" && ! grep -q 'glpat-SeCrEt999' \"\$SD.log\""
# Verify kit-doctor parses compound (cd ... && ...) && uv run --no-project ... cleanly and succeeds in --local mode
SD_BIN="$WORK/sd-bin"; mkdir -p "$SD_BIN"
for tool in uv sqlfluff gitleaks; do printf '#!/bin/sh\nexit 0\n' > "$SD_BIN/$tool"; chmod +x "$SD_BIN/$tool"; done
sed -i.bak -e 's#^cmd_lint:.*#cmd_lint: (cd ingestion \&\& uv run ruff check .) \&\& uv run --no-project --with pyyaml python tools/checks/check_serving.py#' \
  -e 's#^cmd_typecheck:.*#cmd_typecheck:#' -e 's#^cmd_test:.*#cmd_test:#' -e 's#^cmd_build:.*#cmd_build:#' -e 's#^cmd_install:.*#cmd_install: (cd ingestion \&\& uv sync)#' \
  "$SD/.agent/project.yaml" && rm -f "$SD/.agent/project.yaml.bak"
printf 'ok\n' > "$SD/.agent/context/PROJECT.md"
sd_doc_rc=0; sd_doc="$(cd "$SD" && PATH="$SD_BIN:$PATH" .agent/scripts/kit-doctor 2>&1)" || sd_doc_rc=$?
check "kit-doctor parses compound cmd_lint without '(cd' false error and exits 0 in --local mode" "[ $sd_doc_rc -eq 0 ] && ! printf '%s\n' \"\$sd_doc\" | grep -q \"'(cd'\" && printf '%s\n' \"\$sd_doc\" | grep -q 'lint: uv run python' && printf '%s\n' \"\$sd_doc\" | grep -q 'local-only mode'"
# Verify warn_ignored_kit_files / kit-doctor report exact subpath (docs/daily/) instead of docs/ when excluded via .git/info/exclude
SD_EX="$WORK/sd-exclude"; fresh "$SD_EX"
( cd "$SD_EX" && git init -q -b main && printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify && mkdir -p .git/info && printf "docs/daily/\n" > .git/info/exclude )
"$KIT" init "$SD_EX" --stack node --modules none --yes --no-deps --no-setup --no-tools >"$SD_EX.log" 2>&1
sd_ex_doc="$(cd "$SD_EX" && .agent/scripts/kit-doctor 2>&1 || true)"
check "ignored subfolder docs/daily/ in .git/info/exclude does not roll up to docs/ or blame .gitignore" "grep 'ignores kit files' \"\$SD_EX.log\" | grep -q '.git/info/exclude' && grep 'ignores kit files' \"\$SD_EX.log\" | grep -q 'docs/daily/' && ! grep 'ignores kit files' \"\$SD_EX.log\" | grep -qE ' docs/( |$)' && printf '%s\n' \"\$sd_ex_doc\" | grep -q 'docs/daily/'"
# Verify kit-adopt-scan skips Python/SQL type hints (email: str, [str]) and Markdown doc table rows
printf 'field: [str]\n' >> "$SD/docs/skeleton.md"
sd_scan="$(cd "$SD" && .agent/scripts/kit-adopt-scan 2>/dev/null || true)"
check "kit-adopt-scan ignores type annotations (email: str, [str]) and table docs in §4" "! printf '%s\n' \"\$sd_scan\" | grep -q 'skeleton.md'"
# Verify --local with --preset app (devops) + partial tracked .claude/ + transition out of --local cleanly
SD_APP="$WORK/sd-local-app"; fresh "$SD_APP"
( cd "$SD_APP" && git init -q -b main && mkdir -p .claude/commands docs && printf "# cmd\n" > .claude/commands/x.md && printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && printf "*.md\n" > docs/.gitignore && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify )
"$KIT" init "$SD_APP" --stack node --preset app --harness claude --local --yes --no-deps --no-setup --no-tools >"$SD_APP.log" 2>&1
check "--local + --preset app keeps tracked files and .env.example/.claude clean" "[ -z \"\$(git -C \"\$SD_APP\" status --porcelain)\" ] && [ ! -e \"\$SD_APP/.env.example\" ]"
"$KIT" init "$SD_APP" --stack node --preset app --harness claude --yes --no-deps --no-setup --no-tools >"$SD_APP.shared.log" 2>&1
check "re-running without --local clears local_only from kit.lock & detects docs/.gitignore accurately" "! grep -q '^local_only:' \"\$SD_APP/.agent/kit.lock\" && grep 'ignores kit files' \"\$SD_APP.shared.log\" | grep -q 'docs/\.gitignore'"
# Verify trailing `uv run --project` without value does not crash kit-doctor under set -u
sed -i.bak 's#^cmd_lint:.*#cmd_lint: uv run --project#' "$SD/.agent/project.yaml" && rm -f "$SD/.agent/project.yaml.bak"
sd_trail_rc=0; sd_trail="$(cd "$SD" && PATH="$SD_BIN:$PATH" .agent/scripts/kit-doctor 2>&1)" || sd_trail_rc=$?
check "kit-doctor handles trailing uv run --project without unbound variable error" "[ $sd_trail_rc -eq 0 ] && ! printf '%s\n' \"\$sd_trail\" | grep -q 'unbound variable'"
# Verify kit-compose profiles warns on shared platform/.env fallback for staging/prod
sd_prof="$(cd "$SD" && .agent/scripts/kit-compose profiles 2>&1 || true)"
check "kit-compose profiles warns when staging/prod fall back to shared .env" "printf '%s\n' \"\$sd_prof\" | grep -q 'shared fallback!' && printf '%s\n' \"\$sd_prof\" | grep -q 'fall back to shared'"
fi

# ---------------------------------------------------------------- dangling instructions, global pip, harness auto, inception gate, README drift (0.20.0)
if in_shard 8; then
printf '\n== installed playbooks only point at installed commands / kinds / playbooks; dev deps never pip-install outside a venv\n'
refcheck() { # refcheck <project> → prints "<file>: <problem>" for every reference to something this install does not have
  # A reference is fine on a line — or under a heading — that says it is conditional: "when/if … installed|enabled|active".
  ( cd "$1" || exit 2
    local cond='(when|if|once|unless)[^.;|]*(installed|enabled|active|present)|optional plugin'
    local kinds=" task testplan adr module doc " names=" " f k d
    for f in .agent/plugins/*/new-*.sh; do [ -f "$f" ] && { k="${f##*/new-}"; kinds="$kinds${k%.sh} "; }; done
    for d in .agent/skills/*/; do [ -d "$d" ] && names="$names$(basename "$d") "; done
    for f in .agent/scripts/*; do names="$names$(basename "$f") "; done
    find AGENTS.md .agent/skills .agent/rules .agent/checklists .agent/plugins .claude/agents -name '*.md' 2>/dev/null | sort |
    while IFS= read -r f; do
      awk -v cond="$cond" -v f="$f" -v kinds="$kinds" -v names="$names" '
        function lc(s) { return tolower(s) }
        /^#/ { sec = (lc($0) ~ cond) }
        { if (sec || lc($0) ~ cond) next
          s = $0
          while (match(s, /\.agent\/scripts\/kit-[a-z0-9-]+/)) { r = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
            if (system("[ -e \"" r "\" ]") != 0) print f ": missing script " r }
          s = " " $0
          while (match(s, /[^.a-zA-Z0-9_-]kit-new [a-z]+/)) { r = substr(s, RSTART + 9, RLENGTH - 9); s = substr(s, RSTART + RLENGTH)
            if (index(kinds, " " r " ") == 0) print f ": kit-new kind \"" r "\" not installed" }
          s = $0
          while (match(s, /(`|\*\*)(kit|mp)-[a-z0-9-]+/)) { r = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH); sub(/^[`*]+/, "", r)
            if (index(names, " " r " ") == 0) print f ": playbook/command \"" r "\" not installed" } }' "$f"
    done )
}
for pr in data platform minimal; do
  A="$WORK/refs-$pr"; fresh "$A"; (cd "$A" && git init -q -b main && printf 'name: x\n' > dbt_project.yml)
  "$KIT" init "$A" --yes --no-deps --no-setup --no-tools --stack dbt --preset "$pr" --harness claude >"$A.log" 2>&1 || true
  refs="$(refcheck "$A" || true)"; [ -z "$refs" ] || printf '%s\n' "$refs" | sed 's/^/       /'
  check "$pr preset: playbooks reference only installed commands, kit-new kinds and playbooks" "[ -f \"\$A/.agent/scripts/kit-new\" ] && [ -z \"\$refs\" ]"
done
A="$WORK/refs-data"   # the playbook's fallback path works on the lean data preset
out="$(cd "$A" && .agent/scripts/kit-new change add-orders --schema data-flow 2>&1 || true)"
check "data preset: kit-data tells the agent what to do without openspec" "printf '%s' \"\$out\" | grep -q 'unknown document kind' && grep -q 'Without it: one kit task per dataset' \"\$A/.agent/skills/kit-data/SKILL.md\""
commit_all "$A"; "$KIT" add openspec --dir "$A" </dev/null >"$A.add.log" 2>&1 || true   # no tty → module setup (network) skipped
check "kit add openspec later also brings the data-flow schema of module data" "[ -f \"\$A/openspec/schemas/kit-flow/schema.yaml\" ] && [ -f \"\$A/openspec/schemas/data-flow/schema.yaml\" ]"

# --yes on a new dbt project: dev deps (pip) are not installed into the machine's interpreter when no virtualenv is active
PB="$WORK/fake-pip"; rm -rf "$PB"; mkdir -p "$PB"
printf '#!/bin/sh\necho "$@" >> "%s/pip.calls"\n' "$PB" > "$PB/pip"; chmod +x "$PB/pip"
A="$WORK/deps-dbt"; fresh "$A"; (cd "$A" && git init -q -b main && printf 'name: x\n' > dbt_project.yml)
( unset VIRTUAL_ENV; PATH="$PB:$PATH" "$KIT" init "$A" --yes --no-setup --no-tools --modules none --stack dbt >"$A.log" 2>&1 ) || true
check "--yes without a virtualenv: dbt dev deps are not pip-installed globally" "[ ! -f \"\$PB/pip.calls\" ] && grep -q 'no virtualenv active' \"\$A.log\""
A="$WORK/deps-dbt-venv"; fresh "$A"; (cd "$A" && git init -q -b main && printf 'name: x\n' > dbt_project.yml)
( VIRTUAL_ENV="$WORK/venv" PATH="$PB:$PATH" "$KIT" init "$A" --yes --no-setup --no-tools --modules none --stack dbt >"$A.log" 2>&1 ) || true
check "inside a virtualenv they are installed"     "grep -q 'install dbt-core' \"\$PB/pip.calls\" 2>/dev/null"

# --harness auto (default): the harness the repo or the machine already uses gets its adapter (Claude Code: hooks + AGENTS.md import)
lockh() { sed -n 's/^harnesses:[[:space:]]*//p' "$1/.agent/kit.lock" | head -n1; }
A="$WORK/harn-none"; ad "$A" 'touch app.py' --stack python
check "auto, nothing found: clean root, harnesses none" "[ ! -e \"\$A/.claude\" ] && [ ! -e \"\$A/.gemini\" ] && [ \"\$(lockh \"\$A\")\" = none ]"
A="$WORK/harn-repo"; ad "$A" 'touch app.py && printf "# own rules\n" > CLAUDE.md && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack python
check "auto: a repo with CLAUDE.md gets the Claude adapter (hooks)" "[ -f \"\$A/.claude/settings.json\" ] && [ \"\$(lockh \"\$A\")\" = claude ] && grep -q 'claude: repo has' \"\$A.log\""
HB="$WORK/harn-bin"; rm -rf "$HB"; mkdir -p "$HB"; printf '#!/bin/sh\nexit 0\n' > "$HB/claude"; chmod +x "$HB/claude"
A="$WORK/harn-path"; fresh "$A"; (cd "$A" && git init -q -b main && touch app.py)
( unset KIT_HARNESS_DETECT; PATH="$HB:$PATH" "$KIT" init "$A" --yes --no-deps --no-setup --no-tools --modules none --stack python >"$A.log" 2>&1 ) || true
check "auto: claude on PATH → .claude/settings.json + AGENTS.md import" "[ -f \"\$A/.claude/settings.json\" ] && grep -q AGENTS.md \"\$A/.claude/CLAUDE.md\" && [[ \",\$(lockh \"\$A\"),\" == *',claude,'* ]]"
A="$WORK/harn-optout"; fresh "$A"; (cd "$A" && git init -q -b main && touch app.py)
( unset KIT_HARNESS_DETECT; PATH="$HB:$PATH" "$KIT" init "$A" --harness none --yes --no-deps --no-setup --no-tools --modules none --stack python >"$A.log" 2>&1 ) || true
out="$(cd "$A" && PATH="$HB:$PATH" .agent/scripts/kit-doctor 2>&1 || true)"
check "--harness none still wins; kit-doctor says Claude Code runs without hooks" "[ ! -e \"\$A/.claude\" ] && printf '%s\n' \"\$out\" | grep -q 'Claude Code is installed but this project has no .claude/ adapter' && printf '%s\n' \"\$out\" | grep -q -- '--harness claude'"
A="$WORK/harn-optout"; (cd "$A" && git add -A && git -c core.hooksPath=/dev/null commit -qm kit --no-verify) >/dev/null 2>&1
( unset KIT_HARNESS_DETECT; PATH="$HB:$PATH" "$KIT" upgrade "$A" --harness auto >"$A.up.log" 2>&1 ) || true
check "kit upgrade --harness auto adds the detected adapter" "[ -f \"\$A/.claude/settings.json\" ]"

# new project: kit-inception first — product tasks start only once PROJECT.md has no TODO; docs tasks (inception itself) always start
A="$WORK/incept"; fresh "$A"; (cd "$A" && git init -q -b main && printf '{"name":"x","version":"1"}\n' > package.json)
"$KIT" init "$A" --yes --no-deps --no-setup --no-tools --stack node --preset data >"$A.log" 2>&1 || true
commit_all "$A"; git -C "$A" branch -q develop 2>/dev/null || true
check "new project: next step and AGENTS.md route to kit-inception" "grep -q 'run kit-inception, then kit-data, then kit-plan' \"\$A.log\" && grep -q 'kit-inception' \"\$A/AGENTS.md\" && [ -f \"\$A/.agent/skills/kit-inception/SKILL.md\" ] && grep -q '^require_project_context: true' \"\$A/.agent/project.yaml\""
out="$(cd "$A" && .agent/scripts/kit-task new "Orders mart" --type feature >/dev/null && .agent/scripts/kit-task start TASK-001 2>&1)" && rc=0 || rc=$?
check "feature task refused while PROJECT.md has TODO (points to kit-inception)" "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'kit-inception' && [ \"\$(git -C \"\$A\" branch --show-current)\" != feature/TASK-001-orders-mart ]"
out="$(cd "$A" && .agent/scripts/kit-task new "Inception: shop" --type docs >/dev/null && .agent/scripts/kit-task start TASK-002 2>&1)" && rc=0 || rc=$?
check "the inception (docs) task starts with TODOs left"  "[ $rc -eq 0 ] && git -C \"\$A\" branch --show-current | grep -q '^docs/TASK-002-'"
fill_project "$A"; (cd "$A" && git add -A && git -c core.hooksPath=/dev/null commit -qm "docs: charter" --no-verify && git checkout -q develop && git merge -q --no-ff --no-verify docs/TASK-002-inception-shop -m merge) >/dev/null 2>&1
out="$(cd "$A" && .agent/scripts/kit-task start TASK-001 2>&1)" && rc=0 || rc=$?
check "charter written → the feature task starts"       "[ $rc -eq 0 ] && [ \"\$(git -C \"\$A\" branch --show-current)\" = feature/TASK-001-orders-mart ]"
B="$WORK/incept-old"; ad "$B" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node
perl -ni -e 'print unless /^require_project_context:/' "$B/.agent/project.yaml"; commit_all "$B"
"$KIT" upgrade "$B" --allow-dirty >"$B.up.log" 2>&1 || true
check "kit upgrade adds require_project_context: false (in-flight work never blocked)" "grep -q '^require_project_context: false' \"\$B/.agent/project.yaml\""
out_todo="$(cd "$B" && .agent/scripts/kit-doctor 2>&1 || true)"; fill_project "$B"; out="$(cd "$B" && .agent/scripts/kit-doctor 2>&1 || true)"
check "kit-doctor: TODOs flagged, and not the template comment's TODO once the charter is filled" "printf '%s' \"\$out_todo\" | grep -q 'PROJECT.md still has TODOs' && ! printf '%s' \"\$out\" | grep -q 'PROJECT.md still has TODOs'"

# kit-analysis: every finding cites a saved, re-runnable query whose result comes from its current text (kit-dq query / cite, kit-task verify)
A="$WORK/incept"   # data preset, charter filled, on feature/TASK-001-orders-mart
FS="$WORK/fake-sql.sh"; printf '#!/bin/sh\ncat >/dev/null\nprintf "region,orders\\n"; i=0; while [ $i -lt ${FAKE_LINES:-2} ]; do echo "R$i,$i"; i=$((i+1)); done\n' > "$FS"; chmod +x "$FS"
perl -pi -e "s#^cmd_sql:.*#cmd_sql: $FS#; s#^analysis_max_rows:.*#analysis_max_rows: 5#" "$A/.agent/project.yaml"
rep="$(cd "$A" && .agent/scripts/kit-new analysis "Why did orders drop" 2>/dev/null | head -n1 || true)"; rep="${rep:-docs/data/analysis/missing.md}"; q="analysis/why-did-orders-drop/01-orders-by-region.sql"
check "kit-new analysis: report from the template + a query folder" "[ -f \"\$A/\$rep\" ] && [ -d \"\$A/analysis/why-did-orders-drop\" ] && grep -q '^## Findings' \"\$A/\$rep\""
c0=0; (cd "$A" && .agent/scripts/kit-dq cite "$rep" >/dev/null 2>&1) || c0=$?
mkdir -p "$A/analysis/why-did-orders-drop"; printf -- '-- why: orders per region this month\nSELECT region, COUNT(*) AS orders FROM orders GROUP BY region\n' > "$A/$q"
printf -- 'DELETE FROM orders\n' > "$A/analysis/why-did-orders-drop/09-bad.sql"
w=0; (cd "$A" && .agent/scripts/kit-dq query analysis/why-did-orders-drop/09-bad.sql >/dev/null 2>&1) || w=$?
big=0; (cd "$A" && FAKE_LINES=50 .agent/scripts/kit-dq query "$q" >/dev/null 2>&1) || big=$?
check "kit-dq query refuses a write and a row dump (nothing saved)" "[ $w -ne 0 ] && [ $big -ne 0 ] && [ ! -f \"\$A/analysis/why-did-orders-drop/01-orders-by-region.result.txt\" ]"
(cd "$A" && .agent/scripts/kit-dq query "$q" >/dev/null 2>&1) || true
check "kit-dq query saves the result with the query's sha256" "grep -q '^-- query-sha256: ' \"\$A/analysis/why-did-orders-drop/01-orders-by-region.result.txt\" && grep -q '^R1,1' \"\$A/analysis/why-did-orders-drop/01-orders-by-region.result.txt\""
Q="$q" perl -0pi -e 's/^## Findings\n- \n/## Findings\n- R1 has 1 order (`$ENV{Q}`)\n/m' "$A/$rep"
c1=0; (cd "$A" && .agent/scripts/kit-dq cite "$rep" >/dev/null 2>&1) || c1=$?
perl -0pi -e 's/^(- R1 has 1 order [^\n]*\n)/$1- R0 has 0 orders\n/m' "$A/$rep"
c2=0; c2o="$(cd "$A" && .agent/scripts/kit-dq cite "$rep" 2>&1)" || c2=$?
perl -0pi -e 's/- R0 has 0 orders\n//' "$A/$rep"; printf -- '-- edited\n' >> "$A/$q"
c3=0; c3o="$(cd "$A" && .agent/scripts/kit-dq cite "$rep" 2>&1)" || c3=$?
check "kit-dq cite: empty findings fail, a cited current query passes" "[ $c0 -ne 0 ] && [ $c1 -eq 0 ]"
check "kit-dq cite: a finding without a query fails" "[ $c2 -ne 0 ] && printf '%s' \"\$c2o\" | grep -q 'finding without a query'"
check "kit-dq cite: a query edited after its result fails" "[ $c3 -ne 0 ] && printf '%s' \"\$c3o\" | grep -q 'changed after its result'"
vo="$(cd "$A" && .agent/scripts/kit-task verify TASK-001 2>&1 || true)"
check "kit-task verify runs the citation gate on the reports a task changed" "printf '%s' \"\$vo\" | grep -q 'analysis: a finding has no query, or a cited query'"
(cd "$A" && .agent/scripts/kit-dq query "$q" >/dev/null 2>&1) || true; vo="$(cd "$A" && .agent/scripts/kit-task verify TASK-001 2>&1 || true)"
check "… and passes it once the query is re-run" "printf '%s' \"\$vo\" | grep -q 'analysis: every finding cites a query with a current result'"
q_cmt="analysis/why-did-orders-drop/02-block-comment.sql"
printf '/* lead comment; \\x */\nSELECT '\''it'\'''\''s ok'\'' AS note, COUNT(*) FROM orders;\n' > "$A/$q_cmt"
qc_rc=0; (cd "$A" && .agent/scripts/kit-dq query "$q_cmt" >/dev/null 2>&1) || qc_rc=$?
check "kit-dq query accepts SQL block comment with ;/\\ and doubled quotes" "[ $qc_rc -eq 0 ] && [ -f \"\$A/analysis/why-did-orders-drop/02-block-comment.result.txt\" ]"
# a quoting rule the parser does not know (MySQL/Spark backtick, Postgres $$, T-SQL [..]) must not hide a 2nd statement
qd="$A/analysis/why-did-orders-drop"; dq_hidden=0
printf 'SELECT 1 AS `x'\''` ) k; DROP TABLE orders; SELECT * FROM (SELECT 1 -- '\''\n' > "$qd/80-backtick.sql"
printf 'SELECT $$'\''$$ ) k; DROP TABLE orders; SELECT ($$'\''$$\n' > "$qd/81-dollar.sql"
printf 'SELECT 1 AS [x'\''] ) k; DROP TABLE orders; SELECT ([x'\'']\n' > "$qd/82-bracket.sql"
for qf in 80-backtick 81-dollar 82-bracket; do
  (cd "$A" && .agent/scripts/kit-dq query "analysis/why-did-orders-drop/$qf.sql" >/dev/null 2>&1) && dq_hidden=1
  [ -f "$qd/$qf.result.txt" ] && dq_hidden=1
done
rm -f "$qd"/8[0-2]-*
check "kit-dq query refuses a second statement hidden by dialect quoting (backtick, \$\$, [..])" "[ $dq_hidden -eq 0 ]"
# a citation must BE analysis/…sql — docs/data/analysis/…sql or my_analysis/…sql is not checked as analysis/…sql
rep_sub="docs/data/analysis/2026-11-30-subpath.md"
printf '# R\n## Findings\n- R1 has 1 order (`docs/data/analysis/why-did-orders-drop/01-orders-by-region.sql`)\n' > "$A/$rep_sub"
cs_rc=0; (cd "$A" && .agent/scripts/kit-dq cite "$rep_sub" >/dev/null 2>&1) || cs_rc=$?; rm -f "$A/$rep_sub"
check "kit-dq cite does not accept a longer path that merely contains analysis/…sql" "[ $cs_rc -ne 0 ]"
rep_num="docs/data/analysis/2026-11-30-numbered.md"
cat > "$A/$rep_num" <<'EOF'
# Report
## 1. Findings
- R1 has 1 order (`analysis/why-did-orders-drop/01-orders-by-region.sql`)

```markdown
- example bullet inside code fence (analysis/why-did-orders-drop/99-unrun.sql)
```
EOF
cn_rc=0; (cd "$A" && .agent/scripts/kit-dq cite "$rep_num" >/dev/null 2>&1) || cn_rc=$?
check "kit-dq cite accepts numbered Findings heading and ignores fenced code blocks" "[ $cn_rc -eq 0 ]"
perl -pe 's/$/\r/' "$A/$rep_num" > "$A/${rep_num}.crlf"
cn_crlf=0; (cd "$A" && .agent/scripts/kit-dq cite "${rep_num}.crlf" >/dev/null 2>&1) || cn_crlf=$?
rm -f "$A/${rep_num}.crlf"
pun_rc=0; pun_rep="$(cd "$A" && .agent/scripts/kit-new analysis "???" 2>/dev/null | head -n1 || true)" || pun_rc=$?
check "kit-dq cite handles CRLF fences and kit-new analysis falls back on punctuation-only titles" "[ $cn_crlf -eq 0 ] && [ $pun_rc -eq 0 ] && [ -d \"\$A/analysis/analysis\" ] && [ -f \"\$A/\$pun_rep\" ]"

# README must not drift from the code: the preset column of the module table = what `kit list` installs; the harness default is auto
want="$("$KIT" list 2>/dev/null | awk '/^Presets/ {p=1; next} p && /^[[:space:]]+[a-z]+[[:space:]]/ { pr=$1; s=$0; sub(/.*\[/, "", s); sub(/\].*/, "", s); n=split(s, m, " "); for (i=1;i<=n;i++) print m[i] " " pr } p && /^$/ {p=0}' | sort)"
presets="$("$KIT" list 2>/dev/null | awk '/^Presets/ {p=1; next} p && /^[[:space:]]+[a-z]+[[:space:]]/ {print $1} p && /^$/ {p=0}' | tr '\n' ' ')"
have="$(awk -F'|' -v all="$presets" '/^\| Module \| Preset/ {t=1; next} t && !/^\|/ {t=0} t && /^\| `/ {
    m=$2; gsub(/[ `]/, "", m); c=$3
    if (c ~ /Mọi preset/) { n=split(all, a, " "); for (i=1;i<=n;i++) print m " " a[i]; next }
    while (match(c, /`[a-z]+`/)) { print m " " substr(c, RSTART+1, RLENGTH-2); c=substr(c, RSTART+RLENGTH) } }' "$ROOT/README.md" | sort)"
[ "$want" = "$have" ] || diff <(printf '%s\n' "$want") <(printf '%s\n' "$have") | sed 's/^/       /' || true
check "README module table: preset column matches kit list" "[ -n \"\$want\" ] && [ \"\$want\" = \"\$have\" ]"
check "README states the harness default the code uses (auto)" "grep -q 'HARNESSES=auto; CI_MODE=none' \"\$ROOT/kit\" && grep -q 'Mặc định \`kit init\` dùng \*\*\`--harness auto\`\*\*' \"\$ROOT/README.md\""
fi

# ---------------------------------------------------------------- human control: audit trail, questions for the human, human-only decisions, timeline (0.20.0)
if in_shard 9; then
printf '\n== human control: audit trail, questions waiting for the human, decisions only a human makes, task timeline\n'
H="$WORK/human"; fresh "$H"; rm -rf "$H-TASK-002"; (cd "$H" && git init -q -b main && printf '{"name":"x","version":"1"}\n' > package.json)
"$KIT" init "$H" --yes --no-deps --no-setup --no-tools --stack node --harness claude --modules none >"$H.log" 2>&1 || true
fill_project "$H" 2>/dev/null || true; git -C "$H" config user.name "Ann Human"; commit_all "$H"; git -C "$H" branch -q develop 2>/dev/null || true
AL="$H/.agent/local/audit.jsonl"
hk() { local rc=0; CLAUDE_PROJECT_DIR="$H" "$H/.agent/hooks/$1" >/dev/null 2>&1 || rc=$?; echo "$rc"; }   # stdin = hook JSON → exit code
hask() { if CLAUDE_PROJECT_DIR="$H" "$H/.agent/hooks/$1" 2>/dev/null | grep -q '"permissionDecision":"ask"'; then echo ask; else echo pass; fi; }
lines() { local n; n="$(wc -l < "$1" 2>/dev/null | tr -d ' ' || true)"; echo "${n:-0}"; }
(cd "$H" && .agent/scripts/kit-task new "Orders API" --type feature >/dev/null 2>&1 && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1) || true

# audit trail: guardrail stops and asks are recorded, with the task, the reason, and secrets redacted
r1="$(jq -cn '{tool_name:"Read",tool_input:{file_path:".env"}}' | hk guard-files.sh)"
r2="$(jq -cn '{tool_name:"Bash",tool_input:{command:"git push --force origin main API_TOKEN=s3cr3tvalue999"}}' | hk guard-bash.sh)"
r3="$(jq -cn '{tool_name:"Bash",tool_input:{command:"curl -H '\''Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.secretpayload'\'' https://x.test"}}' | hk guard-bash.sh)"
check "audit: Authorization Bearer token is fully redacted (not just 'Bearer')" "! grep -q secretpayload \"\$AL\""
jq -cn '{tool_name:"Edit",tool_input:{file_path:".github/workflows/ci.yml",old_string:"a",new_string:"b"}}' | hk guard-files.sh >/dev/null
check "audit: blocked secret read / force push logged with reason and task" "[ $r1 = 2 ] && [ $r2 = 2 ] && grep -q '\"event\":\"blocked\".*secret file' \"\$AL\" && grep -q '\"event\":\"blocked\".*force push.*\"task\":\"TASK-001\"' \"\$AL\""
check "audit: an ask is logged; a value that looks like a secret is redacted" "grep -q '\"event\":\"asked\".*CI workflow' \"\$AL\" && ! grep -q s3cr3tvalue999 \"\$AL\" && grep -q 'API_TOKEN=\[REDACTED\]' \"\$AL\""
check "audit: kit-task start is logged" "grep -q '\"action\":\"start\".*\"event\":\"task\".*\"task\":\"TASK-001\"' \"\$AL\""
perl -pi -e 's/^audit_log:.*/audit_log: false/' "$H/.agent/project.yaml"; n0="$(lines "$AL")"
jq -cn '{tool_name:"Read",tool_input:{file_path:".env"}}' | hk guard-files.sh >/dev/null; n1="$(lines "$AL")"
perl -pi -e 's/^audit_log:.*/audit_log: true/' "$H/.agent/project.yaml"
check "audit_log: false writes nothing" "[ -f \"\$AL\" ] && [ $n0 -eq $n1 ]"
o="$(cd "$H" && printf 'z\n' > z.txt && git add z.txt && git commit -qm "oops" 2>&1)" || true; (cd "$H" && git reset -q z.txt && rm -f z.txt) || true
check "audit: a git hook refusal is logged with its reason (every harness)" "grep -q '\"event\":\"gate_blocked\",\"gate\":\"commit-msg\",\"reason\":\"not a Conventional Commit: oops\"' \"\$AL\""

# decisions belong to the human: the hooks ask before the agent confirms an assumption or accepts / rejects an ADR
c1="$(jq -cn '{tool_name:"Edit",tool_input:{file_path:"docs/x.md",old_string:"ASSUMPTION: soft delete",new_string:"CONFIRMED: soft delete (Ann)"}}' | hask guard-files.sh)"
c2="$(jq -cn '{tool_name:"Edit",tool_input:{file_path:"docs/x.md",old_string:"CONFIRMED: a (Ann)\nfoo",new_string:"CONFIRMED: a (Ann)\nbar"}}' | hask guard-files.sh)"
c3="$(jq -cn '{tool_name:"MultiEdit",tool_input:{file_path:"docs/x.md",edits:[{old_string:"x",new_string:"y"},{old_string:"ASSUMPTION: b",new_string:"CONFIRMED: b"}]}}' | hask guard-files.sh)"
c4="$(jq -cn '{tool_name:"Write",tool_input:{file_path:"docs/new.md",content:"<!-- a human writes CONFIRMED: <answer> -->\nASSUMPTION: x"}}' | hask guard-files.sh)"
c5="$(jq -cn '{tool_name:"Edit",tool_input:{file_path:"docs/x.md",old_string:"CONFIRMED: a (Ann)",new_string:"CONFIRMED: fake (Bot)"}}' | hask guard-files.sh)"
printf 'ASSUMPTION: soft delete\n' > "$H/docs/spec-edit.md"
c6="$(jq -cn '{tool_name:"Edit",tool_input:{file_path:"docs/spec-edit.md",old_string:"ASSUMPTION",new_string:"CONFIRMED"}}' | hask guard-files.sh)"
rm -f "$H/docs/spec-edit.md"
check "guard-files asks when the agent writes, replaces, or partial-edits CONFIRMED:, not when kept/commented" "[ $c1 = ask ] && [ $c2 = pass ] && [ $c3 = ask ] && [ $c4 = pass ] && [ $c5 = ask ] && [ $c6 = ask ]"
# the question a CONFIRMED answers is part of it: re-pointing a confirmed row asks; ticking / re-aligning / re-indenting does not
printf '| # | Question | Answer |\n|---|---|---|\n| 1 | Use Postgres? | CONFIRMED: yes (Ann) |\n- [ ] Integrations — CONFIRMED: none (Ann)\n' > "$H/docs/spec-q.md"
c7="$(jq -cn '{tool_name:"Edit",tool_input:{file_path:"docs/spec-q.md",old_string:"| 1 | Use Postgres? |",new_string:"| 1 | Use MySQL? |"}}' | hask guard-files.sh)"
c8="$(jq -cn '{tool_name:"Edit",tool_input:{file_path:"docs/spec-q.md",old_string:"- [ ] Integrations",new_string:"  - [x] Integrations"}}' | hask guard-files.sh)"
c9="$(jq -cn '{tool_name:"Edit",tool_input:{file_path:"docs/spec-q.md",old_string:"| 1 | Use Postgres? | CONFIRMED: yes (Ann) |",new_string:"| 1  | Use Postgres?  | CONFIRMED: yes (Ann)  |"}}' | hask guard-files.sh)"
rm -f "$H/docs/spec-q.md"
check "guard-files asks when the question of a CONFIRMED row changes, not for a tick / re-align / re-indent" "[ $c7 = ask ] && [ $c8 = pass ] && [ $c9 = pass ]"
adr="$(cd "$H" && .agent/scripts/kit-new adr "Use Postgres" 2>/dev/null | tail -n1 || true)"; adr="${adr:-docs/adr/0001-missing.md}"
w1="$(jq -cn --arg p "$adr" --arg c "$(sed 's/^status:.*/status: accepted/' "$H/$adr" 2>/dev/null)" '{tool_name:"Write",tool_input:{file_path:$p,content:$c}}' | hask guard-files.sh)"
w2="$(jq -cn --arg p "$adr" --arg c "$(cat "$H/$adr" 2>/dev/null)" '{tool_name:"Write",tool_input:{file_path:$p,content:$c}}' | hask guard-files.sh)"
w3="$(jq -cn --arg p "$adr" '{tool_name:"Edit",tool_input:{file_path:$p,old_string:"status: proposed",new_string:"status: rejected"}}' | hask guard-files.sh)"
w4="$(jq -cn --arg p "$adr" '{tool_name:"Edit",tool_input:{file_path:$p,old_string:"proposed            #",new_string:"accepted            #"}}' | hask guard-files.sh)"
check "guard-files asks when the agent accepts / rejects an ADR (including partial-line Edit), not for other edits" "[ $w1 = ask ] && [ $w2 = pass ] && [ $w3 = ask ] && [ $w4 = ask ]"
b1="$(jq -cn '{tool_name:"Bash",tool_input:{command:"sed -i s/ASSUMPTION:/CONFIRMED:/ .agent/tasks/x.md"}}' | hask guard-bash.sh)"
b2="$(jq -cn '{tool_name:"Bash",tool_input:{command:"grep -n CONFIRMED: .agent/tasks/x.md"}}' | hask guard-bash.sh)"
b3="$(jq -cn '{tool_name:"Bash",tool_input:{command:"bash .agent/scripts/kit-adr accept 1"}}' | hask guard-bash.sh)"
b4="$(jq -cn '{tool_name:"Bash",tool_input:{command:".agent/scripts/kit-adr list"}}' | hask guard-bash.sh)"
b5="$(jq -cn '{tool_name:"Bash",tool_input:{command:"perl -0pi -e '\''s/ASSUMPTION:/CONFIRMED:/'\'' .agent/tasks/x.md"}}' | hask guard-bash.sh)"
b6="$(jq -cn '{tool_name:"Bash",tool_input:{command:".agent/scripts/kit-adr \"accept\" 1"}}' | hask guard-bash.sh)"
b7="$(jq -cn '{tool_name:"Bash",tool_input:{command:".agent/scripts/kit-adr list --json"}}' | hask guard-bash.sh)"
b8="$(jq -cn '{tool_name:"Bash",tool_input:{command:"bash .agent/scripts/kit-adr $'\''accept'\'' 1"}}' | hask guard-bash.sh)"
b9="$(jq -cn '{tool_name:"Bash",tool_input:{command:".agent/scripts/kit-adr list; .agent/scripts/kit-adr $S 1"}}' | hask guard-bash.sh)"
b11="$(jq -cn '{tool_name:"Bash",tool_input:{command:"gawk -i inplace '\''{sub(/ASSUMPTION:/,\"CONFIRMED:\")}1'\'' .agent/tasks/x.md"}}' | hask guard-bash.sh)"
b12="$(jq -cn '{tool_name:"Bash",tool_input:{command:"sed s/ASSUMPTION:/CONFIRMED:/ .agent/tasks/x.md | sponge .agent/tasks/x.md"}}' | hask guard-bash.sh)"
b13="$(jq -cn '{tool_name:"Bash",tool_input:{command:"echo CONFIRMED: yes | dd of=.agent/tasks/x.md"}}' | hask guard-bash.sh)"
check "guard-bash catches gawk -i inplace, | sponge and dd of= writing CONFIRMED:" "[ $b11 = ask ] && [ $b12 = ask ] && [ $b13 = ask ]"
# trusted kit commands with quoted arguments stay trusted ($1 was reset by a later match → fell through to the generic rules)
t1="$(jq -cn '{tool_name:"Bash",tool_input:{command:".agent/scripts/kit-new adr \"Load config from .env files\""}}' | hk guard-bash.sh)"
t2="$(jq -cn '{tool_name:"Bash",tool_input:{command:".agent/scripts/kit-task checkpoint \"deploy terraform apply done\""}}' | hask guard-bash.sh)"
# reading the script / playbook, and fd plumbing next to a decision word, are not decisions
r1="$(jq -cn '{tool_name:"Bash",tool_input:{command:"cat .agent/skills/kit-adr/SKILL.md"}}' | hask guard-bash.sh)"
r2="$(jq -cn '{tool_name:"Bash",tool_input:{command:"ls .agent/scripts/kit-adr"}}' | hask guard-bash.sh)"
r3="$(jq -cn '{tool_name:"Bash",tool_input:{command:"grep -rn \"status: accepted\" docs/adr 2>/dev/null"}}' | hask guard-bash.sh)"
r4="$(jq -cn '{tool_name:"Bash",tool_input:{command:"git -c alias.a=!.agent/scripts/kit-adr a accept 1"}}' | hask guard-bash.sh)"
r5="$(jq -cn '{tool_name:"Bash",tool_input:{command:"echo CONFIRMED: x > a.md 2>/dev/null"}}' | hask guard-bash.sh)"
l1="$(jq -cn '{tool_name:"Write",tool_input:{file_path:".agent/local/audit.jsonl",content:""}}' | hk guard-files.sh)"
l2="$(jq -cn '{tool_name:"Bash",tool_input:{command:"rm -f .agent/local/audit.jsonl"}}' | hask guard-bash.sh)"
l3="$(jq -cn '{tool_name:"Bash",tool_input:{command:": > .agent/local/audit.jsonl"}}' | hask guard-bash.sh)"
l4="$(jq -cn '{tool_name:"Bash",tool_input:{command:"tail -n 5 .agent/local/audit.jsonl 2>/dev/null | python3 -m json.tool"}}' | hask guard-bash.sh)"
check "the audit log: Write is denied, rm / truncation asks, reading it passes" "[ $l1 = 2 ] && [ $l2 = ask ] && [ $l3 = ask ] && [ $l4 = pass ]"
check "guard-bash: quoted kit args stay trusted; cat/ls/grep 2>/dev/null pass; a git alias or a real write still asks" "[ $t1 = 0 ] && [ $t2 = pass ] && [ $r1 = pass ] && [ $r2 = pass ] && [ $r3 = pass ] && [ $r4 = ask ] && [ $r5 = ask ]"
cp "$H/.agent/project.yaml" "$H/.agent/project.yaml.bak"
if grep -q '^compose_default_env:' "$H/.agent/project.yaml"; then perl -pi -e 's/^compose_default_env:.*/compose_default_env: prod/' "$H/.agent/project.yaml"
else printf 'compose_default_env: prod\n' >> "$H/.agent/project.yaml"; fi
b10="$(jq -cn '{tool_name:"Bash",tool_input:{command:".agent/scripts/kit-run u\\p"}}' | hask guard-bash.sh)"
mv "$H/.agent/project.yaml.bak" "$H/.agent/project.yaml"
check "guard-bash catches perl -0pi, wrapper/compound kit-adr, and kit-run u\\p; list passes" "[ $b1 = ask ] && [ $b2 = pass ] && [ $b3 = ask ] && [ $b4 = pass ] && [ $b5 = ask ] && [ $b6 = ask ] && [ $b7 = pass ] && [ $b8 = ask ] && [ $b9 = ask ] && [ $b10 = ask ]"
check "settings.json: kit-adr accept / reject need the human's approval" "jq -e '.permissions.ask | index(\"Bash(.agent/scripts/kit-adr accept:*)\")' \"\$H/.claude/settings.json\" >/dev/null"

# kit-adr records who decided; kit-task verify fails an ADR the task accepted without decided_by
perl -pi -e 's/^status:.*/status: accepted/' "$H/$adr" 2>/dev/null || true
v1="$(cd "$H" && .agent/scripts/kit-task verify TASK-001 2>&1 || true)"
perl -pi -e 's/^status:.*/status: proposed/' "$H/$adr" 2>/dev/null || true
ar=0; (cd "$H" && .agent/scripts/kit-adr accept 1 --note "team agreed" >/dev/null 2>&1) || ar=$?
v2="$(cd "$H" && .agent/scripts/kit-task verify TASK-001 2>&1 || true)"
check "verify: ADR accepted by hand (no decided_by) fails the decisions gate" "printf '%s' \"\$v1\" | grep -q 'decisions: ADR set to accepted/rejected with no .decided_by'"
check "kit-adr accept: status, decided_by (git user.name), decided, note, DECISIONS.md row, audit event" "[ $ar -eq 0 ] && grep -q '^status: accepted' \"\$H/\$adr\" && grep -q '^decided_by: Ann Human' \"\$H/\$adr\" && grep -qE '^decided: [0-9]{4}-' \"\$H/\$adr\" && grep -q 'accepted by Ann Human: team agreed' \"\$H/\$adr\" && grep -q '| ADR-0001 |.*| accepted |' \"\$H/.agent/memory/DECISIONS.md\" && grep -q '\"adr\":\"ADR-0001\".*\"by\":\"Ann Human\".*\"event\":\"adr\"' \"\$AL\""
check "… and then the decisions gate passes" "printf '%s' \"\$v2\" | grep -q 'decisions: every ADR this task accepted/rejected names the human'"
k1=0; k1o="$(cd "$H" && .agent/scripts/kit-adr accept 1 2>&1)" || k1=$?; k2=0; k2o="$(cd "$H" && .agent/scripts/kit-adr reject 9 2>&1)" || k2=$?
check "kit-adr refuses an already-accepted ADR (no template comment leak) and unknown number" "[ $k1 -ne 0 ] && printf '%s' \"\$k1o\" | grep -q 'is already accepted' && ! printf '%s' \"\$k1o\" | grep -q 'written by kit-adr' && [ $k2 -ne 0 ] && printf '%s' \"\$k2o\" | grep -q 'no ADR 0009'"
adr2="$(cd "$H" && .agent/scripts/kit-new adr "Use Kafka" 2>/dev/null | tail -n1 || true)"; adr2="${adr2:-docs/adr/0002-missing.md}"
perl -pi -e 's/^status:.*/status: rejected/' "$H/$adr2" 2>/dev/null || true; perl -pi -e 's/^require_human_decisions:.*/require_human_decisions: false/' "$H/.agent/project.yaml"
v3="$(cd "$H" && .agent/scripts/kit-task verify TASK-001 2>&1 || true)"
perl -pi -e 's/^require_human_decisions:.*/require_human_decisions: true/' "$H/.agent/project.yaml"; v3b="$(cd "$H" && .agent/scripts/kit-task verify TASK-001 2>&1 || true)"
perl -pi -e 's/^status:.*/status: "accepted"/' "$H/$adr2" 2>/dev/null || true; v4="$(cd "$H" && .agent/scripts/kit-task verify TASK-001 2>&1 || true)"
q4="$(jq -cn --arg p "$adr2" '{tool_name:"Edit",tool_input:{file_path:$p,old_string:"status: proposed",new_string:"status: \"accepted\""}}' | hask guard-files.sh)"
q5="$(jq -cn --arg p "$adr2" '{tool_name:"Bash",tool_input:{command:("sed -i '\''s/status: proposed/status: \"rejected\"/'\'' " + $p)}}' | hask guard-bash.sh)"
check "a quoted status (\"accepted\") is still a decision: verify fails it, both hooks ask" "printf '%s' \"\$v4\" | grep -q 'no .decided_by.* 0002-use-kafka' && [ $q4 = ask ] && [ $q5 = ask ]"
perl -pi -e 's/^status:.*/status: proposed/' "$H/$adr2" 2>/dev/null || true; perl -pi -e 's/^require_human_decisions:.*/require_human_decisions: true/' "$H/.agent/project.yaml"
check "require_human_decisions: false skips the decisions gate (true fails the hand-rejected ADR)" "printf '%s' \"\$v3\" | grep -q 'workflow gates' && ! printf '%s' \"\$v3\" | grep -q 'decisions:' && printf '%s' \"\$v3b\" | grep -q 'no .decided_by.* 0002-use-kafka'"
# a title holding "|" must not shift the DECISIONS.md columns: the status lands in the Status column
adr3="$(cd "$H" && .agent/scripts/kit-new adr "Kafka | SQS for events" 2>/dev/null | tail -n1 || true)"
perl -pi -e 's/^audit_log:.*/audit_log: false/' "$H/.agent/project.yaml"   # the timeline / --event checks below count ADR events
(cd "$H" && .agent/scripts/kit-adr reject 3 >/dev/null 2>&1) || true
perl -pi -e 's/^audit_log:.*/audit_log: true/' "$H/.agent/project.yaml"
check "kit-adr: a '|' in the title keeps the DECISIONS.md row intact" "grep -q '^| ADR-0003 |.*| Kafka | SQS for events | rejected |' \"\$H/.agent/memory/DECISIONS.md\""
[ -n "$adr3" ] && rm -f "$H/$adr3"; perl -ni -e 'print unless /^\| ADR-0003 \|/' "$H/.agent/memory/DECISIONS.md"
ls="$(cd "$H" && .agent/scripts/kit-adr list 2>/dev/null || true)"
check "kit-adr list: proposed first, then who decided" "printf '%s\n' \"\$ls\" | head -n1 | grep -q 'ADR-0002 *proposed' && printf '%s' \"\$ls\" | grep -q 'ADR-0001 *accepted .*(by Ann Human)'"

# kit-questions: everything waiting for the human, across tasks and branches
t="$(ls "$H"/.agent/tasks/TASK-001-*.md 2>/dev/null | head -n1)"; t="${t:-$H/.agent/tasks/missing.md}"
perl -0pi -e 's/(\| # \| Question \| Answer \| Who \/ date \|\n\|---\|---\|---\|---\|\n)/$1| 1 | Max page size? | | |\n| 2 | Auth scheme? | JWT | Ann |\n/; s/(## Out of scope\n)/$1ASSUMPTION: orders are soft-deleted\n/' "$t" 2>/dev/null || true
q="$(cd "$H" && .agent/scripts/kit-questions 2>&1 || true)"; qc=0; (cd "$H" && .agent/scripts/kit-questions --check >/dev/null 2>&1) || qc=$?
check "kit-questions: unanswered §2 question, open ASSUMPTION (uncommitted, current task), proposed ADR — not answered ones" "printf '%s' \"\$q\" | grep -q 'TASK-001 §2 #1 — Max page size?' && printf '%s' \"\$q\" | grep -q 'orders are soft-deleted' && printf '%s' \"\$q\" | grep -q 'ADR-0002 — Use Kafka' && ! printf '%s' \"\$q\" | grep -q 'Auth scheme' && [ $qc -eq 1 ]"
mkdir -p "$H/docs"; printf '# Guide\r\n```md\r\nASSUMPTION: fenced example only\r\n```\r\n' > "$H/docs/guide.md"
qf="$(cd "$H" && .agent/scripts/kit-questions 2>&1 || true)"
check "kit-questions ignores ASSUMPTION: inside fenced code blocks (even CRLF) in docs/" "! printf '%s' \"\$qf\" | grep -q 'fenced example only'"
rm -f "$H/docs/guide.md"
(cd "$H" && .agent/scripts/kit-questions --state >/dev/null 2>&1) || true
perl -0pi -e 's/(<!-- kit:questions:end -->\n)/$1- my own line\n/' "$H/.agent/memory/STATE.md"; s1="$(lines "$H/.agent/memory/STATE.md")"
(cd "$H" && .agent/scripts/kit-questions --state >/dev/null 2>&1) || true; s2="$(lines "$H/.agent/memory/STATE.md")"
check "kit-questions --state: block in STATE.md › Open questions, own lines kept, re-run does not grow it" "grep -c 'kit:questions:start' \"\$H/.agent/memory/STATE.md\" | grep -qx 1 && grep -q 'Max page size?' \"\$H/.agent/memory/STATE.md\" && grep -q '^- my own line' \"\$H/.agent/memory/STATE.md\" && [ $s1 -eq $s2 ] && grep -A1 '^## Open questions for the human' \"\$H/.agent/memory/STATE.md\" | tail -n1 | grep -q 'kit:questions:start'"
cx="$(cd "$H" && .agent/scripts/kit-context --brief 2>&1 || true)"
check "kit-context (session start) lists what is waiting for the human" "printf '%s' \"\$cx\" | grep -q 'WAITING FOR THE HUMAN' && printf '%s' \"\$cx\" | grep -q 'Max page size?'"

# timeline: progress log + restore points + guardrail events + decisions + folded edits, in time order
touch "$H/README.md"
for p in package.json README.md; do jq -cn --arg p "$p" '{tool_name:"Edit",tool_input:{file_path:$p}}' | CLAUDE_PROJECT_DIR="$H" "$H/.agent/hooks/post-edit.sh" >/dev/null 2>&1 || true; done
(cd "$H" && .agent/scripts/kit-task checkpoint "orders api" >/dev/null 2>&1) || true
tl="$(cd "$H" && .agent/scripts/kit-audit timeline TASK-001 2>&1 || true)"
check "kit-audit timeline: progress log, restore point, guardrail event, decision, folded edits" "printf '%s' \"\$tl\" | grep -q 'log  *started on feature/TASK-001' && printf '%s' \"\$tl\" | grep -q 'kit/TASK-001/cp-1' && printf '%s' \"\$tl\" | grep -q 'blocked: access to secret file' && printf '%s' \"\$tl\" | grep -q 'ADR-0001 accepted by Ann Human' && printf '%s' \"\$tl\" | grep -q '2 edit(s): package.json, README.md'"
st_line="$(printf '%s\n' "$tl" | grep -n 'started on' | head -n1 | cut -d: -f1 || true)"; cp_line="$(printf '%s\n' "$tl" | grep -n 'checkpoint cp-1' | head -n1 | cut -d: -f1 || true)"
check "… in time order (start before the checkpoint)" "[ -n \"\$st_line\" ] && [ -n \"\$cp_line\" ] && [ \"\$st_line\" -lt \"\$cp_line\" ]"
tj="$(cd "$H" && .agent/scripts/kit-board --timeline TASK-001 --json 2>/dev/null | jq -r '.events | length' 2>/dev/null || true)"
sm="$(cd "$H" && .agent/scripts/kit-audit summary 2>&1 || true)"; fa="$(cd "$H" && .agent/scripts/kit-audit --event adr 2>&1 || true)"
check "kit-board --timeline --json, kit-audit summary and --event filter" "[ \"\${tj:-0}\" -ge 5 ] && printf '%s' \"\$sm\" | grep -qE '^  blocked +[0-9]' && printf '%s' \"\$sm\" | grep -q '^  TASK-001 ' && [ \"\$(printf '%s\n' \"\$fa\" | grep -c .)\" -eq 1 ] && printf '%s' \"\$fa\" | grep -q 'ADR-0001 accepted by Ann Human'"
(cd "$H" && .agent/scripts/kit-daily >/dev/null 2>&1) || true
check "kit-daily: guardrail counts and decisions (no commands or paths)" "grep -qE '^- blocked [1-9][0-9]* · asked [1-9]' \"\$H/docs/daily/\$(date +%Y-%m)/\$(date +%Y-%m-%d).md\" 2>/dev/null && grep -q '^- ADR-0001 accepted by Ann Human' \"\$H/docs/daily/\$(date +%Y-%m)/\$(date +%Y-%m-%d).md\" && ! grep -q 's3cr3t\|git push --force' \"\$H/docs/daily/\$(date +%Y-%m)/\$(date +%Y-%m-%d).md\""

# questions from a task on another branch are seen from develop; a task worktree logs into the main log; protected commit refused + logged
(cd "$H" && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore(TASK-001): notes" --no-verify && git checkout -q develop) >/dev/null 2>&1 || true
q2="$(cd "$H" && .agent/scripts/kit-questions 2>&1 || true)"
check "kit-questions on develop sees the committed question of a task branch" "[ \"\$(git -C \"\$H\" branch --show-current)\" = develop ] && printf '%s' \"\$q2\" | grep -q 'TASK-001 §2 #1 — Max page size?'"
(cd "$H" && printf 'y\n' > p.txt && git add p.txt && git commit -qm "feat: direct" >/dev/null 2>&1; git reset -q p.txt; rm -f p.txt) || true
check "audit: commit on a protected branch refused and logged (pre-commit)" "grep -q '\"event\":\"gate_blocked\",\"gate\":\"pre-commit\",\"reason\":\"direct commits to protected branch' \"\$AL\""
(cd "$H" && .agent/scripts/kit-task new "Second" --type feature >/dev/null 2>&1 && git add -A .agent/tasks && git -c core.hooksPath=/dev/null commit -qm "docs: plan" --no-verify && .agent/scripts/kit-task start TASK-002 --worktree >/dev/null 2>&1) || true
(cd "$H-TASK-002" && printf 'x\n' > w.txt && .agent/scripts/kit-task checkpoint "in worktree" >/dev/null 2>&1) || true
check "a task worktree writes into the main worktree's audit log" "[ -d \"\$H-TASK-002\" ] && grep -q '\"action\":\"checkpoint\".*\"task\":\"TASK-002\"' \"\$AL\" && [ ! -f \"\$H-TASK-002/.agent/local/audit.jsonl\" ]"
ae1=0; ae1o="$(cd "$H" && .agent/scripts/kit-audit --task 2>&1)" || ae1=$?
ae2=0; ae2o="$(cd "$H" && .agent/scripts/kit-adr accept 1 --by 2>&1)" || ae2=$?
check "kit-audit & kit-adr fail clearly when a value option has no argument" "[ $ae1 -ne 0 ] && printf '%s' \"\$ae1o\" | grep -q 'requires a value' && [ $ae2 -ne 0 ] && printf '%s' \"\$ae2o\" | grep -q 'requires a name'"
(cd "$H" && git merge --no-ff -qm "feat(TASK-001): orders api" feature/TASK-001-orders-api && git branch -D feature/TASK-001-orders-api >/dev/null && .agent/scripts/kit-task merged TASK-001 >/dev/null 2>&1) || true
tlm="$(cd "$H" && .agent/scripts/kit-audit timeline TASK-001 2>&1 || true)"
check "kit-audit timeline keeps commits via refs/tags/kit/TASK-001/merged after branch deletion" "printf '%s' \"\$tlm\" | grep -q 'commit  *[0-9a-f]\\+ chore(TASK-001): notes'"
adr_crlf="$(cd "$H" && .agent/scripts/kit-new adr "CRLF Test" 2>/dev/null | tail -n1 || true)"; adr_crlf="${adr_crlf:-docs/adr/0003-missing.md}"
perl -pi -e 's/\n/\r\n/' "$H/$adr_crlf"
crlf_rc=0; (cd "$H" && .agent/scripts/kit-adr accept 3 --by Ann >/dev/null 2>&1) || crlf_rc=$?
rm -f "$H/$adr_crlf"; perl -ni -e 'print unless /ADR-0003/' "$H/.agent/memory/DECISIONS.md"
check "kit-adr accept succeeds on CRLF front matter" "[ $crlf_rc -eq 0 ]"

# upgrade: in-flight work keeps working (decisions gate off), the audit trail is on
U="$WORK/human-old"; ad "$U" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node
perl -ni -e 'print unless /^(require_human_decisions|audit_log):/' "$U/.agent/project.yaml"; commit_all "$U"
"$KIT" upgrade "$U" --allow-dirty >"$U.up.log" 2>&1 || true
check "kit upgrade adds require_human_decisions: false and audit_log: true" "grep -q '^require_human_decisions: false' \"\$U/.agent/project.yaml\" && grep -q '^audit_log: true' \"\$U/.agent/project.yaml\" && [ -f \"\$U/.agent/scripts/kit-audit\" ] && [ -f \"\$U/.agent/scripts/lib-audit.sh\" ]"
no_log_rc=0; (cd "$U" && .agent/scripts/kit-audit summary >/dev/null 2>&1) || no_log_rc=$?
check "kit-audit summary succeeds (exit 0) when audit.jsonl does not exist yet" "[ $no_log_rc -eq 0 ]"
fi

if in_shard 10; then
printf '\n== review follow-ups: audit-log guard, secret redaction, harness lock, local-only settings, compose adoption\n'
CR="$WORK/cr"; fresh "$CR"; (cd "$CR" && git init -q -b main && printf '{"name":"x","version":"1"}\n' > package.json)
"$KIT" init "$CR" --yes --no-deps --no-setup --no-tools --stack node --modules none --harness claude >"$CR.log" 2>&1 || true
fill_project "$CR" 2>/dev/null || true; commit_all "$CR"
CRL="$CR/.agent/local/audit.jsonl"
cr_cmd() { jq -cn --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}'; }
cr_ask() { if CLAUDE_PROJECT_DIR="$CR" "$CR/.agent/hooks/guard-bash.sh" 2>/dev/null | grep -q '"permissionDecision":"ask"'; then echo ask; else echo pass; fi; }

# the audit log is the agent's own record: an interpreter rewrites it with no shell redirection to match on
a_py="$(cr_cmd 'python3 -c "from pathlib import Path; Path('"'"'.agent/local/audit.jsonl'"'"').write_text('"'"''"'"')"' | cr_ask)"
a_nd="$(cr_cmd 'node -e "require('"'"'fs'"'"').writeFileSync('"'"'.agent/local/audit.jsonl'"'"', '"'"''"'"')"' | cr_ask)"
a_rd="$(cr_cmd 'cat .agent/local/audit.jsonl | head -n 5' | cr_ask)"
a_gr="$(cr_cmd 'grep blocked .agent/local/audit.jsonl' | cr_ask)"
check "guard-bash asks before an interpreter rewrites the audit log" "[ \"\$a_py\" = ask ] && [ \"\$a_nd\" = ask ]"
check "guard-bash still lets the audit log be read"                  "[ \"\$a_rd\" = pass ] && [ \"\$a_gr\" = pass ]"

# a quoted secret value contains spaces: matching only up to the first space leaves the secret in the log
mkdir -p "$CR/.agent/local"   # created lazily by the first audit event, which this case must not depend on
cat > "$CR/.agent/local/redact.sh" <<'RS'
source .agent/scripts/lib-audit.sh
audit_event blocked reason="export DB_PASSWORD='hunter two three'"
audit_event blocked reason='psql "password=my long secret" -h db'
audit_event blocked reason='git commit -m "fix: tidy the readme" && npm test'
# a secret can also arrive with no = or : after its name: a space-separated CLI flag, a curl credential,
# or an identifier argument (aws configure set <key> <value>)
cu=user; cpw='my pass'   # split, so the literal credential never sits in this file for a secret scanner to find
audit_event blocked reason="curl -u '$cu:$cpw' https://x.test"
audit_event blocked reason="aws configure set aws_secret_access_key 'AB CD EF'"
audit_event blocked reason="mysql --password 'my db pass' -h db"
# …while these carry no secret and must survive untouched
audit_event blocked reason='docker run -u 1000 --rm alpine'
audit_event blocked reason='kubectl get secret my-secret -o yaml'
audit_event blocked reason='echo "the secret sauce recipe"'
RS
(cd "$CR" && KIT_ROOT="$CR" bash .agent/local/redact.sh) >/dev/null 2>&1 || true
rm -f "$CR/.agent/local/redact.sh"
check "audit: a quoted secret value with spaces is redacted whole" "[ -s \"\$CRL\" ] && ! grep -q 'hunter two' \"\$CRL\" && ! grep -q 'long secret' \"\$CRL\""
check "audit: ordinary command metadata survives redaction"       "grep -q 'tidy the readme' \"\$CRL\" && grep -q 'npm test' \"\$CRL\""
check "audit: a secret with no = or : after its name is redacted too" "! grep -q 'my pass' \"\$CRL\" && ! grep -q 'AB CD EF' \"\$CRL\" && ! grep -q 'my db pass' \"\$CRL\""
check "audit: -u 1000, a secret-named resource and plain prose are not redacted" "grep -q -- '-u 1000' \"\$CRL\" && grep -q 'my-secret -o yaml' \"\$CRL\" && grep -q 'secret sauce recipe' \"\$CRL\""

# re-running kit init on an existing project.yaml must still record the harness selection it installed
CH="$WORK/cr-lock"; fresh "$CH"; (cd "$CH" && git init -q -b main && printf '{"name":"x","version":"1"}\n' > package.json)
"$KIT" init "$CH" --yes --no-deps --no-setup --no-tools --stack node --modules none --harness none >"$CH.log" 2>&1 || true
"$KIT" init "$CH" --yes --no-deps --no-setup --no-tools --stack node --modules none --harness claude >"$CH.2.log" 2>&1 || true
check "re-init records the harness it installed in kit.lock" "grep -q '^harnesses: claude$' \"\$CH/.agent/kit.lock\" && [ -f \"\$CH/.claude/settings.json\" ]"
commit_all "$CH"; "$KIT" upgrade "$CH" --allow-dirty >"$CH.up.log" 2>&1 || true
check "the next upgrade does not drop that adapter again"    "[ -f \"\$CH/.claude/settings.json\" ]"

# --local promises a clean git status, and .git/info/exclude cannot hide a change to a tracked file
CLO="$WORK/cr-local"; fresh "$CLO"
(cd "$CLO" && git init -q -b main && printf '{"name":"x","version":"1"}\n' > package.json && mkdir -p .claude \
  && printf '{"permissions":{"deny":["Bash(rm -rf /)"]}}\n' > .claude/settings.json \
  && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: init" --no-verify)
clo_sha="$(sha "$CLO/.claude/settings.json")"
"$KIT" init "$CLO" --yes --no-deps --no-setup --no-tools --stack node --modules none --harness claude --local >"$CLO.log" 2>&1 || true
check "--local leaves a tracked .claude/settings.json untouched" "[ \"\$clo_sha\" = \"\$(sha \"\$CLO/.claude/settings.json\")\" ] && [ -z \"\$(git -C \"\$CLO\" status --porcelain -- .claude/settings.json)\" ] && grep -q 'tracked by git' \"\$CLO.log\""

# compose adoption: a test-only project is not part of the app stack, and the conventional override stays a dev overlay
CC="$WORK/cr-compose"
ad "$CC" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && printf "services:\n  app:\n    image: nginx\n" > compose.yaml && printf "services:\n  app:\n    ports: [\"8080:80\"]\n" > compose.override.yaml && mkdir -p tests && printf "services:\n  db:\n    image: postgres:16\n" > tests/compose.yml' --stack node --modules devops
check "adoption ignores a test-only compose file" "[ \"\$(pv \"\$CC\" compose_base)\" = 'compose.yaml' ]"
perl -ni -e 'print unless /^compose_override_dev:/' "$CC/.agent/project.yaml"   # exercise the discovery fallback, not the mapping
cc_dev="$(cd "$CC" && .agent/scripts/kit-compose --env dev files 2>/dev/null | tr '\n' ' ')"
cc_prd="$(cd "$CC" && .agent/scripts/kit-compose --env prod files 2>/dev/null | tr '\n' ' ')"
check "dev keeps the compose.override.yaml plain docker compose merged" "printf '%s' \"\$cc_dev\" | grep -q -- '-f compose.yaml -f compose.override.yaml'"
check "prod never inherits that dev override"                          "! printf '%s' \"\$cc_prd\" | grep -q 'compose.override'"

CM="$WORK/cr-compose-multi"
ad "$CM" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && printf "services:\n  app:\n    image: nginx\n" > compose.yaml && mkdir -p platform/compose && printf "services:\n  spark:\n    image: spark\n" > platform/compose/core.yml' --stack node --modules devops
check "independent Compose projects are not merged into one compose_base" "[ -z \"\$(pv \"\$CM\" compose_base)\" ] && grep -q 'several Compose projects found' \"\$CM.log\""

# disabling a harness may only delete files that still equal the kit's version
CK="$WORK/cr-keep"; fresh "$CK"; (cd "$CK" && git init -q -b main && printf '{"name":"x","version":"1"}\n' > package.json)
"$KIT" init "$CK" --yes --no-deps --no-setup --no-tools --stack node --modules none --harness claude >"$CK.log" 2>&1 || true
ck_sr="$(ls "$CK"/.claude/rules/stack-*.md 2>/dev/null | head -n1)"
printf '%s\n' '# project rule: never use any()' >> "$ck_sr"
jq '.permissions.deny = ((.permissions.deny // []) + ["Bash(curl evil.test)"])' "$CK/.claude/settings.json" > "$CK/s.tmp" && mv "$CK/s.tmp" "$CK/.claude/settings.json"
perl -ni -e 'print unless m{\.claude/(rules/stack-|settings\.json|CLAUDE\.md)}' "$CK/.agent/kit.manifest"   # the fallback path
commit_all "$CK"
"$KIT" upgrade "$CK" --harness none --allow-dirty >"$CK.up.log" 2>&1 || true
check "an edited stack rule and custom deny rules survive --harness none" "[ -f \"\$ck_sr\" ] && grep -q 'never use any()' \"\$ck_sr\" && grep -q 'curl evil.test' \"\$CK/.claude/settings.json\""
check "the files kept are reported for manual cleanup"                    "grep -q 'differ from the kit' \"\$CK.up.log\""
check "an untouched kit file is still removed"                            "[ ! -f \"\$CK/.claude/CLAUDE.md\" ]"

# --json must survive whichever side of --timeline it was typed on (the flag was discarded by an early exec)
(cd "$CR" && .agent/scripts/kit-task new "Board check" --type chore >/dev/null 2>&1) || true
kb_a="$(cd "$CR" && .agent/scripts/kit-board --json --timeline TASK-001 2>/dev/null || true)"; kb_a="${kb_a:0:1}"
kb_b="$(cd "$CR" && .agent/scripts/kit-board --timeline TASK-001 --json 2>/dev/null || true)"; kb_b="${kb_b:0:1}"
check "kit-board --timeline honours --json in either order" "[ \"\$kb_a\" = '{' ] && [ \"\$kb_b\" = '{' ]"

# decided_by is one YAML scalar: writing it unquoted and then stripping '#' as a comment renamed the decision maker
(cd "$CR" && .agent/scripts/kit-new adr "Pick a queue" >/dev/null 2>&1) || true
(cd "$CR" && .agent/scripts/kit-adr accept 0001 --by "Pat #1" >/dev/null 2>&1) || true
adr_by="$(cd "$CR" && .agent/scripts/kit-adr list --json 2>/dev/null | jq -r '.[0].decided_by // ""')"
check "kit-adr keeps a '#' inside the decision maker name" "[ \"\$adr_by\" = 'Pat #1' ]"

# a newline between "source" and its value is valid JSON; a regex over the raw text recorded the wrong event
printf '{\n  "source"\n  :\n  "resume"\n}\n' | (cd "$CR" && CLAUDE_PROJECT_DIR="$CR" .agent/hooks/session-start.sh) >/dev/null 2>&1 || true
check "session-start parses 'source' as JSON, not by regex" "grep -q '\"source\":\"resume\"' \"\$CRL\""

# && inside a quoted argument is not a command boundary
perl -pi -e "s|^cmd_lint:.*|cmd_lint: bash -c 'true && true'|" "$CR/.agent/project.yaml"
cd_out="$(cd "$CR" && .agent/scripts/kit-doctor 2>&1 || true)"
check "kit-doctor does not split && inside quotes" "printf '%s' \"\$cd_out\" | grep -q 'lint: bash' && ! printf '%s' \"\$cd_out\" | grep -qF \"'true'\""

# only an explicit 'harnesses: none' may skip OpenSpec; an unrecognised list is a broken lock, not a silent skip
CO="$WORK/cr-openspec"; fresh "$CO"; (cd "$CO" && git init -q -b main && echo '{}' > package.json)
"$KIT" init "$CO" --yes --no-deps --no-setup --no-tools --stack node --modules none --harness none >"$CO.log" 2>&1 || true
co_none=0; (cd "$CO" && "$ROOT/modules/openspec/setup.sh" >/dev/null 2>&1) || co_none=$?
perl -pi -e 's/\r?\n/\r\n/' "$CO/.agent/kit.lock"   # a CRLF lock must reach the same branch
co_crlf=0; (cd "$CO" && "$ROOT/modules/openspec/setup.sh" >/dev/null 2>&1) || co_crlf=$?
check "openspec setup skips 'harnesses: none' quietly, with an LF or CRLF lock" "[ $co_none -eq 0 ] && [ $co_crlf -eq 0 ] && [ ! -e \"\$CO/.claude\" ] && [ ! -e \"\$CO/.agents\" ] && [ ! -e \"\$CO/.gemini\" ]"
perl -pi -e 's/^harnesses:.*\r?$/harnesses: foo/' "$CO/.agent/kit.lock"
co_bad=0; co_out="$(cd "$CO" && "$ROOT/modules/openspec/setup.sh" 2>&1)" || co_bad=$?
check "openspec setup fails loudly on an unrecognised harness list" "[ $co_bad -ne 0 ] && printf '%s' \"\$co_out\" | grep -q 'no supported harness'"

# the adoption scan must accept the overlays the runner actually uses, including under a configured compose_dir
CD2="$WORK/cr-cdir"
ad "$CD2" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && mkdir -p deployment && printf "services:\n  app:\n    image: nginx\n" > deployment/core.yml && printf "services:\n  app:\n    environment: [A=1]\n" > deployment/compose.dev.yaml && printf "services:\n  app:\n    environment: [A=2]\n" > deployment/compose.staging.yaml && printf "services:\n  app:\n    environment: [A=3]\n" > deployment/compose.prod.yaml' --stack node --modules devops
perl -ni -e 'print unless /^compose_override_/' "$CD2/.agent/project.yaml"   # exercise discovery, not the mapping
check "compose_dir is adopted as the layout root" "[ \"\$(pv \"\$CD2\" compose_dir)\" = 'deployment' ] && [ \"\$(pv \"\$CD2\" compose_base)\" = 'core.yml' ]"
cd2_scan="$(cd "$CD2" && .agent/scripts/kit-adopt-scan --out "$CD2/scan.md" 2>/dev/null || true)"
check "adopt-scan finds the overlays under compose_dir" "! printf '%s' \"\$cd2_scan\" | grep -q 'Compose profile overlays missing'"

# a finding is the whole list item, and every CommonMark bullet counts
CQ="$WORK/cr-dq"; fresh "$CQ"; (cd "$CQ" && git init -q -b main && printf '[project]\nname="d"\n' > pyproject.toml)
"$KIT" init "$CQ" --yes --no-deps --no-setup --no-tools --stack python --modules data >"$CQ.log" 2>&1 || true
mkdir -p "$CQ/analysis/orders" "$CQ/docs/data/analysis"
printf 'SELECT 1\n' > "$CQ/analysis/orders/01-count.sql"
printf -- '-- query: analysis/orders/01-count.sql\n-- query-sha256: %s\n-- ran: 2026-01-01T00:00:00Z\n-- lines: 1\n\n1\n' "$(sha "$CQ/analysis/orders/01-count.sql")" > "$CQ/analysis/orders/01-count.result.txt"
printf '# Wrapped\n\n## Findings\n- Orders fell by 12 percent\n  (`analysis/orders/01-count.sql`).\n' > "$CQ/docs/data/analysis/wrap.md"
printf '# Plus\n\n## Findings\n- Orders fell (`analysis/orders/01-count.sql`).\n+ Revenue rose 3 percent.\n' > "$CQ/docs/data/analysis/plus.md"
dq_w=0; (cd "$CQ" && .agent/scripts/kit-dq cite docs/data/analysis/wrap.md >/dev/null 2>&1) || dq_w=$?
dq_p=0; (cd "$CQ" && .agent/scripts/kit-dq cite docs/data/analysis/plus.md >/dev/null 2>&1) || dq_p=$?
check "kit-dq cite accepts a citation on a wrapped continuation line" "[ $dq_w -eq 0 ]"
check "kit-dq cite rejects an uncited + bullet beside a cited one"   "[ $dq_p -ne 0 ]"

# a missing charter is not a finished charter
CT="$WORK/cr-charter"; fresh "$CT"; (cd "$CT" && git init -q -b main && printf '{"name":"x","version":"1"}\n' > package.json)
"$KIT" init "$CT" --yes --no-deps --no-setup --no-tools --stack node --modules none --harness none >"$CT.log" 2>&1 || true
perl -pi -e 's/^require_project_context:.*/require_project_context: true/' "$CT/.agent/project.yaml"
rm -f "$CT/.agent/context/PROJECT.md"
commit_all "$CT"; git -C "$CT" branch -q develop 2>/dev/null || true
(cd "$CT" && .agent/scripts/kit-task new "Orders API" --type feature >/dev/null 2>&1) || true
(cd "$CT" && .agent/scripts/kit-task new "Fill the charter" --type docs >/dev/null 2>&1) || true
ct_f=0; ct_out="$(cd "$CT" && .agent/scripts/kit-task start TASK-001 2>&1)" || ct_f=$?
(cd "$CT" && git checkout -q develop 2>/dev/null) || true   # independent of whether TASK-001 was (wrongly) allowed
ct_d=0; (cd "$CT" && .agent/scripts/kit-task start TASK-002 >/dev/null 2>&1) || ct_d=$?
check "a feature task cannot start without PROJECT.md when the gate is on" "[ $ct_f -ne 0 ] && printf '%s' \"\$ct_out\" | grep -q 'PROJECT.md does not exist'"
check "a docs task may still start (it is what fills the charter)"          "[ $ct_d -eq 0 ]"

# ADR-0001: each environment is its own Compose project, so staging/prod cannot reconcile dev containers or
# share its named volumes. dev keeps the bare name (no migration, same stack as a hand-typed docker compose).
CP="$WORK/cr-project"
ad "$CP" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json' --stack node --modules devops
cp_dev="$(cd "$CP" && .agent/scripts/kit-compose --env dev project 2>/dev/null || true)"
cp_stg="$(cd "$CP" && .agent/scripts/kit-compose --env staging project 2>/dev/null || true)"
cp_prd="$(cd "$CP" && .agent/scripts/kit-compose --env prod project 2>/dev/null || true)"
check "dev keeps the bare project name, staging/prod are suffixed" "[ -n \"\$cp_dev\" ] && [ \"\$cp_stg\" = \"\$cp_dev-staging\" ] && [ \"\$cp_prd\" = \"\$cp_dev-prod\" ]"
cp_base_name="$(sed -n 's/^name: //p' "$CP/compose.yaml" | head -n1)"
check "the generated base names the dev project (a hand-typed docker compose hits the same stack)" "[ \"\$cp_base_name\" = \"\$cp_dev\" ]"
cp_f="$(cd "$CP" && .agent/scripts/kit-compose --env prod files 2>/dev/null | tr '\n' ' ')"
check "kit-compose passes -p before the -f files" "printf '%s' \"\$cp_f\" | grep -q -- \"^-p \$cp_prd -f \""
# the name is read on every run, so renaming the project renames its stack
perl -pi -e 's/^name: .*/name: Renamed Thing/' "$CP/.agent/project.yaml"
cp_ren="$(cd "$CP" && .agent/scripts/kit-compose --env prod project 2>/dev/null || true)"
check "renaming the project renames the Compose project" "[ \"\$cp_ren\" = 'renamed-thing-prod' ]"
# ... and the rename is reported with the command that cleans up the stack left behind
mkdir -p "$CP/.agent/local"; printf 'old-name-prod\n' > "$CP/.agent/local/compose-project.prod"
cp_doc="$(cd "$CP" && .agent/scripts/kit-doctor 2>&1 || true)"
check "kit-doctor reports the stack left behind by a rename" "printf '%s' \"\$cp_doc\" | grep -q 'docker compose -p old-name-prod down'"
perl -pi -e 's/^compose_project:.*/compose_project: pinned-stack/' "$CP/.agent/project.yaml"
cp_pin="$(cd "$CP" && .agent/scripts/kit-compose --env prod project 2>/dev/null || true)"
check "compose_project pins the name when set" "[ \"\$cp_pin\" = 'pinned-stack-prod' ]"

# cmd_up goes through kit-compose, which refuses a .example for `up`: dev must get a real env file at init,
# or `kit-run up` — the command the next steps and the kit-docker playbook give — dies on a fresh project.
CU="$WORK/cr-up"; fresh "$CU"; (cd "$CU" && git init -q -b main && printf '{"name":"x","version":"1"}\n' > package.json)
"$KIT" init "$CU" --yes --no-deps --no-setup --no-tools --stack node --modules devops --services postgres >"$CU.log" 2>&1 || true
cu_dev="$(cd "$CU" && .agent/scripts/kit-compose --env dev files 2>&1 | tr '\n' ' ')"
cu_prd=0; (cd "$CU" && .agent/scripts/kit-compose --env prod up >/dev/null 2>&1) || cu_prd=$?
check "a fresh project can run dev (compose/.env.dev exists, not the .example)" "[ -f \"\$CU/compose/.env.dev\" ] && printf '%s' \"\$cu_dev\" | grep -q -- '--env-file compose/.env.dev '"
check "the generated dev env file is git-ignored"                               "git -C \"\$CU\" check-ignore -q compose/.env.dev && [ -z \"\$(git -C \"\$CU\" status --porcelain -- compose/.env.dev)\" ]"
check "staging/prod still refuse up without a human-made env file"              "[ $cu_prd -ne 0 ]"

# -p selects the stack exactly as --env does, and kit-compose/kit-doctor hand out `docker compose -p <p>-prod down`
gp() { if printf '%s' "$(jq -cn --arg c "$1" '{tool_input:{command:$c}}')" | CLAUDE_PROJECT_DIR="$CR" "$CR/.agent/hooks/guard-bash.sh" 2>/dev/null | grep -q '"permissionDecision":"ask"'; then echo ask; else echo pass; fi; }
g1="$(gp 'docker compose -p myapp-prod down')"; g2="$(gp 'docker compose --project-name myapp-staging up -d')"
g3="$(gp 'COMPOSE_PROJECT_NAME=myapp-prod docker compose down')"; g4="$(gp 'docker compose -p myapp up -d')"
check "guard asks for a staging/prod stack selected with -p / COMPOSE_PROJECT_NAME" "[ \"\$g1\" = ask ] && [ \"\$g2\" = ask ] && [ \"\$g3\" = ask ]"
check "a dev project name is still not asked about"                                 "[ \"\$g4\" = pass ]"

# Question rounds: a playbook asks one round, the table remembers it, and kit-questions carries what is still owed
# into the next session — so round 2 continues instead of starting the interview again.
QR="$WORK/cr-rounds"; fresh "$QR"; (cd "$QR" && git init -q -b main && printf '{"name":"x","version":"1"}\n' > package.json)
"$KIT" init "$QR" --yes --no-deps --no-setup --no-tools --stack node --modules ba,sa --harness none >"$QR.log" 2>&1 || true
check "project.yaml carries questions_per_round"        "grep -q '^questions_per_round: 6' \"\$QR/.agent/project.yaml\""
check "the shared question-round rule is installed"     "[ -f \"\$QR/.agent/rules/core/questions.md\" ] && grep -q 'add more' \"\$QR/.agent/rules/core/questions.md\""
check "the interview tables carry a round column"       "grep -q '^| # | Vòng |' \"\$QR/docs/ba/BRIEF.md\" && grep -q '^| # | Round |' \"\$QR/docs/architecture/SOLUTION.md\""
# round 1: two answered, one still owed — and a second round numbered 7, also owed
python3 - "$QR" <<'PYQR'
import pathlib, sys
q = pathlib.Path(sys.argv[1])
b = q / "docs/ba/BRIEF.md"; s = b.read_text()
# the respondent column is moved BEFORE the answer column: matching "lời" anywhere would pick the wrong one
s = s.replace("| # | Vòng | Chiều | Câu hỏi (kèm lựa chọn) | Đề xuất | Trả lời | Người trả lời / Ngày |",
              "| # | Vòng | Chiều | Câu hỏi (kèm lựa chọn) | Đề xuất | Người trả lời / Ngày | Trả lời |")
s = s.replace("| 1 | 1 | A | | | | |", "| 1 | 1 | A | Đo bằng chỉ số nào? a) GMV b) số đơn | b | tungnt / 2026-11-30 | b |")
# row 2 is unanswered but HAS a respondent value — only the real answer column may close a row
s = s.replace("| 2 | 1 | B | | | | |", "| 2 | 1 | B | Ai được duyệt đơn? a) admin b) manager | b | tungnt / 2026-11-30 |  |")
# row 3 carries an escaped pipe; the Term/Meaning table after it must not be read as a Q&A table
s = s.replace("| 3 | 1 | C | | | | |",
              "| 3 | 1 | C | Chọn a \\| b? | a | | |\n| 7 | 2 | D | Đơn huỷ có hoàn kho? a) có b) không | a | | |\n"
              "\n| Term | Meaning |\n|---|---|\n| Question | Answer |\n| Optional |  |\n")
b.write_text(s)
a = q / "docs/architecture/SOLUTION.md"; t = a.read_text()
t = t.replace("|---|---|---|---|---|---|---|\n", "|---|---|---|---|---|---|---|\n| 1 | 1 | Scale | Tải đỉnh bao nhiêu rps? | 200 |  |  |\n", 1)
a.write_text(t)
# an OpenSpec proposal, with SHOUTED headers, is scanned too; an archived one is not
for d, hdr in (("openspec/changes/add-x", "| # | QUESTION | ANSWER | Who / date |"),
               ("openspec/changes/archive/old", "| # | Question | Answer | Who / date |")):
    c = q / d; c.mkdir(parents=True, exist_ok=True)
    (c / "proposal.md").write_text("## Clarifications\n" + hdr + "\n|---|---|---|---|\n| 1 | Có cần audit log không? | | |\n")
PYQR
qr_out="$(cd "$QR" && .agent/scripts/kit-questions 2>&1)"
check "kit-questions lists the unanswered interview questions (both templates)" "printf '%s' \"\$qr_out\" | grep -q 'docs/ba/BRIEF.md #2' && printf '%s' \"\$qr_out\" | grep -q 'docs/ba/BRIEF.md #7' && printf '%s' \"\$qr_out\" | grep -q 'docs/architecture/SOLUTION.md #1'"
check "an answered row is not asked again"                                      "! printf '%s' \"\$qr_out\" | grep -q 'BRIEF.md #1'"
check "a respondent column before the answer column is not read as the answer"  "printf '%s' \"\$qr_out\" | grep -q 'BRIEF.md #2'"
check "an escaped pipe inside a cell does not shift the columns"                "printf '%s' \"\$qr_out\" | grep -qF 'BRIEF.md #3 — Chọn a | b?'"
check "a data row that reads like a header does not start a Q&A table"          "! printf '%s' \"\$qr_out\" | grep -q Optional"
check "an OpenSpec proposal is scanned (SHOUTED headers too), its archive is not" "printf '%s' \"\$qr_out\" | grep -q 'openspec/changes/add-x/proposal.md #1' && ! printf '%s' \"\$qr_out\" | grep -q archive"
# an ASSUMPTION inside a proposal's Clarifications is owed by a human exactly as it is in a task file
printf '## Clarifications\n| # | Question | Answer | Who / date |\n|---|---|---|---|\n| 1 | Which queue? | ASSUMPTION: Redis Streams |  |\n' > "$QR/openspec/changes/add-x/assume.md"
qr_as="$(cd "$QR" && .agent/scripts/kit-questions 2>&1)"
check "an unconfirmed ASSUMPTION in an OpenSpec proposal is reported" "printf '%s' \"\$qr_as\" | grep -q 'Confirm assumption' && printf '%s' \"\$qr_as\" | grep -q 'openspec/changes/add-x/assume.md'"
# header names must be the column itself, not a longer word starting with it, and Vietnamese must case-fold
mkdir -p "$QR/docs/edge"
printf '## Q\n| # | Question | Answered by / date | Answer |\n|---|---|---|---|\n| 1 | Still open? | tungnt / 2026-11-30 |  |\n| 2 | Settled? |  | yes |\n' > "$QR/docs/edge/en.md"
printf '## Q\n| # | CÂU HỎI | TRẢ LỜI |\n|---|---|---|\n| 1 | Chữ hoa có đọc được không? |  |\n' > "$QR/docs/edge/vi.md"
printf '## Q\n| Question | Answer |\n|---|---|\n| First with no number column |  |\n| Second with no number column |  |\n' > "$QR/docs/edge/nonum.md"
printf '## Q\n| # | Câu hỏi | Trả lời |\n|---|---|---|\n| 1 | Vòng một |  |\n\n| 7 | Vòng hai sau dòng trống |  |\n' > "$QR/docs/edge/rounds.md"
printf '## Doc\n| Term | Meaning |\n|---|---|\n| Grain | one row |\n\n| # | Question | Answer |\n|---|---|---|\n| 1 | Second table after a blank line |  |\n' > "$QR/docs/edge/two.md"
qr_edge="$(cd "$QR" && .agent/scripts/kit-questions 2>&1)"
qr_c="$(cd "$QR" && LC_ALL=C .agent/scripts/kit-questions 2>&1)"
check "a column named 'Answered by / date' is not used as the answer"  "printf '%s' \"\$qr_edge\" | grep -q 'edge/en.md #1' && ! printf '%s' \"\$qr_edge\" | grep -q 'edge/en.md #2'"
check "an upper-case Vietnamese header is read (CÂU HỎI / TRẢ LỜI)"    "printf '%s' \"\$qr_edge\" | grep -q 'edge/vi.md #1'"
check "rows appended after a blank line stay in the same table"        "printf '%s' \"\$qr_edge\" | grep -q 'edge/rounds.md #7'"
check "without a # column each row still gets its own reference"       "printf '%s' \"\$qr_edge\" | grep -q 'edge/nonum.md #row 1' && printf '%s' \"\$qr_edge\" | grep -q 'edge/nonum.md #row 2'"
check "a Q&A table right after another table is still read"            "printf '%s' \"\$qr_edge\" | grep -q 'edge/two.md #1'"
check "the file prefilter does not depend on the caller's locale"      "printf '%s' \"\$qr_c\" | grep -q 'edge/vi.md #1' && [ \"\$(printf '%s' \"\$qr_c\" | grep -c 'edge/')\" = \"\$(printf '%s' \"\$qr_edge\" | grep -c 'edge/')\" ]"
# kit-context runs this at every session start: the scan must not cost one process per document.
# 300 plain tables took ~7.5s with two perls per file and ~0.2s with a single pass; the bound separates them
# with room for a slow runner.
mkdir -p "$QR/docs/bulk"
python3 - "$QR/docs/bulk" <<'PYBULK'
import pathlib, sys
d = pathlib.Path(sys.argv[1])
for i in range(300):
    (d / f"doc{i}.md").write_text(f"# Doc {i}\n\n| Term | Meaning | Owner |\n|---|---|---|\n| a | b | c |\n")
PYBULK
qr_t0="$(date +%s)"; qr_rc=0; (cd "$QR" && .agent/scripts/kit-questions >/dev/null 2>&1) || qr_rc=$?; qr_dt=$(( $(date +%s) - qr_t0 ))
rm -rf "$QR/docs/bulk"
# the run must SUCCEED as well as be fast: a scan that dies immediately is not a fast scan
check "the Q&A scan stays one pass over the document tree (300 tables < 5s)" "[ $qr_rc -eq 0 ] && [ $qr_dt -lt 5 ]"
# every interview playbook must own a table kit-questions can actually read, or its questions die with the session.
# Checked end to end: drop an unanswered probe row into each table and see whether kit-questions reports it.
QD="$WORK/cr-qdocs"; fresh "$QD"; (cd "$QD" && git init -q -b main && printf '[project]\nname="d"\n' > pyproject.toml)
"$KIT" init "$QD" --yes --no-deps --no-setup --no-tools --stack python --modules ba,sa,data,devops,security --harness none >"$QD.log" 2>&1 || true
(cd "$QD" && .agent/scripts/kit-new analysis "Probe" >/dev/null 2>&1) || true
python3 - "$QD" <<'PYQD'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
q_re = re.compile(r'^(question|câu hỏi)\b', re.I); a_re = re.compile(r'^(answer|trả lời)\b', re.I)
docs = ["docs/ba/BRIEF.md", "docs/architecture/SOLUTION.md", "docs/data/DATA-ARCHITECTURE.md",
        "docs/data/catalog/README.md", "docs/platform/PLATFORM.md", "docs/security/THREAT-MODEL.md"]
for d in docs:
    f = root / d
    if not f.exists(): print("ABSENT", d); continue
    lines = f.read_text().split("\n"); hit = None
    for k, l in enumerate(lines):
        if not l.lstrip().startswith("|"): continue
        if k + 1 >= len(lines) or not re.match(r'^\s*\|[\s:|-]+\|?\s*$', lines[k + 1]): continue
        cells = [c.strip() for c in l.split("|")]
        qi = next((i for i, c in enumerate(cells) if q_re.match(c)), None)
        ai = next((i for i, c in enumerate(cells) if a_re.match(c)), None)
        if qi is not None and ai is not None and qi != ai: hit = (k, len(cells), qi); break
    if hit is None: print("NOTABLE", d); continue
    k, n, qi = hit
    row = ["" for _ in range(n)]; row[qi] = "PROBE " + d
    lines.insert(k + 2, "|".join(row))
    f.write_text("\n".join(lines))
PYQD
qd_out="$(cd "$QD" && .agent/scripts/kit-questions 2>&1)"
qd_missing=""
for d in docs/ba/BRIEF.md docs/architecture/SOLUTION.md docs/data/DATA-ARCHITECTURE.md docs/data/catalog/README.md docs/platform/PLATFORM.md docs/security/THREAT-MODEL.md; do
  printf '%s' "$qd_out" | grep -qF "PROBE $d" || qd_missing="$qd_missing $d"
done
check "every interview document ships a Q&A table kit-questions can read" "[ -z \"\$qd_missing\" ] || { printf '       missing:%s\\n' \"\$qd_missing\"; false; }"

# ... and each playbook must POINT AT a heading that really exists: the table above being readable is
# no use if the skill sends the agent to a section nobody has. 0.22.2 shipped kit-data and kit-catalog
# pointing at "Lam ro voi nguoi", a heading no template carries, so those questions were written
# nowhere and kit-questions found nothing — exactly what the table exists to prevent.
qp_bad="$(cd "$ROOT" && python3 - . <<'PYQP'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
bad = []
for f in sorted(root.glob("modules/*/files/.agent/skills/*/SKILL.md")):
    mod = f.relative_to(root).parts[1]
    for line in f.read_text().split("\n"):
        m = re.search(r"Record every Q and A in \x60([^\x60]+\.md)\x60\s*\u203a\s*\*([^*]+)\*", line)
        if not m: continue
        doc, head = m.group(1), m.group(2).strip()
        tpl = root / "modules" / mod / "files" / doc
        if not tpl.exists():
            bad.append(f"{doc}: no such template for {mod}")
        elif not any(head in l for l in tpl.read_text().split("\n") if l.startswith("#")):
            bad.append(f"{doc}: no heading contains " + repr(head))
print(" | ".join(bad))
PYQP
)"
check "every playbook points at a Q&A heading its template really has" "[ -z \"\$qp_bad\" ] || { printf '       %s\\n' \"\$qp_bad\"; false; }"

# The scan is a top-level pipeline, so grep is in the errexit path and exits 1 when it matches nothing. Two
# shapes must both survive: a tree whose only table is excluded (the second grep returns nothing) and a tree
# with no table at all (the first one does). These guard the pipeline shape introduced in 0.22.2.
QN="$WORK/cr-notables"; fresh "$QN"; (cd "$QN" && git init -q -b main && printf '{"name":"x","version":"1"}\n' > package.json)
"$KIT" init "$QN" --yes --no-deps --no-setup --no-tools --stack node --modules none --harness none >"$QN.log" 2>&1 || true
rm -rf "$QN/docs"; mkdir -p "$QN/docs/archive"
printf '# Only prose here\n' > "$QN/docs/plain.md"
printf '| # | Question | Answer |\n|---|---|---|\n| 1 | Archived, must be ignored |  |\n' > "$QN/docs/archive/old.md"
qn_rc=0; qn_out="$(cd "$QN" && .agent/scripts/kit-questions 2>&1)" || qn_rc=$?
qn_src=0; (cd "$QN" && .agent/scripts/kit-questions --state >/dev/null 2>&1) || qn_src=$?
check "a tree whose only table is archived still reports"              "[ $qn_rc -eq 0 ] && printf '%s' \"\$qn_out\" | grep -q 'nothing is waiting'"
check "...and --state still writes STATE.md instead of dying on grep"  "[ $qn_src -eq 0 ] && grep -q 'kit:questions:start' \"\$QN/.agent/memory/STATE.md\""
rm -rf "$QN/docs/archive" "$QN/.agent/memory/STATE.md"
cp "$QN/.agent/memory/STATE.md.bak" "$QN/.agent/memory/STATE.md" 2>/dev/null || printf '# State\n\n## Open questions for the human\n- none\n' > "$QN/.agent/memory/STATE.md"
qn_rc2=0; qn_out2="$(cd "$QN" && .agent/scripts/kit-questions 2>&1)" || qn_rc2=$?
qn_src2=0; (cd "$QN" && .agent/scripts/kit-questions --state >/dev/null 2>&1) || qn_src2=$?
check "a tree with NO table at all still reports and writes STATE.md"  "[ $qn_rc2 -eq 0 ] && [ $qn_src2 -eq 0 ] && printf '%s' \"\$qn_out2\" | grep -q 'nothing is waiting' && grep -q 'kit:questions:start' \"\$QN/.agent/memory/STATE.md\""
cl_n="$(grep -n 'playbook (`kit-inception`' "$ROOT/CHANGELOG.md" | head -n1 | cut -d: -f1)"
cl_said="$(sed -n "${cl_n}p" "$ROOT/CHANGELOG.md" | grep -oE '[0-9]+ playbook' | grep -oE '^[0-9]+')"
cl_names="$(sed -n "${cl_n},$((cl_n + 1))p" "$ROOT/CHANGELOG.md" | grep -oE '`kit-[a-z-]+`' | sort -u | grep -c .)"
check "the changelog's playbook count matches the playbooks it lists" "[ -n \"\$cl_said\" ] && [ \"\$cl_said\" = \"\$cl_names\" ]"
qr_state=0; (cd "$QR" && .agent/scripts/kit-questions --state >/dev/null 2>&1) || qr_state=$?
check "they reach STATE.md, so a new session sees what is owed" "[ $qr_state -eq 0 ] && grep -q 'BRIEF.md #7' \"\$QR/.agent/memory/STATE.md\""
fi

# ---------------------------------------------------------------- 11. obsidian module: cross-project knowledge vault (kit-kb)
if in_shard 11; then
printf '\n== obsidian module: harvest → inbox, promote → knowledge, recall at task start\n'
KBW="$WORK/kb"; fresh "$KBW"
unset KIT_OBSIDIAN_VAULT
export KIT_KB_CONFIG_DIR="$KBW/conf" KIT_KB_STATE_DIR="$KBW/state" KIT_KB_DATA_DIR="$KBW/data" KIT_KB_LAUNCHD_DIR="$KBW/agents" KIT_KB_NO_LAUNCHCTL=1
OB="$WORK/ob"; ad "$OB" 'printf "{\"name\":\"x\",\"version\":\"1\"}\n" > package.json && git add -A && git -c core.hooksPath=/dev/null commit -qm base --no-verify' --stack node --modules obsidian
kb="$OB/.agent/scripts/kit-kb"
check "module installs kit-kb, its playbook and plugin hooks" "[ -x \"\$kb\" ] && [ -f \"\$OB/.agent/skills/kit-kb/SKILL.md\" ] && [ -f \"\$OB/.agent/plugins/obsidian/context.sh\" ] && [ -f \"\$OB/.agent/plugins/obsidian/task.sh\" ] && grep -q 'kit-kb search' \"\$OB/AGENTS.md\""
kb_rc=0; kb_err="$("$kb" search dbt 2>&1)" || kb_rc=$?
co_none="$(cd "$OB" && .agent/scripts/kit-context --topic dbt 2>&1)"
check "no vault yet: search says how to set one up, kit-context stays quiet" "[ $kb_rc -ne 0 ] && printf '%s' \"\$kb_err\" | grep -q 'kit-kb init' && ! printf '%s' \"\$co_none\" | grep -q VAULT"
V="$KBW/vault"; "$kb" init "$V" >/dev/null
check "init remembers the vault per machine and creates inbox + knowledge folders" "grep -qx \"vault=\$V\" \"\$KBW/conf/kb.conf\" && [ -d \"\$V/00-inbox\" ] && [ -d \"\$V/20-knowledge/lessons-learned\" ] && [ -d \"\$V/20-knowledge/patterns\" ]"
printf '%s\n' '\bACMECORP\b' >> "$KBW/conf/kb-redact"
mkdir -p "$OB/docs/adr"
# The token below is 36 ZERO-ENTROPY chars on purpose: it matches kit-kb's
# gh[pousr]_[A-Za-z0-9]{36,} so the withhold path is exercised, but stays under gitleaks'
# github-pat entropy=3, so the lint job does not fail on a deliberate fixture. Keep it unrealistic.
cat >> "$OB/.agent/memory/LESSONS.md" <<'EOF'
- 2026-12-01 [dbt] incremental model without unique_key duplicated rows → set unique_key
- 2026-12-02 [auth] token ghp_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx leaked in a log → rotate it
- 2026-12-03 [api] the ACMECORP gateway answers 200 on errors → check body.status
EOF
printf -- '---\nid: ADR-0001\ntitle: Use DuckDB in CI\nstatus: accepted\n---\n# ADR-0001\n' > "$OB/docs/adr/0001-use-duckdb.md"
printf -- '---\nid: ADR-0002\ntitle: Maybe Kafka\nstatus: proposed            # proposed | accepted\n---\n' > "$OB/docs/adr/0002-kafka.md"
SP="$KBW/repo with space"; mkdir -p "$SP/docs/adr"; git -C "$SP" init -q
printf -- '---\nid: ADR-0007\ntitle: Spaced repo decision\nstatus: accepted\n---\n' > "$SP/docs/adr/0007-spaced.md"
echo "$KBW/gone-repo" > "$KBW/conf/kb-repos"   # a repo that moved away must not stop the others
"$kb" register "$OB" >/dev/null; "$kb" register "$SP" >/dev/null
hv_rc=0; "$kb" harvest >"$KBW/h1.log" 2>&1 || hv_rc=$?
inbox="$(cat "$V"/00-inbox/harvest-*.md 2>/dev/null || true)"
check "harvest collects new lessons and accepted ADRs into the inbox, with their source" "printf '%s' \"\$inbox\" | grep -q '^- \[ \] 2026-12-01 \[dbt\] incremental.*ob@[0-9a-f]*:.agent/memory/LESSONS.md:L[0-9]' && printf '%s' \"\$inbox\" | grep -q 'ADR-0001: Use DuckDB in CI'"
check "a proposed ADR is not harvested"                     "! printf '%s' \"\$inbox\" | grep -q 'Maybe Kafka'"
check "a lesson with a secret is withheld, never copied"    "printf '%s' \"\$inbox\" | grep -q 'withheld: possible secret' && ! printf '%s' \"\$inbox\" | grep -q ghp_"
check "redact-list terms are masked in the inbox"           "printf '%s' \"\$inbox\" | grep -q 'the ‹redacted› gateway' && ! printf '%s' \"\$inbox\" | grep -q ACMECORP"
check "a repo path with spaces is read (its ADRs too)"      "printf '%s' \"\$inbox\" | grep -q 'ADR-0007: Spaced repo decision'"
check "an unreadable repo is reported and fails the run, the others are still harvested" "[ $hv_rc -ne 0 ] && grep -q 'cannot read .*gone-repo' \"\$KBW/h1.log\" && printf '%s' \"\$inbox\" | grep -q 'ADR-0007'"
"$kb" unregister "$KBW/gone-repo" >/dev/null
n1="$(cat "$V"/00-inbox/harvest-*.md | grep -c '^- \[ \]')"
"$kb" harvest >"$KBW/h2.log" 2>&1
n2="$(cat "$V"/00-inbox/harvest-*.md | grep -c '^- \[ \]')"
echo '- 2026-12-04 [dbt] seeds with a header typo load silently → test the column list' >> "$OB/.agent/memory/LESSONS.md"
"$kb" harvest >/dev/null 2>&1
n3="$(cat "$V"/00-inbox/harvest-*.md | grep -c '^- \[ \]')"
check "harvest twice adds nothing; a new lesson is added once" "grep -q 'nothing new' \"\$KBW/h2.log\" && [ \"$n1\" = \"$n2\" ] && [ \"$n3\" = \"\$(( $n2 + 1 ))\" ]"
FN="$KBW/old-repo"; mkdir -p "$FN/.agent/memory"; git -C "$FN" init -q; echo '- 2025-01-01 [ci] an old lesson' > "$FN/.agent/memory/LESSONS.md"
"$kb" register --from-now "$FN" >/dev/null; "$kb" harvest >/dev/null 2>&1
check "register --from-now skips what the repo already has"   "! cat \"\$V\"/00-inbox/harvest-*.md | grep -q 'an old lesson'"
# promote: the only door into 20-knowledge/, and it refuses secrets and client names
p_rc1=0; printf 'Set password = "hunter2hunter2" in the job\n' | "$kb" promote --type lesson --title "Job password" --tags ci --source t >/dev/null 2>&1 || p_rc1=$?
p_rc2=0; printf 'The ACMECORP gateway lies\n' | "$kb" promote --type lesson --title "Gateway status" --tags api --source t >/dev/null 2>&1 || p_rc2=$?
check "promote refuses a secret and a redact-list term, writing nothing" "[ $p_rc1 -ne 0 ] && [ $p_rc2 -ne 0 ] && [ -z \"\$(ls \"\$V/20-knowledge/lessons-learned\")\" ]"
printf '## Vấn đề\nModel incremental không có unique_key sinh dòng trùng.\n' > "$KBW/body.md"
np="$("$kb" promote --type lesson --title "Bẫy incremental dbt: trùng dòng" --tags "dbt, #Incremental Models" --source "ob@abc:.agent/memory/LESSONS.md:L5" --body-file "$KBW/body.md")"
nf="$V/$np"
check "promote writes a schema note with an ASCII file name from a Vietnamese title" "[ \"\$np\" = 20-knowledge/lessons-learned/bay-incremental-dbt-trung-dong.md ] && grep -q '^type: lesson' \"\$nf\" && grep -q '^  - incremental-models' \"\$nf\" && grep -q '^last_verified: ' \"\$nf\" && grep -q '^# Bẫy incremental dbt' \"\$nf\""
p_rc3=0; "$kb" promote --type lesson --title "Bẫy incremental dbt: trùng dòng" --tags dbt --source t --body-file "$KBW/body.md" >/dev/null 2>&1 || p_rc3=$?
sed -i.bak 's/^created: .*/created: 2020-01-01/' "$nf" && rm -f "$nf.bak"
"$kb" promote --type lesson --title "Bẫy incremental dbt: trùng dòng" --tags perf --source "other@def:x" --update --body-file "$KBW/body.md" >/dev/null
check "an existing note is revised only with --update, which merges tags/sources and keeps created" "[ $p_rc3 -ne 0 ] && grep -q '^created: 2020-01-01' \"\$nf\" && grep -q 'ob@abc' \"\$nf\" && grep -q 'other@def' \"\$nf\" && grep -q '^  - incremental-models' \"\$nf\" && grep -q '^  - perf' \"\$nf\""
check "search finds a note by tag; --paths gives the file"    "\"\$kb\" search dbt | grep -q 'Bẫy incremental dbt' && [ \"\$(\"\$kb\" search 'node\\.js|dbt' --paths)\" = \"\$nf\" ]"
co_topic="$(cd "$OB" && .agent/scripts/kit-context --topic dbt)"
check "kit-context --topic shows vault notes"                 "printf '%s' \"\$co_topic\" | grep -q 'VAULT KNOWLEDGE' && printf '%s' \"\$co_topic\" | grep -q 'bay-incremental-dbt'"
fill_project "$OB"; commit_all "$OB"
kid="$(cd "$OB" && .agent/scripts/kit-task new "Fix duplicate rows" --tags '[dbt]' | tail -n1)"
ks="$(cd "$OB" && .agent/scripts/kit-task start "$kid" 2>&1)"
check "kit-task start lists vault notes for the task's tags" "printf '%s' \"\$ks\" | grep -q 'Knowledge from other projects' && printf '%s' \"\$ks\" | grep -q 'bay-incremental-dbt'"
co_full="$(cd "$OB" && .agent/scripts/kit-context)"; co_brief="$(cd "$OB" && .agent/scripts/kit-context --brief)"   # on the task branch: tags [dbt]
check "the full context of a [dbt] task shows vault notes; its session-start brief does not" "printf '%s' \"\$co_full\" | grep -q 'VAULT KNOWLEDGE' && printf '%s' \"\$co_brief\" | grep -q 'ACTIVE TASK' && ! printf '%s' \"\$co_brief\" | grep -q 'VAULT KNOWLEDGE'"
printf -- '---\ntitle: No tags\ntype: lesson\nsource: x\nupdated: 2026-01-01\n---\nx\n' > "$V/20-knowledge/lessons-learned/no-tags.md"
l_rc1=0; "$kb" lint "$np" >/dev/null 2>&1 || l_rc1=$?
l_rc2=0; l_out="$("$kb" lint 2>&1)" || l_rc2=$?
check "lint passes a promoted note and fails a note without tags" "[ $l_rc1 -eq 0 ] && [ $l_rc2 -ne 0 ] && printf '%s' \"\$l_out\" | grep -q 'no-tags.md: missing tags'"
printf -- '---\ntitle: Old\ntype: pattern\ntags: [k8s]\nsource: x\nlast_verified: 2020-01-01\n---\nx\n' > "$V/20-knowledge/patterns/old.md"
st1="$("$kb" stale)"; "$kb" verify 20-knowledge/patterns/old.md >/dev/null; st2="$("$kb" stale)"
check "stale lists a note not verified for 180 days; verify clears it" "printf '%s' \"\$st1\" | grep -q 'old.md — last verified 2020-01-01' && ! printf '%s' \"\$st2\" | grep -q 'old.md'"
KIT_KB_SCHEDULER=launchd "$kb" schedule install --at 2:05 >/dev/null 2>&1
pl="$KBW/agents/com.agent-kit.kb-harvest.plist"
s_rc1=0; KIT_KB_SCHEDULER=launchd "$kb" schedule status >/dev/null 2>&1 || s_rc1=$?
echo '# local change' >> "$KBW/data/kit-kb"
s_rc2=0; KIT_KB_SCHEDULER=launchd "$kb" schedule status >/dev/null 2>&1 || s_rc2=$?
check "schedule install writes a launchd job that runs a copy of kit-kb harvest at the hour asked" "grep -q '<string>harvest</string>' \"\$pl\" && grep -q '<key>Hour</key><integer>2</integer><key>Minute</key><integer>5</integer>' \"\$pl\" && grep -q \"\$KBW/data/kit-kb\" \"\$pl\" && [ $s_rc1 -eq 0 ]"
check "schedule status notices the job runs an older kit-kb"   "[ $s_rc2 -eq 2 ]"
KIT_KB_SCHEDULER=launchd "$kb" schedule remove >/dev/null 2>&1
cron_line="$(KIT_KB_SCHEDULER=cron "$kb" schedule install --at 23:59 2>/dev/null)"
check "schedule remove deletes the job; on Linux install prints a crontab line" "[ ! -e \"\$pl\" ] && printf '%s' \"\$cron_line\" | grep -q '^59 23 \* \* \* .*kit-kb.* harvest'"
# review findings of the first version — each check fails without its fix
H1="$(ls "$V"/00-inbox/harvest-*.md | head -n1)"
echo '- 2026-12-05 [dbt] a lesson written while the inbox was read-only → keep it' >> "$OB/.agent/memory/LESSONS.md"
chmod 444 "$H1"; w_rc=0; "$kb" harvest >/dev/null 2>&1 || w_rc=$?; chmod 644 "$H1"
"$kb" harvest >/dev/null 2>&1
check "an inbox that cannot be written fails the harvest and loses nothing" "[ $w_rc -ne 0 ] && grep -q 'inbox was read-only' \"\$H1\""
AC="$KBW/acmecorp-portal"; mkdir -p "$AC/.agent/memory" "$AC/docs/adr"; echo '- 2026-12-01 [sso] tokens expire early → refresh ahead' > "$AC/.agent/memory/LESSONS.md"
printf -- '---\ntitle: Pick the IdP\nstatus: accepted\n---\n' > "$AC/docs/adr/0004-acmecorp-sso.md"
"$kb" register "$AC" >/dev/null; "$kb" harvest >/dev/null 2>&1
check "a client name is masked in repo names and ADR file names too" "grep -q 'tokens expire early' \"\$H1\" && ! grep -qi acmecorp \"\$H1\" && grep -q '‹redacted›-portal' \"\$H1\""
printf 'acme(\n' >> "$KBW/conf/kb-redact"
echo '- 2026-12-06 [dbt] after a typo in kb-redact → still harvested later' >> "$OB/.agent/memory/LESSONS.md"
r_rc=0; r_out="$("$kb" harvest 2>&1)" || r_rc=$?
r_rc2=0; printf 'x\n' | "$kb" promote --type lesson --title "Any" --tags x --source s >/dev/null 2>&1 || r_rc2=$?
sed -i.bak '/^acme($/d' "$KBW/conf/kb-redact" && rm -f "$KBW/conf/kb-redact.bak"
"$kb" harvest >/dev/null 2>&1
check "a broken kb-redact line fails harvest and promote loudly, and loses nothing" "[ $r_rc -ne 0 ] && printf '%s' \"\$r_out\" | grep -q 'kb-redact line [0-9]* is not a valid regex' && [ $r_rc2 -ne 0 ] && grep -q 'typo in kb-redact' \"\$H1\""
printf -- '---\ntitle: Kafka\nstatus: accepted\n---\n' > "$OB/docs/adr/0003-chọn-kafka.md"
"$kb" harvest >/dev/null 2>&1
UV="$KBW/Kiến thức"; mkdir -p "$UV"
u_np="$(printf 'x\n' | KIT_OBSIDIAN_VAULT="$UV" "$kb" promote --type pattern --title "Bẫy kafka" --tags kafka --source s 2>&1)"
u_s="$(KIT_OBSIDIAN_VAULT="$UV" "$kb" search kafka)"
check "non-ASCII vault paths and file names stay intact" "grep -q 'docs/adr/0003-chọn-kafka.md' \"\$H1\" && [ -f \"\$UV/20-knowledge/patterns/bay-kafka.md\" ] && [ \"\$(ls \"\$KBW\" | grep -c '^Ki')\" = 1 ] && printf '%s' \"\$u_s\" | grep -q 'Bẫy kafka — 20-knowledge/patterns/bay-kafka.md'"
printf -- 'x\n' | "$kb" promote --type pattern --title "Keep my keys" --tags '*alias,{x},2024' --confidence high --source s >/dev/null
kp="$V/20-knowledge/patterns/keep-my-keys.md"
perl -0pi -e 's/^---\n# /aliases:\n  - Keep\nrelated: "[[x]]"\n---\n# /m' "$kp"
printf 'y\n' | "$kb" promote --type pattern --title "Keep my keys" --tags more --source t --update >/dev/null
check "promote --update keeps keys it does not manage and the note's confidence" "grep -q '^confidence: high' \"\$kp\" && grep -q '^  - Keep' \"\$kp\" && grep -q '^related: \"\[\[x\]\]\"' \"\$kp\""
check "tags are reduced to what YAML and Obsidian accept"   "grep -q '^  - alias\$' \"\$kp\" && grep -q '^  - x\$' \"\$kp\" && ! grep -q '^  - 2024' \"\$kp\" && ! grep -q '[*{]' \"\$kp\""
mkdir "$KBW/state/harvest.lock"; echo 999999 > "$KBW/state/harvest.lock/pid"
lk_rc=0; "$kb" harvest >/dev/null 2>&1 || lk_rc=$?
mkdir "$KBW/state/harvest.lock"; echo $$ > "$KBW/state/harvest.lock/pid"
lk_rc2=0; "$kb" harvest >/dev/null 2>&1 || lk_rc2=$?
rm -f "$KBW/state/harvest.lock/pid"; rmdir "$KBW/state/harvest.lock"
check "a lock left by a dead harvest is taken over; a live one is respected" "[ $lk_rc -eq 0 ] && [ $lk_rc2 -ne 0 ]"
xs_pl="$(env -u KIT_KB_CONFIG_DIR -u KIT_KB_STATE_DIR XDG_CONFIG_HOME="$KBW/x d%g" XDG_STATE_HOME="$KBW/xs" KIT_OBSIDIAN_VAULT="$V" KIT_KB_SCHEDULER=launchd "$kb" schedule install >/dev/null 2>&1; cat "$pl")"
xs_cr="$(env -u KIT_KB_CONFIG_DIR -u KIT_KB_STATE_DIR XDG_CONFIG_HOME="$KBW/x d%g" XDG_STATE_HOME="$KBW/xs" KIT_OBSIDIAN_VAULT="$V" KIT_KB_SCHEDULER=cron "$kb" schedule install 2>/dev/null | grep harvest)"
KIT_KB_SCHEDULER=launchd "$kb" schedule remove >/dev/null 2>&1
check "the scheduled job gets the config/state dirs this shell resolved (XDG_*)" "printf '%s' \"\$xs_pl\" | grep -q \"<string>\$KBW/x d%g/agent-kit</string>\" && printf '%s' \"\$xs_pl\" | grep -q \"<string>\$KBW/xs/agent-kit/kb</string>\""
check "the crontab line quotes paths and escapes %"         "printf '%s' \"\$xs_cr\" | grep -qF \"KIT_KB_CONFIG_DIR='\$KBW/x d\\%g/agent-kit'\""
dr="$(cd "$OB" && .agent/scripts/kit-doctor 2>&1 || true)"
check "kit doctor reports the vault and that this repo is registered" "printf '%s' \"\$dr\" | grep -q 'knowledge vault:' && printf '%s' \"\$dr\" | grep -q 'registered for the lessons harvest'"
unset KIT_KB_CONFIG_DIR KIT_KB_STATE_DIR KIT_KB_DATA_DIR KIT_KB_LAUNCHD_DIR KIT_KB_NO_LAUNCHCTL
fi

# shared by the 0.25 workflow-gate shards (12, 13)
pin_budgets() { # pin_budgets <dir> — the 0.25 budgets these size-gate cases were written against (defaults are larger since 0.26)
  git -C "$1" checkout -q "$(yv "$1" develop_branch)" 2>/dev/null || true   # kit-task start branches from develop_branch
  perl -pi -e 's/^checkpoint_max_loc:.*/checkpoint_max_loc: 250/; s/^size_loc_s:.*/size_loc_s: 150/; s/^size_loc_m:.*/size_loc_m: 500/' "$1/.agent/project.yaml"; commit_all "$1" >/dev/null 2>&1 || true
}
wg_project() { # wg_project <dir> [kit init args…] — node project on develop, PROJECT.md filled, no tool commands (kit-run check passes offline)
  local d="$1"; shift; fresh "$d"
  (cd "$d" && git init -q -b main && printf '{"name":"x","version":"1.0.0"}\n' > package.json && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: init" --no-verify)
  "$KIT" init "$d" --stack node --modules none --harness claude --yes --no-deps --no-setup --no-tools "$@" >"$d.log" 2>&1 || true
  fill_project "$d"
  perl -pi -e 's/^(cmd_(?:lint|test|test_fast|format_check|typecheck|build|arch|audit|dup|coverage|specs)):.*/$1:/; s/^stop_checks:.*/stop_checks: none/' "$d/.agent/project.yaml"
  commit_all "$d" >/dev/null 2>&1 || true   # a shared install: the kit is committed on main (a --local one keeps it out of git: nothing to add)
  (cd "$d" && git branch develop && git checkout -q develop)
}
wg_fill() { # wg_fill <task file> [S] — a complete plan: §1 source, §2 ticked, §3 (every sub-section, or Approach for S), ACs in When/Then
  perl -0pi -e 's/(## 1\. Understand\n(?:<!--.*?-->\n)?)/$1Source: request (T, 2026-12-08). Measured: the list returns 20 rows.\n/s; s/^- \[ \] (Actor|Data|Edge|Errors|Numbers|State|Integrations|Scope)(.*)$/- [x] $1$2 — known/mg;
    s/(### Approach\n(?:<!--.*?-->\n)?)/$1Add the endpoint.\n/s; s/- \[ \] AC1 — Given … When … Then …/- [ ] AC1 — Given an order When GET \/orders Then 200/' "$1"
  [ "${2:-}" = S ] || perl -0pi -e 's/(### (?:Alternatives considered|Touches|Risks|Slices)\n(?:<!--.*?-->\n)?)/$1filled\n/sg' "$1"
}

if in_shard 12; then
printf '\n== 0.25 workflow gates: local-only push, plan gate + plan-ok, size gate, template 3 verify\n'
# B1 — a --local install never pushes: not on checkpoint (push_checkpoints: true), not on finish
LR="$WORK/wg-remote.git"; rm -rf "$LR"; git init -q --bare "$LR"
L="$WORK/wg-local"; wg_project "$L" --local
(cd "$L" && git remote add origin "$LR" && git -c core.hooksPath=/dev/null push -q origin main develop 2>/dev/null)
lo="$(cd "$L" && grep -q '^push_checkpoints: true' .agent/project.yaml && .agent/scripts/kit-task new "Small fix" --type fix --size S >/dev/null \
  && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1 && mkdir -p tests src && echo t > tests/a.test.js && echo x > src/a.js \
  && .agent/scripts/kit-task checkpoint "a works" 2>&1)"
check "--local: checkpoint keeps the restore point local (push_checkpoints: true ignored)" "git -C \"\$L\" rev-parse -q --verify refs/tags/kit/TASK-001/cp-1 >/dev/null && ! git ls-remote --heads \"\$LR\" | grep -q TASK-001 && ! printf '%s' \"\$lo\" | grep -q 'pushed backup'"
lf="$(cd "$L" && f="$(ls .agent/tasks/TASK-001-*.md)" && wg_fill "$f" S && perl -0pi -e 's/- \[ \] AC1/- [x] AC1/; s/(## 7\. Result\n(?:<!--.*?-->\n)?)/$1Fixed.\n/s' "$f" \
  && sv0="$( { .agent/scripts/kit-task verify 2>&1 || true; } )" && printf '%s' "$sv0" > "$WORK/wg-s-noplan.out" \
  && .agent/scripts/kit-new testplan TASK-001 >/dev/null 2>&1 && perl -pi -e 's/\| \| todo \|\s*$/| tests\/a.test.js | automated |/' docs/qa/TASK-001.md \
  && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 · MINOR 0 — by code-reviewer" >/dev/null && .agent/scripts/kit-task finish 2>&1 || true)"
check "--local: finish pushes nothing, opens no PR, and names the team branch without the task id" "! git ls-remote --heads \"\$LR\" | grep -q 'fix/' && printf '%s' \"\$lf\" | grep -q 'nothing pushed' && printf '%s' \"\$lf\" | grep -q 'HEAD:fix/small-fix'"
N="$WORK/wg-shared"; wg_project "$N"; NR="$WORK/wg-shared-remote.git"; rm -rf "$NR"; git init -q --bare "$NR"
(cd "$N" && git remote add origin "$NR" && git -c core.hooksPath=/dev/null push -q origin main develop 2>/dev/null && .agent/scripts/kit-task new "Shared" --size S >/dev/null \
  && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1 && echo x > a.js && .agent/scripts/kit-task checkpoint "a" >/dev/null 2>&1) || true
check "a shared install still pushes checkpoints (push_checkpoints: true)" "git ls-remote --heads \"\$NR\" | grep -q 'TASK-001'"
check "size S skips the plan approval, not the test plan: verify fails without docs/qa (review finding)" "grep -q 'missing docs/qa/TASK-001.md' \"\$WORK/wg-s-noplan.out\" && ! grep -q 'plan not approved' \"\$WORK/wg-s-noplan.out\""

# B2 / C — plan-check, plan-ok, the PreToolUse plan gate and its memory
P="$WORK/wg-plan"; wg_project "$P"
pc() { local rc=0; (cd "$P" && .agent/scripts/kit-task plan-check "$1" >"$WORK/wg-pc.out" 2>&1) || rc=$?; echo "$rc"; }
check "plan gate: code off a task branch → 'no task'; docs never gated" "[ \"\$(pc src/a.js)\" = 1 ] && grep -q 'no task' \"\$WORK/wg-pc.out\" && [ \"\$(pc docs/x.md)\" = 0 ] && [ \"\$(pc README.md)\" = 0 ]"
nt1="$(jq -cn '{tool_name:"Edit",session_id:"nt",tool_input:{file_path:"src/a.js",old_string:"a",new_string:"b"}}' | CLAUDE_PROJECT_DIR="$P" "$P/.agent/hooks/guard-files.sh" 2>/dev/null)"
mkdir -p "$P/src" && echo x > "$P/src/a.js"   # the edit happened (post-edit runs only then, on a file that exists)
jq -cn '{tool_name:"Edit",tool_input:{file_path:"src/a.js"}}' | CLAUDE_PROJECT_DIR="$P" "$P/.agent/hooks/post-edit.sh" >/dev/null 2>&1 || true
nt2="$(jq -cn '{tool_name:"Edit",session_id:"nt",tool_input:{file_path:"src/b.js",old_string:"a",new_string:"b"}}' | CLAUDE_PROJECT_DIR="$P" "$P/.agent/hooks/guard-files.sh" 2>/dev/null)"
check "off a task branch, one approved ask covers the next files of the session (review finding)" "printf '%s' \"\$nt1\" | grep -q 'no task' && [ -z \"\$nt2\" ]"
rm -rf "$P/.agent/local/plan-gate.state" "$P/src"   # kit-task start below needs a clean tree
(cd "$P" && .agent/scripts/kit-task new "Orders API" >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
PF="$(ls "$P"/.agent/tasks/TASK-001-*.md)"
check "kit-task new writes template 4 with size M and an empty plan_approved" "grep -qx 'template: 4' \"\$PF\" && grep -qx 'size: M' \"\$PF\" && grep -qx 'plan_approved:' \"\$PF\""
check "plan gate: an empty plan lists §1, §2, §3 sub-sections, ACs, test plan and the approval" "[ \"\$(pc src/a.js)\" = 1 ] && grep -q '§1 Understand' \"\$WORK/wg-pc.out\" && grep -q '8 checklist' \"\$WORK/wg-pc.out\" && grep -q 'Alternatives considered' \"\$WORK/wg-pc.out\" && grep -q 'none written' \"\$WORK/wg-pc.out\" && grep -q 'docs/qa/TASK-001.md' \"\$WORK/wg-pc.out\" && grep -q 'plan-ok TASK-001' \"\$WORK/wg-pc.out\""
check "plan gate: a test file may come before the test plan doc" "[ \"\$(pc tests/orders.test.js)\" = 1 ] && ! grep -q 'docs/qa' \"\$WORK/wg-pc.out\""
ok_rc=0; (cd "$P" && .agent/scripts/kit-task plan-ok >/dev/null 2>&1) || ok_rc=$?
check "plan-ok refuses an incomplete plan" "[ $ok_rc -ne 0 ] && grep -qx 'plan_approved:' \"\$PF\""
wg_fill "$PF"; perl -pi -e 's/^- \[ \] AC1 .*/- [ ] AC1 — ran OK locally, 23 rows\n- [ ] AC2 — Cho đơn mới Khi gọi GET Thì trả 200/' "$PF"
check "ACs must state behaviour: evidence fails, Vietnamese Cho/Khi/Thì passes" "[ \"\$(pc src/a.js)\" = 1 ] && grep -q 'not in When … Then … form: AC1\$' \"\$WORK/wg-pc.out\""
perl -pi -e 's/AC1 — ran OK locally, 23 rows/AC1 — Given an order When GET \/orders Then 200/' "$PF"; (cd "$P" && .agent/scripts/kit-new testplan TASK-001 >/dev/null 2>&1)
# what matters: the approval is the only plan problem left. Lines that are not plan problems (a tool's warning on stderr) do not
# count, and the output is shown when it holds anything else, so a CI-only failure says what it saw.
pc_rc="$(pc src/a.js)"; pc_other="$(grep -E '^(§|Acceptance|no test plan|no task|task file)' "$WORK/wg-pc.out" || true)"
[ "$(grep -c . "$WORK/wg-pc.out")" = 1 ] || sed 's/^/       plan-check: /' "$WORK/wg-pc.out"
check "plan-check / verify print no awk warnings (gawk: section regexes reach awk through ENVIRON, not -v)" "! grep -q 'awk: warning' \"\$WORK/wg-pc.out\" && ! (cd \"\$P\" && .agent/scripts/kit-task verify 2>&1) | grep -q 'awk: warning'"
check "a complete plan still waits for the human's plan-ok" "[ \"\$pc_rc\" = 1 ] && [ -z \"\$pc_other\" ] && grep -q 'plan not approved' \"\$WORK/wg-pc.out\""
gfp() { jq -cn --arg t "${3:-Edit}" --arg p "$1" --arg s "$2" '{tool_name:$t,session_id:$s,tool_input:{file_path:$p,old_string:"a",new_string:"b"}}' | CLAUDE_PROJECT_DIR="$P" "$P/.agent/hooks/guard-files.sh" 2>/dev/null; }
pep() { jq -cn --arg p "$1" '{tool_name:"Edit",tool_input:{file_path:$p}}' | CLAUDE_PROJECT_DIR="$P" "$P/.agent/hooks/post-edit.sh" >/dev/null 2>&1; }
mkdir -p "$P/src"; echo x > "$P/src/a.js"
g1="$(gfp src/a.js s1)"; g2="$(gfp src/a.js s1)"; pep src/a.js; g3="$(gfp src/a.js s1)"; g4="$(gfp src/a.js s2)"
check "plan gate hook asks before code while the plan is not approved" "printf '%s' \"\$g1\" | jq -e '.hookSpecificOutput.permissionDecision == \"ask\"' >/dev/null && printf '%s' \"\$g1\" | grep -q 'plan gate'"
check "a refused edit asks again; an edit that happened is remembered for that session only" "printf '%s' \"\$g2\" | grep -q '\"ask\"' && [ -z \"\$g3\" ] && printf '%s' \"\$g4\" | grep -q '\"ask\"'"
check "plan gate never asks for docs or notes" "[ -z \"\$(gfp docs/notes.md s1)\" ] && [ -z \"\$(gfp README.md s1)\" ]"
perl -pi -e 's/^plan_gate:.*/plan_gate: off/' "$P/.agent/project.yaml"; g5="$(gfp src/a.js s7)"; perl -pi -e 's/^plan_gate:.*/plan_gate: ask/' "$P/.agent/project.yaml"
check "plan_gate: off turns the hook off" "[ -z \"\$g5\" ]"
pa="$(jq -cn --arg p "$PF" '{tool_name:"Edit",session_id:"s1",tool_input:{file_path:$p,old_string:"plan_approved:\n",new_string:"plan_approved: agent 2026-12-08 10:00\n"}}' | CLAUDE_PROJECT_DIR="$P" "$P/.agent/hooks/guard-files.sh" 2>/dev/null)"
check "the agent writing plan_approved: asks the human" "printf '%s' \"\$pa\" | grep -q 'only a human approves the plan'"
gbp() { jq -cn --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}' | CLAUDE_PROJECT_DIR="$P" "$P/.agent/hooks/guard-bash.sh" 2>/dev/null; }
check "a checkpoint message that mentions plan-ok does not ask (review finding)" "[ -z \"\$(gbp '.agent/scripts/kit-task checkpoint \"document the plan-ok flow\"')\" ]"
check "kit-task plan-ok from the agent asks, however it is spelled; reading the script does not" "gbp '.agent/scripts/kit-task plan-ok TASK-001' | grep -q 'approving a task plan' && gbp \"bash ./.agent/scripts/kit-task 'plan-ok'\" | grep -q 'approving a task plan' && [ -z \"\$(gbp 'grep -n plan-ok .agent/scripts/kit-task')\" ] && gbp \"sed -i 's/^plan_approved:.*/plan_approved: me/' .agent/tasks/x.md\" | grep -q 'plan_approved'"
lw="$(jq -cn --arg p "$PF" '{tool_name:"Edit",session_id:"s1",tool_input:{file_path:$p,old_string:"size: M",new_string:"size: S"}}' | CLAUDE_PROJECT_DIR="$P" "$P/.agent/hooks/guard-files.sh" 2>/dev/null)"
lt="$(jq -cn --arg p "$PF" '{tool_name:"Edit",session_id:"s1",tool_input:{file_path:$p,old_string:"template: 4",new_string:"template: 2"}}' | CLAUDE_PROJECT_DIR="$P" "$P/.agent/hooks/guard-files.sh" 2>/dev/null)"
check "the agent lowering size: or template: of its task asks the human, from Edit or the shell (review finding)" "printf '%s' \"\$lw\" | grep -q 'drops gates' && printf '%s' \"\$lt\" | grep -q 'drops gates' && gbp \"sed -i 's/^size: M/size: S/' .agent/tasks/TASK-001-x.md\" | grep -q 'drops gates'"
(cd "$P" && .agent/scripts/kit-task plan-ok --by "Human H" >/dev/null 2>&1) || true
check "plan-ok records who and when; plan-check passes afterwards" "grep -qE '^plan_approved: Human H [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}\$' \"\$PF\" && [ \"\$(pc src/a.js)\" = 0 ] && grep -q 'Plan approved by Human H' \"\$PF\""
check "settings: plan-ok needs the human's OK, plan-check and size are allowed" "jq -e '.permissions.ask | index(\"Bash(.agent/scripts/kit-task plan-ok:*)\")' \"\$P/.claude/settings.json\" >/dev/null && jq -e '.permissions.allow | index(\"Bash(.agent/scripts/kit-task size)\")' \"\$P/.claude/settings.json\" >/dev/null"

# template 3 verify: approval, §3 sub-sections, order warnings; size S relaxes; size L does not start
vo="$(cd "$P" && sed -i.bak 's/^plan_approved:.*/plan_approved:/' "$PF" && rm -f "$PF.bak" && perl -0pi -e 's/(### Risks\n(?:<!--.*?-->\n)?)filled\n/$1/s' "$PF" && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "verify (template 3): fails without the plan approval and with an empty §3 sub-section" "printf '%s' \"\$vo\" | grep -q '3 plan not approved' && printf '%s' \"\$vo\" | grep -q '3 Solution: fill Risks'"
(cd "$P" && echo 'code' > src/b.js && git add -A && git -c core.hooksPath=/dev/null commit -qm "code first" --no-verify && mkdir -p tests && echo t > tests/b.test.js && git add -A && git -c core.hooksPath=/dev/null commit -qm "tests later" --no-verify)
vo="$(cd "$P" && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "verify warns when the tests came after the code" "printf '%s' \"\$vo\" | grep -q 'tests first: code came in'"
(cd "$P" && .agent/scripts/kit-task new "Huge thing" --size L >/dev/null 2>&1)
sl_rc=0; sl="$(cd "$P" && .agent/scripts/kit-task start TASK-002 2>&1)" || sl_rc=$?
check "kit-task start refuses a size-L task" "[ $sl_rc -ne 0 ] && printf '%s' \"\$sl\" | grep -q 'size L' && [ \"\$(git -C \"\$P\" branch --show-current)\" = feature/TASK-001-orders-api ]"
bad_size_rc=0; (cd "$P" && .agent/scripts/kit-task new "x" --size XL >/dev/null 2>&1) || bad_size_rc=$?
check "kit-task new rejects an unknown size" "[ $bad_size_rc -ne 0 ]"
LG="$WORK/wg-legacy"; wg_project "$LG"
lv="$(cd "$LG" && .agent/scripts/kit-task new "Old" >/dev/null && f="$(ls .agent/tasks/TASK-001-*.md)" && perl -pi -e 's/^template: [34]/template: 2/; s/^size: .*\n//; s/^plan_approved:.*\n//' "$f" \
  && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1 && perl -0pi -e 's/(## 3\. Solution\n(?:<!--.*?-->\n)?)/$1Old-style solution.\n/s' "$f" && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "a template-2 task in flight is not asked for plan-ok, §3 sub-sections or When/Then" "printf '%s' \"\$lv\" | grep -q '3 Solution filled' && ! printf '%s' \"\$lv\" | grep -qE 'plan not approved|When … Then'"

dv="$(cd "$LG" && .agent/scripts/kit-task new "Write the runbook" --type docs >/dev/null 2>&1 && f="$(ls .agent/tasks/TASK-002-*.md)" \
  && perl -0pi -e 's/(### Approach\n(?:<!--.*?-->\n)?)/$1Write it.\n/s' "$f" && { .agent/scripts/kit-task verify TASK-002 2>&1 || true; })"
check "a docs task of size M needs only §3 Approach, and no plan approval" "printf '%s' \"\$dv\" | grep -q '3 Solution filled (Approach' && ! printf '%s' \"\$dv\" | grep -q 'plan not approved'"

# B3 — the size gate in the Stop hook
Z="$WORK/wg-size"; wg_project "$Z"; pin_budgets "$Z"
(cd "$Z" && .agent/scripts/kit-task new "Sized" >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
sgz() { printf '{"stop_hook_active":false}' | CLAUDE_PROJECT_DIR="$Z" "$Z/.agent/hooks/stop-gate.sh" 2>/dev/null; }
mkdir -p "$Z/src"; seq 1 100 > "$Z/src/small.js"
check "size gate: under checkpoint_max_loc → the turn ends normally" "[ -z \"\$(sgz)\" ]"
seq 1 300 > "$Z/src/a.js"; seq 1 900 > "$Z/data.csv"; z1="$(sgz)"
check "size gate: past checkpoint_max_loc → checkpoint now (data/lock files not counted)" "printf '%s' \"\$z1\" | jq -e '.decision == \"block\"' >/dev/null && printf '%s' \"\$z1\" | grep -q '400 changed lines since the last restore point'"
(cd "$Z" && .agent/scripts/kit-task checkpoint "a" >/dev/null 2>&1); seq 1 30 > "$Z/src/b.js"
check "size gate: a checkpoint resets the count" "[ -z \"\$(sgz)\" ]"
seq 1 200 > "$Z/src/c.js"; z2="$(sgz)"; z3="$(sgz)"
check "size gate: past the size-M budget → stop adding scope, once per multiple of the budget" "printf '%s' \"\$z2\" | grep -q 'TASK-001 is past its size budget: 630 changed lines, size M allows 500' && [ -z \"\$z3\" ]"
seq 1 400 > "$Z/src/d.js"; (cd "$Z" && .agent/scripts/kit-task checkpoint "d" >/dev/null 2>&1); seq 1 10 > "$Z/src/e.js"; z4="$(sgz)"
check "size gate: … and again at twice the budget" "printf '%s' \"\$z4\" | grep -q '1040 changed lines'"
(cd "$Z" && .agent/scripts/kit-task checkpoint "e" >/dev/null 2>&1); seq 1 600 > "$Z/src/f.js"; (cd "$Z" && .agent/scripts/kit-task checkpoint "f" >/dev/null 2>&1); z5="$(sgz)"
check "size gate: the budget counts committed work — an agent that checkpoints before every stop is still stopped (review finding)" "[ -z \"\$(git -C \"\$Z\" status --porcelain -- src)\" ] && printf '%s' \"\$z5\" | grep -q '1640 changed lines'"
(cd "$Z" && .agent/scripts/kit-task rollback --to cp-1 >/dev/null 2>&1 && seq 1 5 > src/g.js); zr="$(cd "$Z" && .agent/scripts/kit-task size)"
check "size: after a rollback the count starts at the restore point still in HEAD's history (review finding)" "printf '%s' \"\$zr\" | grep -q '^since_cp=5 '"
rm -f "$Z/src/g.js"; (cd "$Z" && git reset -q --hard "$(git for-each-ref --sort=-creatordate --format='%(refname:short)' 'refs/heads/backup/' | head -n1)")
vz="$(cd "$Z" && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "verify warns the reviewer about a task past its size" "printf '%s' \"\$vz\" | grep -q 'size: 1640 changed lines, budget of size M is 500'"
# finding 5 — plan-ok from the main checkout approves the worktree's copy
WT="$WORK/wg-wt"; wg_project "$WT"; rm -rf "$WT-TASK-001"
(cd "$WT" && .agent/scripts/kit-task new "Parallel" >/dev/null && git add -A && git -c core.hooksPath=/dev/null commit -qm "plan" --no-verify && .agent/scripts/kit-task start TASK-001 --worktree >/dev/null 2>&1) || true
WF="$(ls "$WT-TASK-001"/.agent/tasks/TASK-001-*.md 2>/dev/null | head -n1)"
[ -z "$WF" ] || { wg_fill "$WF"; (cd "$WT-TASK-001" && .agent/scripts/kit-new testplan TASK-001 >/dev/null 2>&1); }
(cd "$WT" && .agent/scripts/kit-task plan-ok TASK-001 --by "Human W" >/dev/null 2>&1) || true
check "plan-ok TASK-NNN run from the main checkout approves the task in its worktree (review finding)" "[ -n \"\$WF\" ] && grep -q '^plan_approved: Human W' \"\$WF\" && ! grep -q '^plan_approved: Human W' \"\$WT\"/.agent/tasks/TASK-001-*.md"

# upgrade: the new keys reach an existing project.yaml
U="$WORK/wg-up"; wg_project "$U"
perl -ni -e 'print unless /^(plan_gate|require_plan_approval|checkpoint_max_loc|size_loc_s|size_loc_m|size_exclude_regex|size_test_pct|size_test_regex|ci_docs_only_regex|ci_docs_code_regex|parallel_test_jobs):/' "$U/.agent/project.yaml"
commit_all "$U"; "$KIT" upgrade "$U" >"$U.up.log" 2>&1 || true
check "kit upgrade adds the plan / size gate keys to an existing project.yaml" "grep -q '^plan_gate: ask' \"\$U/.agent/project.yaml\" && grep -q '^checkpoint_max_loc: 500' \"\$U/.agent/project.yaml\" && grep -q '^size_loc_m: 2000' \"\$U/.agent/project.yaml\" && grep -q '^size_test_pct: 50' \"\$U/.agent/project.yaml\""
check "kit upgrade adds ci_docs_only_regex empty, ci_docs_code_regex, and parallel_test_jobs: 1 (review finding)" "grep -q '^ci_docs_only_regex:' \"\$U/.agent/project.yaml\" && [ -z \"\$(yv \"\$U\" ci_docs_only_regex)\" ] && grep -q 'ci_docs_only_regex added empty' \"\$U.up.log\" && grep -q '^ci_docs_code_regex:' \"\$U/.agent/project.yaml\" && grep -q '^parallel_test_jobs: 1' \"\$U/.agent/project.yaml\""
fi

if in_shard 13; then
printf '\n== 0.25.1: plan approval from the chat, review fixes on the plan / size gates\n'
R1="$WORK/wr-size"; wg_project "$R1"; pin_budgets "$R1"
(cd "$R1" && .agent/scripts/kit-task new "Sized" >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
sgr() { printf '{"stop_hook_active":false}' | CLAUDE_PROJECT_DIR="$R1" "$R1/.agent/hooks/stop-gate.sh" 2>/dev/null; }
mkdir -p "$R1/src"; seq 1 300 > "$R1/src/a.js"; : > "$R1/src/zz_empty.js"; printf '\0\1\2' > "$R1/src/zz_bin.js"
rs_rc=0; rs="$(cd "$R1" && .agent/scripts/kit-task size 2>&1)" || rs_rc=$?
check "size: an empty or binary untracked file does not switch the size gate off (review finding)" "[ $rs_rc -eq 0 ] && printf '%s' \"\$rs\" | grep -q '^since_cp=300 ' && sgr | grep -q '300 changed lines since the last restore point'"
rm -f "$R1/src/zz_empty.js" "$R1/src/zz_bin.js"; (cd "$R1" && .agent/scripts/kit-task checkpoint "a" >/dev/null 2>&1)
(cd "$R1" && git checkout -q main && mkdir -p lib && seq 1 400 > lib/base.js && git add -A && git -c core.hooksPath=/dev/null commit -qm "feat: base work" --no-verify \
  && git checkout -q feature/TASK-001-sized && git -c core.hooksPath=/dev/null merge -q --no-edit main) >/dev/null 2>&1 || true
rm1="$(cd "$R1" && .agent/scripts/kit-task size)"; rcp="$(cd "$R1" && .agent/scripts/kit-task checkpoint "base merged" 2>&1)"; rm2="$(cd "$R1" && .agent/scripts/kit-task size)"
check "size: the base branch merged in is not counted as the task's lines (review finding)" "printf '%s' \"\$rm1\" | grep -q '^since_cp=300 cp_max=250 total=300 '"
check "checkpoint on a clean tree marks a HEAD no checkpoint holds yet, so the size gate can be cleared (review finding)" "printf '%s' \"\$rcp\" | grep -q 'restore point kit/TASK-001/cp-2' && printf '%s' \"\$rm2\" | grep -q '^since_cp=0 ' && (cd \"\$R1\" && .agent/scripts/kit-task checkpoint again 2>&1) | grep -q 'nothing to checkpoint'"

R2="$WORK/wr-gates"; wg_project "$R2"
(cd "$R2" && .agent/scripts/kit-task new "Orders" >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
RF="$(ls "$R2"/.agent/tasks/TASK-001-*.md)"; RFR="${RF#"$R2"/}"
gfr() { jq -cn --arg t "$1" --arg p "$2" --arg o "$3" --arg n "$4" '{tool_name:$t,session_id:"r",tool_input:{file_path:$p,old_string:$o,new_string:$n,content:$n}}' | CLAUDE_PROJECT_DIR="$R2" "$R2/.agent/hooks/guard-files.sh" 2>/dev/null; }
gbr() { jq -cn --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}' | CLAUDE_PROJECT_DIR="$R2" "$R2/.agent/hooks/guard-bash.sh" 2>/dev/null | grep -q '"permissionDecision":"ask"' && echo ask || echo pass; }
check "turning a feature task into a chore asks the human; feature → fix does not (review finding)" "gfr Edit \"\$RF\" 'type: feature' 'type: chore' | grep -q 'drops gates' && [ -z \"\$(gfr Edit \"\$RF\" 'type: feature' 'type: fix')\" ]"
check "a second task file for the same id asks; a new id does not (review finding)" "gfr Write \"\$R2/.agent/tasks/TASK-001-0.md\" '' 'template: 2' | grep -q 'second file for TASK-001' && [ -z \"\$(gfr Write \"\$R2/.agent/tasks/TASK-009-new.md\" '' 'x')\" ]"
check "shell: deleting template:, a relative path or a type change on the task file asks (review finding)" "[ \"\$(gbr \"sed -i '/^template:/d' \$RFR\")\" = ask ] && [ \"\$(gbr \"cd .agent/tasks && sed -i 's/^size: M/size: S/' \${RFR##*/}\")\" = ask ] && [ \"\$(gbr \"sed -i 's/^type: feature/type: chore/' \$RFR\")\" = ask ] && [ \"\$(gbr \"grep -n size: \$RFR\")\" = pass ]"
check "shell: plan-ok through a variable or a glob asks; echo / a commit message naming it do not (review finding)" "[ \"\$(gbr 'K=.agent/scripts/kit-task; \$K plan-ok TASK-001')\" = ask ] && [ \"\$(gbr '.agent/scripts/kit-tas? plan-ok')\" = ask ] && [ \"\$(gbr 'echo plan-ok')\" = pass ] && [ \"\$(gbr 'git commit -m \"docs: plan-ok flow\"')\" = pass ]"
check "shell: writing .agent/project.yaml asks (the gate switches live there); reading it does not (review finding)" "[ \"\$(gbr \"sed -i 's/^plan_gate: ask/plan_gate: off/' .agent/project.yaml\")\" = ask ] && [ \"\$(gbr 'cat .agent/project.yaml 2>/dev/null')\" = pass ]"

# ACs: any checklist bullet, bold / dashed ids, no id; verify's tick check reads the same bullets
wg_fill "$RF"; perl -0pi -e 's/- \[ \] AC1 — Given an order When GET \/orders Then 200\n/* [ ] **AC-1** — Given an order When GET \/orders Then 200\n1. [ ] Cho đơn mới Khi gọi GET Thì trả 200\n- [ ] ran OK locally\n/' "$RF"
(cd "$R2" && .agent/scripts/kit-task plan-check src/a.js > "$WORK/wr-ac.out" 2>&1) || true
check "ACs in other list styles are read; one without When/Then is named by its position (review finding)" "grep -q 'not in When … Then … form: #3\$' \"\$WORK/wr-ac.out\" && ! grep -q 'none written' \"\$WORK/wr-ac.out\""
perl -0pi -e 's/^\* \[ \]/* [x]/m; s/^1\. \[ \]/1. [x]/m; s/^- \[ \] ran OK locally\n//m' "$RF"
check "verify counts * [x] and 1. [x] as ticked ACs" "(cd \"\$R2\" && .agent/scripts/kit-task verify 2>&1) | grep -q 'all acceptance criteria ticked'"
R3="$WORK/wr-legacy"; wg_project "$R3"
(cd "$R3" && .agent/scripts/kit-task new "Old" >/dev/null && f="$(ls .agent/tasks/TASK-001-*.md)" && perl -pi -e 's/^template: [34]/template: 2/; s/^size: .*\n//; s/^plan_approved:.*\n//; s/^- \[ \] AC1 — Given … When … Then …/- [ ] the list shows 20 rows/' "$f" \
  && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1 && { .agent/scripts/kit-task plan-check src/a.js > "$WORK/wr-legacy.out" 2>&1 || true; })
check "a template-2 task in flight with ACs written without ids is not told it has none (review finding)" "[ -s \"\$WORK/wr-legacy.out\" ] && ! grep -q 'Acceptance criteria' \"\$WORK/wr-legacy.out\""

# NotebookEdit: the plan gate asks on notebook_path, and post-edit remembers the approval
mkdir -p "$R2/nb"; echo '{}' > "$R2/nb/a.ipynb"
nb1="$(jq -cn '{tool_name:"NotebookEdit",session_id:"nb",tool_input:{notebook_path:"nb/a.ipynb"}}' | CLAUDE_PROJECT_DIR="$R2" "$R2/.agent/hooks/guard-files.sh" 2>/dev/null)"
jq -cn '{tool_name:"NotebookEdit",tool_input:{notebook_path:"nb/a.ipynb"}}' | CLAUDE_PROJECT_DIR="$R2" "$R2/.agent/hooks/post-edit.sh" >/dev/null 2>&1 || true
nb2="$(jq -cn '{tool_name:"NotebookEdit",session_id:"nb",tool_input:{notebook_path:"nb/a.ipynb"}}' | CLAUDE_PROJECT_DIR="$R2" "$R2/.agent/hooks/guard-files.sh" 2>/dev/null)"
check "a notebook edit the human allowed is remembered like any other (review finding)" "printf '%s' \"\$nb1\" | grep -q 'plan gate' && [ -z \"\$nb2\" ] && jq -e '[.hooks.PostToolUse[] | select(.matcher == \"NotebookEdit\")] | length == 1' \"\$R2/.claude/settings.json\" >/dev/null"

# second review: sub-bullets, a non-canonical type, test-plan coverage for every AC style
perl -0pi -e 's/(\* \[x\] \*\*AC-1\*\*[^\n]*\n)/$1  - [ ] note under AC1\n  - [x] covers empty input\n/' "$RF"
check "a sub-bullet under an AC is part of it, not another AC (second review)" "(cd \"\$R2\" && .agent/scripts/kit-task verify 2>&1) | grep -q 'all acceptance criteria ticked' && ! (cd \"\$R2\" && .agent/scripts/kit-task plan-check src/a.js 2>&1) | grep -q 'When … Then … form'"
perl -pi -e 's/^type: .*/type: Feature  # renamed/' "$RF"
check "type: 'Feature  # note' is still a feature: the plan approval stays required (second review)" "(cd \"\$R2\" && .agent/scripts/kit-task plan-check src/a.js 2>&1) | grep -q 'plan not approved'"
(cd "$R2" && .agent/scripts/kit-new testplan TASK-001 >/dev/null 2>&1)
check "kit-new testplan makes a row for every AC style; verify checks each against it (second review)" "grep -q 'AC1 — Given an order' \"\$R2/docs/qa/TASK-001.md\" && grep -q '#2 — Cho đơn mới' \"\$R2/docs/qa/TASK-001.md\" && perl -ni -e 'print unless /AC1 — Given an order/' \"\$R2/docs/qa/TASK-001.md\" && (cd \"\$R2\" && .agent/scripts/kit-task verify 2>&1) | grep -q 'AC without test cases in docs/qa/TASK-001.md: AC1'"
check "shell: plan-ok inside backticks asks; a copy or checkout over the task file asks (second review)" "[ \"\$(gbr 'echo \`.agent/scripts/kit-task plan-ok TASK-001\`')\" = ask ] && [ \"\$(gbr \"cp /tmp/x.md \$RFR\")\" = ask ] && [ \"\$(gbr \"git checkout main -- \$RFR\")\" = ask ] && [ \"\$(gbr 'git checkout main -- .agent/project.yaml')\" = ask ]"
check "shell: code that mentions a task id and type:, or project.yaml read into another file, does not ask (second review)" "[ \"\$(gbr \"\$(printf 'cat > src/types.ts <<X\n// TASK-001-x.md\ntype A = { type: string }\nX')\")\" = pass ] && [ \"\$(gbr 'cat .agent/project.yaml > /tmp/x')\" = pass ] && [ \"\$(gbr \"echo '- note' >> \$RFR\")\" = pass ]"
# every one-line ask "…" in the hooks closes its string where the call ends: a stray " turns <name> into a redirect, and the hook
# then exits without asking (it happened: plan_approved: written by the agent went through)
aq="$(perl -ne 'next unless /\bask "/; my $r = substr($_, index($_, "ask \"") + 5); my ($i, $d) = (0, 0); my $ok = 0;
  while ($i < length $r) { my $ch = substr($r, $i, 1);
    if ($ch eq "\\") { $i += 2; next } if (substr($r, $i, 2) =~ /^\$[({]$/) { $d++; $i += 2; next } if ($ch =~ /^[)}]$/ && $d) { $d--; $i++; next }
    if ($ch eq "\"" && !$d) { my $rest = substr($r, $i + 1); $ok = ($rest =~ /^\s*(?:;;|;|\)|&&|\|\||fi\b|$)/) ? 1 : 2; last } $i++ }
  print "$ARGV:$.: $_" if $ok == 2; } continue { close ARGV if eof' "$ROOT"/core/.agent/hooks/*.sh)"
[ -z "$aq" ] || printf '%s\n' "$aq" | sed 's/^/       /'
check "hooks: every one-line ask \"…\" message closes its quotes where the call ends (second review)" "[ -z \"\$aq\" ]"

# A — the human approves in the chat; the agent runs plan-ok, the permission prompt is the approval (works from a phone)
check "playbook: ask 'Approve this plan?', then run plan-ok --by on their yes — not 'run it yourself' in a terminal" "grep -q 'Approve this plan?' \"\$R2/.agent/skills/kit-task/SKILL.md\" && grep -q 'Allow is the' \"\$R2/.agent/skills/kit-task/SKILL.md\" && ! grep -qF 'TASK-NNN\` themselves' \"\$R2/.agent/skills/kit-task/SKILL.md\" && grep -q 'Approve this plan?' \"\$R2/AGENTS.md\" && grep -q -- '--by' \"\$WORK/wr-ac.out\""
fi

if in_shard 14; then
printf '\n== 0.26: budgets from project.yaml, a fairer line count, checkpoint subjects, heredoc bodies are data\n'
# A real full-stack slice (DB + API + UI + tests) ran 1,500–2,000 lines; at 500 the agent split tasks it had to merge back
S="$WORK/w26-size"; wg_project "$S"
check "defaults: size M 2000, S 300, checkpoint every 500, tests count 50%" "[ \"\$(yv \"\$S\" size_loc_m)\" = 2000 ] && [ \"\$(yv \"\$S\" size_loc_s)\" = 300 ] && [ \"\$(yv \"\$S\" checkpoint_max_loc)\" = 500 ] && [ \"\$(yv \"\$S\" size_test_pct)\" = 50 ]"
check "playbooks name the budget keys, not numbers; kit-plan prefers fewer, fuller tasks" "! grep -qE '150–350|150-350|budget 500|Budget 500|> 350' \"\$S/AGENTS.md\" \"\$S/.agent/skills/kit-plan/SKILL.md\" \"\$S/.agent/skills/kit-task/SKILL.md\" \"\$S/.agent/rules/core/workflow.md\" \"\$S/.agent/tasks/_TEMPLATE.md\" && grep -q 'Prefer fewer, fuller tasks' \"\$S/.agent/skills/kit-plan/SKILL.md\""
git -C "$S" checkout -q "$(yv "$S" develop_branch)"   # kit-task start branches from develop_branch
perl -pi -e 's/^size_loc_m:.*/size_loc_m: 1234/' "$S/.agent/project.yaml"
mkdir -p "$S/src"; seq 1 100 > "$S/src/m.js"; commit_all "$S"
check "kit-context prints the project's own budgets" "(cd \"\$S\" && .agent/scripts/kit-context --brief) | grep -q 'M ≤ 1234'"
(cd "$S" && .agent/scripts/kit-task new "Count" >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
seq 101 200 > "$S/src/m.js"                                            # 100 lines rewritten: 100 changes, not 200
mkdir -p "$S/tests" "$S/src/gen"; seq 1 200 > "$S/tests/m.test.js"     # a test file: 50% → 100
seq 1 300 > "$S/src/gen/api.ts"; printf 'src/gen/** linguist-generated\n' > "$S/.gitattributes"   # generated: 0
ss="$(cd "$S" && .agent/scripts/kit-task size)"
check "size: a rewritten line is one change, tests count size_test_pct, linguist-generated files are not counted" "printf '%s' \"\$ss\" | grep -q '^since_cp=200 .* total=200 '"

# the agent wrote "feat(x): …" as the message: the nested prefix pushed subjects past 100 chars and the commit-msg hook refused
long="feat(api): $(printf 'thêm %.0s' $(seq 1 40))đăng nhập"
(cd "$S" && .agent/scripts/kit-task checkpoint "$long" >/dev/null 2>&1) || true
cps="$(git -C "$S" log -1 --format=%s)"; cpb="$(git -C "$S" log -1 --format=%b)"
check "checkpoint: a long message with its own type(scope) prefix still commits — subject cut, whole message in the body" "printf '%s' \"\$cps\" | grep -q '^chore(TASK-001): checkpoint 1 - thêm' && [ \"\$(printf '%s' \"\$cps\" | LC_ALL=C wc -c | tr -d ' ')\" -le 100 ] && ! printf '%s' \"\$cps\" | grep -qF 'feat(api)' && printf '%s' \"\$cpb\" | grep -q 'đăng nhập'"
seq 1 5 > "$S/src/n.js"; (cd "$S" && .agent/scripts/kit-task checkpoint "chore(TASK-001): checkpoint 7 - docs(TASK-001): record review" >/dev/null 2>&1) || true
check "checkpoint: a nested 'chore(TASK): checkpoint N - docs(x):' prefix is dropped" "[ \"\$(git -C \"\$S\" log -1 --format=%s)\" = 'chore(TASK-001): checkpoint 2 - record review' ]"

perl -pi -e 's/^size_loc_m:.*/size_loc_m: 50/' "$S/.agent/project.yaml"; seq 1 80 > "$S/src/o.js"
so="$(printf '{"stop_hook_active":false}' | CLAUDE_PROJECT_DIR="$S" "$S/.agent/hooks/stop-gate.sh" 2>/dev/null)"
check "stop gate past the budget: ask the user, never split the task on your own" "printf '%s' \"\$so\" | grep -q 'ASK the user' && ! printf '%s' \"\$so\" | grep -q 'put the rest into new tasks'"

# heredoc bodies: prose written to a doc (cat > f, a python script editing a doc) named sudo / .env / kit-adr and was blocked
gbx() { local rc=0 out; out="$(jq -cn --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}' | CLAUDE_PROJECT_DIR="$S" "$S/.agent/hooks/guard-bash.sh" 2>&1)" || rc=$?
  if [ $rc -eq 2 ]; then echo deny; elif printf '%s' "$out" | grep -q '"permissionDecision":"ask"'; then echo ask; else echo pass; fi; }
h_doc="$(printf "cat > docs/setup.md <<'EOF'\nInstall with sudo apt install jq; keep secrets in .env, then kit-adr accept 0003\nEOF")"
h_py="$(printf "python3 - <<'EOF'\np='docs/a.md'; s=open(p).read().replace('x', 'đặt biến trong .env, không dùng sudo; \`.env\`')\nopen(p,'w').write(s)\nEOF")"
h_py_env="$(printf "python3 - <<'EOF'\nprint(open('.env').read())\nEOF")"
h_py_sudo="$(printf "python3 - <<'EOF'\nimport subprocess; subprocess.run(['sudo', 'ls'])\nEOF")"
h_sh_file="$(printf "cat > /tmp/x.sh <<'EOF'\nsudo ls\nEOF\nbash /tmp/x.sh")"
h_bash="$(printf "bash <<'EOF'\nsudo ls\nEOF")"
h_adr_py="$(printf "python3 - <<'EOF'\nimport subprocess; subprocess.run(['.agent/scripts/kit-adr', 'accept', '3'])\nEOF")"
check "guard: heredoc prose written to a file or by a python script is data — sudo, .env, kit-adr in it pass" "[ \"\$(gbx \"\$h_doc\")\" = pass ] && [ \"\$(gbx \"\$h_py\")\" = pass ]"
h_py_sys="$(printf "python3 - <<'EOF'\nimport os; os.system(\"cat /app/.env\")\nEOF")"
h_py_chain="$(printf "python3 - <<'EOF'\nimport os; os.system('ls && sudo rm x')\nEOF")"
check "guard: a python body that opens .env or runs sudo is still blocked" "[ \"\$(gbx \"\$h_py_env\")\" = deny ] && [ \"\$(gbx \"\$h_py_sudo\")\" = deny ] && [ \"\$(gbx \"\$h_py_sys\")\" = deny ] && [ \"\$(gbx \"\$h_py_chain\")\" = deny ]"
check "guard: a heredoc that a shell runs stays a command; plain sudo / cat .env still blocked" "[ \"\$(gbx \"\$h_sh_file\")\" = deny ] && [ \"\$(gbx \"\$h_bash\")\" = deny ] && [ \"\$(gbx 'sudo ls')\" = deny ] && [ \"\$(gbx 'cat .env')\" = deny ]"
check "guard: kit-adr listed or read is no decision; accept from the shell or from a script still asks" "[ \"\$(gbx '.agent/scripts/kit-adr 2>&1 | head -8')\" = pass ] && [ \"\$(gbx 'sed -n 1,15p .agent/scripts/kit-adr')\" = pass ] && [ \"\$(gbx '.agent/scripts/kit-adr accept 0003')\" = ask ] && [ \"\$(gbx \"\$h_adr_py\")\" = ask ]"
# review findings: only the narrow shape is relaxed — everything else is checked as a whole, as before 0.26
h_run_py="$(printf "cat > /tmp/x.py <<'EOF'\nprint(open('.env').read())\nEOF\npython3 /tmp/x.py")"
h_run_abs="$(printf "cat > /tmp/x <<'EOF'\nsudo ls\nEOF\nchmod +x /tmp/x; /tmp/x")"
h_quoted="$(printf 'echo "use <<EOF for heredocs"\nsudo ls\ncat .env')"
h_unquoted="$(printf 'cat > out.txt <<EOF\n$(sudo ls)\nEOF')"
h_make="$(printf "make -f - <<'EOF'\nall:\n\tsudo ls\nEOF")"
h_py_pipe="$(printf "python3 - <<'EOF'\nimport os; os.system(\"cat .env | head\")\nEOF")"
check "guard: writing a script and running it, a quoted <<, an unquoted delimiter, another consumer stay strict (review)" "[ \"\$(gbx \"\$h_run_py\")\" = deny ] && [ \"\$(gbx \"\$h_run_abs\")\" = deny ] && [ \"\$(gbx \"\$h_quoted\")\" = deny ] && [ \"\$(gbx \"\$h_unquoted\")\" = deny ] && [ \"\$(gbx \"\$h_make\")\" = deny ] && [ \"\$(gbx \"\$h_py_pipe\")\" = deny ]"
check "guard: awk is no 'reader' — awk running kit-adr through system() asks (review)" "[ \"\$(gbx \"awk -v a=accept 'BEGIN{c=\\\".agent/scripts/kit-adr \\\" a \\\" 0003\\\"; system(c)}'\")\" = ask ]"
mkdir -p "$S/gen"; seq 1 50 > "$S/gen/đăng-nhập.ts"; printf 'gen/** linguist-generated\n' >> "$S/.gitattributes"
sa="$(cd "$S" && .agent/scripts/kit-task size)"; sb="$(cd "$S" && rm -rf gen && .agent/scripts/kit-task size)"
check "size: a generated file with a non-ASCII name is not counted either (review)" "[ \"\$(printf '%s' \"\$sa\" | sed 's/.*total=\([0-9]*\).*/\1/')\" = \"\$(printf '%s' \"\$sb\" | sed 's/.*total=\([0-9]*\).*/\1/')\" ]"
fi

if in_shard 15; then
printf '\n== 0.27 living docs: Docs impact table, lessons from review findings, module docs, missing daily reports\n'
D="$WORK/di"; wg_project "$D"
(cd "$D" && .agent/scripts/kit-task new "Orders list" --size M >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
DF="$(ls "$D"/.agent/tasks/TASK-001-*.md)"; wg_fill "$DF"
perl -pi -e 's/^- \[ \] AC1/- [x] AC1/' "$DF"
(cd "$D" && .agent/scripts/kit-new testplan TASK-001 >/dev/null 2>&1)
perl -pi -e 's/\| unit \| \| \| \| \| todo \|/| unit | | | tests\/orders.test.js | pass |/' "$D/docs/qa/TASK-001.md"
mkdir -p "$D/src" "$D/tests"; echo 'export const list = 1;' > "$D/src/orders.js"; echo 't' > "$D/tests/orders.test.js"
(cd "$D" && git add -A && git -c core.hooksPath=/dev/null commit -qm "feat: orders" --no-verify && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 1 fixed — by reviewer" >/dev/null 2>&1)
dv() { (cd "$D" && { .agent/scripts/kit-task verify 2>&1 || true; }); }
v1="$(dv)"
check "template 4: an untouched Docs impact table fails, row by row, and the table skeleton is no Result" "printf '%s' \"\$v1\" | grep -q '7 Docs impact rows left empty: Module doc, Data model' && printf '%s' \"\$v1\" | grep -q '7 Result is empty'"
check "template 4: a review MAJOR without a LESSONS.md change fails" "printf '%s' \"\$v1\" | grep -q 'lessons: a review found MAJOR 1'"
perl -0pi -e 's/(## 7\. Result\n(?:<!--.*?-->\n)?)/$1Orders list endpoint; unit test.\n/s' "$DF"
perl -0pi -e 's/^\| Module doc (.*?)\| \|$/| Module doc $1| `docs\/modules\/orders.md` |/m; s/^\| Data model (.*?)\| \|$/| Data model $1| n\/a |/m;
  s/^\| API contract \| \|$/| API contract | `docs\/STYLEGUIDE.md` read\/write rules |/m; s/^\| Security (.*?)\| \|$/| Security $1| updated it |/m;
  s/^\| (Glossary|Architecture|ADR)(.*?)\| \|$/| $1$2| n\/a — no new term, module or choice |/mg; s/^\| Lessons (.*?)\| \|$/| Lessons $1| `.agent\/memory\/LESSONS.md` |/m' "$DF"
v2="$(dv)"
check "Docs impact: n/a needs a reason; a row must name a file; a named file must change in this branch; prose 'read/write' is no path" "printf '%s' \"\$v2\" | grep -q \"'n/a' without a reason: Data model\" && printf '%s' \"\$v2\" | grep -q 'name no file: Security' && printf '%s' \"\$v2\" | grep -q 'did not change — Module doc: docs/modules/orders.md' && printf '%s' \"\$v2\" | grep -q 'API contract: docs/STYLEGUIDE.md' && ! printf '%s' \"\$v2\" | grep -q 'read/write'"
mdo2_rc=0; (cd "$D" && .agent/scripts/kit-new module-doc orders >/dev/null 2>&1 && { .agent/scripts/kit-new module-doc orders >/dev/null 2>&1 || exit 7; }) || mdo2_rc=$?
check "kit-new module-doc writes docs/modules/<name>.md from the template, indexes it once, never overwrites" "[ -f \"\$D/docs/modules/orders.md\" ] && grep -q '^# Module orders' \"\$D/docs/modules/orders.md\" && [ \"\$(grep -c '(orders.md)' \"\$D/docs/modules/README.md\")\" = 1 ] && [ $mdo2_rc -eq 7 ]"
perl -0pi -e 's/^\| Data model (.*?)\| n\/a \|$/| Data model $1| n\/a — no schema change |/m; s/^\| API contract \| .*$/| API contract | n\/a — no endpoint |/m; s/^\| Security (.*?)\| updated it \|$/| Security $1| n\/a — no personal data |/m' "$DF"
echo '- 2026-12-10 [api] lost update → lock the row' >> "$D/.agent/memory/LESSONS.md"
v3="$(dv)"
check "Docs impact filled truthfully + a lesson for the MAJOR: the docs gates pass" "printf '%s' \"\$v3\" | grep -q '7 Docs impact: every area updated' && printf '%s' \"\$v3\" | grep -q 'lessons: the review found MAJOR 1' && printf '%s' \"\$v3\" | grep -q '7 Result filled' && printf '%s' \"\$v3\" | grep -q 'living docs updated with the code'"
# a template-3 task in flight keeps its gates
(cd "$D" && git add -A && git -c core.hooksPath=/dev/null commit -qm docs --no-verify && .agent/scripts/kit-task new "Older" --size S >/dev/null 2>&1)
OF="$(ls "$D"/.agent/tasks/TASK-002-*.md)"; perl -pi -e 's/^template: 4/template: 3/' "$OF"
ov="$(cd "$D" && { .agent/scripts/kit-task verify TASK-002 2>&1 || true; })"
check "a template-3 task gets no Docs impact or lessons gate" "! printf '%s' \"\$ov\" | grep -qE 'Docs impact|lessons:'"
# size S: a blank table is skipped, a half-filled one is checked
(cd "$D" && .agent/scripts/kit-task new "Tiny fix" --type fix --size S >/dev/null 2>&1)
SF="$(ls "$D"/.agent/tasks/TASK-003-*.md)"; perl -0pi -e 's/(## 7\. Result\n(?:<!--.*?-->\n)?)/$1Typo fixed.\n/s' "$SF"
sv1="$(cd "$D" && { .agent/scripts/kit-task verify TASK-003 2>&1 || true; })"
perl -0pi -e 's/^\| ADR \| \|$/| ADR | n\/a |/m' "$SF"
sv2="$(cd "$D" && { .agent/scripts/kit-task verify TASK-003 2>&1 || true; })"
check "size S: a blank Docs impact table is skipped; once a row is filled the table is checked" "printf '%s' \"\$sv1\" | grep -q 'Docs impact skipped (size S' && ! printf '%s' \"\$sv1\" | grep -q 'rows left empty' && printf '%s' \"\$sv2\" | grep -q 'rows left empty: Module doc' && printf '%s' \"\$sv2\" | grep -q \"'n/a' without a reason: ADR\""
# kit-daily --missing writes the report of every day with commits and no report, and only those
DD="$WORK/di-daily"; wg_project "$DD"
d2="$(date -d '-2 days' +%Y-%m-%d 2>/dev/null || date -v-2d +%Y-%m-%d)"; d1="$(date -d '-1 days' +%Y-%m-%d 2>/dev/null || date -v-1d +%Y-%m-%d)"
(cd "$DD" && echo a > a.txt && git add -A && GIT_AUTHOR_DATE="$d2 10:00:00" GIT_COMMITTER_DATE="$d2 10:00:00" git -c core.hooksPath=/dev/null commit -qm "a" --no-verify)
mo="$(cd "$DD" && .agent/scripts/kit-daily --missing 3 2>&1)"
check "kit-daily --missing writes a day with commits, skips a day without" "[ -f \"\$DD/docs/daily/\${d2:0:7}/\$d2.md\" ] && [ ! -f \"\$DD/docs/daily/\${d1:0:7}/\$d1.md\" ] && printf '%s' \"\$mo\" | grep -q 'had commits and no report'"
mo2="$(cd "$DD" && .agent/scripts/kit-daily --missing 3 2>&1)"
check "kit-daily --missing leaves existing reports alone" "! printf '%s' \"\$mo2\" | grep -q 'had commits' && [ \"\$(grep -c \"(\${d2:0:7}/\$d2.md)\" \"\$DD/docs/daily/README.md\")\" = 1 ]"

printf '\n== 0.27.1 review fixes: whole backticked paths, missing areas, fenced headings, --local lessons row, daily, module-doc names\n'
# a whole backticked path with accents or spaces is one path; a fenced "## Example" in §7 is no section boundary
mkdir -p "$D/docs/modules"; echo '# t' > "$D/docs/modules/tài-khoản.md"; echo '# g' > "$D/docs/My Guide.md"
perl -CSD -Mutf8 -0pi -e 's/^\| Module doc (.*?)\| `docs\/modules\/orders.md` \|$/| Module doc $1| `docs\/modules\/tài-khoản.md`, `docs\/My Guide.md` |/m' "$DF"
perl -0pi -e 's/(## 7\. Result\n(?:<!--.*?-->\n)?)/$1```md\n## Example\n### Docs impact\n| Area | x |\n```\n/s' "$DF"
v4="$(dv)"
check "Docs impact: a whole backticked path (accents, spaces) is matched as one path; a fenced heading is no section" "printf '%s' \"\$v4\" | grep -q '7 Docs impact: every area updated' && printf '%s' \"\$v4\" | grep -q '7 Result filled' && ! printf '%s' \"\$v4\" | grep -q 'did not change'"
# a table cut down to some rows names the areas that went missing
cp "$DF" "$WORK/di-task.bak"; perl -0pi -e 's/^\| (Glossary|Data model)[^\n]*\n//mg' "$DF"
v5="$(dv)"; cp "$WORK/di-task.bak" "$DF"
check "Docs impact: an area deleted from the table is reported missing" "printf '%s' \"\$v5\" | grep -q 'areas missing from the table: Data model, Glossary'"
# --local install: a Lessons row naming .agent/… is handled, not "names no file"
cp "$D/.agent/kit.lock" "$WORK/di-lock.bak"; echo 'local_only: true' >> "$D/.agent/kit.lock"
perl -0pi -e 's/^\| Lessons (.*?)\| `\.agent\/memory\/LESSONS\.md` \|$/| Lessons $1| .agent\/memory\/LESSONS.md |/m' "$DF"
v6="$(dv)"; cp "$WORK/di-lock.bak" "$D/.agent/kit.lock"
check "--local install: a Lessons row naming .agent/memory/LESSONS.md is handled (no 'name no file')" "! printf '%s' \"\$v6\" | grep -q 'name no file' && printf '%s' \"\$v6\" | grep -q '7 Docs impact: every area updated'"
# kit-new module-doc: "readme" is not the index; a title with ": " and quotes stays valid YAML
(cd "$D" && .agent/scripts/kit-new module-doc readme >/dev/null 2>&1 && .agent/scripts/kit-new module-doc 'Orders: "B"' >/dev/null 2>&1) || true
check "kit-new module-doc: 'readme' gets readme-module.md and the index stays an index" "[ -f \"\$D/docs/modules/readme-module.md\" ] && grep -q '(readme-module.md)' \"\$D/docs/modules/README.md\" && ! grep -q '^title:' \"\$D/docs/modules/README.md\""
check "kit-new module-doc: the front matter title is a quoted, escaped YAML string" "grep -qxF 'title: \"Module Orders: \\\"B\\\"\"' \"\$D/docs/modules/orders-b.md\""
# kit-daily --missing: a leading zero is decimal; a day with only a stash is no day with commits
mo3_rc=0; mo3="$(cd "$DD" && .agent/scripts/kit-daily --missing 08 2>&1)" || mo3_rc=$?
check "kit-daily --missing 08 reads the day count as decimal" "[ $mo3_rc -eq 0 ] && printf '%s' \"\$mo3\" | grep -q 'in the last 8 day'"
DS="$WORK/di-stash"; wg_project "$DS"; d3="$(date -d '-3 days' +%Y-%m-%d 2>/dev/null || date -v-3d +%Y-%m-%d)"
(cd "$DS" && tf="$(git ls-files | grep -m1 "\.md$")" && echo x >> "$tf" && GIT_AUTHOR_DATE="$d3 10:00:00" GIT_COMMITTER_DATE="$d3 10:00:00" git stash -q)
mo4="$(cd "$DS" && .agent/scripts/kit-daily --missing 5 2>&1)"
check "kit-daily --missing: a day with only a stash gets no report" "[ -n \"\$(git -C \"\$DS\" stash list)\" ] && [ ! -f \"\$DS/docs/daily/\${d3:0:7}/\$d3.md\" ]"
fi

if in_shard 16; then
printf '\n== kit-task start --worktree: an uncommitted task file does not stay behind in the main checkout (0.28)\n'
WU="$WORK/wt-untracked"; wg_project "$WU"; rm -rf "$WU-TASK-001"
(cd "$WU" && git checkout -q develop 2>/dev/null; .agent/scripts/kit-task new "Leftover" >/dev/null 2>&1 && .agent/scripts/kit-task start TASK-001 --worktree >/dev/null 2>&1) || true
check "start --worktree moves an uncommitted task file to the task branch, none left in the main checkout" "ls \"\$WU-TASK-001\"/.agent/tasks/TASK-001-*.md >/dev/null 2>&1 && ! ls \"\$WU\"/.agent/tasks/TASK-001-*.md >/dev/null 2>&1 && git -C \"\$WU-TASK-001\" log -1 --format=%s | grep -q 'start task (worktree)'"
WC="$WORK/wt-committed"; wg_project "$WC"; rm -rf "$WC-TASK-001"
(cd "$WC" && git checkout -q develop 2>/dev/null; .agent/scripts/kit-task new "Planned" >/dev/null 2>&1) || true
commit_all "$WC" >/dev/null 2>&1 || true
(cd "$WC" && .agent/scripts/kit-task start TASK-001 --worktree >/dev/null 2>&1) || true
check "start --worktree keeps a task file that is committed on the base" "ls \"\$WC\"/.agent/tasks/TASK-001-*.md >/dev/null 2>&1 && [ -d \"\$WC-TASK-001\" ]"
printf '\n== kit-task start: a refusal over untracked files says how to get past it\n'
WX="$WORK/wt-xlsx"; wg_project "$WX"
(cd "$WX" && git checkout -q develop 2>/dev/null; .agent/scripts/kit-task new "Report" >/dev/null 2>&1; : > T1.xlsx)
out="$(cd "$WX" && .agent/scripts/kit-task start TASK-001 2>&1 || true)"
check "the refusal names .git/info/exclude and --worktree" "printf '%s' \"\$out\" | grep -q 'T1.xlsx' && printf '%s' \"\$out\" | grep -q '.git/info/exclude, or start with --worktree'"

printf '\n== 0.28 performance: local docs-only skip, no double prepush on checkpoint/finish, parallel_test_jobs across worktrees\n'
DOR="$WORK/local-do-remote.git"; rm -rf "$DOR"; git init -q --bare "$DOR"
DO="$WORK/local-do"; wg_project "$DO"
perl -pi -e 's/^develop_branch:.*/develop_branch: develop/; s/^cmd_lint:.*/cmd_lint: echo L >> .run-log/; s/^cmd_test:.*/cmd_test: echo T >> .run-log/' "$DO/.agent/project.yaml"
commit_all "$DO" >/dev/null 2>&1 || true
(cd "$DO" && git remote add origin "$DOR" && git -c core.hooksPath=/dev/null push -q origin main develop 2>/dev/null \
  && git checkout -q -b docs/plan-x && mkdir -p docs && echo "plan" > docs/plan.md && git add -A docs/plan.md && git commit -qm "docs: plan")
do_out="$(cd "$DO" && rm -f .run-log && .agent/scripts/kit-run check 2>&1)"
check "local docs-only: kit-run check skips lint/test and runs specs/trace/secrets" "printf '%s' \"\$do_out\" | grep -q 'docs-only branch' && [ ! -f \"\$DO/.run-log\" ]"
(cd "$DO" && mkdir -p src && echo x > src/a.js)
(cd "$DO" && rm -f .run-log && .agent/scripts/kit-run check >/dev/null 2>&1) || true
check "local docs-only: an untracked code file triggers full check" "grep -qx 'T' \"\$DO/.run-log\""
rm -rf "$DO/src" "$DO/.run-log"
do_push="$(cd "$DO" && git push origin docs/plan-x 2>&1)"
check "local docs-only: manual git push skips code pre-push checks" "printf '%s' \"\$do_push\" | grep -q 'skipping code pre-push checks' && [ ! -f \"\$DO/.run-log\" ]"
(cd "$DO" && git checkout -q develop && git checkout -q -b feature/TASK-009-code && mkdir -p src && echo x > src/b.js && git add -A src && git commit -qm "feat(TASK-009): code")
code_sha="$(git -C "$DO" rev-parse HEAD)"
(cd "$DO" && git checkout -q docs/plan-x && rm -f .run-log && git push origin "$code_sha:refs/heads/feature/TASK-009-code" >/dev/null 2>&1)
check "pre-push: pushing a non-HEAD code SHA while on a docs branch still runs prepush_checks" "grep -qx 'T' \"\$DO/.run-log\""
prot_rc=0; (cd "$DO" && git push origin docs/plan-x:develop >/dev/null 2>&1) || prot_rc=$?
check "pre-push: protected branch push is still blocked on docs-only branch" "[ $prot_rc -ne 0 ]"

# checkpoint & finish do not re-run prepush_checks on a commit just checked
DFR="$WORK/dup-finish-remote.git"; rm -rf "$DFR"; git init -q --bare "$DFR"
DFW="$WORK/dup-finish"; wg_project "$DFW"
perl -pi -e 's/^develop_branch:.*/develop_branch: develop/; s/^cmd_lint:.*/cmd_lint: echo L >> .run-log/; s/^cmd_test:.*/cmd_test: echo T >> .run-log/; s/^push_checkpoints:.*/push_checkpoints: true/' "$DFW/.agent/project.yaml"
commit_all "$DFW" >/dev/null 2>&1 || true
(cd "$DFW" && git remote add origin "$DFR" && git -c core.hooksPath=/dev/null push -q origin main develop 2>/dev/null \
  && .agent/scripts/kit-task new "Dup check" --type fix --size S >/dev/null \
  && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1 && mkdir -p src tests && echo x > src/a.js && echo t > tests/a.test.js \
  && .agent/scripts/kit-task checkpoint "wip" >/dev/null 2>&1)
check "checkpoint: remote backup push does not run prepush_checks" "[ ! -f \"\$DFW/.run-log\" ]"
(cd "$DFW" && f="$(ls .agent/tasks/TASK-001-*.md)" && wg_fill "$f" S && perl -0pi -e 's/- \[ \] AC1/- [x] AC1/; s/(## 7\. Result\n(?:<!--.*?-->\n)?)/$1Fixed.\n/s' "$f" \
  && .agent/scripts/kit-new testplan TASK-001 >/dev/null 2>&1 && perl -pi -e 's/\| \| todo \|\s*$/| tests\/a.test.js | automated |/' docs/qa/TASK-001.md \
  && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 · MINOR 0 — by code-reviewer" >/dev/null \
  && .agent/scripts/kit-task checkpoint "ready" >/dev/null 2>&1 \
  && rm -f .run-log && .agent/scripts/kit-task finish >/dev/null 2>&1)
check "finish: runs kit-run check once and does not re-run prepush_checks on push" "[ \"\$(grep -cx 'T' \"\$DFW/.run-log\" 2>/dev/null || echo 0)\" = 1 ]"
tg_out="$(cd "$DFW" && KIT_CI_EVENT=pr KIT_CI_HEAD="$(git rev-parse --abbrev-ref HEAD)" KIT_CI_BASE=develop .agent/scripts/kit-ci task-gates 2>&1)"
check "kit-ci task-gates: PR introducing a new task file not on base branch does not exit 128 under pipefail" "printf '%s' \"\$tg_out\" | grep -q 'gates OK'"

# parallel_test_jobs: 1 serializes heavy steps across worktrees and reclaims dead PID slots
PW="$WORK/pw-repo"; wg_project "$PW"; PW_WT="$WORK/pw-repo-wt"; rm -rf "$PW_WT"
PW_LOG="$WORK/pw-order.log"; : > "$PW_LOG"
perl -pi -e "s|^cmd_test:.*|cmd_test: sh -c 'echo START >> \"$PW_LOG\"; sleep 2; echo END >> \"$PW_LOG\"'|" "$PW/.agent/project.yaml"
printf 'parallel_test_jobs: 1\n' >> "$PW/.agent/project.yaml"
commit_all "$PW" >/dev/null 2>&1 || true
(cd "$PW" && git worktree add -q -b feature/TASK-001-wt "$PW_WT" develop)
(cd "$PW" && .agent/scripts/kit-run test >"$WORK/pw1.out" 2>&1) &
p1=$!
for _ in $(seq 1 50); do [ -f "$PW/.git/kit-run-slots/slot-1/owner" ] && break; sleep 0.2; done
(cd "$PW_WT" && .agent/scripts/kit-run test >"$WORK/pw2.out" 2>&1) &
p2=$!
wait "$p1"; rc1=$?; wait "$p2"; rc2=$?
pw_seq="$(tr '\n' ',' < "$PW_LOG")"
check "parallel_test_jobs=1 serializes heavy steps across worktrees" "[ $rc1 -eq 0 ] && [ $rc2 -eq 0 ] && [ \"\$pw_seq\" = 'START,END,START,END,' ] && grep -q 'waiting for parallel worktree slot' \"\$WORK/pw2.out\""
(: ) & dead_pid=$!; wait "$dead_pid" || true
mkdir -p "$PW/.git/kit-run-slots/slot-1" && printf '%s\tdead:test\n' "$dead_pid" > "$PW/.git/kit-run-slots/slot-1/owner"
(cd "$PW" && .agent/scripts/kit-run test >"$WORK/pw3.out" 2>&1)
check "parallel_test_jobs reclaims stale dead-PID slot and cleans up" "! grep -q 'waiting for parallel worktree slot' \"\$WORK/pw3.out\" && [ ! -d \"\$PW/.git/kit-run-slots/slot-1\" ]"
: > "$PW_LOG"
(cd "$PW" && CI=true .agent/scripts/kit-run test >"$WORK/pw4a.out" 2>&1) & c1=$!
(cd "$PW_WT" && CI=true .agent/scripts/kit-run test >"$WORK/pw4b.out" 2>&1) & c2=$!
wait "$c1"; wait "$c2"
pw_ci="$(tr '\n' ',' < "$PW_LOG")"
check "CI=true bypasses parallel_test_jobs slot lock" "[ \"\$pw_ci\" = 'START,START,END,END,' ]"

# sync_done in worktree start & finish: archives review tasks merged into origin/develop even when local develop is behind
SDR="$WORK/sd-remote.git"; rm -rf "$SDR"; git init -q --bare "$SDR"
SDW="$WORK/sd-repo"; wg_project "$SDW"; rm -rf "$WORK/sd-repo-TASK-002" "$WORK/sd-repo-TASK-003" "$WORK/sd-merger"
perl -pi -e 's/^develop_branch:.*/develop_branch: develop/' "$SDW/.agent/project.yaml"
commit_all "$SDW" >/dev/null 2>&1 || true
(cd "$SDW" && git remote add origin "$SDR" && git -c core.hooksPath=/dev/null push -q origin main develop 2>/dev/null \
  && .agent/scripts/kit-task new "Merged upstream" --type fix --size S >/dev/null \
  && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1 && mkdir -p src tests && echo a > src/a.js && echo ta > tests/a.test.js \
  && .agent/scripts/kit-task checkpoint "t1 wip" >/dev/null 2>&1 \
  && f="$(ls .agent/tasks/TASK-001-*.md)" && wg_fill "$f" S && perl -0pi -e 's/- \[ \] AC1/- [x] AC1/; s/(## 7\. Result\n(?:<!--.*?-->\n)?)/$1Done.\n/s' "$f" \
  && .agent/scripts/kit-new testplan TASK-001 >/dev/null 2>&1 && perl -pi -e 's/\| \| todo \|\s*$/| tests\/a.test.js | automated |/' docs/qa/TASK-001.md \
  && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 · MINOR 0 — by code-reviewer" >/dev/null \
  && .agent/scripts/kit-task checkpoint "t1 ready" >/dev/null 2>&1 && .agent/scripts/kit-task finish >/dev/null 2>&1 \
  && git checkout -q develop && .agent/scripts/kit-task new "Parallel work" --type fix --size S >/dev/null \
  && .agent/scripts/kit-task start TASK-002 --worktree >/dev/null 2>&1)
git clone -q "$SDR" "$WORK/sd-merger"
(cd "$WORK/sd-merger" && git checkout -q develop && git merge -q --no-ff origin/fix/TASK-001-merged-upstream -m "Merge PR #1: TASK-001" && git push -q origin develop)
(cd "$WORK/sd-repo-TASK-002" && git fetch -q origin develop && GIT_EDITOR=true git merge -q origin/develop --no-edit \
  && mkdir -p src tests && echo b > src/b.js && echo tb > tests/b.test.js \
  && .agent/scripts/kit-task checkpoint "t2 wip" >/dev/null 2>&1 \
  && f="$(ls .agent/tasks/TASK-002-*.md)" && wg_fill "$f" S && perl -0pi -e 's/- \[ \] AC1/- [x] AC1/; s/(## 7\. Result\n(?:<!--.*?-->\n)?)/$1Done.\n/s' "$f" \
  && .agent/scripts/kit-new testplan TASK-002 >/dev/null 2>&1 && perl -pi -e 's/\| \| todo \|\s*$/| tests\/b.test.js | automated |/' docs/qa/TASK-002.md \
  && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 · MINOR 0 — by code-reviewer" >/dev/null \
  && .agent/scripts/kit-task checkpoint "t2 ready" >/dev/null 2>&1 && .agent/scripts/kit-task finish >/dev/null 2>&1)
sd_m="$(date +%Y-%m)"
sd_arch="$(ls "$WORK/sd-repo-TASK-002/.agent/tasks/archive/$sd_m"/TASK-001-*.md 2>/dev/null | head -n1 || true)"
sd_gates="$(cd "$WORK/sd-repo-TASK-002" && KIT_CI_EVENT=pr KIT_CI_HEAD="$(git rev-parse --abbrev-ref HEAD)" KIT_CI_BASE=develop .agent/scripts/kit-ci task-gates 2>&1)"
check "finish: archives review task merged in origin/develop when local develop is behind" "[ -f \"\$sd_arch\" ] && grep -q '^status: done' \"\$sd_arch\" && [ ! -e \"\$WORK/sd-repo-TASK-002/.agent/tasks/TASK-001-merged-upstream.md\" ] && printf '%s' \"\$sd_gates\" | grep -q 'gates OK'"
(cd "$SDW" && .agent/scripts/kit-task new "Fresh wt" --type fix --size S >/dev/null && .agent/scripts/kit-task start TASK-003 --worktree >/dev/null 2>&1)
sd_wt_arch="$(ls "$WORK/sd-repo-TASK-003/.agent/tasks/archive/$sd_m"/TASK-001-*.md 2>/dev/null | head -n1 || true)"
check "start --worktree: archives review task merged in origin/develop inside worktree initial commit" "[ -f \"\$sd_wt_arch\" ] && grep -q '^status: done' \"\$sd_wt_arch\" && [ ! -e \"\$WORK/sd-repo-TASK-003/.agent/tasks/TASK-001-merged-upstream.md\" ]"
fi

if [ "$SHARD_TOTAL" -gt 0 ]; then
  printf '%d\n' "$fail" > "$WORK/.fail"
  exit $((fail > 0 ? 1 : 0))
fi
printf '\n%d failure(s) — workdir %s\n' "$fail" "$WORK"
[ $fail -eq 0 ]
