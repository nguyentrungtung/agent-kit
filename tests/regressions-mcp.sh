#!/usr/bin/env bash
# Offline regression suite for kit-mcp (profiles, HTTP transport, multi-harness sync, secret refusal),
# MCP modules (serena read-only, codegraph, context7, browser-qa, postgres-mcp), and kit-db read-only guardrails.
# Usage: tests/regressions-mcp.sh [workdir]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT="$ROOT/kit"
WORK="${1:-$(mktemp -d)}"
CLEANUP=0
[ $# -ge 1 ] || CLEANUP=1
mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd)"
trap '[ "$CLEANUP" -eq 1 ] && rm -rf "$WORK" || true' EXIT

export GIT_AUTHOR_NAME=kit GIT_AUTHOR_EMAIL=kit@example.invalid
export GIT_COMMITTER_NAME=kit GIT_COMMITTER_EMAIL=kit@example.invalid
export KIT_HARNESS_DETECT=repo

fail=0
pass=0
check() {
  local name="$1" cond="$2"
  if eval "$cond"; then
    printf '  ok   %s\n' "$name"
    pass=$((pass + 1))
  else
    printf '  FAIL %s\n' "$name"
    fail=$((fail + 1))
  fi
}

fresh() { rm -rf "$1"; mkdir -p "$1"; }

# Stub binaries so status checks are deterministic regardless of host tools
STUBBIN="$WORK/stubbin"
mkdir -p "$STUBBIN"
for b in codegraph uvx npx playwright-cli; do
  printf '#!/bin/sh\necho "%s 1.0.0"\n' "$b" > "$STUBBIN/$b"
  chmod +x "$STUBBIN/$b"
done

printf '== 1. Module install, metadata & docs verification ==\n'
P="$WORK/mcp-all"
fresh "$P"
(cd "$P" && git init -q -b main && touch app.py)
"$KIT" init "$P" --stack python \
  --modules codegraph,serena,context7,browser-qa,postgres-mcp \
  --harness claude,gemini,codex,antigravity \
  --yes --no-deps --no-setup --no-tools >"$P.init.log" 2>&1

check "serena mcp.json enforces --mode read-only" \
  "jq -e '.mcpServers.serena.args | index(\"--mode\") != null and .[index(\"--mode\")+1] == \"read-only\"' '$P/.agent/plugins/serena/mcp.json' >/dev/null"
check "serena mcp.meta.json sets profile=lsp and read_only=true" \
  "jq -e '.profile == \"lsp\" and .read_only == true and (.deny_tools | index(\"replace_symbol_body\") != null)' '$P/.agent/plugins/serena/mcp.meta.json' >/dev/null"
check "serena agent-summary mentions read-only and Claude native LSP" \
  "grep -q 'read-only' '$P/.agent/plugins/serena/agent-summary.md' && grep -q 'typescript-lsp' '$P/.agent/plugins/serena/agent-summary.md' && grep -q 'jdtls-lsp' '$P/.agent/plugins/serena/agent-summary.md'"

check "codegraph mcp.meta.json sets profile=core and read_only=true" \
  "jq -e '.profile == \"core\" and .read_only == true and (.allow_tools | index(\"codegraph_explore\") != null)' '$P/.agent/plugins/codegraph/mcp.meta.json' >/dev/null"
check "codegraph rule covers worktree projectPath and codegraph affected" \
  "grep -q 'projectPath' '$P/.agent/rules/core/code-intelligence.md' && grep -q 'codegraph affected' '$P/.agent/rules/core/code-intelligence.md'"

check "context7 uses Streamable HTTP URL and profile=core" \
  "jq -e '.mcpServers.context7.url == \"https://mcp.context7.com/mcp\"' '$P/.agent/plugins/context7/mcp.json' >/dev/null && jq -e '.profile == \"core\" and .transport == \"http\" and .read_only == true' '$P/.agent/plugins/context7/mcp.meta.json' >/dev/null"

check "browser-qa configures chrome-devtools --headless --slim (profile ui-debug)" \
  "jq -e '.mcpServers[\"chrome-devtools\"].args | index(\"--headless\") != null and index(\"--slim\") != null' '$P/.agent/plugins/browser-qa/mcp.json' >/dev/null && jq -e '.profile == \"ui-debug\" and .read_only == true' '$P/.agent/plugins/browser-qa/mcp.meta.json' >/dev/null"
