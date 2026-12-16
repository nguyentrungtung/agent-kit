#!/usr/bin/env bash
# Shared helpers for agent-kit scripts. Source it; do not execute.
set -euo pipefail

KIT_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
KIT_DIR="$KIT_ROOT/.agent"
KIT_CFG="$KIT_DIR/project.yaml"
KIT_TASKS="$KIT_DIR/tasks"

c_red=$'\033[31m'; c_grn=$'\033[32m'; c_yel=$'\033[33m'; c_dim=$'\033[2m'; c_off=$'\033[0m'
[ -t 1 ] || { c_red=; c_grn=; c_yel=; c_dim=; c_off=; }

info() { printf '%s[kit]%s %s\n' "$c_grn" "$c_off" "$*"; }
warn() { printf '%s[kit]%s %s\n' "$c_yel" "$c_off" "$*" >&2; }
# A git hook sets KIT_AUDIT_GATE=<hook name>: its refusals are then recorded in the audit trail (gate_blocked).
die()  {
  printf '%s[kit] ERROR:%s %s\n' "$c_red" "$c_off" "$*" >&2
  [ -z "${KIT_AUDIT_GATE:-}" ] || { audit_event gate_blocked gate="$KIT_AUDIT_GATE" reason="$*"; KIT_AUDIT_LOGGED=1; }
  exit 1
}
_kit_lib_audit="$(dirname "${BASH_SOURCE[0]}")/lib-audit.sh"
if [ -f "$_kit_lib_audit" ]; then source "$_kit_lib_audit"; else audit_event() { :; }; fi
audit_gate() { # audit_gate <git hook name> — record this hook's refusals (die, or any other non-zero exit) as gate_blocked
  KIT_AUDIT_GATE="$1"
  trap '_kit_rc=$?; [ "$_kit_rc" -eq 0 ] || [ -n "${KIT_AUDIT_LOGGED:-}" ] || audit_event gate_blocked gate="$KIT_AUDIT_GATE" reason="exit $_kit_rc - see the hook output"' EXIT
}

# cfg <key> [default] — read a flat "key: value" line from project.yaml
cfg() {
  local key="$1" def="${2:-}" val=""
  if [ -f "$KIT_CFG" ]; then
    # value after "key:", minus an inline " # comment", trimmed
    val="$(sed -n "s/^${key}:[[:space:]]*//p" "$KIT_CFG" | head -n1 | sed -E 's/(^|[[:space:]]+)#.*$//; s/[[:space:]]+$//')"
  fi
  printf '%s' "${val:-$def}"
}

main_branch()    { cfg main_branch main; }
develop_branch() { cfg develop_branch develop; }
staging_branch() { cfg staging_branch ""; }   # optional long-lived pre-production branch; empty = release/* is what staging runs
protected_branches() { printf '%s %s %s %s\n' "$(main_branch)" "$(develop_branch)" "$(staging_branch)" "$(cfg protected_extra 'master release/* hotfix/*')"; }

