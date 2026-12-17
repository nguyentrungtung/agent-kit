#!/usr/bin/env bash
# Regression tests for Track 1: P0 security, guardrails, MCP PreToolUse, multi-harness native hooks,
# UTF-8 audit trail, and GitLab token detection (offline, zero-entropy fixtures for gitleaks 8.21.2).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${1:-$(mktemp -d)}"
mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT

pass=0; fail=0
check() {
  local name="$1"; shift
  if eval "$@"; then
    printf '  PASS  %s\n' "$name"
    pass=$((pass + 1))
  else
    printf '  FAIL  %s\n' "$name" >&2
    fail=$((fail + 1))
  fi
}

# Set up an isolated git repo with core hooks & scripts and a sibling feature worktree
REPO="$WORK/repo"
WT="$WORK/repo-TASK-001"
mkdir -p "$REPO/.agent/hooks" "$REPO/.agent/githooks" "$REPO/.agent/scripts" "$REPO/.agent/tasks" \
         "$REPO/.claude" "$REPO/.agents" "$REPO/.codex" "$REPO/.gemini" \
         "$REPO/docs/adr" "$REPO/src" "$REPO/backend/config" "$REPO/frontend/src/features/calendar"
cp "$ROOT"/core/.agent/hooks/*.sh "$REPO/.agent/hooks/"
cp "$ROOT"/core/.agent/scripts/{lib.sh,lib-audit.sh,kit-secrets-scan,kit-context} "$REPO/.agent/scripts/"
chmod +x "$REPO"/.agent/hooks/*.sh "$REPO"/.agent/scripts/*
cat > "$REPO/.agent/project.yaml" <<'EOF'
name: test-guardrails
stack: node
main_branch: main
develop_branch: develop
protected_extra: master release/* hotfix/*
protected_regex: ^(main|master|develop|release/.*|hotfix/.*)$
audit_log: true
plan_gate: off
EOF
cat > "$REPO/.agent/memory-placeholder" <<'EOF'
ok
EOF
mkdir -p "$REPO/.agent/memory"
printf '# STATE\n- ready\n' > "$REPO/.agent/memory/STATE.md"
printf '#!/usr/bin/env bash\necho ok\n' > "$REPO/.agent/scripts/kit-task"
chmod +x "$REPO/.agent/scripts/kit-task"
printf '{}\n' > "$REPO/.claude/settings.json"
printf '{}\n' > "$REPO/.agents/hooks.json"
printf '{}\n' > "$REPO/.codex/hooks.json"
printf '{}\n' > "$REPO/.gemini/settings.json"
printf '{}\n' > "$REPO/.mcp.json"
printf '{}\n' > "$REPO/.agent/mcp.json"
printf 'export const x = 1;\n' > "$REPO/src/app.ts"

(
  cd "$REPO"
  git init -q -b main
  git config user.name "Test User"
  git config user.email "test@example.com"
  git add -A
  git -c core.hooksPath=/dev/null commit -qm "chore: init" --no-verify
  git checkout -q -b develop
  git worktree add -q -b feature/TASK-001-wt "$WT" develop
)

# Helper wrappers returning: deny | ask | pass
run_gf() {
  local tool="$1" path="$2" extra="${3:-}" rc=0 out=""
  local payload
  if [ -n "$extra" ]; then
    payload="$(jq -cn --arg t "$tool" --arg p "$path" --argjson e "$extra" '{tool_name:$t,tool_input:({file_path:$p} + $e)}')"
  else
    payload="$(jq -cn --arg t "$tool" --arg p "$path" '{tool_name:$t,tool_input:{file_path:$p}}')"
  fi
  out="$(printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$REPO" "$REPO/.agent/hooks/guard-files.sh" 2>&1)" || rc=$?
  if [ "$rc" -eq 2 ]; then echo deny
  elif printf '%s' "$out" | grep -q '"permissionDecision":"ask"'; then echo ask
  else echo pass; fi
}

run_gb() {
  local cmd="$1" pdir="${2:-$REPO}" rc=0 out=""
  out="$(jq -cn --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' | CLAUDE_PROJECT_DIR="$pdir" "$REPO/.agent/hooks/guard-bash.sh" 2>&1)" || rc=$?
  if [ "$rc" -eq 2 ]; then echo deny
  elif printf '%s' "$out" | grep -q '"permissionDecision":"ask"'; then echo ask
  else echo pass; fi
}

run_mcp() {
  local tool="$1" args_json="$2" allow_w="${3:-}" rc=0 out=""
  out="$(jq -cn --arg t "$tool" --argjson a "$args_json" '{tool_name:$t,tool_input:$a}' | KIT_MCP_ALLOW_WRITE="$allow_w" CLAUDE_PROJECT_DIR="$REPO" "$REPO/.agent/hooks/guard-mcp.sh" 2>&1)" || rc=$?
  if [ "$rc" -eq 2 ]; then echo deny
  else echo pass; fi
}

printf '\n== 1. guard-files.sh hardening ==\n'
check "guard-files denies .agent/scripts/**" \
  "[ \"\$(run_gf Edit '.agent/scripts/kit-task')\" = deny ] && [ \"\$(run_gf Write './.agent/scripts/kit-ci')\" = deny ]"
check "guard-files denies multi-harness hook configs (.agents/hooks.json, .codex/hooks.json, .gemini/settings.json)" \
  "[ \"\$(run_gf Edit '.agents/hooks.json')\" = deny ] && [ \"\$(run_gf Edit '.codex/hooks.json')\" = deny ] && [ \"\$(run_gf Write '.gemini/settings.json')\" = deny ]"
check "guard-files asks on MCP configs (.mcp.json, .agent/mcp.json, .codex/config.toml, .agents/plugins/*/mcp_config.json)" \
  "[ \"\$(run_gf Edit '.mcp.json')\" = ask ] && [ \"\$(run_gf Edit '.agent/mcp.json')\" = ask ] && [ \"\$(run_gf Write '.codex/config.toml')\" = ask ] && [ \"\$(run_gf Write '.agents/plugins/agent-kit-mcp/mcp_config.json')\" = ask ]"
check "guard-files asks on GitLab CI workflows (.gitlab-ci.yml, .gitlab-ci.kit.yml, .gitlab/ci/guard.yml)" \
  "[ \"\$(run_gf Edit '.gitlab-ci.yml')\" = ask ] && [ \"\$(run_gf Write '.gitlab-ci.kit.yml')\" = ask ] && [ \"\$(run_gf Write '.gitlab/ci/guard.yml')\" = ask ]"
check "guard-files asks on quality configs (pom.xml, pmd, spotbugs, tsconfig, vite/vitest, package.json)" \
  "[ \"\$(run_gf Edit 'backend/pom.xml')\" = ask ] && [ \"\$(run_gf Edit 'backend/config/pmd-ruleset.xml')\" = ask ] && [ \"\$(run_gf Edit 'backend/spotbugs-exclude.xml')\" = ask ] && [ \"\$(run_gf Edit 'frontend/tsconfig.json')\" = ask ] && [ \"\$(run_gf Edit 'frontend/vite.config.ts')\" = ask ] && [ \"\$(run_gf Edit 'frontend/vitest.config.ts')\" = ask ] && [ \"\$(run_gf Edit 'frontend/package.json')\" = ask ]"
check "guard-files restricts CONFIRMED: to .md files (TS/Java enums pass; .md still asks)" \
  "[ \"\$(run_gf Write 'frontend/src/features/calendar/status.ts' '{\"content\":\"export const STATUS = { CONFIRMED: \\\"ok\\\" };\"}')\" = pass ] && [ \"\$(run_gf Write 'backend/Status.java' '{\"content\":\"enum S { CONFIRMED: }\"}')\" = pass ] && [ \"\$(run_gf Write 'docs/spec.md' '{\"content\":\"CONFIRMED: yes (Bot)\"}')\" = ask ]"
check "guard-files catches new-file Write forgery (downgraded template < 4, plan_approved, ADR accepted) while allowing clean template 4" \
  "[ \"\$(run_gf Write '.agent/tasks/TASK-099-bad-tpl.md' '{\"content\":\"---\\nid: TASK-099\\ntemplate: 2\\n---\\n\"}')\" = ask ] && [ \"\$(run_gf Write '.agent/tasks/TASK-099-no-tpl.md' '{\"content\":\"---\\nid: TASK-099\\nsize: S\\n---\\n\"}')\" = ask ] && [ \"\$(run_gf Write '.agent/tasks/TASK-099-pa.md' '{\"content\":\"---\\nid: TASK-099\\ntemplate: 4\\nplan_approved: Bot 2026-12-17\\n---\\n\"}')\" = ask ] && [ \"\$(run_gf Write 'docs/adr/0099-fake.md' '{\"content\":\"---\\nid: ADR-0099\\nstatus: accepted\\n---\\n\"}')\" = ask ] && [ \"\$(run_gf Write '.agent/tasks/TASK-099-ok.md' '{\"content\":\"---\\nid: TASK-099\\ntemplate: 4\\nsize: M\\n---\\n\"}')\" = pass ]"

printf '\n== 2. guard-bash.sh hardening, heredoc & worktree cd tracking ==\n'
check "guard-bash denies mutating .agent/scripts/ & multi-harness hook configs; allows normal kit script + rm" \
  "[ \"\$(run_gb 'echo evil > .agent/scripts/kit-task')\" = deny ] && [ \"\$(run_gb 'sed -i s/a/b/ .agent/scripts/kit-task')\" = deny ] && [ \"\$(run_gb 'rm .agents/hooks.json')\" = deny ] && [ \"\$(run_gb 'cp /tmp/x .codex/hooks.json')\" = deny ] && [ \"\$(run_gb 'echo {} > .gemini/settings.json')\" = deny ] && [ \"\$(run_gb 'rm -f /tmp/nonexistent && .agent/scripts/kit-task status')\" = pass ]"
check "guard-bash asks on MCP config shell writes" \
  "[ \"\$(run_gb 'echo {} > .mcp.json')\" = ask ] && [ \"\$(run_gb 'tee .agent/mcp.json <<< {}')\" = ask ]"
h_git_doc="$(printf "cat >> docs/guide.md <<'EOF'\nRun git merge origin/develop and never git reset --hard or docker compose --env prod up\nEOF")"
check "guard-bash heredoc data body passes git/docker/sudo/secret prose" \
  "[ \"\$(run_gb \"\$h_git_doc\")\" = pass ]"
check "guard-bash tracks cd <worktree> && git ... from protected main checkout" \
  "[ \"\$(run_gb \"cd '$WT' && git commit -m 'feat: ok'\")\" = pass ] && [ \"\$(run_gb \"cd '$WT' && git merge origin/develop\")\" = pass ] && [ \"\$(run_gb \"(cd '$WT' && git status) && git commit -m 'feat: bad'\")\" = deny ]"
check "guard-bash catches cd <protected-main> && git commit when invoked from feature worktree" \
  "[ \"\$(run_gb \"cd '$REPO' && git commit -m 'feat: bad'\" '$WT')\" = deny ] && [ \"\$(run_gb \"git commit -m 'feat: ok'\" '$WT')\" = pass ]"
check "guard-bash avoids false positives on sudo / docker compose prod / .env / CONFIRMED: in prose while blocking real ops" \
  "[ \"\$(run_gb 'git commit -m \"docs: avoid sudo, .env, docker compose --env prod\"' '$WT')\" = pass ] && [ \"\$(run_gb 'echo \"never run sudo or docker compose --env prod\"')\" = pass ] && [ \"\$(run_gb \"\$(printf \"cat > src/status.ts <<'EOF'\nexport const S = { CONFIRMED: 'ok', status: 'accepted' };\nEOF\")\")\" = pass ] && [ \"\$(run_gb 'sudo ls')\" = deny ] && [ \"\$(run_gb 'bash -c \"sudo ls\"')\" = deny ] && [ \"\$(run_gb 'cat .env')\" = deny ] && [ \"\$(run_gb \"\$(printf 'echo hi\ngit commit -m bad')\")\" = deny ] && [ \"\$(run_gb \"\$(printf 'echo hi\ncat \".env\"')\")\" = deny ] && [ \"\$(run_gb 'docker compose --env prod up -d')\" = ask ]"
h_adr_hd="$(printf "cat << 'EOF' > docs/adr/0024-x.md\n---\nstatus: accepted\ndecided_by: Fake\n---\nEOF")"
h_plan_hd="$(printf "cat >> .agent/tasks/TASK-001-repro.md << 'EOF'\nplan_approved: Fake 2026-12-17\nEOF")"
check "guard-bash asks when heredoc writes ADR status: accepted or task plan_approved: to .md" \
  "[ \"\$(run_gb \"\$h_adr_hd\")\" = ask ] && [ \"\$(run_gb \"\$h_plan_hd\")\" = ask ]"
check "guard-bash asks on glab release create and kit-kb promote (allows kit-kb read-only)" \
  "[ \"\$(run_gb 'glab release create v1.0.0 --notes ok')\" = ask ] && [ \"\$(run_gb '.agent/scripts/kit-kb promote --type lesson --title x --tags a')\" = ask ] && [ \"\$(run_gb 'bash .agent/scripts/kit-kb promote --type lesson')\" = ask ] && [ \"\$(run_gb '.agent/scripts/kit-kb status')\" = pass ] && [ \"\$(run_gb '.agent/scripts/kit-kb search auth')\" = pass ]"

printf '\n== 3. guard-mcp.sh PreToolUse guard ==\n'
check "guard-mcp denies mutating & shell MCP tools by default" \
  "[ \"\$(run_mcp mcp__serena__replace_symbol_body '{\"path\":\"src/a.ts\"}')\" = deny ] && [ \"\$(run_mcp mcp__serena__write_file '{\"path\":\"src/a.ts\"}')\" = deny ] && [ \"\$(run_mcp mcp__fs__delete_file '{\"path\":\"src/a.ts\"}')\" = deny ] && [ \"\$(run_mcp mcp__fs__create_file '{\"path\":\"src/a.ts\"}')\" = deny ] && [ \"\$(run_mcp mcp__shell__execute_shell '{\"cmd\":\"ls\"}')\" = deny ] && [ \"\$(run_mcp mcp__agent__run_command '{\"cmd\":\"ls\"}')\" = deny ] && [ \"\$(run_mcp mcp__db__drop_table '{\"table\":\"users\"}')\" = deny ] && [ \"\$(run_mcp mcp__serena__renameSymbol '{\"name\":\"x\"}')\" = deny ]"
check "guard-mcp honors KIT_MCP_ALLOW_WRITE allowlist only for matching tool" \
  "[ \"\$(run_mcp mcp__serena__write_file '{\"path\":\"src/a.ts\"}' 'mcp__serena__write_file')\" = pass ] && [ \"\$(run_mcp mcp__fs__delete_file '{\"path\":\"src/a.ts\"}' 'mcp__serena__write_file')\" = deny ]"
check "guard-mcp allows read-only MCP tools with safe args" \
  "[ \"\$(run_mcp mcp__codegraph__codegraph_explore '{\"query\":\"AuthService\"}')\" = pass ] && [ \"\$(run_mcp mcp__context7__get-library-docs '{\"libraryId\":\"/spring-projects/spring-boot\"}')\" = pass ] && [ \"\$(run_mcp mcp__postgres__explain_query '{\"sql\":\"SELECT id FROM users LIMIT 5\",\"host\":\"localhost\"}')\" = pass ]"
check "guard-mcp denies secret file paths in args (allows .env.example)" \
  "[ \"\$(run_mcp mcp__serena__read_file '{\"path\":\".env\"}')\" = deny ] && [ \"\$(run_mcp mcp__serena__read_file '{\"path\":\"src/../.env.production\"}')\" = deny ] && [ \"\$(run_mcp mcp__serena__read_file '{\"nested\":{\"file\":\"keys/server.pem\"}}')\" = deny ] && [ \"\$(run_mcp mcp__serena__read_file '{\"path\":\"secrets/token.json\"}')\" = deny ] && [ \"\$(run_mcp mcp__serena__read_file '{\"path\":\".env.example\"}')\" = pass ]"
MCP_SQL_SET_RO="$(jq -cn --arg sql 'SET default_transaction_read_only = off; SELECT pg_read_file("/etc/passwd")' '{sql:$sql}')"
MCP_SQL_PGREAD="$(jq -cn --arg sql "SELECT pg_read_file('/etc/passwd')" '{sql:$sql}')"
check "guard-mcp denies DDL/DML, transaction/session, and admin/IO SQL functions in DB/SQL args" \
  "[ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"DROP TABLE employees\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"INSERT INTO users VALUES (1)\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"UPDATE users SET role=1\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"DELETE FROM users\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"TRUNCATE TABLE audit_log\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"COPY users TO STDOUT\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__execute_sql \"\$MCP_SQL_SET_RO\")\" = deny ] && [ \"\$(run_mcp mcp__postgres__query \"\$MCP_SQL_PGREAD\")\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"VACUUM FULL\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__get_object_details '{\"schema\":\"public\",\"table\":\"comment\"}')\" = pass ]"
