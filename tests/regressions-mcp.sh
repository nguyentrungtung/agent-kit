#!/usr/bin/env bash
# Offline regression suite for kit-mcp (profiles, HTTP transport, multi-harness sync, secret refusal,
# ownership/error handling, Codex env forwarding & collision safety), MCP modules (serena, codegraph,
# context7, browser-qa, postgres-mcp), and kit-db read-only guardrails.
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
# Invoke commands/functions directly with quoted arguments (never eval) so workdirs with spaces or apostrophes work.
check() {
  local name="$1"; shift
  if "$@"; then
    printf '  ok   %s\n' "$name"
    pass=$((pass + 1))
  else
    printf '  FAIL %s\n' "$name"
    fail=$((fail + 1))
  fi
}

fresh() { rm -rf "$1"; mkdir -p "$1"; }

jq_ok() { local expr="$1" file="$2"; jq -e "$expr" "$file" >/dev/null 2>&1; }
str_has() { local text="$1" pat="$2"; printf '%s\n' "$text" | grep -Fq -- "$pat"; }
str_has_e() { local text="$1" pat="$2"; printf '%s\n' "$text" | grep -Eq -- "$pat"; }
str_lacks() { local text="$1" pat="$2"; ! printf '%s\n' "$text" | grep -Fq -- "$pat"; }
file_has() { local file="$1" pat="$2"; grep -Fq -- "$pat" "$file"; }
file_has_e() { local file="$1" pat="$2"; grep -Eq -- "$pat" "$file"; }
file_has_x() { local file="$1" line="$2"; grep -Fxq -- "$line" "$file"; }
file_lacks() { local file="$1" pat="$2"; ! grep -Fq -- "$pat" "$file"; }
toml_valid() {
  local file="$1"
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import tomllib' 2>/dev/null; then
    python3 -c 'import sys, tomllib; tomllib.loads(open(sys.argv[1], "r", encoding="utf-8").read())' "$file"
  else
    # Fallback check: no duplicate [mcp_servers.<k>] headers
    ! awk '/^[[:space:]]*\[mcp_servers\.[^]]+\][[:space:]]*$/ { if (seen[$0]++) exit 0 } END { exit 1 }' "$file"
  fi
}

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
env -u CONTEXT7_API_KEY "$KIT" init "$P" --stack python \
  --modules codegraph,serena,context7,browser-qa,postgres-mcp \
  --harness claude,gemini,codex,antigravity \
  --yes --no-deps --no-setup --no-tools >"$P.init.log" 2>&1

check "serena mcp.json uses valid upstream --context ide --mode planning (no invalid read-only mode)" \
  jq_ok '.mcpServers.serena.args | (index("--context") != null and .[index("--context")+1] == "ide") and (index("--mode") != null and .[index("--mode")+1] == "planning") and (index("read-only") == null)' \
  "$P/.agent/plugins/serena/mcp.json"
check "serena mcp.meta.json sets profile=lsp, read_only=true, and complete mutating deny_tools" \
  jq_ok '.profile == "lsp" and .read_only == true and (.deny_tools | index("replace_symbol_body") != null and index("create_text_file") != null and index("replace_in_files") != null and index("safe_delete_symbol") != null and index("execute_shell_command") != null and index("write_memory") != null)' \
  "$P/.agent/plugins/serena/mcp.meta.json"
_check_serena_summary() {
  file_has_e "$P/.agent/plugins/serena/agent-summary.md" '[Rr]ead-only' \
    && file_has "$P/.agent/plugins/serena/agent-summary.md" '--context ide --mode planning' \
    && file_lacks "$P/.agent/plugins/serena/agent-summary.md" '--mode read-only' \
    && file_has "$P/.agent/plugins/serena/agent-summary.md" 'typescript-lsp' \
    && file_has "$P/.agent/plugins/serena/agent-summary.md" 'jdtls-lsp'
}
check "serena agent-summary mentions read-only (--context ide --mode planning) and Claude native LSP" _check_serena_summary

check "codegraph mcp.meta.json sets profile=core and read_only=true" \
  jq_ok '.profile == "core" and .read_only == true and (.allow_tools | index("codegraph_explore") != null)' \
  "$P/.agent/plugins/codegraph/mcp.meta.json"
_check_codegraph_rule() {
  file_has "$P/.agent/rules/core/code-intelligence.md" 'projectPath' \
    && file_has "$P/.agent/rules/core/code-intelligence.md" 'codegraph affected'
}
check "codegraph rule covers worktree projectPath and codegraph affected" _check_codegraph_rule

_check_context7_meta() {
  jq_ok '.mcpServers.context7.url == "https://mcp.context7.com/mcp" and .mcpServers.context7.headers.Authorization == "Bearer ${CONTEXT7_API_KEY}"' "$P/.agent/plugins/context7/mcp.json" \
    && jq_ok '.profile == "core" and .transport == "http" and .read_only == true and (.env_optional | index("CONTEXT7_API_KEY") != null)' "$P/.agent/plugins/context7/mcp.meta.json"
}
check "context7 uses Streamable HTTP URL, env-backed optional auth header, and profile=core" _check_context7_meta

_check_bqa_meta() {
  jq_ok '.mcpServers["chrome-devtools"].args | index("--headless") != null and index("--slim") != null' "$P/.agent/plugins/browser-qa/mcp.json" \
    && jq_ok '.profile == "ui-debug" and .read_only == true' "$P/.agent/plugins/browser-qa/mcp.meta.json"
}
check "browser-qa configures chrome-devtools --headless --slim (profile ui-debug)" _check_bqa_meta
_check_bqa_rule() {
  file_has "$P/.agent/rules/core/browser-qa.md" '@playwright/cli' \
    && file_has "$P/.agent/rules/core/browser-qa.md" 'cmd_e2e' \
    && file_has "$P/.agent/rules/core/browser-qa.md" '127.0.0.1'
}
check "browser-qa rule recommends @playwright/cli + cmd_e2e and localhost-only" _check_bqa_rule

_check_pg_meta() {
  jq_ok '.mcpServers["postgres-mcp"].command == "uvx" and (.mcpServers["postgres-mcp"].args | index("--access-mode=restricted") != null) and .mcpServers["postgres-mcp"].env.DATABASE_URI == "${KIT_DEV_DB_RO_URI}"' "$P/.agent/plugins/postgres-mcp/mcp.json" \
    && jq_ok '.profile == "db" and .read_only == true and (.env_required | index("KIT_DEV_DB_RO_URI") != null)' "$P/.agent/plugins/postgres-mcp/mcp.meta.json"
}
check "postgres-mcp uses crystaldba restricted mode + env placeholder (profile db)" _check_pg_meta
_check_pg_rule() {
  file_has "$P/.agent/rules/core/postgres-mcp.md" 'kit_ai_ro' \
    && file_has "$P/.agent/rules/core/postgres-mcp.md" 'default_transaction_read_only = on' \
    && file_has "$P/.agent/rules/core/postgres-mcp.md" '@modelcontextprotocol/server-postgres'
}
check "postgres-mcp rule documents kit_ai_ro and forbids deprecated server-postgres" _check_pg_rule

doc_out="$(cd "$P" && env -u CONTEXT7_API_KEY PATH="$STUBBIN:$PATH" .agent/scripts/kit-doctor 2>&1 || true)"
_check_doctor() {
  str_has "$doc_out" 'context7 HTTP MCP' \
    && str_has "$doc_out" 'playwright-cli available' \
    && str_has "$doc_out" 'postgres-mcp'
}
check "kit-doctor runs cleanly with all new MCP modules" _check_doctor

printf '\n== 2. kit-mcp status: HTTP transport, env-missing, >3 server warning ==\n'
st_unset="$(cd "$P" && env -u KIT_DEV_DB_RO_URI -u CONTEXT7_API_KEY PATH="$STUBBIN:$PATH" .agent/scripts/kit-mcp status 2>&1)"
check "HTTP server context7 shows http transport and available (NOT MISSING)" \
  str_has_e "$st_unset" '^context7[[:space:]]+core[[:space:]]+http[[:space:]]+yes[[:space:]]+available[[:space:]]+https://mcp\.context7\.com/mcp'
check "postgres-mcp shows env-missing when KIT_DEV_DB_RO_URI is unset" \
  str_has_e "$st_unset" '^postgres-mcp[[:space:]]+db[[:space:]]+stdio[[:space:]]+yes[[:space:]]+env-missing'
