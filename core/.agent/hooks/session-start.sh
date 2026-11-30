#!/usr/bin/env bash
# SessionStart hook: stdout is injected into the agent's context. Keep it SHORT.
cd "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null || exit 0
src="$(cat | sed -n 's/.*"source"[[:space:]]*:[[:space:]]*"\([a-z]*\)".*/\1/p' | head -n1)"   # startup | resume | clear | compact
if [ -f .agent/scripts/lib-audit.sh ]; then
  ( PROJECT_DIR="$(pwd -P)"; source .agent/scripts/lib-audit.sh; audit_event session_start actor=agent source="${src:-startup}" ) 2>/dev/null || true
fi
.agent/scripts/kit-context --brief 2>/dev/null | head -n 70
cat <<'EOF'

### Session rules (agent-kit)
- One task per session. Work only on a task branch (kit-task start TASK-NNN).
- Checkpoint after each green step: .agent/scripts/kit-task checkpoint "<msg>"
- Before ending or when context feels heavy: run the kit-handoff playbook, then start a fresh session.
EOF
exit 0