check "browser-qa rule recommends @playwright/cli + cmd_e2e and localhost-only" \
  "grep -q '@playwright/cli' '$P/.agent/rules/core/browser-qa.md' && grep -q 'cmd_e2e' '$P/.agent/rules/core/browser-qa.md' && grep -q '127.0.0.1' '$P/.agent/rules/core/browser-qa.md'"

check "postgres-mcp uses crystaldba restricted mode + env placeholder (profile db)" \
  "jq -e '.mcpServers[\"postgres-mcp\"].command == \"uvx\" and (.mcpServers[\"postgres-mcp\"].args | index(\"--access-mode=restricted\") != null) and .mcpServers[\"postgres-mcp\"].env.DATABASE_URI == \"\${KIT_DEV_DB_RO_URI}\"' '$P/.agent/plugins/postgres-mcp/mcp.json' >/dev/null && jq -e '.profile == \"db\" and .read_only == true and (.env_required | index(\"KIT_DEV_DB_RO_URI\") != null)' '$P/.agent/plugins/postgres-mcp/mcp.meta.json' >/dev/null"
check "postgres-mcp rule documents kit_ai_ro and forbids deprecated server-postgres" \
  "grep -q 'kit_ai_ro' '$P/.agent/rules/core/postgres-mcp.md' && grep -q 'default_transaction_read_only = on' '$P/.agent/rules/core/postgres-mcp.md' && grep -q '@modelcontextprotocol/server-postgres' '$P/.agent/rules/core/postgres-mcp.md'"

doc_out="$(cd "$P" && PATH="$STUBBIN:$PATH" .agent/scripts/kit-doctor 2>&1 || true)"
check "kit-doctor runs cleanly with all new MCP modules" \
  "printf '%s\n' \"\$doc_out\" | grep -q 'context7 HTTP MCP' && printf '%s\n' \"\$doc_out\" | grep -q 'playwright-cli available' && printf '%s\n' \"\$doc_out\" | grep -q 'postgres-mcp'"

printf '\n== 2. kit-mcp status: HTTP transport, env-missing, >3 server warning ==\n'
st_unset="$(cd "$P" && env -u KIT_DEV_DB_RO_URI PATH="$STUBBIN:$PATH" .agent/scripts/kit-mcp status 2>&1)"
check "HTTP server context7 shows http transport and available (NOT MISSING)" \
  "printf '%s\n' \"\$st_unset\" | grep -E '^context7[[:space:]]+core[[:space:]]+http[[:space:]]+yes[[:space:]]+available[[:space:]]+https://mcp\.context7\.com/mcp' >/dev/null"
check "postgres-mcp shows env-missing when KIT_DEV_DB_RO_URI is unset" \
  "printf '%s\n' \"\$st_unset\" | grep -E '^postgres-mcp[[:space:]]+db[[:space:]]+stdio[[:space:]]+yes[[:space:]]+env-missing' >/dev/null"
check "status warns when >3 servers are active" \
  "printf '%s\n' \"\$st_unset\" | grep -qE '5 active MCP servers \(>3\)'"

st_set="$(cd "$P" && KIT_DEV_DB_RO_URI='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' PATH="$STUBBIN:$PATH" .agent/scripts/kit-mcp status 2>&1)"
check "postgres-mcp shows available when KIT_DEV_DB_RO_URI is set and uvx exists" \
  "printf '%s\n' \"\$st_set\" | grep -E '^postgres-mcp[[:space:]]+db[[:space:]]+stdio[[:space:]]+yes[[:space:]]+available' >/dev/null"

printf '\n== 3. Merge precedence fix + multi-harness sync (claude, gemini, codex, antigravity) ==\n'
# Pre-seed stale serena (without --mode read-only) + user-custom server in .mcp.json
cat > "$P/.mcp.json" <<'EOF'
{
  "mcpServers": {
    "user-custom": { "command": "echo", "args": ["keep-me"] },
    "serena": { "type": "stdio", "command": "uvx", "args": ["serena", "old-stale-arg"] }
  }
}
EOF

# Pre-seed Gemini settings with hooks + context + user-custom server
mkdir -p "$P/.gemini"
cat > "$P/.gemini/settings.json" <<'EOF'
{
  "context": { "fileName": ["AGENTS.md", "GEMINI.md"] },
  "hooks": { "BeforeTool": [{ "matcher": "run_shell_command", "hooks": [] }] },
  "mcpServers": {
    "user-gemini": { "command": "echo", "args": ["keep-gemini"] }
  }
}
EOF