check "status warns when >3 servers are active" \
  str_has_e "$st_unset" '5 active MCP servers \(>3\)'

st_set="$(cd "$P" && env -u CONTEXT7_API_KEY KIT_DEV_DB_RO_URI='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' PATH="$STUBBIN:$PATH" .agent/scripts/kit-mcp status 2>&1)"
check "postgres-mcp shows available when KIT_DEV_DB_RO_URI is set, uvx exists, and Codex maps DATABASE_URI" \
  str_has_e "$st_set" '^postgres-mcp[[:space:]]+db[[:space:]]+stdio[[:space:]]+yes[[:space:]]+available'

printf '\n== 3. Merge precedence + multi-harness sync + Claude deny_tools + Codex env forwarding ==\n'
cat > "$P/.mcp.json" <<'EOF'
{
  "mcpServers": {
    "user-custom": { "command": "echo", "args": ["keep-me"] },
    "serena": { "type": "stdio", "command": "uvx", "args": ["serena", "old-stale-arg"] }
  }
}
EOF
mkdir -p "$P/.claude"
cat > "$P/.claude/settings.local.json" <<'EOF'
{
  "permissions": {
    "allow": ["Read(/tmp/keep-wt/**)"],
    "deny": ["Read(./user-secret.txt)"]
  }
}
EOF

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

mkdir -p "$P/.codex"
cat > "$P/.codex/config.toml" <<'EOF'
model = "gpt-5"

[mcp_servers.user_manual]
command = "echo"
args = ["manual-top"]
EOF

mkdir -p "$P/.agents/plugins/agent-kit-mcp"
cat > "$P/.agents/plugins/agent-kit-mcp/mcp_config.json" <<'EOF'
{
  "mcpServers": {
    "user-agy": { "command": "echo", "args": ["keep-agy"] }
  }
}
EOF

(cd "$P" && env -u CONTEXT7_API_KEY .agent/scripts/kit-mcp sync --target all >/dev/null 2>&1)

check "merge precedence fixed: stale serena updated to --mode planning while user-custom preserved" \
  jq_ok '(.mcpServers.serena.args | index("planning") != null) and (.mcpServers.serena.args | index("old-stale-arg") == null) and .mcpServers["user-custom"].args[0] == "keep-me"' \
  "$P/.mcp.json"
check "claude sync enforces serena deny_tools in .claude/settings.local.json permissions.deny while keeping user rules" \
  jq_ok '(.permissions.allow | index("Read(/tmp/keep-wt/**)") != null) and (.permissions.deny | index("Read(./user-secret.txt)") != null and index("mcp__serena__create_text_file") != null and index("mcp__serena__replace_symbol_body") != null and index("mcp__serena__execute_shell_command") != null)' \
  "$P/.claude/settings.local.json"
check "claude .mcp.json renders anonymous context7 (no auth header when CONTEXT7_API_KEY unset)" \
  jq_ok '.mcpServers.context7.type == "http" and .mcpServers.context7.url == "https://mcp.context7.com/mcp" and (.mcpServers.context7.headers == null)' \
  "$P/.mcp.json"

check "gemini settings maps url->httpUrl, allow->includeTools, deny->excludeTools and preserves context+hooks+user server" \
  jq_ok '.context.fileName[0] == "AGENTS.md" and (.hooks.BeforeTool | length == 1) and .mcpServers["user-gemini"].args[0] == "keep-gemini" and .mcpServers.context7.httpUrl == "https://mcp.context7.com/mcp" and (.mcpServers.context7.url == null) and (.mcpServers.context7.headers == null) and (.mcpServers.context7.includeTools | index("query-docs") != null) and (.mcpServers.serena.excludeTools | index("replace_symbol_body") != null and index("create_text_file") != null)' \
  "$P/.gemini/settings.json"

_check_codex_sync() {
  toml_valid "$P/.codex/config.toml" \
    && file_has "$P/.codex/config.toml" 'model = "gpt-5"' \
    && file_has "$P/.codex/config.toml" '[mcp_servers.user_manual]' \
    && file_has_x "$P/.codex/config.toml" '# kit:mcp:start' \
    && file_has_x "$P/.codex/config.toml" '# kit:mcp:end' \
    && file_has "$P/.codex/config.toml" '[mcp_servers.context7]' \
    && file_has "$P/.codex/config.toml" 'url = "https://mcp.context7.com/mcp"' \
    && file_lacks "$P/.codex/config.toml" 'bearer_token_env_var = "CONTEXT7_API_KEY"' \
    && file_has "$P/.codex/config.toml" 'enabled_tools = ["resolve-library-id", "query-docs"]' \
    && file_has "$P/.codex/config.toml" 'disabled_tools = ["replace_symbol_body"' \
    && file_has "$P/.codex/config.toml" 'env_vars = ["KIT_DEV_DB_RO_URI"]' \
    && file_lacks "$P/.codex/config.toml" 'DATABASE_URI = "${KIT_DEV_DB_RO_URI}"'
}
check "codex config.toml renders valid TOML blocks, env_vars wrapper for postgres-mcp, and preserves manual config" _check_codex_sync

# Live execution check: Codex launch wrapper for postgres-mcp delivers parent KIT_DEV_DB_RO_URI as child DATABASE_URI
_check_codex_pg_runtime() {
  local probe_bin="$WORK/pg-probe-bin" got_set got_unset
  mkdir -p "$probe_bin"
  cat > "$probe_bin/uvx" <<'EOF'
#!/bin/sh
printf 'DATABASE_URI=%s|ARGS=%s\n' "${DATABASE_URI:-<UNSET>}" "$*"
EOF
  chmod +x "$probe_bin/uvx"
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import tomllib' 2>/dev/null; then
    got_set="$(PATH="$probe_bin:$PATH" KIT_DEV_DB_RO_URI='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' python3 -c '
import os, subprocess, sys, tomllib
cfg = tomllib.loads(open(sys.argv[1], "r", encoding="utf-8").read())
srv = cfg["mcp_servers"]["postgres-mcp"]
assert srv["env_vars"] == ["KIT_DEV_DB_RO_URI"], srv
child_env = {"PATH": os.environ["PATH"]}
for v in srv["env_vars"]:
    if v in os.environ:
        child_env[v] = os.environ[v]
out = subprocess.check_output([srv["command"], *srv["args"]], env=child_env, text=True)
print(out, end="")
' "$P/.codex/config.toml")"
    got_unset="$(PATH="$probe_bin:$PATH" env -u KIT_DEV_DB_RO_URI python3 -c '
import os, subprocess, sys, tomllib
cfg = tomllib.loads(open(sys.argv[1], "r", encoding="utf-8").read())
srv = cfg["mcp_servers"]["postgres-mcp"]
child_env = {"PATH": os.environ["PATH"]}
out = subprocess.check_output([srv["command"], *srv["args"]], env=child_env, text=True)
print(out, end="")
' "$P/.codex/config.toml")"
    [ "$got_set" = "DATABASE_URI=postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app|ARGS=postgres-mcp --access-mode=restricted" ] \
      && [ "$got_unset" = "DATABASE_URI=<UNSET>|ARGS=postgres-mcp --access-mode=restricted" ] \
      && file_lacks "$P/.codex/config.toml" 'aaaaaaaaaaaaaaaa'
  else
    file_has "$P/.codex/config.toml" 'export DATABASE_URI=\"$KIT_DEV_DB_RO_URI\"'
  fi
}
check "codex postgres-mcp wrapper delivers DATABASE_URI from KIT_DEV_DB_RO_URI at launch without writing URI to TOML" _check_codex_pg_runtime