# ---- gitflow (community git-flow + Conventional Branch): one definition for hooks, CI and kit-task
#   main/master  production only — receives release/* and hotfix/* (tagged vX.Y.Z)      → PRODUCTION
#   develop      integration — every feature/bugfix/… merges here, deployed for UAT      → DEV / UAT
#   staging      optional; else release/* is the release candidate                      → STAGING
#   feature/ feat/ bugfix/ fix/ refactor/ chore/ docs/ test/ ci/ perf/ build/ style/ revert/  from develop → develop
#   release/vX.Y.Z  from develop → main (+ back-merge to develop) · hotfix/…  from main → main (+ back-merge to develop) · support/…  old majors
branch_types() { cfg branch_types 'feature feat bugfix fix hotfix release support refactor chore docs test ci perf build style revert'; }
# branches created by tools (dependency bots, GitHub's revert button, merge queues) follow their own naming: never checked
branch_exempt() { printf '%s' "$1" | grep -Eq "$(cfg branch_exempt_regex '^(dependabot/|renovate/|snyk-|revert-[0-9]+-|gh-readonly-queue/)')"; }
gitflow_mode() { cfg gitflow_enforce block; }   # block = CI fails · warn = CI only warns (kit upgrade writes warn for projects from < 0.14)
branch_name_problem() { # branch_name_problem <branch> — prints why the name breaks the convention (nothing = fine)
  local b="$1" t rest max ver='v?[0-9]+([.][0-9]+){1,2}'
  case " $(main_branch) $(develop_branch) $(staging_branch) main master develop " in *" $b "*) return 0 ;; esac
  if branch_exempt "$b"; then return 0; fi
  t="${b%%/*}"; rest="${b#*/}"
  if [ "$t" = "$b" ] || [ -z "$rest" ]; then echo "no '<type>/' prefix — use <type>/TASK-NNN-<short-description>, type one of: $(branch_types)"; return 0; fi
  case " $(branch_types) " in *" $t "*) ;; *) echo "type '$t' is not one of: $(branch_types)"; return 0 ;; esac
  max="$(cfg branch_max_len 60)"
  if [ "${#b}" -gt "$max" ]; then echo "longer than $max characters"; return 0; fi
  # description: lowercase kebab-case, led by the kit task id (TASK-NNN) on code branches, may end in a version (back-merge-v1.2.0);
  # release/hotfix/support may be just a version (release/v1.5.0)
  case "$t" in release|hotfix|support) if printf '%s' "$rest" | grep -Eq "^${ver}(-[a-z0-9.]+)?\$"; then return 0; fi ;; esac
  printf '%s' "$rest" | grep -Eq "^([A-Z][A-Z0-9]*-[0-9]+(-[a-z0-9]+)*|[a-z0-9]+(-[a-z0-9]+)*)(-${ver})?\$" \
    || echo "after '$t/' use TASK-NNN-<lowercase-kebab-case> (a-z 0-9 -); release/hotfix may be a version (v1.4.0)"
  return 0
}
merge_target_problem() { # merge_target_problem <source branch> <target branch> — prints why gitflow forbids that merge (nothing = fine)
  local h="$1" b="$2" mb db sb
  mb="$(main_branch)"; db="$(develop_branch)"; sb="$(staging_branch)"
  [ "$mb" != "$db" ] || return 0   # trunk-based: everything goes to main
  if branch_exempt "$h"; then return 0; fi
  if [ "$b" = "$mb" ] || [ "$b" = master ]; then
    case "$h" in release/*|hotfix/*) return 0 ;; esac
    if [ -n "$sb" ] && [ "$h" = "$sb" ]; then return 0; fi
    if [ "$h" = "$db" ]; then echo "$db does not go straight to $b — cut a release from it (kit-release prepare → release/vX.Y.Z), test it on staging, then PR the release into $b"; return 0; fi
    echo "only release/* or hotfix/*$( [ -n "$sb" ] && echo " (or $sb)") merge into $b (go-live) — open '$h' into $db"; return 0
  fi
  if [ -n "$sb" ] && [ "$b" = "$sb" ]; then
    case "$h" in "$db"|release/*|hotfix/*) return 0 ;; esac
    echo "only $db, release/* or hotfix/* go to $sb — open '$h' into $db"
  fi
  return 0
}

is_protected() { # is_protected <branch>
  local b="$1" p list
  list="$(protected_branches)"
  set -f   # release/* must stay a pattern, not be expanded against folders of the repo
  for p in $list; do
    # shellcheck disable=SC2053
    if [[ "$b" == $p ]]; then set +f; return 0; fi
  done
  set +f
  return 1
}

git_provider() { # github | gitlab | none — project.yaml git_provider, else guessed (kit init writes it explicitly; self-hosted: set it)
  local p; p="$(cfg git_provider)"
  if [ -z "$p" ]; then   # same rules as `kit init` (detect_provider): remote host, then the CI files the repo already has
    case "$(git remote get-url "${KIT_REMOTE:-origin}" 2>/dev/null || true)" in
      *github*) p=github ;; *gitlab*) p=gitlab ;;
      *) if [ -f "$KIT_ROOT/.gitlab-ci.yml" ] || [ -d "$KIT_ROOT/.gitlab" ]; then p=gitlab; else p=github; fi ;;
    esac
  fi
  printf '%s' "$p"
}

# kit init --local: the kit stays on this machine (.git/info/exclude). The team's remote must not see its footprint either —
# no pushed TASK-NNN branches, no checkpoint commits sent, no PR opened by the kit; the human pushes under the team's names.
local_only() { [ "$(sed -n 's/^local_only:[[:space:]]*//p' "$KIT_DIR/kit.lock" 2>/dev/null | head -n1 | tr -d ' \r')" = true ]; }

current_branch() { git rev-parse --abbrev-ref HEAD 2>/dev/null || echo ""; }

# Task id from branch name, e.g. feature/TASK-012-login -> TASK-012
task_from_branch() { current_branch | grep -oE 'TASK-[0-9]+' | head -n1 || true; }

task_file() { # task_file TASK-012 → active file, else archived one (.agent/tasks/archive/YYYY-MM/)
  local f; f="$(ls "$KIT_TASKS"/"$1"-*.md "$KIT_TASKS"/"$1".md 2>/dev/null | head -n1 || true)"
  [ -n "$f" ] || f="$(ls "$KIT_TASKS"/archive/*/"$1"-*.md 2>/dev/null | head -n1 || true)"
  printf '%s' "$f"
}

fm_get() { sed -n "s/^$2:[[:space:]]*//p" "$1" | head -n1; }   # fm_get <file> <key>
task_type() { # task_type <task file> → the type, as the gates read it: no "# comment", no quotes, lower case ("Feature " = feature)
  fm_get "$1" type | sed -E 's/[[:space:]]+#.*$//; s/^["'"'"']//; s/["'"'"'][[:space:]]*$//; s/[[:space:]]+$//' | tr -d '\r' | tr '[:upper:]' '[:lower:]'
}
ac_items() { # ac_items <task file> → "<id>\t<x|o>\t<text>" per acceptance criterion: a checklist item ("- [ ]", "* [x]", "1. [ ]")
  # at the list's own indentation — a sub-bullet under an AC is part of it, not another AC. id: AC<n> ("**AC-1**" too), else #<n>
  perl -0ne 's/<!--.*?-->//gs; my ($s) = /^## Acceptance criteria[^\n]*\n(.*?)(?=^## |\z)/ms or exit 0; my @it;
    for (split /\n/, $s) { push @it, [length $1, (lc $2 eq "x" ? "x" : "o"), $3] if /^([ \t]*)(?:[-*+]|\d+[.)])[ \t]+\[(.)\][ \t]*(.*?)\r?$/ }
    @it or exit 0; my ($min) = sort { $a <=> $b } map { $_->[0] } @it; my $n = 0;
    for my $i (@it) { next if $i->[0] > $min; $n++; my $t = $i->[2]; my $id = "#$n";
      if ($t =~ s/^\**[ \t]*AC[-_ ]?([0-9]+)\b[ \t]*\**//i) { $id = "AC$1"; $t =~ s/^[ \t]*(?:\x{2014}|\xe2\x80\x94|\xe2\x80\x93|-|:)?[ \t]*// }
      print "$id\t$i->[1]\t$t\n" }' "$1"
}
# stdin: an ADR → its status, lowercase, without YAML quotes or a trailing comment (`status: "Accepted" # x` → accepted)
adr_status_norm() { sed -n 's/^status:[[:space:]]*//p' | head -n1 | tr -d "\r\"'" | awk '{print tolower($1)}'; }
adr_status() { adr_status_norm < "$1"; }   # adr_status <file>
fm_set() { # fm_set <file> <key> <value>  (only inside the front matter)
  local f="$1" k="$2" v="$3"
  awk -v k="$k" -v v="$v" 'BEGIN{n=0;done=0}
    /^---[[:space:]]*$/ && n<2 {n++; if(n==2 && !done){print k": "v; done=1}; print; next}
    n==1 && !done && $0 ~ "^"k":" {print k": "v; done=1; next}
    {print}' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}

today() { date +%Y-%m-%d; }
now()   { date '+%Y-%m-%d %H:%M'; }

# ---- task views across branches (board, gh sync) ----
fmv() { printf '%s\n' "$1" | sed -n "s/^$2:[[:space:]]*//p" | head -n1; }   # fmv "<content>" <key>
task_branch() { # task_branch TASK-012 → local task branch name (not backup/*), else remote one
  local b
  b="$(git for-each-ref --format='%(refname:short)' "refs/heads/*/$1-*" 2>/dev/null | grep -v '^backup/' | head -n1 || true)"
  [ -n "$b" ] || b="$(git for-each-ref --format='%(refname:short)' "refs/remotes/*/*/$1-*" 2>/dev/null | grep -v '/backup/' | head -n1 || true)"
  printf '%s' "$b"
}
task_names_all() { # repo-relative paths of every task: working tree (active + archive), then ones only on branches
  local seen=" " p b n
  for p in $( (ls "$KIT_TASKS" 2>/dev/null | grep -E '^TASK-[0-9]+.*\.md$' | sed 's#^#.agent/tasks/#'
               ls "$KIT_TASKS"/archive/*/ 2>/dev/null >/dev/null && find "$KIT_TASKS/archive" -name 'TASK-*.md' | sed "s#^$KIT_ROOT/##") || true); do
    n="$(basename "$p")"; case "$seen" in *" $n "*) continue ;; esac; seen="$seen$n "; echo "$p"
  done
  for b in $(git for-each-ref --format='%(refname:short)' refs/heads 2>/dev/null | grep -v '^backup/'); do
    for p in $(git ls-tree --name-only "$b" .agent/tasks/ 2>/dev/null | grep -E '/TASK-[0-9]+[^/]*\.md$' || true); do
      n="$(basename "$p")"; case "$seen" in *" $n "*) continue ;; esac; seen="$seen$n "; echo "$p"
    done
  done
}
task_view() { # task_view <repo-relative task path> → freshest content: its branch tip, else working tree, else develop/main
  local rel="$1" name id br b; name="$(basename "$rel")"; id="$(printf '%s' "$name" | grep -oE '^TASK-[0-9]+')"
  case "$rel" in */archive/*) cat "$KIT_ROOT/$rel" 2>/dev/null; return 0 ;; esac   # archived = final
  br="$(task_branch "$id")"
  if [ -n "$br" ] && git cat-file -e "$br:$rel" 2>/dev/null; then git show "$br:$rel"; return; fi
  [ -f "$KIT_ROOT/$rel" ] && { cat "$KIT_ROOT/$rel"; return; }
  for b in "$(develop_branch)" "$(main_branch)"; do git cat-file -e "$b:$rel" 2>/dev/null && { git show "$b:$rel"; return; }; done
  return 0
}
branch_merged() { # branch_merged <branch> → tip contained in develop or main
  local tip; tip="$(git rev-parse -q --verify "$1" 2>/dev/null || true)"; [ -n "$tip" ] || return 1
  git merge-base --is-ancestor "$tip" "$(develop_branch)" 2>/dev/null || git merge-base --is-ancestor "$tip" "$(main_branch)" 2>/dev/null
}
task_effective_status() { # task_effective_status "<content>" → status, review+merged → done
  local st br; st="$(fmv "$1" status)"; br="$(fmv "$1" branch)"
  if [ "$st" = review ] && [ -n "$br" ] && branch_merged "$br"; then st=done; fi
  printf '%s' "${st:-todo}"
}
# GitHub issue link: front matter `issue:` or the mapping file .agent/tasks/.issues (TASK-NNN=<n>, written by sync-gh;
# kept outside task files so task branches never conflict with it)
ISSUE_MAP="$KIT_TASKS/.issues"
issue_of() { # issue_of <TASK-ID> [<task-content>]
  local n=""; [ -n "${2:-}" ] && n="$(fmv "$2" issue)"
  [ -n "$n" ] || n="$(sed -n "s/^$1=//p" "$ISSUE_MAP" 2>/dev/null | tail -n1)"
  [ -n "$n" ] || n="$(git show "$(develop_branch):.agent/tasks/.issues" 2>/dev/null | sed -n "s/^$1=//p" | tail -n1 || true)"
  printf '%s' "$n"
}
issue_set() { # issue_set <TASK-ID> <n>
  touch "$ISSUE_MAP"; grep -v "^$1=" "$ISSUE_MAP" > "$ISSUE_MAP.tmp" || true
  echo "$1=$2" >> "$ISSUE_MAP.tmp"; sort -o "$ISSUE_MAP" "$ISSUE_MAP.tmp"; rm -f "$ISSUE_MAP.tmp"
}

# ascii_slug "<text>" [maxlen] → lowercase kebab-case ASCII; strips Vietnamese/Latin diacritics (đ → d)
ascii_slug() {
  perl -CSA -MUnicode::Normalize -e '
    my $s = NFD($ARGV[0]); $s =~ s/\pM//g; $s =~ tr/\x{111}\x{110}/dD/; $s = lc $s;
    $s =~ s/[^a-z0-9]+/-/g; $s =~ s/^-+|-+$//g; print $s' -- "$1" | cut -c1-"${2:-50}" | sed -E 's/-+$//'
}

# norm_tags_re "<raw tags>" → POSIX ERE alternation (e.g. 'auth|api') safe for grep -iE; empty if none
norm_tags_re() {
  printf '%s' "${1:-}" | tr -d '\r\t[]"'\'' ' | tr ',' '|' | sed -E 's/\|+/|/g; s/^\|//; s/\|$//; s/[.^$*+?()\\{}]/\\&/g'
}

# docs_only_paths — read repo-relative paths on stdin; return 0 iff non-empty and every path matches
# ci_docs_only_regex without matching ci_docs_code_regex. Empty ci_docs_only_regex = feature off (returns 1).
docs_only_paths() {
  local re ex f saw=0
  re="$(cfg ci_docs_only_regex '')"; ex="$(cfg ci_docs_code_regex '^docs/api/')"
  [ -n "$re" ] || return 1
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    saw=1
    if ! [[ $f =~ $re ]] || { [ -n "$ex" ] && [[ $f =~ $ex ]]; }; then
      return 1
    fi
  done
  [ $saw -eq 1 ]
}

# local_branch_is_docs_only — return 0 iff current non-protected branch has ≥ 1 changed/untracked path
# relative to its target branch and every one of them passes docs_only_paths (renames keep old path too).
local_branch_is_docs_only() {
  local re br base rem bref d1 d2 d3 d4 files
  re="$(cfg ci_docs_only_regex '')"; [ -n "$re" ] || return 1
  br="$(current_branch)"
  [ -n "$br" ] && [ "$br" != HEAD ] || return 1
  is_protected "$br" && return 1
  case "$br" in hotfix/*) base="$(main_branch)" ;; *) base="$(develop_branch)" ;; esac
  rem="${KIT_REMOTE:-origin}"
  bref=""
  if git rev-parse -q --verify "refs/remotes/$rem/$base" >/dev/null 2>&1 \
     && git merge-base "refs/remotes/$rem/$base" HEAD >/dev/null 2>&1; then
    bref="refs/remotes/$rem/$base"
  elif git rev-parse -q --verify "refs/heads/$base" >/dev/null 2>&1 \
     && git merge-base "refs/heads/$base" HEAD >/dev/null 2>&1; then
    bref="refs/heads/$base"
  else
    return 1
  fi
  d1="$(git -c core.quotePath=false diff --name-only --no-renames "$bref...HEAD" 2>/dev/null)" || return 1
  d2="$(git -c core.quotePath=false diff --name-only --no-renames HEAD 2>/dev/null)" || return 1
  d3="$(git -c core.quotePath=false diff --cached --name-only --no-renames 2>/dev/null)" || return 1
  d4="$(git -c core.quotePath=false ls-files --others --exclude-standard 2>/dev/null)" || return 1
  files="$(printf '%s\n%s\n%s\n%s\n' "$d1" "$d2" "$d3" "$d4" | awk 'NF' | sort -u)"
  [ -n "$files" ] || return 1
  printf '%s\n' "$files" | docs_only_paths
}