# Pre-seed Codex config.toml with manual settings before and after
mkdir -p "$P/.codex"
cat > "$P/.codex/config.toml" <<'EOF'
model = "gpt-5"

[mcp_servers.user_manual]
command = "echo"
args = ["manual-top"]
EOF

# Pre-seed Antigravity plugin mcp_config.json with a user server
mkdir -p "$P/.agents/plugins/agent-kit-mcp"
cat > "$P/.agents/plugins/agent-kit-mcp/mcp_config.json" <<'EOF'
{
  "mcpServers": {
    "user-agy": { "command": "echo", "args": ["keep-agy"] }
  }
}
EOF

(cd "$P" && .agent/scripts/kit-mcp sync --target all >/dev/null 2>&1)

check "merge precedence fixed: stale serena updated to --mode read-only while user-custom preserved" \
  "jq -e '(.mcpServers.serena.args | index(\"read-only\") != null) and (.mcpServers.serena.args | index(\"old-stale-arg\") == null) and .mcpServers[\"user-custom\"].args[0] == \"keep-me\"' '$P/.mcp.json' >/dev/null"
check "claude .mcp.json renders HTTP context7 with type=http and url" \
  "jq -e '.mcpServers.context7.type == \"http\" and .mcpServers.context7.url == \"https://mcp.context7.com/mcp\"' '$P/.mcp.json' >/dev/null"

check "gemini settings maps url->httpUrl, allow->includeTools, deny->excludeTools and preserves context+hooks+user server" \
  "jq -e '.context.fileName[0] == \"AGENTS.md\" and (.hooks.BeforeTool | length == 1) and .mcpServers[\"user-gemini\"].args[0] == \"keep-gemini\" and .mcpServers.context7.httpUrl == \"https://mcp.context7.com/mcp\" and (.mcpServers.context7.url == null) and (.mcpServers.context7.includeTools | index(\"query-docs\") != null) and (.mcpServers.serena.excludeTools | index(\"replace_symbol_body\") != null)' '$P/.gemini/settings.json' >/dev/null"

check "codex config.toml renders TOML blocks inside markers and preserves manual user config" \
  "grep -q '^model = \"gpt-5\"' '$P/.codex/config.toml' && grep -q '^\[mcp_servers\.user_manual\]' '$P/.codex/config.toml' && grep -q '^# kit:mcp:start$' '$P/.codex/config.toml' && grep -q '^# kit:mcp:end$' '$P/.codex/config.toml' && grep -q '^\[mcp_servers\.context7\]' '$P/.codex/config.toml' && grep -q 'url = \"https://mcp.context7.com/mcp\"' '$P/.codex/config.toml' && grep -q 'enabled_tools = \[\"resolve-library-id\", \"query-docs\"\]' '$P/.codex/config.toml' && grep -q 'disabled_tools = \[\"replace_symbol_body\"' '$P/.codex/config.toml'"

# Append manual user config AFTER # kit:mcp:end to test middle-block replacement preserves both sides
printf '\n[profiles.manual_footer]\napproval_policy = "on-request"\n' >> "$P/.codex/config.toml"

check "antigravity plugin bundle created with plugin.json, Streamable HTTP url, and user-agy preserved" \
  "jq -e '.name == \"agent-kit-mcp\"' '$P/.agents/plugins/agent-kit-mcp/plugin.json' >/dev/null && jq -e '.mcpServers.context7.url == \"https://mcp.context7.com/mcp\" and (.mcpServers.context7.type == null) and .mcpServers.codegraph.command == \"codegraph\" and .mcpServers[\"user-agy\"].args[0] == \"keep-agy\"' '$P/.agents/plugins/agent-kit-mcp/mcp_config.json' >/dev/null"

printf '\n== 4. Profile switching (list / use / reset) + --prune ==\n'
plist="$(cd "$P" && .agent/scripts/kit-mcp profile list 2>&1)"
check "profile list displays core, lsp, ui-debug, db" \
  "printf '%s\n' \"\$plist\" | grep -q '^core ' && printf '%s\n' \"\$plist\" | grep -q '^lsp ' && printf '%s\n' \"\$plist\" | grep -q '^ui-debug ' && printf '%s\n' \"\$plist\" | grep -q '^db '"