# Verify status detects unmapped Codex child env (both literal placeholder and bare env_vars without child mapping)
_check_codex_status_env_detect() {
  local bak="$WORK/codex-bak.toml" st_bad1 st_bad2
  cp "$P/.codex/config.toml" "$bak"
  cat > "$P/.codex/config.toml" <<'EOF'
# kit:mcp:start
[mcp_servers.postgres-mcp]
command = "uvx"
args = ["postgres-mcp", "--access-mode=restricted"]
env_vars = ["KIT_DEV_DB_RO_URI"]
# kit:mcp:end
EOF
  st_bad1="$(cd "$P" && env -u CONTEXT7_API_KEY KIT_DEV_DB_RO_URI='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' PATH="$STUBBIN:$PATH" .agent/scripts/kit-mcp status 2>&1)"
  cat > "$P/.codex/config.toml" <<'EOF'
# kit:mcp:start
[mcp_servers.postgres-mcp]
command = "uvx"
args = ["postgres-mcp", "--access-mode=restricted"]

[mcp_servers.postgres-mcp.env]
DATABASE_URI = "${KIT_DEV_DB_RO_URI}"
# kit:mcp:end
EOF
  st_bad2="$(cd "$P" && env -u CONTEXT7_API_KEY KIT_DEV_DB_RO_URI='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' PATH="$STUBBIN:$PATH" .agent/scripts/kit-mcp status 2>&1)"
  mv "$bak" "$P/.codex/config.toml"
  str_has "$st_bad1" 'env-unmapped' && str_has "$st_bad1" 'DATABASE_URI' \
    && str_has "$st_bad2" 'env-unmapped' && str_has "$st_bad2" 'DATABASE_URI'
}
check "kit-mcp status flags Codex when parent var is set but child DATABASE_URI is unmapped or literal" _check_codex_status_env_detect

# Append manual user config AFTER # kit:mcp:end to test middle-block replacement preserves both sides
printf '\n[profiles.manual_footer]\napproval_policy = "on-request"\n' >> "$P/.codex/config.toml"

_check_agy_sync() {
  jq_ok '.name == "agent-kit-mcp"' "$P/.agents/plugins/agent-kit-mcp/plugin.json" \
    && jq_ok '.mcpServers.context7.url == "https://mcp.context7.com/mcp" and (.mcpServers.context7.type == null) and (.mcpServers.context7.headers == null) and (.mcpServers.context7.variables == null) and .mcpServers.codegraph.command == "codegraph" and .mcpServers["user-agy"].args[0] == "keep-agy"' "$P/.agents/plugins/agent-kit-mcp/mcp_config.json"
}
check "antigravity plugin bundle created with plugin.json, Streamable HTTP url, no variables in anon mode, and user-agy preserved" _check_agy_sync

# Keyed Context7 mode: exporting CONTEXT7_API_KEY activates env-backed auth on Claude/Gemini/Codex and Antigravity plugin variables without writing the literal key
_check_context7_keyed_and_anon() {
  local st_keyed_before st_agy_missing_vars agy_bak="$WORK/agy-vars-bak.json"
  st_keyed_before="$(cd "$P" && CONTEXT7_API_KEY='aaaaaaaaaaaaaaaaaaaaaaaa' PATH="$STUBBIN:$PATH" .agent/scripts/kit-mcp status 2>&1)"
  (cd "$P" && CONTEXT7_API_KEY='aaaaaaaaaaaaaaaaaaaaaaaa' .agent/scripts/kit-mcp sync --target all >/dev/null 2>&1)
  local keyed_ok=0
  if str_has "$st_keyed_before" 'run .agent/scripts/kit-mcp sync' \
    && jq_ok '.mcpServers.context7.headers.Authorization == "Bearer ${CONTEXT7_API_KEY}"' "$P/.mcp.json" \
    && jq_ok '.mcpServers.context7.headers.Authorization == "Bearer ${CONTEXT7_API_KEY}"' "$P/.gemini/settings.json" \
    && jq_ok '.mcpServers.context7.headers.Authorization == "Bearer ${CONTEXT7_API_KEY}" and (.mcpServers.context7.variables | type == "array" and any(.name == "CONTEXT7_API_KEY" and (.title | length > 0) and (.description | length > 0)))' "$P/.agents/plugins/agent-kit-mcp/mcp_config.json" \
    && file_has "$P/.codex/config.toml" 'bearer_token_env_var = "CONTEXT7_API_KEY"' \
    && file_lacks "$P/.mcp.json" 'aaaaaaaaaaaaaaaaaaaaaaaa' \
    && file_lacks "$P/.agents/plugins/agent-kit-mcp/mcp_config.json" 'aaaaaaaaaaaaaaaaaaaaaaaa' \
    && file_lacks "$P/.codex/config.toml" 'aaaaaaaaaaaaaaaaaaaaaaaa'; then
    keyed_ok=1
  fi
  # kit-mcp status must flag stale Antigravity config that has ${CONTEXT7_API_KEY} header without variables declaration
  cp "$P/.agents/plugins/agent-kit-mcp/mcp_config.json" "$agy_bak"
  jq 'del(.mcpServers.context7.variables)' "$agy_bak" > "$P/.agents/plugins/agent-kit-mcp/mcp_config.json"
  st_agy_missing_vars="$(cd "$P" && CONTEXT7_API_KEY='aaaaaaaaaaaaaaaaaaaaaaaa' PATH="$STUBBIN:$PATH" .agent/scripts/kit-mcp status 2>&1)"
  mv "$agy_bak" "$P/.agents/plugins/agent-kit-mcp/mcp_config.json"
  # Re-sync anonymously when key is unset
  (cd "$P" && env -u CONTEXT7_API_KEY .agent/scripts/kit-mcp sync --target all >/dev/null 2>&1)
  [ "$keyed_ok" -eq 1 ] \
    && str_has "$st_agy_missing_vars" 'run .agent/scripts/kit-mcp sync' \
    && jq_ok '.mcpServers.context7.headers == null' "$P/.mcp.json" \
    && jq_ok '.mcpServers.context7.headers == null and .mcpServers.context7.variables == null' "$P/.agents/plugins/agent-kit-mcp/mcp_config.json" \
    && file_lacks "$P/.codex/config.toml" 'bearer_token_env_var = "CONTEXT7_API_KEY"' \
    && file_has "$P/.agent/plugins/context7/agent-summary.md" 'Antigravity' \
    && file_has "$P/.agent/plugins/context7/doctor.sh" 'Antigravity'
}
check "context7 uses env auth on Claude/Gemini/Codex, declares Antigravity plugin variables when keyed, and stays anonymous when unset" _check_context7_keyed_and_anon

printf '\n== 4. Profile switching (list / use / reset) + --prune + validation ordering ==\n'
plist="$(cd "$P" && .agent/scripts/kit-mcp profile list 2>&1)"
_check_plist() {
  str_has_e "$plist" '^core ' && str_has_e "$plist" '^lsp ' && str_has_e "$plist" '^ui-debug ' && str_has_e "$plist" '^db '
}
check "profile list displays core, lsp, ui-debug, db" _check_plist

(cd "$P" && env -u CONTEXT7_API_KEY .agent/scripts/kit-mcp profile use core --target all >/dev/null 2>&1)
_check_profile_core() {
  file_has_x "$P/.agent/local/mcp-profiles" 'core' \
    && jq_ok '.mcpServers.codegraph and .mcpServers.context7 and (.mcpServers.serena == null) and (.mcpServers["chrome-devtools"] == null) and (.mcpServers["postgres-mcp"] == null) and .mcpServers["user-custom"]' "$P/.mcp.json" \
    && jq_ok '(.permissions.deny | index("Read(./user-secret.txt)") != null and index("mcp__serena__create_text_file") == null)' "$P/.claude/settings.local.json" \
    && jq_ok '.mcpServers.codegraph and .mcpServers.context7 and (.mcpServers.serena == null) and .mcpServers["user-gemini"] and (.hooks.BeforeTool | length == 1)' "$P/.gemini/settings.json" \
    && jq_ok '.mcpServers.codegraph and .mcpServers.context7 and (.mcpServers.serena == null) and .mcpServers["user-agy"]' "$P/.agents/plugins/agent-kit-mcp/mcp_config.json" \
    && file_has "$P/.codex/config.toml" '[mcp_servers.context7]' \
    && file_lacks "$P/.codex/config.toml" '[mcp_servers.serena]' \
    && file_has "$P/.codex/config.toml" '[mcp_servers.user_manual]' \
    && file_has "$P/.codex/config.toml" '[profiles.manual_footer]'
}
check "profile use core prunes non-core servers & serena Claude deny rules while keeping user entries" _check_profile_core

st_core="$(cd "$P" && env -u CONTEXT7_API_KEY PATH="$STUBBIN:$PATH" .agent/scripts/kit-mcp status 2>&1)"
check "status has NO >3 server warning when narrowed to core (2 active servers)" \
  str_lacks "$st_core" 'may bloat context'