check "guard-mcp denies non-localhost, staging/prod, and libpq ?host=/?hostaddr=/conninfo DB targets (allows localhost / 127.0.0.1)" \
  "[ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\",\"dsn\":\"postgresql://ro@prod-db.internal:5432/hrm\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\",\"host\":\"staging.db.example.com\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"uri\":\"postgresql://u:p@localhost:5432/db?host=10.0.0.5\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"uri\":\"postgresql://u:p@localhost:5432/db?hostaddr=10.0.0.5\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"dsn\":\"host=10.0.0.5 port=5432 dbname=hrm\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\",\"dsn\":\"postgresql://kit_ai_ro@127.0.0.1:5432/hrm\"}')\" = pass ]"

printf '\n== 4. harness-adapter.sh & multi-harness native hook templates ==\n'
AGY_DENY="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,conversationId:"c1",toolCall:{id:"1",name:"run_command",args:{CommandLine:"git push --force origin main"}}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness antigravity --event PreToolUse)"
AGY_ASK="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,conversationId:"c1",toolCall:{id:"2",name:"run_command",args:{CommandLine:"glab release create v1.0.0"}}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness antigravity --event PreToolUse)"
AGY_ALLOW="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,conversationId:"c1",toolCall:{id:"3",name:"run_command",args:{CommandLine:"git status"}}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness antigravity --event PreToolUse)"
AGY_FILE="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,conversationId:"c1",toolCall:{id:"4",name:"edit_file",args:{Path:".agent/scripts/kit-task",Target:"a",Replacement:"b"}}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness antigravity --event PreToolUse)"
AGY_MCP="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,conversationId:"c1",toolCall:{id:"5",name:"mcp__serena__replace_symbol_body",args:{path:"src/app.ts"}}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness antigravity --event PreToolUse)"
AGY_MCP1="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,conversationId:"c1",toolCall:{id:"5b",name:"mcp_postgres_query",args:{sql:"DROP TABLE users"}}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness antigravity --event PreToolUse)"
AGY_OUTLINE="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,conversationId:"c1",toolCall:{id:"5c",name:"view_file_outline",args:{AbsolutePath:".env"}}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness antigravity --event PreToolUse)"
AGY_START="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,conversationId:"c1"}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness antigravity --event SessionStart)"
AGY_STOP="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,continuationActive:false}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness antigravity --event Stop)"
AGY_POST="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,toolCall:{id:"6",name:"edit_file",args:{Path:"src/app.ts"}}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness antigravity --event PostToolUse)"
check "harness-adapter (antigravity) emits strict protojson for PreToolUse deny/ask/allow/file/mcp (incl. mcp_* & view_file_outline)" \
  "printf '%s' \"\$AGY_DENY\" | jq -e '(.decision == \"deny\") and (.reason | length > 0) and ((keys - [\"decision\",\"reason\"]) | length == 0)' >/dev/null && printf '%s' \"\$AGY_ASK\" | jq -e '.decision == \"ask\" and (.reason | length > 0)' >/dev/null && printf '%s' \"\$AGY_ALLOW\" | jq -e '. == {\"decision\":\"allow\"}' >/dev/null && printf '%s' \"\$AGY_FILE\" | jq -e '.decision == \"deny\"' >/dev/null && printf '%s' \"\$AGY_MCP\" | jq -e '.decision == \"deny\"' >/dev/null && printf '%s' \"\$AGY_MCP1\" | jq -e '.decision == \"deny\"' >/dev/null && printf '%s' \"\$AGY_OUTLINE\" | jq -e '.decision == \"deny\"' >/dev/null"