(cd "$P" && .agent/scripts/kit-mcp profile use core --target all >/dev/null 2>&1)
check "profile use core stores .agent/local/mcp-profiles and prunes non-core servers from all harnesses (keeping user servers)" \
  "grep -qx 'core' '$P/.agent/local/mcp-profiles' && \
   jq -e '.mcpServers.codegraph and .mcpServers.context7 and (.mcpServers.serena == null) and (.mcpServers[\"chrome-devtools\"] == null) and (.mcpServers[\"postgres-mcp\"] == null) and .mcpServers[\"user-custom\"]' '$P/.mcp.json' >/dev/null && \
   jq -e '.mcpServers.codegraph and .mcpServers.context7 and (.mcpServers.serena == null) and .mcpServers[\"user-gemini\"] and (.hooks.BeforeTool | length == 1)' '$P/.gemini/settings.json' >/dev/null && \
   jq -e '.mcpServers.codegraph and .mcpServers.context7 and (.mcpServers.serena == null) and .mcpServers[\"user-agy\"]' '$P/.agents/plugins/agent-kit-mcp/mcp_config.json' >/dev/null && \
   grep -q '^\[mcp_servers\.context7\]' '$P/.codex/config.toml' && ! grep -q '^\[mcp_servers\.serena\]' '$P/.codex/config.toml' && grep -q '^\[mcp_servers\.user_manual\]' '$P/.codex/config.toml' && grep -q '^\[profiles\.manual_footer\]' '$P/.codex/config.toml'"

st_core="$(cd "$P" && PATH="$STUBBIN:$PATH" .agent/scripts/kit-mcp status 2>&1)"
check "status has NO >3 server warning when narrowed to core (2 active servers)" \
  "! printf '%s\n' \"\$st_core\" | grep -q 'may bloat context'"

(cd "$P" && .agent/scripts/kit-mcp profile use core,ui-debug --target all >/dev/null 2>&1)
check "profile use core,ui-debug adds chrome-devtools while keeping lsp/db pruned" \
  "jq -e '.mcpServers.codegraph and .mcpServers.context7 and .mcpServers[\"chrome-devtools\"] and (.mcpServers.serena == null) and (.mcpServers[\"postgres-mcp\"] == null)' '$P/.mcp.json' >/dev/null"

(cd "$P" && .agent/scripts/kit-mcp profile reset --target all >/dev/null 2>&1)
check "profile reset returns to core and prunes chrome-devtools" \
  "grep -qx 'core' '$P/.agent/local/mcp-profiles' && jq -e '.mcpServers.codegraph and .mcpServers.context7 and (.mcpServers[\"chrome-devtools\"] == null)' '$P/.mcp.json' >/dev/null"

printf '\n== 5. Secret-literal sync refusal (zero-entropy test fixtures) ==\n'
S="$WORK/mcp-secrets"
fresh "$S"
(cd "$S" && git init -q -b main && touch app.py)
"$KIT" init "$S" --stack python --modules none --harness claude --yes --no-deps --no-setup --no-tools >/dev/null 2>&1
mkdir -p "$S/.agent/plugins/badsec"

# 5a. Literal API key in env
cat > "$S/.agent/plugins/badsec/mcp.json" <<'EOF'
{
  "mcpServers": {
    "bad1": {
      "type": "stdio",
      "command": "echo",
      "args": ["ok"],
      "env": { "CONTEXT7_API_KEY": "aaaaaaaaaaaaaaaaaaaaaaaa" }
    }
  }
}
EOF
rc_s1=0; (cd "$S" && .agent/scripts/kit-mcp sync --target claude >/dev/null 2>&1) || rc_s1=$?
check "refuses sync when env contains literal API key" "[ $rc_s1 -ne 0 ] && [ ! -e '$S/.mcp.json' ]"

# 5b. Literal Bearer token in headers
cat > "$S/.agent/plugins/badsec/mcp.json" <<'EOF'
{
  "mcpServers": {
    "bad2": {
      "type": "http",
      "url": "https://mcp.example.invalid/mcp",
      "headers": { "Authorization": "Bearer aaaaaaaaaaaaaaaaaaaaaaaa" }
    }
  }
}
EOF
rc_s2=0; (cd "$S" && .agent/scripts/kit-mcp sync --target claude >/dev/null 2>&1) || rc_s2=$?
check "refuses sync when headers.Authorization contains literal token" "[ $rc_s2 -ne 0 ] && [ ! -e '$S/.mcp.json' ]"