# browser-qa setup.sh honors selected MCP profile (does NOT bypass with --server)
_check_bqa_setup_profile() {
  (cd "$P" && env -u CONTEXT7_API_KEY bash "$ROOT/modules/browser-qa/setup.sh" >/dev/null 2>&1)
  jq_ok '.mcpServers["chrome-devtools"] == null' "$P/.mcp.json" || return 1
  (cd "$P" && env -u CONTEXT7_API_KEY .agent/scripts/kit-mcp profile use core,ui-debug --target all >/dev/null 2>&1)
  (cd "$P" && env -u CONTEXT7_API_KEY bash "$ROOT/modules/browser-qa/setup.sh" >/dev/null 2>&1)
  jq_ok '.mcpServers["chrome-devtools"] != null and (.mcpServers.serena == null) and (.mcpServers["postgres-mcp"] == null)' "$P/.mcp.json"
}
check "browser-qa setup.sh keeps chrome-devtools disabled under core and enabled under core,ui-debug" _check_bqa_setup_profile

# Profile validation before saving: bogus --target must NOT overwrite .agent/local/mcp-profiles
_check_profile_validate_first() {
  local rc1=0 rc2=0
  (cd "$P" && .agent/scripts/kit-mcp profile use db --target bogus >/dev/null 2>&1) || rc1=$?
  file_has_x "$P/.agent/local/mcp-profiles" 'core,ui-debug' || return 1
  (cd "$P" && .agent/scripts/kit-mcp profile reset --target bogus >/dev/null 2>&1) || rc2=$?
  [ "$rc1" -ne 0 ] && [ "$rc2" -ne 0 ] && file_has_x "$P/.agent/local/mcp-profiles" 'core,ui-debug'
}
check "profile use/reset reject invalid --target BEFORE saving .agent/local/mcp-profiles" _check_profile_validate_first

# Partial sync failure in profile use must report partial sync and NOT save the new profile
_check_profile_partial_fail() {
  local bak="$WORK/gem-bak.json" out="" rc=0
  cp "$P/.gemini/settings.json" "$bak"
  printf '{corrupt json' > "$P/.gemini/settings.json"
  out="$(cd "$P" && .agent/scripts/kit-mcp profile use db --target all 2>&1)" || rc=$?
  mv "$bak" "$P/.gemini/settings.json"
  [ "$rc" -ne 0 ] \
    && file_has_x "$P/.agent/local/mcp-profiles" 'core,ui-debug' \
    && str_has "$out" 'partial sync' \
    && str_has "$out" 'failed: gemini'
}
check "profile use does not save selection on partial sync failure and reports failed targets" _check_profile_partial_fail

(cd "$P" && env -u CONTEXT7_API_KEY .agent/scripts/kit-mcp profile reset --target all >/dev/null 2>&1)
_check_profile_reset() {
  file_has_x "$P/.agent/local/mcp-profiles" 'core' \
    && jq_ok '.mcpServers.codegraph and .mcpServers.context7 and (.mcpServers["chrome-devtools"] == null)' "$P/.mcp.json"
}
check "profile reset returns to core and prunes chrome-devtools" _check_profile_reset

printf '\n== 5. Secret-literal sync refusal (zero-entropy test fixtures) ==\n'
S="$WORK/mcp-secrets"
fresh "$S"
(cd "$S" && git init -q -b main && touch app.py)
"$KIT" init "$S" --stack python --modules none --harness claude --yes --no-deps --no-setup --no-tools >/dev/null 2>&1
mkdir -p "$S/.agent/plugins/badsec"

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
_check_s1() { [ "$rc_s1" -ne 0 ] && [ ! -e "$S/.mcp.json" ]; }
check "refuses sync when env contains literal API key" _check_s1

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
_check_s2() { [ "$rc_s2" -ne 0 ] && [ ! -e "$S/.mcp.json" ]; }
check "refuses sync when headers.Authorization contains literal token" _check_s2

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
_check_s3() { [ "$rc_s3" -ne 0 ] && [ ! -e "$S/.mcp.json" ]; }
check "refuses sync when DATABASE_URI embeds literal password" _check_s3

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
_check_s4() { [ "$rc_s4" -ne 0 ] && [ ! -e "$S/.mcp.json" ]; }
check "refuses sync when args contain --api-key literal" _check_s4

cat > "$S/.agent/plugins/badsec/mcp.json" <<'EOF'
{
  "mcpServers": {
    "good-env": {
      "type": "http",
      "url": "https://mcp.example.invalid/mcp",
      "headers": {
        "Authorization": "Bearer ${CONTEXT7_API_KEY}",
        "X-Custom-Key": "${CUSTOM_API_KEY}"
      }
    }
  }
}
EOF
rc_s5=0; (cd "$S" && .agent/scripts/kit-mcp sync --target all >/dev/null 2>&1) || rc_s5=$?
_check_s5() {
  [ "$rc_s5" -eq 0 ] \
    && jq_ok '.mcpServers["good-env"].headers.Authorization == "Bearer ${CONTEXT7_API_KEY}"' "$S/.mcp.json" \
    && file_has "$S/.codex/config.toml" 'bearer_token_env_var = "CONTEXT7_API_KEY"' \
    && file_has "$S/.codex/config.toml" 'env_http_headers = { X-Custom-Key = "CUSTOM_API_KEY" }'
}
check "accepts \${ENV_VAR} placeholders in headers and maps Codex bearer_token_env_var + env_http_headers" _check_s5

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
_check_s6() {
  jq_ok '.mcpServers["inline-meta"]._kit == null' "$S/.agent/mcp.json" \
    && jq_ok '.mcpServers["inline-meta"]._kit == null' "$S/.mcp.json" \
    && jq_ok '.mcpServers["inline-meta"].includeTools == ["ping"]' "$S/.gemini/settings.json" \
    && file_has "$S/.codex/config.toml" 'enabled_tools = ["ping"]'
}
check "inline _kit metadata is stripped from .agent/mcp.json and .mcp.json and mapped to Gemini/Codex" _check_s6

printf '\n== 6. kit-mcp reliability: malformed plugin, error propagation, per-target ownership, Codex collisions & literal status ==\n'
R="$WORK/mcp-reliability"
fresh "$R"
(cd "$R" && git init -q -b main && touch app.py)
"$KIT" init "$R" --stack python --modules none --harness claude,gemini,codex,antigravity --yes --no-deps --no-setup --no-tools >/dev/null 2>&1

mkdir -p "$R/.agent/plugins/alpha" "$R/.agent/plugins/beta"
cat > "$R/.agent/plugins/alpha/mcp.json" <<'EOF'
{"mcpServers":{"srv-a":{"type":"stdio","command":"echo","args":["a"]}}}
EOF
cat > "$R/.agent/plugins/beta/mcp.json" <<'EOF'
{"mcpServers":{"srv-b":{"type":"stdio","command":"echo","args":["b"]}}}
EOF
(cd "$R" && .agent/scripts/kit-mcp sync --target all >/dev/null 2>&1)

# 6a. Malformed mcp.json or mcp.meta.json aborts sync --prune BEFORE pruning existing working entries
_check_malformed_plugin() {
  printf '{broken' > "$R/.agent/plugins/alpha/mcp.json"
  local rc1=0 rc2=0 rc_empty=0
  (cd "$R" && .agent/scripts/kit-mcp sync --target all --prune >/dev/null 2>&1) || rc1=$?
  jq_ok '.mcpServers["srv-a"] != null and .mcpServers["srv-b"] != null' "$R/.mcp.json" || return 1
  # Restore valid mcp.json, break mcp.meta.json
  printf '{"mcpServers":{"srv-a":{"type":"stdio","command":"echo","args":["a"]}}}\n' > "$R/.agent/plugins/alpha/mcp.json"
  printf '{broken' > "$R/.agent/plugins/alpha/mcp.meta.json"
  (cd "$R" && .agent/scripts/kit-mcp sync --target all --prune >/dev/null 2>&1) || rc2=$?
  jq_ok '.mcpServers["srv-a"] != null and .mcpServers["srv-b"] != null' "$R/.mcp.json" || return 1
  rm -f "$R/.agent/plugins/alpha/mcp.meta.json"
  # Valid empty mcpServers object succeeds (distinct from parse failure)
  mkdir -p "$R/.agent/plugins/emptyplug"
  printf '{"mcpServers":{}}\n' > "$R/.agent/plugins/emptyplug/mcp.json"
  (cd "$R" && .agent/scripts/kit-mcp sync --target all >/dev/null 2>&1) || rc_empty=$?
  rm -rf "$R/.agent/plugins/emptyplug"
  [ "$rc1" -ne 0 ] && [ "$rc2" -ne 0 ] && [ "$rc_empty" -eq 0 ]
}
check "malformed mcp.json or mcp.meta.json stops sync before pruning; empty mcpServers succeeds" _check_malformed_plugin

