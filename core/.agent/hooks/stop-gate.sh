#!/usr/bin/env bash
# Stop hook: before the agent ends its turn on a task branch with uncommitted CODE changes,
# run the fast gates (project.yaml: stop_checks, default "format_check lint test_fast"; empty commands are skipped). If they fail,
# block the stop once and hand the errors back so the agent fixes them (or explains why it can't).
# Counts the same failure across turns (.agent/local/stop-gate.state); at stop_repeat_max it tells the agent to roll back or ask.
# Never loops: when Claude is already continuing because of this hook (stop_hook_active), it lets go.
# Also the size gate (kit-task size): checkpoint after checkpoint_max_loc changed lines; stop a task that outgrows its size budget.
source "$(dirname "$0")/_hooklib.sh"
cd "$PROJECT_DIR" 2>/dev/null || exit 0

state=".agent/local/stop-gate.state"   # "<fingerprint>@<branch> <count>"; cleared when the gate passes or nothing is left to check
[ "$(json_get stop_hook_active)" = "true" ] && exit 0
branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
printf '%s' "$branch" | grep -qE 'TASK-[0-9]+' || { rm -f "$state"; exit 0; }

# only code changes count (docs, task/memory/context notes are free)
changed="$(git status --porcelain 2>/dev/null | cut -c4- | sed 's/.* -> //' \
  | grep -vE '^(docs/|\.agent/(tasks|memory|context|local)/)|\.md$' || true)"
[ -n "$changed" ] || rm -f "$state"   # nothing uncommitted: no quality checks — but the size budget still counts committed work

# Size gate (kit-task size): too many changed lines since the last restore point → checkpoint now; a task past the budget of its
# size (template 3: S/M) → stop adding scope, once per multiple of the budget. Never fails the hook: no task file, no numbers.
size_reason=""
sz="$(.agent/scripts/kit-task size 2>/dev/null || true)"
if [ -n "$sz" ]; then
  kv() { printf '%s\n' "$sz" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -n1; }
  since="$(kv since_cp)"; cpmax="$(kv cp_max)"; total="$(kv total)"; budget="$(kv budget)"; tsize="$(kv size)"; tid="$(kv task)"
  for v in since cpmax total budget; do case "${!v}" in ''|*[!0-9]*) printf -v "$v" 0 ;; esac; done
  if [ "$cpmax" -gt 0 ] && [ "$since" -gt "$cpmax" ]; then
    size_reason="$since changed lines since the last restore point (checkpoint_max_loc: $cpmax) — too much to review or roll back in one piece.
Get this step green (kit-run check) and run: .agent/scripts/kit-task checkpoint \"<what works now>\" — or, if it went sideways, kit-task rollback."
  fi
  if [ "$budget" -gt 0 ] && [ "$total" -gt "$budget" ]; then
    lvl=$(( total / budget )); sst=".agent/local/size-gate.state"
    prev="$(sed -n "s/^$tid //p" "$sst" 2>/dev/null | tail -n1)"; case "$prev" in ''|*[!0-9]*) prev=0 ;; esac
    if [ "$lvl" -gt "$prev" ]; then
      mkdir -p .agent/local; { grep -v "^$tid " "$sst" 2>/dev/null || true; echo "$tid $lvl"; } > "$sst.tmp" && mv "$sst.tmp" "$sst"
      audit_event stop_blocked actor=agent gate=size task="$tid" total="$total" budget="$budget"
      size_reason="${size_reason:+$size_reason

}$tid is past its size budget: $total changed lines, size $tsize allows $budget (.agent/project.yaml size_loc_$(printf "%s" "$tsize" | tr "SML" "sml")).
STOP adding scope. Finish and checkpoint the current slice, then ASK the user — do not split the task on your own. The user
decides: keep going in this task (they raise the budget in .agent/project.yaml), or move the slices left into a new task (kit-plan)."
    fi
  fi
fi

steps="$(cfg_hook stop_checks)"; steps="${steps:-format_check lint test_fast}"
size_block() {
  if command -v jq >/dev/null 2>&1; then jq -cn --arg r "agent-kit size gate: $size_reason" '{decision:"block", reason:$r}'
  else R="agent-kit size gate: $size_reason" perl -MJSON::PP -e 'print JSON::PP->new->encode({decision=>"block", reason=>$ENV{R}})'; fi
  exit 0
}
# an agent that checkpoints before every stop leaves nothing uncommitted: the budget above has already counted that work
if [ -z "$changed" ]; then [ -z "$size_reason" ] || size_block; exit 0; fi
if [ "$steps" = none ]; then [ -z "$size_reason" ] || size_block; exit 0; fi

out="$(.agent/scripts/kit-run $steps 2>&1)" && { rm -f "$state"; [ -z "$size_reason" ] || size_block; exit 0; }

# the same failure turn after turn = patching in circles. Fingerprint the failing lines without numbers (line/col/timings change).
fp="$(printf '%s\n' "$out" | grep -vE '^\[(run |skip)\]' | tr -d '0-9' | sort -u | cksum | cut -d' ' -f1)@$branch"
max="$(cfg_hook stop_repeat_max)"; max="${max:-3}"
n=1; prev="$(cat "$state" 2>/dev/null || true)"
[ "${prev%% *}" = "$fp" ] && n=$(( ${prev##* } + 1 ))
mkdir -p .agent/local; printf '%s %s\n' "$fp" "$n" > "$state"
audit_event stop_blocked actor=agent steps="$steps" repeat="$n" files="$(printf '%s\n' "$changed" | head -n 5 | paste -sd' ' -)"

reason="agent-kit stop gate: uncommitted code changes fail \`kit-run $steps\`.
Fix the problems below (do not relax tool configs), re-run the gate, then \`kit-task checkpoint\`.
If you cannot fix them now, tell the user exactly what is failing and why.
"
if [ "$n" -ge "$max" ]; then reason="$reason
SAME FAILURE $n turns in a row: stop patching. Roll back to the last green restore point (kit-task rollback) or ask the user,
and write what you tried and why it failed in .agent/memory/LESSONS.md before changing direction.
"; fi
reason="$reason
$(printf '%s\n' "$out" | grep -vE '^\[(run |skip)\]' | tail -n 40)"
[ -z "$size_reason" ] || reason="$reason

Also — $size_reason"

if command -v jq >/dev/null 2>&1; then
  jq -cn --arg r "$reason" '{decision:"block", reason:$r}'
else
  R="$reason" perl -MJSON::PP -e 'print JSON::PP->new->encode({decision=>"block", reason=>$ENV{R}})'
fi
exit 0