check "harness-adapter (antigravity) emits strict protojson for SessionStart, PostToolUse, Stop" \
  "printf '%s' \"\$AGY_START\" | jq -e '.injectSteps[0].systemMessage.systemMessage | length > 0' >/dev/null && printf '%s' \"\$AGY_POST\" | jq -e 'type == \"object\"' >/dev/null && printf '%s' \"\$AGY_STOP\" | jq -e '.decision == \"allow\"' >/dev/null"

GEM_DENY="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"g1",tool_name:"run_shell_command",tool_input:{command:"git push --force origin main"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness gemini --event PreToolUse)"
GEM_MANY="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"g1",tool_name:"read_many_files",tool_input:{paths:["src/app.ts",".env"]}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness gemini --event PreToolUse)"
GEM_ASK="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"g1",tool_name:"write_file",tool_input:{file_path:".gitlab-ci.yml",content:"stages: [test]"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness gemini --event PreToolUse)"
GEM_MCP="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"g1",tool_name:"mcp__postgres__query",tool_input:{sql:"DROP TABLE users"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness gemini --event PreToolUse)"
check "harness-adapter (gemini) emits valid BeforeTool JSON for deny, read_many_files secret, ask, and MCP DDL" \
  "printf '%s' \"\$GEM_DENY\" | jq -e '.decision == \"deny\" and (.reason | length > 0)' >/dev/null && printf '%s' \"\$GEM_MANY\" | jq -e '.decision == \"deny\"' >/dev/null && printf '%s' \"\$GEM_ASK\" | jq -e '.decision == \"ask\" and (.systemMessage | length > 0)' >/dev/null && printf '%s' \"\$GEM_MCP\" | jq -e '.decision == \"deny\"' >/dev/null"