# 6b. Per-target ownership survives non-prune sync, single-target prune, AND failed target writes (Arch #3 + L590 + L563)
_check_per_target_ownership() {
  # Remove alpha plugin, run sync WITHOUT --prune: configs keep srv-a AND ownership keeps srv-a
  rm -rf "$R/.agent/plugins/alpha"
  (cd "$R" && .agent/scripts/kit-mcp sync --target all >/dev/null 2>&1)
  jq_ok '.mcpServers["srv-a"] != null' "$R/.mcp.json" || return 1
  jq_ok '.mcpServers["srv-a"] != null' "$R/.gemini/settings.json" || return 1
  jq_ok '(.targets.claude | index("srv-a") != null) and (.targets.gemini | index("srv-a") != null)' "$R/.agent/local/mcp-managed.json" || return 1

  # Prune ONLY Claude: Claude drops srv-a, Gemini retains ownership of srv-a
  (cd "$R" && .agent/scripts/kit-mcp sync --target claude --prune >/dev/null 2>&1)
  jq_ok '.mcpServers["srv-a"] == null and .mcpServers["srv-b"] != null' "$R/.mcp.json" || return 1
  jq_ok '.mcpServers["srv-a"] != null' "$R/.gemini/settings.json" || return 1
  jq_ok '(.targets.claude | index("srv-a") == null) and (.targets.gemini | index("srv-a") != null)' "$R/.agent/local/mcp-managed.json" || return 1

  # Corrupt Gemini JSON during prune: sync MUST fail AND keep Gemini ownership of srv-a for retry
  local gbak="$WORK/r-gem-bak.json" rc_fail=0
  cp "$R/.gemini/settings.json" "$gbak"
  printf '{broken json' > "$R/.gemini/settings.json"
  (cd "$R" && .agent/scripts/kit-mcp sync --target all --prune >/dev/null 2>&1) || rc_fail=$?
  [ "$rc_fail" -ne 0 ] || return 1
  jq_ok '.targets.gemini | index("srv-a") != null' "$R/.agent/local/mcp-managed.json" || return 1
  # Repair Gemini JSON (still containing srv-a) and retry sync --prune -> now srv-a is pruned cleanly!
  mv "$gbak" "$R/.gemini/settings.json"
  (cd "$R" && .agent/scripts/kit-mcp sync --target all --prune >/dev/null 2>&1)
  jq_ok '.mcpServers["srv-a"] == null and .mcpServers["srv-b"] != null' "$R/.gemini/settings.json" \
    && jq_ok '.mcpServers["srv-a"] == null and .mcpServers["srv-b"] != null' "$R/.agents/plugins/agent-kit-mcp/mcp_config.json" \
    && jq_ok '(.targets.gemini | index("srv-a") == null)' "$R/.agent/local/mcp-managed.json"
}
check "per-target ownership survives non-prune sync, single-target prune, and failed-harness retry" _check_per_target_ownership

# 6c. Error propagation for all 4 harnesses + unchanged sync returns 0
_check_error_propagation_all_targets() {
  local rc_unch=0 rc_c=0 rc_g=0 rc_x=0 rc_a=0
  (cd "$R" && .agent/scripts/kit-mcp sync --target all >/dev/null 2>&1) || rc_unch=$?
  [ "$rc_unch" -eq 0 ] || return 1

  local cb="$WORK/e-c" gb="$WORK/e-g" xb="$WORK/e-x" ab="$WORK/e-a"
  cp "$R/.mcp.json" "$cb"; cp "$R/.gemini/settings.json" "$gb"; cp "$R/.codex/config.toml" "$xb"; cp "$R/.agents/plugins/agent-kit-mcp/mcp_config.json" "$ab"

  printf '{bad' > "$R/.mcp.json"
  (cd "$R" && .agent/scripts/kit-mcp sync --target claude >/dev/null 2>&1) || rc_c=$?
  mv "$cb" "$R/.mcp.json"

  printf '{bad' > "$R/.gemini/settings.json"
  (cd "$R" && .agent/scripts/kit-mcp sync --target gemini >/dev/null 2>&1) || rc_g=$?
  mv "$gb" "$R/.gemini/settings.json"

  printf '# kit:mcp:start\n[mcp_servers.broken]\ncommand = "echo"\n' > "$R/.codex/config.toml"
  (cd "$R" && .agent/scripts/kit-mcp sync --target codex >/dev/null 2>&1) || rc_x=$?
  mv "$xb" "$R/.codex/config.toml"

  printf '{bad' > "$R/.agents/plugins/agent-kit-mcp/mcp_config.json"
  (cd "$R" && .agent/scripts/kit-mcp sync --target antigravity >/dev/null 2>&1) || rc_a=$?
  mv "$ab" "$R/.agents/plugins/agent-kit-mcp/mcp_config.json"

  [ "$rc_c" -ne 0 ] && [ "$rc_g" -ne 0 ] && [ "$rc_x" -ne 0 ] && [ "$rc_a" -ne 0 ]
}
check "sync returns 0 when unchanged and returns non-zero on invalid/corrupt config across all 4 harnesses" _check_error_propagation_all_targets

# 6d. Codex manual table collision: never appends duplicate [mcp_servers.<k>] table
_check_codex_manual_collision() {
  mkdir -p "$R/.agent/plugins/ctx"
  printf '{"mcpServers":{"context7":{"type":"http","url":"https://mcp.context7.com/mcp"}}}\n' > "$R/.agent/plugins/ctx/mcp.json"
  cat > "$R/.codex/config.toml" <<'EOF'
model = "gpt-5"

[mcp_servers.context7]
url = "https://manual.example.invalid/mcp"

[mcp_servers.other_manual]
command = "echo"
EOF
  local out
  out="$(cd "$R" && .agent/scripts/kit-mcp sync --target codex 2>&1)"
  rm -rf "$R/.agent/plugins/ctx"
  toml_valid "$R/.codex/config.toml" \
    && [ "$(grep -c '^\[mcp_servers\.context7\]$' "$R/.codex/config.toml")" -eq 1 ] \
    && file_has "$R/.codex/config.toml" 'url = "https://manual.example.invalid/mcp"' \
    && file_has "$R/.codex/config.toml" '[mcp_servers.other_manual]' \
    && file_has "$R/.codex/config.toml" '[mcp_servers.srv-b]' \
    && str_has "$out" 'manual [mcp_servers.context7]'
}
check "codex sync detects manual [mcp_servers.context7] collision, preserves valid TOML and manual tables" _check_codex_manual_collision

# 6e. Codex status compares server names literally (docs.v2 must NOT match [mcp_servers.docs-v2])
_check_codex_literal_status() {
  local D="$WORK/mcp-dots"
  fresh "$D"
  (cd "$D" && git init -q -b main && touch app.py)
  "$KIT" init "$D" --stack python --modules none --harness codex --yes --no-deps --no-setup --no-tools >/dev/null 2>&1
  mkdir -p "$D/.agent/plugins/dot" "$D/.codex"
  printf '{"mcpServers":{"docs.v2":{"type":"http","url":"https://mcp.example.invalid/mcp"}}}\n' > "$D/.agent/plugins/dot/mcp.json"
  printf '[mcp_servers.docs-v2]\nurl = "https://mcp.example.invalid/mcp"\n' > "$D/.codex/config.toml"
  local st_before st_after
  st_before="$(cd "$D" && .agent/scripts/kit-mcp status 2>&1)"
  (cd "$D" && .agent/scripts/kit-mcp sync --target codex >/dev/null 2>&1)
  st_after="$(cd "$D" && .agent/scripts/kit-mcp status 2>&1)"
  str_has "$st_before" 'run .agent/scripts/kit-mcp sync' \
    && str_lacks "$st_after" 'run .agent/scripts/kit-mcp sync' \
    && file_has "$D/.codex/config.toml" '[mcp_servers."docs.v2"]' \
    && toml_valid "$D/.codex/config.toml"
}
check "kit-mcp status matches Codex server names literally (docs.v2 does not match docs-v2)" _check_codex_literal_status

