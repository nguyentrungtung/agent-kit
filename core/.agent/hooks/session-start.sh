#!/usr/bin/env bash
# SessionStart hook: stdout is injected into the agent's context. Keep it SHORT.
cd "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null || exit 0
# startup | resume | clear | compact — parsed as JSON: a newline between "source": and its value is still valid JSON,
# and a regex over the raw text would then record the wrong event.
src="$(cat | perl -MJSON::PP -0 -ne 'my $j = eval { JSON::PP->new->decode($_) };
  my $s = (ref $j eq "HASH" && defined $j->{source} && !ref $j->{source}) ? $j->{source} : "";
  $s =~ s/[^a-z]//g; print $s' 2>/dev/null || true)"
if [ -f .agent/scripts/lib-audit.sh ]; then
  ( PROJECT_DIR="$(pwd -P)"; source .agent/scripts/lib-audit.sh; audit_event session_start actor=agent source="${src:-startup}" ) 2>/dev/null || true
fi
.agent/scripts/kit-context --brief 2>/dev/null | head -n 70
cat <<'EOF'

### Session rules (agent-kit)
- One task per session. Work only on a task branch (kit-task start TASK-NNN).
- Plan before code: §1–§3, ACs and test plan, then STOP and ask "Approve this plan?"; on their yes run kit-task plan-ok TASK-NNN --by <name> (they Allow it) (size M). Big request → kit-plan.
- Checkpoint after each green step: .agent/scripts/kit-task checkpoint "<msg>"
- Before ending or when context feels heavy: run the kit-handoff playbook, then start a fresh session.
EOF
exit 0