# 5c. Literal password embedded in DB URI
cat > "$S/.agent/plugins/badsec/mcp.json" <<'EOF'
{
  "mcpServers": {
    "bad3": {
      "type": "stdio",
      "command": "uvx",
      "args": ["postgres-mcp", "--access-mode=restricted"],
      "env": { "DATABASE_URI": "postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app" }
    }
  }
}
EOF
rc_s3=0; (cd "$S" && .agent/scripts/kit-mcp sync --target claude >/dev/null 2>&1) || rc_s3=$?
check "refuses sync when DATABASE_URI embeds literal password" "[ $rc_s3 -ne 0 ] && [ ! -e '$S/.mcp.json' ]"

# 5d. Literal secret in CLI flag arg
cat > "$S/.agent/plugins/badsec/mcp.json" <<'EOF'
{
  "mcpServers": {
    "bad4": {
      "type": "stdio",
      "command": "npx",
      "args": ["-y", "@upstash/context7-mcp", "--api-key", "aaaaaaaaaaaaaaaaaaaaaaaa"]
    }
  }
}
EOF
rc_s4=0; (cd "$S" && .agent/scripts/kit-mcp sync --target claude >/dev/null 2>&1) || rc_s4=$?
check "refuses sync when args contain --api-key literal" "[ $rc_s4 -ne 0 ] && [ ! -e '$S/.mcp.json' ]"

# 5e. Placeholder ${ENV_VAR} is allowed cleanly
cat > "$S/.agent/plugins/badsec/mcp.json" <<'EOF'
{
  "mcpServers": {
    "good-env": {
      "type": "http",
      "url": "https://mcp.example.invalid/mcp",
      "headers": { "Authorization": "Bearer ${CONTEXT7_API_KEY}" }
    }
  }
}
EOF
rc_s5=0; (cd "$S" && .agent/scripts/kit-mcp sync --target claude >/dev/null 2>&1) || rc_s5=$?
check "accepts \${ENV_VAR} placeholders in headers and syncs cleanly" \
  "[ $rc_s5 -eq 0 ] && jq -e '.mcpServers[\"good-env\"].headers.Authorization == \"Bearer \${CONTEXT7_API_KEY}\"' '$S/.mcp.json' >/dev/null"

# 5f. Inline _kit metadata is stripped from canonical and harness outputs
cat > "$S/.agent/plugins/badsec/mcp.json" <<'EOF'
{
  "mcpServers": {
    "inline-meta": {
      "type": "http",
      "url": "https://mcp.example.invalid/mcp",
      "_kit": { "profile": "core", "read_only": true, "allow_tools": ["ping"] }
    }
  }
}
EOF
(cd "$S" && .agent/scripts/kit-mcp sync --target all --prune >/dev/null 2>&1)
check "inline _kit metadata is stripped from .agent/mcp.json and .mcp.json and mapped to Gemini/Codex" \
  "jq -e '.mcpServers[\"inline-meta\"]._kit == null' '$S/.agent/mcp.json' >/dev/null && \
   jq -e '.mcpServers[\"inline-meta\"]._kit == null' '$S/.mcp.json' >/dev/null && \
   jq -e '.mcpServers[\"inline-meta\"].includeTools == [\"ping\"]' '$S/.gemini/settings.json' >/dev/null && \
   grep -q 'enabled_tools = \[\"ping\"\]' '$S/.codex/config.toml'"

printf '\n== 6. kit-db read-only CLI wrapper guardrails ==\n'
FAKE_PSQL="$WORK/fake-psql"
PSQL_LOG="$WORK/psql.log"
cat > "$FAKE_PSQL" <<'EOF'
#!/bin/sh
printf 'PGOPTIONS=%s\nARGS=%s\n' "${PGOPTIONS:-}" "$*" >> "${PSQL_LOG_FILE}"
echo "FAKE_PSQL_OK"
EOF
chmod +x "$FAKE_PSQL"

# Valid local dev calls
: > "$PSQL_LOG"
out_schema="$(cd "$P" && PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' .agent/scripts/kit-db schema 2>&1)"
check "kit-db schema runs read-only with PGOPTIONS read_only + statement_timeout" \
  "printf '%s' \"\$out_schema\" | grep -q 'FAKE_PSQL_OK' && grep -q 'default_transaction_read_only=on' '$PSQL_LOG' && grep -q 'statement_timeout=5000' '$PSQL_LOG' && grep -q -- '-c \\\\dt' '$PSQL_LOG'"