# 6f. Malformed plugin stops `profile use` and `profile reset` (including --target canonical) without deleting .agent/mcp.json
_check_profile_malformed_plugin() {
  local M="$WORK/mcp-prof-bad" rc_use=0 rc_rst=0
  fresh "$M"
  (cd "$M" && git init -q -b main && touch app.py)
  "$KIT" init "$M" --stack python --modules none --harness claude --yes --no-deps --no-setup --no-tools >/dev/null 2>&1
  mkdir -p "$M/.agent/plugins/goodp" "$M/.agent/plugins/badp"
  printf '{"mcpServers":{"good-srv":{"type":"stdio","command":"echo","args":["ok"]}}}\n' > "$M/.agent/plugins/goodp/mcp.json"
  (cd "$M" && .agent/scripts/kit-mcp profile use all --target canonical >/dev/null 2>&1)
  jq_ok '.mcpServers["good-srv"] != null' "$M/.agent/mcp.json" || return 1

  printf '{broken' > "$M/.agent/plugins/badp/mcp.json"
  (cd "$M" && .agent/scripts/kit-mcp profile use core --target canonical >/dev/null 2>&1) || rc_use=$?
  [ "$rc_use" -ne 0 ] || return 1
  jq_ok '.mcpServers["good-srv"] != null' "$M/.agent/mcp.json" || return 1
  file_has_x "$M/.agent/local/mcp-profiles" 'all' || return 1

  (cd "$M" && .agent/scripts/kit-mcp profile reset --target canonical >/dev/null 2>&1) || rc_rst=$?
  [ "$rc_rst" -ne 0 ] \
    && jq_ok '.mcpServers["good-srv"] != null' "$M/.agent/mcp.json" \
    && file_has_x "$M/.agent/local/mcp-profiles" 'all'
}
check "profile use/reset fail closed on malformed plugin and preserve existing .agent/mcp.json (--target canonical)" _check_profile_malformed_plugin

# 6g. Empty (0-byte) and multi-object JSON settings files are rejected across all harnesses (and prevent partial Claude sync)
_check_empty_json_rejected() {
  local E="$WORK/mcp-empty-json" rc_g=0 rc_a=0 rc_cm=0 rc_cl=0 rc_two=0
  fresh "$E"
  (cd "$E" && git init -q -b main && touch app.py)
  "$KIT" init "$E" --stack python --modules none --harness claude,gemini,antigravity --yes --no-deps --no-setup --no-tools >/dev/null 2>&1
  mkdir -p "$E/.agent/plugins/p1" "$E/.gemini" "$E/.claude" "$E/.agents/plugins/agent-kit-mcp"
  printf '{"mcpServers":{"p1":{"type":"stdio","command":"echo","args":["1"]}}}\n' > "$E/.agent/plugins/p1/mcp.json"
  printf '{"deny_tools":["write_file"]}\n' > "$E/.agent/plugins/p1/mcp.meta.json"

  : > "$E/.gemini/settings.json"
  (cd "$E" && .agent/scripts/kit-mcp sync --target gemini >/dev/null 2>&1) || rc_g=$?
  printf '{}\n' > "$E/.gemini/settings.json"

  : > "$E/.agents/plugins/agent-kit-mcp/mcp_config.json"
  (cd "$E" && .agent/scripts/kit-mcp sync --target antigravity >/dev/null 2>&1) || rc_a=$?

  : > "$E/.mcp.json"
  (cd "$E" && .agent/scripts/kit-mcp sync --target claude >/dev/null 2>&1) || rc_cm=$?
  rm -f "$E/.mcp.json"

  # Empty .claude/settings.local.json must fail Claude sync WITHOUT creating/updating .mcp.json
  : > "$E/.claude/settings.local.json"
  (cd "$E" && .agent/scripts/kit-mcp sync --target claude >/dev/null 2>&1) || rc_cl=$?
  [ ! -e "$E/.mcp.json" ] || return 1

  # Two JSON objects in a settings file must also be rejected
  printf '{}\n{}\n' > "$E/.gemini/settings.json"
  (cd "$E" && .agent/scripts/kit-mcp sync --target gemini >/dev/null 2>&1) || rc_two=$?

  [ "$rc_g" -ne 0 ] && [ "$rc_a" -ne 0 ] && [ "$rc_cm" -ne 0 ] && [ "$rc_cl" -ne 0 ] && [ "$rc_two" -ne 0 ]
}
check "sync rejects empty (0-byte) and multi-object JSON configs across Gemini, Antigravity, and Claude (no partial Claude sync)" _check_empty_json_rejected

# 6h. Claude two-phase deny commit: never remove old denies before .mcp.json succeeds; roll back new denies on .mcp.json failure
_check_claude_deny_twophase() {
  local C="$WORK/mcp-claude-2p" mv_bin="$WORK/mv-fail-mcp" real_mv rc_prune=0 rc_swap=0
  real_mv="$(command -v mv)"
  fresh "$C"
  mkdir -p "$mv_bin"
  cat > "$mv_bin/mv" <<EOF
#!/bin/sh
for a in "\$@"; do
  case "\$a" in
    */.mcp.json|.mcp.json) exit 1 ;;
  esac
done
exec "$real_mv" "\$@"
EOF
  chmod +x "$mv_bin/mv"

  (cd "$C" && git init -q -b main && touch app.py)
  "$KIT" init "$C" --stack python --modules none --harness claude --yes --no-deps --no-setup --no-tools >/dev/null 2>&1
  mkdir -p "$C/.agent/plugins/oldp"
  printf '{"mcpServers":{"old-srv":{"type":"stdio","command":"echo","args":["old"]}}}\n' > "$C/.agent/plugins/oldp/mcp.json"
  printf '{"profile":"lsp","deny_tools":["old_write"]}\n' > "$C/.agent/plugins/oldp/mcp.meta.json"
  (cd "$C" && .agent/scripts/kit-mcp sync --target claude >/dev/null 2>&1)
  jq_ok '.permissions.deny | index("mcp__old-srv__old_write") != null' "$C/.claude/settings.local.json" || return 1

  # 1) Prune fails on .mcp.json replacement -> old server AND old deny MUST remain intact
  (cd "$C" && PATH="$mv_bin:$PATH" .agent/scripts/kit-mcp profile use core --target claude >/dev/null 2>&1) || rc_prune=$?
  [ "$rc_prune" -ne 0 ] || return 1
  jq_ok '.mcpServers["old-srv"] != null' "$C/.mcp.json" || return 1
  jq_ok '.permissions.deny | index("mcp__old-srv__old_write") != null' "$C/.claude/settings.local.json" || return 1

  # 2) Add new server with deny + prune old server while .mcp.json replacement fails -> old deny kept AND new deny rolled back
  mkdir -p "$C/.agent/plugins/newp"
  printf '{"mcpServers":{"new-srv":{"type":"stdio","command":"echo","args":["new"]}}}\n' > "$C/.agent/plugins/newp/mcp.json"
  printf '{"profile":"core","deny_tools":["new_write"]}\n' > "$C/.agent/plugins/newp/mcp.meta.json"
  (cd "$C" && PATH="$mv_bin:$PATH" .agent/scripts/kit-mcp profile use core --target claude >/dev/null 2>&1) || rc_swap=$?
  [ "$rc_swap" -ne 0 ] || return 1
  jq_ok '.mcpServers["old-srv"] != null and .mcpServers["new-srv"] == null' "$C/.mcp.json" || return 1
  jq_ok '(.permissions.deny | index("mcp__old-srv__old_write") != null) and (.permissions.deny | index("mcp__new-srv__new_write") == null)' "$C/.claude/settings.local.json" || return 1

  # 3) Retry with working mv -> new-srv + new deny applied, old-srv + old deny pruned cleanly
  (cd "$C" && .agent/scripts/kit-mcp profile use core --target claude >/dev/null 2>&1) \
    && jq_ok '.mcpServers["new-srv"] != null and .mcpServers["old-srv"] == null' "$C/.mcp.json" \
    && jq_ok '(.permissions.deny | index("mcp__new-srv__new_write") != null) and (.permissions.deny | index("mcp__old-srv__old_write") == null)' "$C/.claude/settings.local.json"
}
check "claude sync defers deny removals until .mcp.json succeeds and rolls back new denies on .mcp.json commit failure" _check_claude_deny_twophase

