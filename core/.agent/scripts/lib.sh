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
branch_exempt() { printf '%s' "$1" | grep -Eq "$(cfg branch_exempt_regex '^(dependabot/|renovate/|snyk-|revert-[0-9a-f]+(-|$)|gh-readonly-queue/)')"; }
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
commit_merges_task() { # commit_merges_task <sha> <id> [branch] [tip] [since] — verify a candidate squash commit actually contains the task's merge evidence
  local sha="$1" id="$2" br="${3:-}" tip="${4:-}" since="${5:-}"
  local changed tf="" blob st bbr tip_files f has_non_task=0 overlap=0
  changed="$(git -c core.quotePath=false diff-tree --no-commit-id --name-only -r -m --first-parent --root "$sha" 2>/dev/null || true)"
  [ -n "$changed" ] || return 1
  tf="$(printf '%s\n' "$changed" | grep -E "^\.agent/tasks/(archive/[^/]+/)?${id}(-[^/]+)?\.md$" | head -n1 || true)"
  [ -n "$tf" ] || return 1
  blob="$(git show "$sha:$tf" 2>/dev/null || true)"
  [ -n "$blob" ] || return 1
  st="$(fmv "$blob" status | tr -d '\r' | sed -E 's/[[:space:]]+$//')"
  case "$st" in review|done) ;; *) return 1 ;; esac
  if [ -n "$br" ]; then
    bbr="$(fmv "$blob" branch | tr -d '\r' | sed -E 's/[[:space:]]+$//')"
    [ -z "$bbr" ] || [ "$bbr" = "$br" ] || return 1
  fi
  if [ -n "$tip" ] && [ -n "$since" ]; then
    tip_files="$(git -c core.quotePath=false diff --name-only "$since" "$tip" 2>/dev/null || true)"
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      case "$f" in .agent/tasks/*) continue ;; esac
      has_non_task=1
      if printf '%s\n' "$changed" | grep -qxF -- "$f"; then
        overlap=1; break
      fi
    done <<< "$tip_files"
    [ "$has_non_task" -eq 0 ] || [ "$overlap" -eq 1 ] || return 1
  fi
  return 0
}
branch_merged() { # branch_merged <branch> [task-id] → merged into develop/main (local or remote), tagged kit/<id>/merged, or verified squash-merge commit for TASK-NNN
  local br="${1:-}" id="${2:-}" rem dev mn tip="" t targets=() tref since sha subj
  [ -n "$id" ] || id="$(printf '%s' "$br" | grep -oE 'TASK-[0-9]+' | head -n1 || true)"
  rem="${KIT_REMOTE:-origin}"; dev="$(develop_branch)"; mn="$(main_branch)"
  if [ -n "$id" ] && git rev-parse -q --verify "refs/tags/kit/$id/merged^{commit}" >/dev/null 2>&1; then
    return 0
  fi
  for t in "refs/heads/$dev" "refs/heads/$mn" "refs/remotes/$rem/$dev" "refs/remotes/$rem/$mn"; do
    git rev-parse -q --verify "${t}^{commit}" >/dev/null 2>&1 && targets+=("$t")
  done
  [ ${#targets[@]} -gt 0 ] || return 1
  if [ -n "$br" ]; then
    tip="$(git rev-parse -q --verify "refs/heads/$br^{commit}" 2>/dev/null \
      || git rev-parse -q --verify "refs/remotes/$rem/$br^{commit}" 2>/dev/null \
      || git rev-parse -q --verify "$br^{commit}" 2>/dev/null || true)"
    if [ -n "$tip" ]; then
      for tref in "${targets[@]}"; do
        git merge-base --is-ancestor "$tip" "$tref" 2>/dev/null && return 0
      done
    fi
  fi
  if [ -n "$id" ]; then
    local base_tag=""
    base_tag="$(git rev-parse -q --verify "refs/tags/kit/$id/base^{commit}" 2>/dev/null || true)"
    for tref in "${targets[@]}"; do
      since=""
      if [ -n "$tip" ]; then
        since="$(git merge-base "$tip" "$tref" 2>/dev/null || true)"
      elif [ -n "$base_tag" ] && git merge-base --is-ancestor "$base_tag" "$tref" 2>/dev/null; then
        since="$base_tag"
      fi
      while IFS="$(printf '\t')" read -r sha subj; do
        [ -n "$sha" ] && [ -n "$subj" ] || continue
        case "$subj" in Revert\ *|revert\ *) continue ;; esac
        if printf '%s' "$subj" | grep -Eq "(^|[^A-Za-z0-9])${id}([^0-9]|$)"; then
          commit_merges_task "$sha" "$id" "$br" "$tip" "$since" && return 0
        fi
      done < <(git log --first-parent --fixed-strings --grep="$id" --format='%H	%s' "${since:+$since..}$tref" 2>/dev/null || true)
    done
  fi
  return 1
}
task_effective_status() { # task_effective_status "<content>" → status, review+merged → done
  local st br id; st="$(fmv "$1" status)"; br="$(fmv "$1" branch)"; id="$(fmv "$1" id)"
  if [ "$st" = review ] && { [ -n "$br" ] || [ -n "$id" ]; } && branch_merged "$br" "$id"; then st=done; fi
  printf '%s' "${st:-todo}"
}

# kit_tasks_meta_tsv [--active-only] [--no-dirty] — 1-pass Perl collector over all tasks (working tree, archive, branches).
# Outputs 16 tab-separated fields per task:
#   id status priority type title branch worktree issue goal_ref depends_on started done checkpoints dirty file tags
kit_tasks_meta_tsv() {
  local active_only=0 no_dirty=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --active-only) active_only=1 ;;
      --no-dirty) no_dirty=1 ;;
    esac
    shift
  done
  KIT_META_ROOT="$KIT_ROOT" KIT_META_TASKS="$KIT_TASKS" \
  KIT_META_DEV="$(develop_branch)" KIT_META_MAIN="$(main_branch)" \
  KIT_META_REM="${KIT_REMOTE:-origin}" \
  KIT_META_ACTIVE="$active_only" KIT_META_NODIRTY="$no_dirty" \
  perl -CSD -e '
    use strict; use warnings;
    use Encode qw(decode_utf8 encode_utf8);
    use IPC::Open2 qw(open2);
    use File::Find qw(find);

    sub B { my $s = shift; return utf8::is_utf8($s) ? encode_utf8($s) : $s; }
    my $root        = decode_utf8($ENV{KIT_META_ROOT} // "");
    my $tasks_dir   = decode_utf8($ENV{KIT_META_TASKS} // "");
    my $dev         = decode_utf8($ENV{KIT_META_DEV} // "develop");
    my $mn          = decode_utf8($ENV{KIT_META_MAIN} // "main");
    my $rem         = decode_utf8($ENV{KIT_META_REM} // "origin");
    my $active_only = $ENV{KIT_META_ACTIVE} ? 1 : 0;
    my $no_dirty    = $ENV{KIT_META_NODIRTY} ? 1 : 0;

    sub run_git_lines {
      my ($dir, @args) = @_;
      my $pid = open my $fh, "-|";
      return () unless defined $pid;
      if ($pid == 0) {
        open STDERR, ">", "/dev/null";
        exec("git", "-C", B($dir), map { B($_) } @args) or exit 127;
      }
      binmode($fh, ":raw");
      my @out;
      while (my $l = <$fh>) { chomp $l; push @out, decode_utf8($l); }
      close $fh;
      return @out;
    }

    my (%local_sha, %remote_sha, %tb_local, %tb_local_full, %tb_remote, %tb_remote_full);
    my (%cp_cnt, %merged_tag, %base_tag);
    my @refs = run_git_lines($root, "for-each-ref", "--format=%(refname)\t%(objectname)", "refs/heads", "refs/remotes", "refs/tags/kit");
    for my $line (@refs) {
      my ($ref, $sha) = split /\t/, $line, 2;
      next unless defined $sha;
      if ($ref =~ m{^refs/heads/(.+)$}) {
        my $sh = $1;
        next if $sh =~ m{^backup/};
        $local_sha{$sh} = $sha;
        if ($sh =~ m{^[^/]+/(TASK-[0-9]+)-}) {
          $tb_local{$1} //= $sh;
          $tb_local_full{$1} //= $ref;
        }
      } elsif ($ref =~ m{^refs/remotes/(.+)$}) {
        my $sh = $1;
        next if $sh =~ m{/backup/};
        $remote_sha{$sh} = $sha;
        if ($sh =~ m{^[^/]+/[^/]+/(TASK-[0-9]+)-}) {
          $tb_remote{$1} //= $sh;
          $tb_remote_full{$1} //= $ref;
        }
      } elsif ($ref =~ m{^refs/tags/kit/(TASK-[0-9]+)/(.+)$}) {
        my ($tid, $kind) = ($1, $2);
        if ($kind =~ /^cp-/) { $cp_cnt{$tid}++; }
        elsif ($kind eq "merged") { $merged_tag{$tid} = $sha; }
        elsif ($kind eq "base")   { $base_tag{$tid}   = $sha; }
      }
    }

    my @targets;
    for my $t ("refs/heads/$dev", "refs/heads/$mn", "refs/remotes/$rem/$dev", "refs/remotes/$rem/$mn") {
      if ($t =~ m{^refs/heads/(.+)$} && exists $local_sha{$1}) { push @targets, $t; }
      elsif ($t =~ m{^refs/remotes/(.+)$} && exists $remote_sha{$1}) { push @targets, $t; }
    }

    # Persistent git cat-file --batch process for zero-fork tree/blob reads
    my ($cf_r, $cf_w, $cf_pid);
    if (@refs) {
      eval { $cf_pid = open2($cf_r, $cf_w, "git", "-C", B($root), "cat-file", "--batch"); };
      if ($cf_w) { binmode($cf_r); binmode($cf_w); my $old = select($cf_w); $| = 1; select($old); }
    }
    sub cat_batch {
      my ($spec) = @_;
      return (undef, undef) unless $cf_pid && $cf_w && $cf_r;
      print $cf_w encode_utf8("$spec\n") or return (undef, undef);
      my $hdr = <$cf_r>;
      return (undef, undef) unless defined $hdr;
      $hdr =~ s/\r?\n\z//;
      return (undef, undef) if $hdr =~ / missing$/;
      my ($sha, $type, $size) = split / /, $hdr;
      return (undef, undef) unless defined $size && $size =~ /^\d+$/;
      my $buf = "";
      my $rem_bytes = $size;
      while ($rem_bytes > 0) {
        my $n = read($cf_r, my $chunk, $rem_bytes);
        last unless $n;
        $buf .= $chunk;
        $rem_bytes -= $n;
      }
      read($cf_r, my $nl, 1);
      return ($type, $buf);
    }

    # Load .issues map once (disk first, develop fallback)
    my (%iss_disk, %iss_dev);
    if (open my $ih, "<:encoding(UTF-8)", B("$tasks_dir/.issues")) {
      while (my $l = <$ih>) { chomp $l; $l =~ s/\r$//; $iss_disk{$1} = $2 if $l =~ /^(TASK-[0-9]+)=(.+)$/; }
      close $ih;
    }
    if (exists $local_sha{$dev}) {
      my ($t, $b) = cat_batch("refs/heads/$dev:.agent/tasks/.issues");
      if (defined $t && $t eq "blob") {
        for my $l (split /\r?\n/, decode_utf8($b)) { $iss_dev{$1} = $2 if $l =~ /^(TASK-[0-9]+)=(.+)$/; }
      }
    }

    # Discover task files in task_names_all order: active disk, archive disk, local branches
    my (%seen_base, @rels, %found_br);
    if (opendir my $dh, B($tasks_dir)) {
      for my $raw_e (sort readdir $dh) {
        my $e = decode_utf8($raw_e);
        next unless $e =~ /^TASK-[0-9]+.*\.md$/ && -f B("$tasks_dir/$e");
        next if $seen_base{$e}++;
        push @rels, ".agent/tasks/$e";
      }
      closedir $dh;
    }
    if (!$active_only && -d B("$tasks_dir/archive")) {
      my @arch;
      find({ no_chdir => 1, wanted => sub {
        return unless -f $_ && /\/TASK-[^\/]*\.md$/;
        my $p = decode_utf8($_);
        $p =~ s{^\Q$root\E/}{};
        push @arch, $p;
      } }, B("$tasks_dir/archive"));
      for my $rel (sort @arch) {
        (my $base = $rel) =~ s{.*/}{};
        next if $seen_base{$base}++;
        push @rels, $rel;
      }
    }
    for my $br (sort keys %local_sha) {
      my $oid_bytes = 20;
      if (defined $local_sha{$br} && length($local_sha{$br}) >= 40 && length($local_sha{$br}) % 2 == 0) {
        $oid_bytes = int(length($local_sha{$br}) / 2);
      }
      my ($t, $b) = cat_batch("refs/heads/$br:.agent/tasks");
      next unless defined $t && $t eq "tree";
      while ($b =~ /\G[0-7]+ ([^\0]+)\0(.{$oid_bytes})/sg) {
        my $entry = decode_utf8($1);
        next unless $entry =~ /^TASK-[0-9]+[^\/]*\.md$/;
        next if $seen_base{$entry}++;
        $found_br{".agent/tasks/$entry"} = "refs/heads/$br";
        push @rels, ".agent/tasks/$entry";
      }
    }

    sub read_file_raw {
      my ($p) = @_;
      open my $fh, "<:raw", encode_utf8($p) or return undef;
      local $/; my $raw = <$fh>; close $fh;
      return $raw;
    }
    sub is_ancestor {
      my ($a, $b) = @_;
      my $pid = fork();
      return 0 unless defined $pid;
      if ($pid == 0) {
        open STDOUT, ">", "/dev/null";
        open STDERR, ">", "/dev/null";
        exec("git", "-C", B($root), "merge-base", "--is-ancestor", B($a), B($b)) or exit 127;
      }
      waitpid($pid, 0);
      return ($? == 0) ? 1 : 0;
    }
    my %squash_cache;
    sub squash_commits_for {
      my ($tref) = @_;
      return $squash_cache{$tref} if exists $squash_cache{$tref};
      my @rows;
      for my $line (run_git_lines($root, "log", "--first-parent", "--fixed-strings", "--grep=TASK-", "--format=%H\t%s", $tref)) {
        my ($sha, $s) = split /\t/, $line, 2;
        next unless defined $s;
        next if $s =~ /^revert\s/i;
        push @rows, [$sha, $s];
      }
      $squash_cache{$tref} = \@rows;
      return $squash_cache{$tref};
    }
    sub commit_merges_task {
      my ($sha, $id, $br, $tip, $since) = @_;
      my @changed = run_git_lines($root, "-c", "core.quotePath=false", "diff-tree", "--no-commit-id", "--name-only", "-r", "-m", "--first-parent", "--root", $sha);
      return 0 unless @changed;
      my ($tf) = grep { m{^\.agent/tasks/(?:archive/[^/]+/)?\Q$id\E(?:-[^/]+)?\.md$} } @changed;
      return 0 unless defined $tf;
      my ($ct, $cb) = cat_batch("$sha:$tf");
      return 0 unless defined $ct && $ct eq "blob";
      my $txt = decode_utf8($cb);
      my ($st, $bbr) = ("", "");
      my ($in_fm, $nl) = (0, 0);
      for my $l (split /\r?\n/, $txt) {
        $nl++;
        if ($nl == 1 && $l =~ /^---\s*$/) { $in_fm = 1; next; }
        last if $in_fm && $l =~ /^---\s*$/;
        last if !$in_fm && $nl > 35;
        if ($l =~ /^status:[ \t]*(.*)$/) { $st = clean_val($1); }
        elsif ($l =~ /^branch:[ \t]*(.*)$/) { $bbr = clean_val($1); }
      }
      return 0 unless $st eq "review" || $st eq "done";
      return 0 if $br ne "" && $bbr ne "" && $bbr ne $br;
      if ($tip ne "" && $since ne "") {
        my %ch = map { $_ => 1 } @changed;
        my ($has_non_task, $overlap) = (0, 0);
        for my $f (run_git_lines($root, "-c", "core.quotePath=false", "diff", "--name-only", $since, $tip)) {
          next if $f eq "" || $f =~ m{^\.agent/tasks/};
          $has_non_task = 1;
          if ($ch{$f}) { $overlap = 1; last; }
        }
        return 0 if $has_non_task && !$overlap;
      }
      return 1;
    }
    sub is_merged_fast {
      my ($br, $id) = @_;
      return 1 if $id ne "" && exists $merged_tag{$id};
      return 0 unless @targets;
      my $tip = "";
      if ($br ne "") {
        $tip = $local_sha{$br} // $remote_sha{"$rem/$br"} // "";
        if ($tip eq "") {
          my ($sha) = run_git_lines($root, "rev-parse", "-q", "--verify", "$br^{commit}");
          $tip = $sha // "";
        }
        if ($tip ne "") {
          for my $tref (@targets) { return 1 if is_ancestor($tip, $tref); }
        }
      }
      if ($id ne "") {
        my $btag = $base_tag{$id} // "";
        for my $tref (@targets) {
          my $rows = squash_commits_for($tref);
          my @hits = grep { $_->[1] =~ /(?:^|[^A-Za-z0-9])\Q$id\E(?:[^0-9]|$)/ } @$rows;
          next unless @hits;
          my $since = "";
          if ($tip ne "") {
            my ($mb) = run_git_lines($root, "merge-base", $tip, $tref);
            $since = $mb // "";
          } elsif ($btag ne "" && is_ancestor($btag, $tref)) {
            $since = $btag;
          }
          for my $h (@hits) {
            next if $since ne "" && is_ancestor($h->[0], $since);
            return 1 if commit_merges_task($h->[0], $id, $br, $tip, $since);
          }
        }
      }
      return 0;
    }
    sub clean_val { my $v = shift // ""; $v =~ s/[\r\t\n]+/ /g; $v =~ s/\s+$//; return $v; }
    sub clean_list {
      my $v = shift // "";
      $v =~ s/(?:^|\s+)#.*$//;
      $v =~ tr/\r\t[]"'\'' //d;
      return $v;
    }

    for my $rel (@rels) {
      (my $base = $rel) =~ s{.*/}{};
      my ($fid) = $base =~ /^(TASK-[0-9]+)/;
      $fid //= "";
      my $raw;
      if ($rel =~ m{/archive/}) {
        $raw = read_file_raw("$root/$rel");
      } else {
        my $ref = $tb_local_full{$fid} // $tb_remote_full{$fid} // "";
        if ($ref ne "") {
          my ($t, $b) = cat_batch("$ref:$rel");
          $raw = $b if defined $t && $t eq "blob";
        }
        if (!defined $raw && -f encode_utf8("$root/$rel")) {
          $raw = read_file_raw("$root/$rel");
        }
        if (!defined $raw) {
          for my $tb ($dev, $mn) {
            next unless exists $local_sha{$tb};
            my ($t, $b) = cat_batch("refs/heads/$tb:$rel");
            if (defined $t && $t eq "blob") { $raw = $b; last; }
          }
        }
        if (!defined $raw && exists $found_br{$rel}) {
          my ($t, $b) = cat_batch("$found_br{$rel}:$rel");
          $raw = $b if defined $t && $t eq "blob";
        }
      }
      next unless defined $raw && length $raw;
      my $txt = decode_utf8($raw);
      my %fm;
      my $in_fm = 0;
      my $nlines = 0;
      for my $l (split /\r?\n/, $txt) {
        $nlines++;
        if ($nlines == 1 && $l =~ /^---\s*$/) { $in_fm = 1; next; }
        last if $in_fm && $l =~ /^---\s*$/;
        last if !$in_fm && $nlines > 35;
        if ($l =~ /^([A-Za-z_][A-Za-z0-9_-]*):[ \t]*(.*)$/) {
          $fm{$1} //= $2;
        }
      }
      my $id = clean_val($fm{id});
      next unless length $id;
      my $st = clean_val($fm{status}) || "todo";
      my $br = clean_val($fm{branch});
      if ($st eq "review" && ($br ne "" || $id ne "") && is_merged_fast($br, $id)) {
        $st = "done";
      }
      $br = $tb_local{$id} // $tb_remote{$id} // "" if $br eq "";
      my $wt = clean_val($fm{worktree});
      my $dirty = "";
      if ($wt ne "" && -d encode_utf8("$root/$wt")) {
        if (!$no_dirty) {
          my @st_lines = run_git_lines("$root/$wt", "status", "--porcelain");
          $dirty = scalar(@st_lines);
        }
      } else {
        $wt = "";
      }
      my $issue = clean_val($fm{issue});
      $issue = $iss_disk{$id} // $iss_dev{$id} // "" if $issue eq "";
      my $pts = $cp_cnt{$id} // 0;
      my @row = (
        $id, $st, clean_val($fm{priority}), clean_val($fm{type}), clean_val($fm{title}),
        $br, $wt, $issue, clean_val($fm{goal_ref}), clean_list($fm{depends_on}),
        clean_val($fm{started}), clean_val($fm{done}), $pts, $dirty, $rel, clean_list($fm{tags})
      );
      print join("\t", @row), "\n";
    }
    if ($cf_pid) { close $cf_w; close $cf_r; waitpid($cf_pid, 0); }
  '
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