: > "$PSQL_LOG"
out_tbl="$(cd "$P" && PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@localhost:5432/app' .agent/scripts/kit-db schema public.employees 2>&1)"
check "kit-db schema public.employees inspects valid identifier" \
  "printf '%s' \"\$out_tbl\" | grep -q 'FAKE_PSQL_OK' && grep -q -- '-c \\\\d+ public.employees' '$PSQL_LOG'"

: > "$PSQL_LOG"
out_exp="$(cd "$P" && PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' .agent/scripts/kit-db explain "SELECT id, 'DROP TABLE fake' AS note FROM employees WHERE company_id = '1';" 2>&1)"
check "kit-db explain allows safe SELECT (even with keywords inside string literals) and wraps in plain EXPLAIN (no ANALYZE)" \
  "printf '%s' \"\$out_exp\" | grep -q 'FAKE_PSQL_OK' && grep -q 'EXPLAIN (COSTS true) SELECT id' '$PSQL_LOG' && ! grep -qi 'ANALYZE' '$PSQL_LOG'"

# Reject unsafe DDL/DML/multi-statement/locking queries
bad_queries=(
  "DROP TABLE employees"
  "DELETE FROM employees WHERE id = 1"
  "UPDATE employees SET salary = 0"
  "INSERT INTO employees VALUES (1)"
  "TRUNCATE TABLE employees"
  "ALTER TABLE employees ADD COLUMN x int"
  "CREATE TABLE evil (id int)"
  "SELECT 1; DROP TABLE employees"
  "COMMIT; DROP TABLE employees"
  "SELECT * FROM employees FOR UPDATE"
  "SELECT * INTO backup_emp FROM employees"
  "EXPLAIN ANALYZE SELECT 1"
  "SELECT /* c */ 1; DELETE FROM employees"
  "WITH d AS (DELETE FROM employees RETURNING *) SELECT * FROM d"
  "SELECT pg_read_file('/etc/passwd')"
)
all_rejected=1
for q in "${bad_queries[@]}"; do
  : > "$PSQL_LOG"
  if (cd "$P" && PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' .agent/scripts/kit-db explain "$q" >/dev/null 2>&1); then
    printf '    UNEXPECTEDLY ALLOWED: %s\n' "$q" >&2
    all_rejected=0
  fi
  if [ -s "$PSQL_LOG" ]; then
    printf '    PSQL INVOKED FOR UNSAFE SQL: %s\n' "$q" >&2
    all_rejected=0
  fi
done
check "kit-db explain rejects all DDL/DML/multi-statement/CTE-write/FOR UPDATE/ANALYZE queries without invoking psql" "[ $all_rejected -eq 1 ]"

# Reject bad table identifier
rc_tbl=0; (cd "$P" && PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' .agent/scripts/kit-db schema "users; DROP TABLE users" >/dev/null 2>&1) || rc_tbl=$?
check "kit-db schema rejects SQL injection in table name" "[ $rc_tbl -ne 0 ]"

# Reject non-local hosts & staging/prod environments
rc_h1=0; (cd "$P" && PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@prod.example.invalid:5432/app' .agent/scripts/kit-db schema >/dev/null 2>&1) || rc_h1=$?
rc_h2=0; (cd "$P" && PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@10.0.0.5:5432/app' .agent/scripts/kit-db schema >/dev/null 2>&1) || rc_h2=$?
rc_h3=0; (cd "$P" && PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='host=db.internal dbname=app' .agent/scripts/kit-db schema >/dev/null 2>&1) || rc_h3=$?
rc_h4=0; (cd "$P" && PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app?hostaddr=10.0.0.9' .agent/scripts/kit-db schema >/dev/null 2>&1) || rc_h4=$?
rc_env=0; (cd "$P" && PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_ENV=prod KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' .agent/scripts/kit-db schema >/dev/null 2>&1) || rc_env=$?
check "kit-db refuses non-local hosts (FQDN, private IP, conninfo, ?hostaddr=) and KIT_ENV=prod" \
  "[ $rc_h1 -ne 0 ] && [ $rc_h2 -ne 0 ] && [ $rc_h3 -ne 0 ] && [ $rc_h4 -ne 0 ] && [ $rc_env -ne 0 ]"

printf '\nregressions-mcp: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