# 6i. Pre-existing user deny rules matching plugin rules are preserved (never claimed as kit-owned or pruned)
_check_claude_preserve_user_deny() {
  local U="$WORK/mcp-user-deny"
  fresh "$U"
  (cd "$U" && git init -q -b main && touch app.py)
  "$KIT" init "$U" --stack python --modules none --harness claude --yes --no-deps --no-setup --no-tools >/dev/null 2>&1
  mkdir -p "$U/.agent/plugins/sp" "$U/.claude"
  printf '{"mcpServers":{"serena":{"type":"stdio","command":"echo","args":["s"]}}}\n' > "$U/.agent/plugins/sp/mcp.json"
  printf '{"profile":"lsp","deny_tools":["create_text_file","replace_symbol_body"]}\n' > "$U/.agent/plugins/sp/mcp.meta.json"
  # User already added mcp__serena__create_text_file before kit ever synced serena
  printf '{"permissions":{"deny":["Read(./local.txt)","mcp__serena__create_text_file"]}}\n' > "$U/.claude/settings.local.json"

  (cd "$U" && .agent/scripts/kit-mcp sync --target claude >/dev/null 2>&1)
  # Kit must record ownership ONLY for replace_symbol_body (which kit inserted), NOT create_text_file (user-owned)
  jq_ok '(.claude_deny | index("mcp__serena__replace_symbol_body") != null) and (.claude_deny | index("mcp__serena__create_text_file") == null)' "$U/.agent/local/mcp-managed.json" || return 1

  # Later pruning serena removes replace_symbol_body while preserving user's create_text_file and Read(./local.txt)
  (cd "$U" && .agent/scripts/kit-mcp profile use core --target claude >/dev/null 2>&1)
  jq_ok '(.permissions.deny | index("Read(./local.txt)") != null and index("mcp__serena__create_text_file") != null and index("mcp__serena__replace_symbol_body") == null)' "$U/.claude/settings.local.json"
}
check "claude sync preserves pre-existing user deny rules even when they match plugin deny_tools" _check_claude_preserve_user_deny

# 6j. Codex managed-block parser handles CRLF consistently and rejects reversed or duplicate markers
_check_codex_crlf_and_markers() {
  local X="$WORK/mcp-codex-crlf" rc_rev=0 rc_dup=0
  fresh "$X"
  (cd "$X" && git init -q -b main && touch app.py)
  "$KIT" init "$X" --stack python --modules none --harness codex --yes --no-deps --no-setup --no-tools >/dev/null 2>&1
  mkdir -p "$X/.agent/plugins/cx" "$X/.codex"
  printf '{"mcpServers":{"srv-x":{"type":"http","url":"https://mcp.example.invalid/mcp"}}}\n' > "$X/.agent/plugins/cx/mcp.json"

  # 1) Existing file with CRLF managed block -> single block replaced cleanly, no duplicate tables
  printf 'model = "gpt-5"\r\n\r\n# kit:mcp:start\r\n[mcp_servers.srv-x]\r\nurl = "https://old.example.invalid/mcp"\r\n# kit:mcp:end\r\n' > "$X/.codex/config.toml"
  (cd "$X" && .agent/scripts/kit-mcp sync --target codex >/dev/null 2>&1) || return 1
  toml_valid "$X/.codex/config.toml" || return 1
  [ "$(grep -c '^\[mcp_servers\.srv-x\]' "$X/.codex/config.toml")" -eq 1 ] || return 1
  file_has "$X/.codex/config.toml" 'url = "https://mcp.example.invalid/mcp"' || return 1
  file_lacks "$X/.codex/config.toml" 'https://old.example.invalid/mcp' || return 1

  # 2) Reversed markers -> sync fails non-zero and leaves file untouched
  printf '# kit:mcp:end\n[mcp_servers.srv-x]\nurl = "https://old.example.invalid/mcp"\n# kit:mcp:start\n' > "$X/.codex/config.toml"
  (cd "$X" && .agent/scripts/kit-mcp sync --target codex >/dev/null 2>&1) || rc_rev=$?
  [ "$rc_rev" -ne 0 ] || return 1
  file_has "$X/.codex/config.toml" 'https://old.example.invalid/mcp' || return 1

  # 3) Duplicate marker pairs -> sync fails non-zero
  printf '# kit:mcp:start\n# kit:mcp:end\n# kit:mcp:start\n# kit:mcp:end\n' > "$X/.codex/config.toml"
  (cd "$X" && .agent/scripts/kit-mcp sync --target codex >/dev/null 2>&1) || rc_dup=$?
  [ "$rc_dup" -ne 0 ]
}
check "codex sync parses CRLF managed blocks consistently (no duplicate tables) and rejects reversed or duplicate markers" _check_codex_crlf_and_markers

printf '\n== 7. kit-db read-only CLI wrapper guardrails ==\n'
FAKE_PSQL="$WORK/fake-psql"
PSQL_LOG="$WORK/psql.log"
cat > "$FAKE_PSQL" <<'EOF'
#!/bin/sh
printf 'PGOPTIONS=%s\nARGS=%s\n' "${PGOPTIONS:-}" "$*" >> "${PSQL_LOG_FILE}"
echo "FAKE_PSQL_OK"
EOF
chmod +x "$FAKE_PSQL"

: > "$PSQL_LOG"
out_schema="$(cd "$P" && env -u PGHOST -u PGHOSTADDR -u PGSERVICE -u PGSERVICEFILE PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' .agent/scripts/kit-db schema 2>&1)"
_check_db_schema() {
  str_has "$out_schema" 'FAKE_PSQL_OK' \
    && file_has "$PSQL_LOG" 'default_transaction_read_only=on' \
    && file_has "$PSQL_LOG" 'statement_timeout=5000' \
    && file_has "$PSQL_LOG" '-c \dt'
}
check "kit-db schema runs read-only with PGOPTIONS read_only + statement_timeout" _check_db_schema

: > "$PSQL_LOG"
out_tbl="$(cd "$P" && env -u PGHOST -u PGHOSTADDR -u PGSERVICE -u PGSERVICEFILE PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@localhost:5432/app' .agent/scripts/kit-db schema public.employees 2>&1)"
_check_db_tbl() {
  str_has "$out_tbl" 'FAKE_PSQL_OK' && file_has "$PSQL_LOG" '-c \d+ public.employees'
}
check "kit-db schema public.employees inspects valid identifier" _check_db_tbl

: > "$PSQL_LOG"
out_ipv6="$(cd "$P" && env -u PGHOST -u PGHOSTADDR -u PGSERVICE -u PGSERVICEFILE PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@[::1]:5432/app' .agent/scripts/kit-db schema 2>&1)"
check "kit-db accepts bracketed IPv6 local URI [::1]" str_has "$out_ipv6" 'FAKE_PSQL_OK'

: > "$PSQL_LOG"
out_exp="$(cd "$P" && env -u PGHOST -u PGHOSTADDR -u PGSERVICE -u PGSERVICEFILE PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' .agent/scripts/kit-db explain "SELECT id, 'DROP TABLE fake' AS note FROM employees WHERE company_id = '1';" 2>&1)"
_check_db_explain_safe() {
  str_has "$out_exp" 'FAKE_PSQL_OK' \
    && file_has "$PSQL_LOG" 'EXPLAIN (COSTS true) SELECT id' \
    && ! grep -qi 'ANALYZE' "$PSQL_LOG"
}
check "kit-db explain allows safe SELECT (even with keywords inside string literals) and wraps in plain EXPLAIN (no ANALYZE)" _check_db_explain_safe