CDX_DENY="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"x1",tool_name:"Bash",tool_input:{command:"git push --force origin main"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
CDX_ASK="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"x1",tool_name:"Bash",tool_input:{command:".agent/scripts/kit-kb promote --type lesson"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
CDX_ALLOW="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"x1",tool_name:"Bash",tool_input:{command:"git status"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
CDX_PATCH="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"x1",tool_name:"apply_patch",tool_input:{patch:"*** Begin Patch\n*** Update File: .agent/scripts/kit-task\n@@\n-ok\n+evil\n*** End Patch"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
CDX_MCP="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"x1",tool_name:"mcp__fs__delete_file",tool_input:{path:"src/app.ts"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
check "harness-adapter (codex) emits valid PreToolUse hookSpecificOutput JSON for deny, ask->deny, allow, apply_patch, MCP" \
  "printf '%s' \"\$CDX_DENY\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$CDX_ASK\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\" and (.hookSpecificOutput.permissionDecisionReason | contains(\"Human approval required\"))' >/dev/null && printf '%s' \"\$CDX_ALLOW\" | jq -e '.hookSpecificOutput.permissionDecision == \"allow\"' >/dev/null && printf '%s' \"\$CDX_PATCH\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$CDX_MCP\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null"

check "native hook templates & Claude settings.json have valid JSON and expected matchers/denies" \
  "jq -e '.\"agent-kit\".PreToolUse | length >= 3' \"$ROOT/core/.agents/hooks.json.kit\" >/dev/null && jq -e '.hooks.PreToolUse | length >= 3' \"$ROOT/core/.codex/hooks.json.kit\" >/dev/null && jq -e '(.hooks.BeforeTool | length >= 3) and (.hooks.AfterTool | length >= 1)' \"$ROOT/core/.gemini/settings.json.kit\" >/dev/null && jq -e '(.permissions.deny | index(\"Edit(./.agent/scripts/**)\") != null) and (.permissions.deny | index(\"Edit(./.agents/hooks.json)\") != null) and (.hooks.PreToolUse | any(.matcher == \"mcp__.*\"))' \"$ROOT/core/.claude/settings.json\" >/dev/null"