# Safe quoted identifiers (including "--", "update", "comment", "start") MUST be accepted
safe_queries=(
  'SELECT 1 "--"'
  'SELECT 1 AS "update"'
  'SELECT "comment", "start" FROM "update"'
  "SELECT E'safe\\'text' AS note"
)
all_safe_ok=1
for q in "${safe_queries[@]}"; do
  : > "$PSQL_LOG"
  if ! (cd "$P" && env -u PGHOST -u PGHOSTADDR -u PGSERVICE -u PGSERVICEFILE PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' .agent/scripts/kit-db explain "$q" >/dev/null 2>&1); then
    printf '    UNEXPECTEDLY REJECTED: %s\n' "$q" >&2
    all_safe_ok=0
  fi
done
check "kit-db explain accepts valid single queries with quoted identifiers (\"--\", \"update\", \"comment\", \"start\") and E'...' strings" test "$all_safe_ok" -eq 1

# Reject unsafe DDL/DML/multi-statement/locking/quoted-identifier-masking/E-string-escape queries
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
  "WITH u AS (UPDATE employees SET salary = 0 RETURNING *) SELECT * FROM u"
  "SELECT pg_read_file('/etc/passwd')"
  'SELECT "pg_read_file"('\''/etc/passwd'\'')'
  'SELECT 1 "--"; SELECT 2'
  'SELECT 1 """--"; DROP TABLE employees'
  "SELECT E'foo\\'--'; DROP TABLE employees"
  "SELECT E'foo\\\\'; DROP TABLE employees"
)
all_rejected=1
for q in "${bad_queries[@]}"; do
  : > "$PSQL_LOG"
  if (cd "$P" && env -u PGHOST -u PGHOSTADDR -u PGSERVICE -u PGSERVICEFILE PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' .agent/scripts/kit-db explain "$q" >/dev/null 2>&1); then
    printf '    UNEXPECTEDLY ALLOWED: %s\n' "$q" >&2
    all_rejected=0
  fi
  if [ -s "$PSQL_LOG" ]; then
    printf '    PSQL INVOKED FOR UNSAFE SQL: %s\n' "$q" >&2
    all_rejected=0
  fi
done
check "kit-db explain rejects all DDL/DML/multi-statement/CTE-write/quoted-ident-masking/E-string/FOR UPDATE/ANALYZE queries" test "$all_rejected" -eq 1

rc_tbl=0; (cd "$P" && env -u PGHOST -u PGHOSTADDR -u PGSERVICE -u PGSERVICEFILE PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' .agent/scripts/kit-db schema "users; DROP TABLE users" >/dev/null 2>&1) || rc_tbl=$?
check "kit-db schema rejects SQL injection in table name" test "$rc_tbl" -ne 0

# Reject non-local hosts, multi-host bypasses, hostless PGHOST/PGSERVICE bypasses, & staging/prod environments
_check_db_nonlocal_rejected() {
  local rc=0
  for u in \
    'postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@prod.example.invalid:5432/app' \
    'postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@10.0.0.5:5432/app' \
    'host=db.internal dbname=app' \
    'host=localhost,db.internal dbname=app' \
    'postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app?hostaddr=10.0.0.9' \
    'postgresql://localhost:5432,203.0.113.10:5432/app' \
    'postgresql://[::1]:5432,203.0.113.10:5432/app' \
    'postgresql://localhost:5432/app?service=prod'; do
    rc=0
    (cd "$P" && env -u PGHOST -u PGHOSTADDR -u PGSERVICE -u PGSERVICEFILE PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL="$u" .agent/scripts/kit-db schema >/dev/null 2>&1) || rc=$?
    [ "$rc" -ne 0 ] || { printf '    UNEXPECTEDLY ALLOWED URL: %s\n' "$u" >&2; return 1; }
  done
  # Reject URI with # before ?host=/?hostaddr=, percent-encoded comma smuggling second host, double-quoted conninfo, and empty hostaddr suppressing PGHOST
  for u in \
    'postgresql://localhost:5432/app#frag?host=203.0.113.10' \
    'postgresql://localhost:5432/app#frag?hostaddr=203.0.113.10' \
    'postgresql://%2Ftmp%2Fpg%2C203.0.113.10:5432/app' \
    'postgresql://localhost%2C203.0.113.10:5432/app' \
    'postgresql://[::1%2C203.0.113.10]:5432/app' \
    'postgresql://%2Ftmp%2F..%2Fetc:5432/app' \
    'dbname="foo host=203.0.113.10 x=" host=localhost' \
    'dbname="foo host=203.0.113.10"' \
    'dbname=my\ db host=203.0.113.10' \
    "host='localhost"; do
    rc=0
    (cd "$P" && env -u PGHOST -u PGHOSTADDR -u PGSERVICE -u PGSERVICEFILE PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL="$u" .agent/scripts/kit-db schema >/dev/null 2>&1) || rc=$?
    [ "$rc" -ne 0 ] || { printf '    UNEXPECTEDLY ALLOWED URL/CONNINFO: %s\n' "$u" >&2; return 1; }
  done
  # Empty hostaddr in conninfo or URI must NOT suppress inherited PGHOST or PGHOSTADDR
  for u in \
    "hostaddr='' dbname=app" \
    'hostaddr= dbname=app' \
    'postgresql:///app?hostaddr=' \
    'hostaddr=127.0.0.1 dbname=app'; do
    rc=0
    (cd "$P" && env -u PGHOSTADDR -u PGSERVICE -u PGSERVICEFILE PGHOST=203.0.113.10 PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL="$u" .agent/scripts/kit-db schema >/dev/null 2>&1) || rc=$?
    [ "$rc" -ne 0 ] || { printf '    UNEXPECTEDLY ALLOWED WITH PGHOST: %s\n' "$u" >&2; return 1; }
  done
  rc=0; (cd "$P" && env -u PGHOST -u PGSERVICE -u PGSERVICEFILE PGHOSTADDR=203.0.113.10 PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL="host=localhost hostaddr='' dbname=app" .agent/scripts/kit-db schema >/dev/null 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || return 1

  # Hostless URI with non-local PGHOST, local URI with non-local PGHOSTADDR, PGSERVICE env, and KIT_ENV=prod
  rc=0; (cd "$P" && env -u PGHOSTADDR -u PGSERVICE -u PGSERVICEFILE PGHOST=203.0.113.10 PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql:///app' .agent/scripts/kit-db schema >/dev/null 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || return 1
  rc=0; (cd "$P" && env -u PGHOST -u PGSERVICE -u PGSERVICEFILE PGHOSTADDR=203.0.113.10 PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql://localhost:5432/app' .agent/scripts/kit-db schema >/dev/null 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || return 1
  rc=0; (cd "$P" && env -u PGHOST -u PGHOSTADDR -u PGSERVICEFILE PGSERVICE=prod PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='postgresql:///app' .agent/scripts/kit-db schema >/dev/null 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || return 1
  rc=0; (cd "$P" && env -u PGHOST -u PGHOSTADDR -u PGSERVICE -u PGSERVICEFILE PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_ENV=prod KIT_DB_URL='postgresql://kit_ai_ro:aaaaaaaaaaaaaaaa@127.0.0.1:5432/app' .agent/scripts/kit-db schema >/dev/null 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || return 1
}
check "kit-db refuses non-local hosts (single, multi-host, #/?host, decoded %2C, double-quote conninfo, empty hostaddr+PGHOST, ?service=, KIT_ENV=prod)" _check_db_nonlocal_rejected

_check_db_local_libpq_accepted() {
  for u in \
    'postgresql://localhost:5432/app#frag' \
    'postgresql://%2Ftmp%2Fpg:5432/app' \
    "host='localhost' dbname='it\\'s ok'" \
    'dbname=my\ db host=localhost' \
    'hostaddr=127.0.0.1 dbname=app'; do
    (cd "$P" && env -u PGHOST -u PGHOSTADDR -u PGSERVICE -u PGSERVICEFILE PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL="$u" .agent/scripts/kit-db schema >/dev/null 2>&1) \
      || { printf '    UNEXPECTEDLY REJECTED VALID LOCAL URL/CONNINFO: %s\n' "$u" >&2; return 1; }
  done
  (cd "$P" && env -u PGSERVICE -u PGSERVICEFILE PGHOST=203.0.113.10 PGHOSTADDR=203.0.113.10 PSQL_LOG_FILE="$PSQL_LOG" KIT_DB_PSQL="$FAKE_PSQL" KIT_DB_URL='host=localhost hostaddr=127.0.0.1 dbname=app' .agent/scripts/kit-db schema >/dev/null 2>&1)
}
check "kit-db accepts valid local URIs/conninfo (single encoded socket path, # in dbname, single-quoted/escaped conninfo, explicit local host+hostaddr)" _check_db_local_libpq_accepted

printf '\nregressions-mcp: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