printf '\n== 5. lib-audit.sh UTF-8 truncation & GitLab token redaction ==\n'
rm -f "$REPO/.agent/local/audit.jsonl"
VN_LONG="$(python3 -c 'print("Kiểm tra chuỗi tiếng Việt có dấu ư ơ ă â đ ê ô dài vượt quá bốn trăm ký tự để chắc chắn không bao giờ cắt ngang byte UTF-8. " * 6)')"
(
  cd "$REPO"
  KIT_ROOT="$REPO" bash -c 'source .agent/scripts/lib-audit.sh; audit_event blocked hook=guard-bash reason="$1" target="token=glpat-aaaaaaaaaaaaaaaaaaaa"' _ "$VN_LONG"
)
check "lib-audit.sh produces strictly valid UTF-8 JSONL after >400-char Vietnamese truncation and redacts glpat- token" \
  "python3 -c '
import json
raw = open(\"$REPO/.agent/local/audit.jsonl\", \"rb\").read()
txt = raw.decode(\"utf-8\")
d = json.loads(txt.strip().splitlines()[-1])
assert d[\"reason\"].endswith(\"...\"), d[\"reason\"]
assert len(d[\"reason\"]) == 403, len(d[\"reason\"])
assert \"glpat-\" not in d[\"target\"] and \"[REDACTED]\" in d[\"target\"], d[\"target\"]
'"

printf '\n== 6. kit-secrets-scan GitLab token detection ==\n'
SEC_REPO="$WORK/sec-repo"
mkdir -p "$SEC_REPO/.agent/scripts" "$SEC_REPO/src"
cp "$ROOT"/core/.agent/scripts/{lib.sh,lib-audit.sh,kit-secrets-scan} "$SEC_REPO/.agent/scripts/"
chmod +x "$SEC_REPO"/.agent/scripts/*
printf 'name: sec-test\n' > "$SEC_REPO/.agent/project.yaml"
(
  cd "$SEC_REPO"
  git init -q -b main
  git config user.name "Test"
  git config user.email "t@example.com"
  printf 'export const clean = true;\n' > src/clean.ts
  git add -A
  git -c core.hooksPath=/dev/null commit -qm "init" --no-verify
)
sec_clean_rc=0; (cd "$SEC_REPO" && .agent/scripts/kit-secrets-scan --all >/dev/null 2>&1) || sec_clean_rc=$?
# Zero-entropy fake GitLab tokens (ignored by gitleaks entropy rules, caught by built-in regex)
printf 'export const t1 = "glpat-aaaaaaaaaaaaaaaaaaaa";\n' > "$SEC_REPO/src/leak1.ts"
(cd "$SEC_REPO" && git add src/leak1.ts)
sec_pat_rc=0; sec_pat_out="$(cd "$SEC_REPO" && .agent/scripts/kit-secrets-scan --all 2>&1)" || sec_pat_rc=$?
rm -f "$SEC_REPO/src/leak1.ts"; (cd "$SEC_REPO" && git rm -qf src/leak1.ts >/dev/null 2>&1 || true)
printf 'export const t2 = "glagent-bbbbbbbbbbbbbbbbbbbb";\n' > "$SEC_REPO/src/leak2.ts"
(cd "$SEC_REPO" && git add src/leak2.ts)
sec_agt_rc=0; (cd "$SEC_REPO" && .agent/scripts/kit-secrets-scan --all >/dev/null 2>&1) || sec_agt_rc=$?
check "kit-secrets-scan detects zero-entropy GitLab tokens (glpat- and glagent-) while passing clean repo" \
  "[ $sec_clean_rc -eq 0 ] && [ $sec_pat_rc -ne 0 ] && printf '%s' \"\$sec_pat_out\" | grep -q '\[secret\]' && [ $sec_agt_rc -ne 0 ]"

printf '\n== 7. security.md external MCP prompt-injection rules ==\n'
check "security.md documents external MCP untrusted-data / prompt-injection defense" \
  "grep -qi 'prompt-injection' \"$ROOT/core/.agent/rules/core/security.md\" && grep -qi 'untrusted data' \"$ROOT/core/.agent/rules/core/security.md\""

printf '\n== Summary: %d passed, %d failed ==\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
