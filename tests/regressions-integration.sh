#!/usr/bin/env bash
# Phase 2 integration regression tests (offline):
#   1. kit remove <module> (unmodified removal, modified preservation & --force, edited MCP outside discovery, failed-prune retry, AGENTS.md, manifest, settings, dangling symlinks, MCP prune)
#   2. wire_harnesses across claude,antigravity,gemini,codex (native hooks, gemini merge preservation, auto MCP sync incl. .mcp.json, --local tracked skip, upgrade --harness none)
#   3. kit init --forge gitlab multi-component CI + CD (.gitlab/ci/cd.yml actual Dockerfile, unique IDs, reserved quality job names) + renovate.json + clean upgrade stability
#   4. auto .gitattributes linguist-generated=true for api module + cmd_apigen + opt-in upgrade defaults for 0.29 gates
#   5. kit-task finish <-> lib-forge.sh end-to-end against fake-gitlab.py (idempotent MR creation, zero-entropy token)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT="$ROOT/kit"
WORK="${1:-$(mktemp -d)}"
CLEANUP=0
[ $# -ge 1 ] || CLEANUP=1
mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd -P)"

export GIT_AUTHOR_NAME=kit GIT_AUTHOR_EMAIL=kit@example.invalid
export GIT_COMMITTER_NAME=kit GIT_COMMITTER_EMAIL=kit@example.invalid
export KIT_HARNESS_DETECT=repo
export GIT_CONFIG_GLOBAL=/dev/null
unset CI GITHUB_ACTIONS GITHUB_EVENT_NAME GITHUB_HEAD_REF GITHUB_BASE_REF GITHUB_REF_NAME \
      GITLAB_CI CI_MERGE_REQUEST_IID CI_MERGE_REQUEST_SOURCE_BRANCH_NAME \
      CI_MERGE_REQUEST_TARGET_BRANCH_NAME CI_COMMIT_BRANCH CI_MERGE_REQUEST_DIFF_BASE_SHA \
      KIT_ALLOW_GUARDRAIL_EDIT KIT_FORGE_NO_GLAB DOCKER_HOST 2>/dev/null || true

GLPID=""
cleanup() {
  [ -n "$GLPID" ] && kill "$GLPID" 2>/dev/null || true
  [ "$CLEANUP" -eq 1 ] && rm -rf "$WORK" || true
}
trap cleanup EXIT

pass=0; fail=0
check() {
  local name="$1" cond="$2" rc=0
  set +o pipefail; eval "$cond" || rc=$?; set -o pipefail
  if [ "$rc" -eq 0 ]; then
    printf '  ok   %s\n' "$name"
    pass=$((pass + 1))
  else
    printf '  FAIL %s\n' "$name" >&2
    fail=$((fail + 1))
  fi
}
fresh() { rm -rf "$1" "$1".*; mkdir -p "$1"; }
commit_all() { (cd "$1" && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: snap" --no-verify); }
yaml_ok() {
  if command -v ruby >/dev/null 2>&1; then
    ruby -ryaml -e 'YAML.load_file(ARGV[0])' "$1" >/dev/null 2>&1
  else
    python3 -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1], encoding="utf-8"))' "$1" >/dev/null 2>&1
  fi
}

# ---------------------------------------------------------------- 1. kit remove <module>
printf '\n== 1. kit remove <module> (openspec, ba, serena, modified preservation, --force)\n'
R1="$WORK/rem-os"; fresh "$R1"
(cd "$R1" && git init -q -b main && printf '{"name":"r1","version":"1.0.0"}\n' > package.json)
"$KIT" init "$R1" --stack node --modules ba,openspec,codegraph,serena --harness claude,antigravity,gemini,codex --yes --no-deps --no-setup --no-tools >"$R1.init.log" 2>&1
check "precondition: openspec, ba, codegraph, serena installed and wired" \
  "[ -f \"\$R1/.agent/plugins/openspec/task.sh\" ] && [ -f \"\$R1/.agent/scripts/kit-openspec\" ] && [ -f \"\$R1/openspec/config.yaml\" ] && grep -q 'kit-openspec' \"\$R1/.claude/settings.json\" && grep -q 'openspec/specs/' \"\$R1/AGENTS.md\""

# Modify openspec/config.yaml to verify user-modified preservation on remove without --force
printf '\n# custom user rule\n' >> "$R1/openspec/config.yaml"
"$KIT" remove openspec --dir "$R1" >"$R1.rem1.log" 2>&1
check "kit remove openspec removes unmodified files, updates lock/project/AGENTS/settings, and keeps user-modified config.yaml" \
  "[ ! -e \"\$R1/.agent/plugins/openspec\" ] && [ ! -e \"\$R1/.agent/scripts/kit-openspec\" ] && [ -f \"\$R1/openspec/config.yaml\" ] && grep -q 'kept user-modified' \"\$R1.rem1.log\" && ! grep -q 'openspec' \"\$R1/.agent/kit.lock\" && ! grep -q 'openspec/specs/' \"\$R1/AGENTS.md\" && ! grep -q 'kit-openspec' \"\$R1/.claude/settings.json\" && ! grep -q 'kit-openspec' \"\$R1/.agent/kit.manifest\""
check "kit remove openspec clears unmodified default cmd_specs in project.yaml" \
  "grep -qE '^cmd_specs:[[:space:]]*$' \"\$R1/.agent/project.yaml\""

# Re-add openspec (offline: no --yes, stdin </dev/null skips network module setup), modify config.yaml again, and remove with --force
"$KIT" add openspec --dir "$R1" </dev/null >"$R1.readd.log" 2>&1
printf '\n# force-removable custom edit\n' >> "$R1/openspec/config.yaml"
"$KIT" remove openspec --dir "$R1" --force >"$R1.rem2.log" 2>&1
check "kit remove openspec --force deletes modified module file too" \
  "[ ! -e \"\$R1/openspec/config.yaml\" ] && [ ! -e \"\$R1/.agent/plugins/openspec\" ]"

# Remove ba (skill-bearing module): dangling .claude/skills/kit-ba symlink must be cleaned
check "precondition: ba skill symlink exists in .claude/skills" "[ -L \"\$R1/.claude/skills/kit-ba\" ]"
"$KIT" remove ba --dir "$R1" >"$R1.remba.log" 2>&1
check "kit remove ba cleans skill files and dangling .claude/skills/kit-ba symlink" \
  "[ ! -e \"\$R1/.agent/skills/kit-ba\" ] && [ ! -L \"\$R1/.claude/skills/kit-ba\" ] && ! grep -q 'kit-ba' \"\$R1/AGENTS.md\""

# Remove serena (MCP module): prunes serena from canonical & all harness MCP configs while keeping codegraph & custom user server
jq '.mcpServers["user-keep"] = {"command":"echo"}' "$R1/.mcp.json" > "$R1/.mcp.json.tmp" && mv "$R1/.mcp.json.tmp" "$R1/.mcp.json"
"$KIT" remove serena --dir "$R1" >"$R1.remser.log" 2>&1
check "kit remove serena prunes serena from all MCP configs while keeping codegraph and user-keep" \
  "[ ! -e \"\$R1/.agent/plugins/serena\" ] && jq -e '(.mcpServers.serena == null) and (.mcpServers.codegraph != null)' \"\$R1/.agent/mcp.json\" >/dev/null && jq -e '(.mcpServers.serena == null) and (.mcpServers.codegraph != null) and (.mcpServers[\"user-keep\"] != null)' \"\$R1/.mcp.json\" >/dev/null && jq -e '(.mcpServers.serena == null) and (.mcpServers.codegraph != null)' \"\$R1/.gemini/settings.json\" >/dev/null && ! grep -q '\[mcp_servers\.serena\]' \"\$R1/.codex/config.toml\" && grep -q '\[mcp_servers\.codegraph\]' \"\$R1/.codex/config.toml\" && jq -e '(.mcpServers.serena == null) and (.mcpServers.codegraph != null)' \"\$R1/.agents/plugins/agent-kit-mcp/mcp_config.json\" >/dev/null"

bad_rem_rc=0; "$KIT" remove nonexistent-mod --dir "$R1" >/dev/null 2>&1 || bad_rem_rc=$?
check "kit remove rejects unknown module cleanly" "[ $bad_rem_rc -ne 0 ]"

# 1b. kit:2287 — Edited plugin MCP definition is preserved outside active plugin discovery and survives kit upgrade
R2="$WORK/rem-mcp-edit"; fresh "$R2"
(cd "$R2" && git init -q -b main && printf '{"name":"r2","version":"1.0.0"}\n' > package.json)
"$KIT" init "$R2" --stack node --modules codegraph,context7 --harness claude,antigravity,gemini,codex --yes --no-deps --no-setup --no-tools >"$R2.init.log" 2>&1
jq '.mcpServers.context7.url = "https://mcp.context7.com/mcp?custom=1"' "$R2/.agent/plugins/context7/mcp.json" > "$R2/.agent/plugins/context7/mcp.json.tmp" \
  && mv "$R2/.agent/plugins/context7/mcp.json.tmp" "$R2/.agent/plugins/context7/mcp.json"
"$KIT" remove context7 --dir "$R2" >"$R2.rem.log" 2>&1
check "kit remove context7 moves edited mcp.json out of .agent/plugins/, reports location, and prunes context7 across all harnesses" \
  "[ ! -e \"\$R2/.agent/plugins/context7\" ] \
   && [ -f \"\$R2/.agent/removed-plugins/context7/mcp.json\" ] \
   && jq -e '.mcpServers.context7.url == \"https://mcp.context7.com/mcp?custom=1\"' \"\$R2/.agent/removed-plugins/context7/mcp.json\" >/dev/null \
   && grep -q '\.agent/removed-plugins/context7/mcp\.json' \"\$R2.rem.log\" \
   && jq -e '(.mcpServers.context7 == null) and (.mcpServers.codegraph != null)' \"\$R2/.agent/mcp.json\" >/dev/null \
   && jq -e '(.mcpServers.context7 == null) and (.mcpServers.codegraph != null)' \"\$R2/.mcp.json\" >/dev/null \
   && jq -e '(.mcpServers.context7 == null) and (.mcpServers.codegraph != null)' \"\$R2/.gemini/settings.json\" >/dev/null \
   && ! grep -q '\[mcp_servers\.context7\]' \"\$R2/.codex/config.toml\" \
   && jq -e '(.mcpServers.context7 == null) and (.mcpServers.codegraph != null)' \"\$R2/.agents/plugins/agent-kit-mcp/mcp_config.json\" >/dev/null"
commit_all "$R2"
"$KIT" upgrade "$R2" >"$R2.up.log" 2>&1
check "kit upgrade keeps preserved .agent/removed-plugins/context7/mcp.json and does not re-enable context7" \
  "[ -f \"\$R2/.agent/removed-plugins/context7/mcp.json\" ] \
   && jq -e '.mcpServers.context7.url == \"https://mcp.context7.com/mcp?custom=1\"' \"\$R2/.agent/removed-plugins/context7/mcp.json\" >/dev/null \
   && jq -e '(.mcpServers.context7 == null) and (.mcpServers.codegraph != null)' \"\$R2/.agent/mcp.json\" >/dev/null \
   && jq -e '(.mcpServers.context7 == null) and (.mcpServers.codegraph != null)' \"\$R2/.mcp.json\" >/dev/null"

# 1c. Arch #3 — Failed MCP prune keeps removed module in kit.lock/project.yaml and returns non-zero; retry completes cleanly
R3="$WORK/rem-retry"; fresh "$R3"
(cd "$R3" && git init -q -b main && printf '{"name":"r3","version":"1.0.0"}\n' > package.json)
"$KIT" init "$R3" --stack node --modules codegraph,serena --harness claude,antigravity,gemini,codex --yes --no-deps --no-setup --no-tools >"$R3.init.log" 2>&1
cp "$R3/.gemini/settings.json" "$R3.gemini.valid.json"
printf '{ invalid json\n' > "$R3/.gemini/settings.json"
rem_fail_rc=0
"$KIT" remove serena --dir "$R3" >"$R3.remfail.log" 2>&1 || rem_fail_rc=$?
check "kit remove fails non-zero on broken harness MCP prune and keeps serena in kit.lock + gemini ownership for retry" \
  "[ $rem_fail_rc -ne 0 ] \
   && grep -qE '^modules:.*serena' \"\$R3/.agent/kit.lock\" \
   && grep -qE '^modules:.*serena' \"\$R3/.agent/project.yaml\" \
   && jq -e '(.mcpServers.serena == null) and (.mcpServers.codegraph != null)' \"\$R3/.mcp.json\" >/dev/null \
   && jq -e '(.targets.gemini | index(\"serena\")) != null' \"\$R3/.agent/local/mcp-managed.json\" >/dev/null"
cp "$R3.gemini.valid.json" "$R3/.gemini/settings.json"
rem_retry_rc=0
"$KIT" remove serena --dir "$R3" >"$R3.remretry.log" 2>&1 || rem_retry_rc=$?
check "re-running kit remove after fixing harness config prunes serena everywhere and commits kit.lock + project.yaml" \
  "[ $rem_retry_rc -eq 0 ] \
   && ! grep -q 'serena' \"\$R3/.agent/kit.lock\" \
   && ! grep -q 'serena' \"\$R3/.agent/project.yaml\" \
   && jq -e '(.mcpServers.serena == null) and (.mcpServers.codegraph != null)' \"\$R3/.gemini/settings.json\" >/dev/null \
   && jq -e '(.targets.gemini | index(\"serena\")) == null' \"\$R3/.agent/local/mcp-managed.json\" >/dev/null"

# ---------------------------------------------------------------- 2. wire_harnesses across all 4 harnesses
printf '\n== 2. wire_harnesses across claude,antigravity,gemini,codex (hooks + MCP + merge + cleanup)\n'
H1="$WORK/har-all"; fresh "$H1"
(cd "$H1" && git init -q -b main && printf '{"name":"h1","version":"1.0.0"}\n' > package.json)
# Pre-populate a user .gemini/settings.json with custom theme, context, hook, and MCP server
mkdir -p "$H1/.gemini"
cat > "$H1/.gemini/settings.json" <<'EOF'
{
  "theme": "Default",
  "context": {
    "fileName": ["CUSTOM.md"],
    "includeDirectories": ["shared"]
  },
  "hooks": {
    "BeforeTool": [
      {
        "matcher": "my_custom_tool",
        "hooks": [
          {
            "name": "user-custom-hook",
            "type": "command",
            "command": "echo ok"
          }
        ]
      }
    ]
  },
  "mcpServers": {
    "user-mcp": {
      "command": "echo"
    }
  }
}
EOF
"$KIT" init "$H1" --stack node --modules codegraph,context7 --harness claude,antigravity,gemini,codex --yes --no-deps --no-setup --no-tools >"$H1.init.log" 2>&1

check "antigravity installs .agents/hooks.json (valid JSON, tracked in manifest)" \
  "[ -f \"\$H1/.agents/hooks.json\" ] && jq -e '.[\"agent-kit\"].PreToolUse | length >= 3' \"\$H1/.agents/hooks.json\" >/dev/null && grep -q '  \.agents/hooks\.json$' \"\$H1/.agent/kit.manifest\""
check "codex installs .codex/hooks.json (valid JSON, tracked in manifest)" \
  "[ -f \"\$H1/.codex/hooks.json\" ] && jq -e '.hooks.PreToolUse | length >= 3' \"\$H1/.codex/hooks.json\" >/dev/null && grep -q '  \.codex/hooks\.json$' \"\$H1/.agent/kit.manifest\""
check "gemini merges hooks & context without clobbering user theme, CUSTOM.md, custom hook, or mcpServers" \
  "jq -e '.theme == \"Default\" and (.context.fileName | index(\"CUSTOM.md\") != null and index(\"AGENTS.md\") != null and index(\"GEMINI.md\") != null) and .context.includeDirectories == [\"shared\"] and ([.hooks.BeforeTool[].hooks[].name] | index(\"user-custom-hook\") != null and index(\"agent-kit-guard-bash\") != null and index(\"agent-kit-guard-mcp\") != null) and (.hooks.AfterTool | length >= 1) and .mcpServers[\"user-mcp\"].command == \"echo\" and .mcpServers.codegraph != null and .mcpServers.context7.httpUrl != null' \"\$H1/.gemini/settings.json\" >/dev/null"
check "claude installs .claude/settings.json AND auto-syncs .mcp.json (codegraph stdio + context7 http)" \
  "[ -f \"\$H1/.claude/settings.json\" ] && jq -e '.mcpServers.codegraph.command == \"codegraph\" and .mcpServers.context7.type == \"http\" and .mcpServers.context7.url != null' \"\$H1/.mcp.json\" >/dev/null"
check "codex & antigravity MCP configs also auto-synced on init" \
  "grep -q '\[mcp_servers\.context7\]' \"\$H1/.codex/config.toml\" && jq -e '.mcpServers.context7.url != null and .mcpServers.codegraph != null' \"\$H1/.agents/plugins/agent-kit-mcp/mcp_config.json\" >/dev/null"
doc_h1="$(cd "$H1" && .agent/scripts/kit-doctor 2>&1 || true)"
check "kit-doctor reports all 4 harnesses active in protection matrix" \
  "printf '%s\n' \"\$doc_h1\" | grep -q 'claude:hooks antigravity:hooks gemini:hooks codex:hooks'"

# User-edit preservation on kit upgrade for .agents/hooks.json and .codex/hooks.json
commit_all "$H1"
"$KIT" upgrade "$H1" >"$H1.up1.log" 2>&1
check "kit upgrade keeps untouched multi-harness hook files clean (no .kit-new, no duplicate gemini hooks)" \
  "[ ! -e \"\$H1/.agents/hooks.json.kit-new\" ] && [ ! -e \"\$H1/.codex/hooks.json.kit-new\" ] && [ \"\$(jq '[.hooks.BeforeTool[].hooks[].name | select(. == \"agent-kit-guard-bash\")] | length' \"\$H1/.gemini/settings.json\")\" = 1 ]"

jq '.["agent-kit"].custom_marker = true' "$H1/.agents/hooks.json" > "$H1/.agents/hooks.json.tmp" && mv "$H1/.agents/hooks.json.tmp" "$H1/.agents/hooks.json"
jq '.custom_marker = true' "$H1/.codex/hooks.json" > "$H1/.codex/hooks.json.tmp" && mv "$H1/.codex/hooks.json.tmp" "$H1/.codex/hooks.json"
commit_all "$H1"
"$KIT" upgrade "$H1" >"$H1.up2.log" 2>&1
check "kit upgrade preserves user-edited .agents/hooks.json and .codex/hooks.json" \
  "jq -e '.[\"agent-kit\"].custom_marker == true' \"\$H1/.agents/hooks.json\" >/dev/null && jq -e '.custom_marker == true' \"\$H1/.codex/hooks.json\" >/dev/null"

# Fresh all-harness install -> kit upgrade --harness none cleans all 4 harness directories cleanly
H2="$WORK/har-clean"; fresh "$H2"
(cd "$H2" && git init -q -b main && printf '{"name":"h2","version":"1.0.0"}\n' > package.json)
"$KIT" init "$H2" --stack node --modules codegraph,context7 --harness all --yes --no-deps --no-setup --no-tools >"$H2.init.log" 2>&1
commit_all "$H2"
"$KIT" upgrade "$H2" --harness none >"$H2.none.log" 2>&1
check "kit upgrade --harness none cleans .claude, .agents, .codex, .gemini, and .mcp.json" \
  "[ ! -e \"\$H2/.claude\" ] && [ ! -e \"\$H2/.agents\" ] && [ ! -e \"\$H2/.codex\" ] && [ ! -e \"\$H2/.gemini\" ] && [ ! -e \"\$H2/.mcp.json\" ] && grep -q '^harnesses: none$' \"\$H2/.agent/kit.lock\""

# 2b. kit:1344 — --local skips every tracked MCP destination (claude/gemini/codex/antigravity) while syncing canonical & untracked targets
H3="$WORK/har-local-all-tracked"; fresh "$H3"
(cd "$H3" && git init -q -b main && printf '{"name":"h3","version":"1.0.0"}\n' > package.json \
  && mkdir -p .gemini .codex .agents/plugins/agent-kit-mcp \
  && printf '{"mcpServers":{"team-srv":{"command":"echo"}}}\n' > .mcp.json \
  && printf '{"theme":"Team","mcpServers":{"team-gem":{"command":"echo"}}}\n' > .gemini/settings.json \
  && printf '[mcp_servers.team_codex]\ncommand = "echo"\n' > .codex/config.toml \
  && printf '{"mcpServers":{"team-agy":{"command":"echo"}}}\n' > .agents/plugins/agent-kit-mcp/mcp_config.json \
  && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: team tracked configs" --no-verify)
"$KIT" init "$H3" --local --stack node --modules codegraph,context7 --harness claude,gemini,codex,antigravity --yes --no-deps --no-setup --no-tools >"$H3.init.log" 2>&1
check "--local preserves all 4 tracked MCP configs untouched while syncing canonical .agent/mcp.json (clean git status)" \
  "[ -z \"\$(git -C \"\$H3\" status --porcelain)\" ] \
   && jq -e '(.mcpServers.codegraph != null) and (.mcpServers.context7 != null)' \"\$H3/.agent/mcp.json\" >/dev/null \
   && jq -e '(.mcpServers.codegraph == null) and (.mcpServers[\"team-srv\"] != null)' \"\$H3/.mcp.json\" >/dev/null \
   && jq -e '(.mcpServers.codegraph == null) and (.mcpServers[\"team-gem\"] != null)' \"\$H3/.gemini/settings.json\" >/dev/null \
   && ! grep -q 'mcp_servers\.codegraph' \"\$H3/.codex/config.toml\" \
   && jq -e '(.mcpServers.codegraph == null) and (.mcpServers[\"team-agy\"] != null)' \"\$H3/.agents/plugins/agent-kit-mcp/mcp_config.json\" >/dev/null"
(cd "$H3" && .agent/scripts/kit-mcp sync >/dev/null 2>&1)
check "subsequent kit-mcp sync in --local repo also leaves all tracked MCP destinations unchanged" \
  "[ -z \"\$(git -C \"\$H3\" status --porcelain)\" ]"

H4="$WORK/har-local-mixed"; fresh "$H4"
(cd "$H4" && git init -q -b main && printf '{"name":"h4","version":"1.0.0"}\n' > package.json \
  && mkdir -p .gemini \
  && printf '{"mcpServers":{"team-srv":{"command":"echo"}}}\n' > .mcp.json \
  && printf '{"theme":"Team"}\n' > .gemini/settings.json \
  && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: partial tracked" --no-verify)
"$KIT" init "$H4" --local --stack node --modules codegraph,context7 --harness claude,gemini,codex,antigravity --yes --no-deps --no-setup --no-tools >"$H4.init.log" 2>&1
check "--local mixed mode skips tracked .mcp.json/.gemini/settings.json while syncing untracked codex/antigravity & keeping git status clean" \
  "[ -z \"\$(git -C \"\$H4\" status --porcelain)\" ] \
   && jq -e '(.mcpServers.codegraph == null) and (.mcpServers[\"team-srv\"] != null)' \"\$H4/.mcp.json\" >/dev/null \
   && jq -e '.mcpServers == null' \"\$H4/.gemini/settings.json\" >/dev/null \
   && grep -q '\[mcp_servers\.codegraph\]' \"\$H4/.codex/config.toml\" \
   && jq -e '(.mcpServers.codegraph != null) and (.mcpServers.context7 != null)' \"\$H4/.agents/plugins/agent-kit-mcp/mcp_config.json\" >/dev/null"

# 2c. kit:2159/2272/2412/2821 — Malformed/empty .claude/settings.json must fail non-zero and preserve settings & .bak-kit across init/add/remove/upgrade
H5="$WORK/har-bad-claude-init"; fresh "$H5"
(cd "$H5" && git init -q -b main && printf '{"name":"h5","version":"1.0.0"}\n' > package.json \
  && mkdir -p .claude \
  && printf '{ malformed json\n' > .claude/settings.json \
  && printf '{"orig":true}\n' > .claude/settings.json.bak-kit)
h5_init_rc=0
"$KIT" init "$H5" --stack node --modules codegraph --harness claude --yes --no-deps --no-setup --no-tools >"$H5.init.log" 2>&1 || h5_init_rc=$?
check "kit:2159 kit init fails non-zero on malformed .claude/settings.json and preserves file + existing .bak-kit" \
  "[ $h5_init_rc -ne 0 ] \
   && [ \"\$(cat \"\$H5/.claude/settings.json\")\" = '{ malformed json' ] \
   && [ \"\$(cat \"\$H5/.claude/settings.json.bak-kit\")\" = '{\"orig\":true}' ]"

H6="$WORK/har-bad-claude-life"; fresh "$H6"
(cd "$H6" && git init -q -b main && printf '{"name":"h6","version":"1.0.0"}\n' > package.json)
"$KIT" init "$H6" --stack node --modules codegraph --harness claude --yes --no-deps --no-setup --no-tools >"$H6.init.log" 2>&1
printf '{"orig":true}\n' > "$H6/.claude/settings.json.bak-kit"
printf '{ malformed json\n' > "$H6/.claude/settings.json"
h6_add_rc=0; "$KIT" add context7 --dir "$H6" </dev/null >"$H6.add.log" 2>&1 || h6_add_rc=$?
check "kit:2272 kit add fails non-zero on malformed .claude/settings.json and preserves file + existing .bak-kit" \
  "[ $h6_add_rc -ne 0 ] \
   && [ \"\$(cat \"\$H6/.claude/settings.json\")\" = '{ malformed json' ] \
   && [ \"\$(cat \"\$H6/.claude/settings.json.bak-kit\")\" = '{\"orig\":true}' ]"
h6_rem_rc=0; "$KIT" remove codegraph --dir "$H6" >"$H6.rem.log" 2>&1 || h6_rem_rc=$?
check "kit:2412 kit remove fails non-zero on malformed .claude/settings.json and preserves file + existing .bak-kit" \
  "[ $h6_rem_rc -ne 0 ] \
   && [ \"\$(cat \"\$H6/.claude/settings.json\")\" = '{ malformed json' ] \
   && [ \"\$(cat \"\$H6/.claude/settings.json.bak-kit\")\" = '{\"orig\":true}' ]"
commit_all "$H6"
h6_upg_rc=0; "$KIT" upgrade "$H6" >"$H6.upg.log" 2>&1 || h6_upg_rc=$?
check "kit:2821 kit upgrade fails non-zero on malformed .claude/settings.json and preserves file + existing .bak-kit" \
  "[ $h6_upg_rc -ne 0 ] \
   && [ \"\$(cat \"\$H6/.claude/settings.json\")\" = '{ malformed json' ] \
   && [ \"\$(cat \"\$H6/.claude/settings.json.bak-kit\")\" = '{\"orig\":true}' ]"
: > "$H6/.claude/settings.json"
commit_all "$H6"
h6_empty_rc=0; "$KIT" upgrade "$H6" >"$H6.empty.log" 2>&1 || h6_empty_rc=$?
check "kit upgrade also rejects empty 0-byte .claude/settings.json without overwriting it" \
  "[ $h6_empty_rc -ne 0 ] && [ ! -s \"\$H6/.claude/settings.json\" ]"

# ---------------------------------------------------------------- 3. kit init --forge gitlab multi-component CI + CD + renovate.json
printf '\n== 3. kit init --forge gitlab multi-component CI + CD + renovate.json\n'
GL1="$WORK/gl-multi"; fresh "$GL1"
(cd "$GL1" && git init -q -b main && mkdir -p backend frontend \
  && printf '<project><modelVersion>4.0.0</modelVersion></project>\n' > backend/pom.xml \
  && printf '{"name":"fe","version":"1.0.0"}\n' > frontend/package.json)
"$KIT" init "$GL1" --stack java-maven:backend:spring,node:frontend:react --modules devops,api --forge gitlab --ci auto --harness none --yes --no-deps --no-setup --no-tools >"$GL1.init.log" 2>&1

check "--forge gitlab sets git_provider: gitlab" "grep -q '^git_provider: gitlab' \"\$GL1/.agent/project.yaml\""
check "multi-component .gitlab-ci.yml is valid YAML with no @@ placeholders" \
  "[ -f \"\$GL1/.gitlab-ci.yml\" ] && yaml_ok \"\$GL1/.gitlab-ci.yml\" && ! grep -q '@@' \"\$GL1/.gitlab-ci.yml\""
check "multi-component .gitlab-ci.yml defines kit-quality-backend (java-maven + DinD + cache) and kit-quality-frontend (node + cache, no DinD)" \
  "ruby -ryaml -e '
    d = YAML.load_file(ARGV[0])
    be = d[\"kit-quality-backend\"] or exit(1)
    fe = d[\"kit-quality-frontend\"] or exit(1)
    ga = d[\"kit-quality-gates\"] or exit(1)
    ok = d.key?(\"kit-guard\") && d.key?(\"kit-sast\") && d.key?(\"kit-deps\") &&
         be[\"image\"].to_s.start_with?(\"maven:\") &&
         be[\"services\"].to_s.include?(\"docker:27-dind\") &&
         be[\"cache\"][\"paths\"].include?(\".m2/repository\") &&
         be[\"script\"].join(\" \").include?(\"kit-run --component backend\") &&
         fe[\"image\"].to_s.start_with?(\"node:\") &&
         fe[\"services\"].nil? &&
         fe[\"cache\"][\"paths\"].include?(\".npm\") &&
         fe[\"script\"].join(\" \").include?(\"kit-run --component frontend\") &&
         ga[\"script\"].join(\" \").include?(\"kit-ci task-gates\")
    exit(ok ? 0 : 1)
  ' \"\$GL1/.gitlab-ci.yml\""
check ".gitlab/ci/cd.yml generated with per-component build jobs and CD_SCAN_IMAGES (valid YAML, no @@)" \
  "[ -f \"\$GL1/.gitlab/ci/cd.yml\" ] && yaml_ok \"\$GL1/.gitlab/ci/cd.yml\" && ! grep -q '@@' \"\$GL1/.gitlab/ci/cd.yml\" && grep -q '^build-backend:' \"\$GL1/.gitlab/ci/cd.yml\" && grep -q '^build-frontend:' \"\$GL1/.gitlab/ci/cd.yml\" && grep -q 'CD_SCAN_IMAGES: \"backend frontend\"' \"\$GL1/.gitlab/ci/cd.yml\""
check "renovate.json generated (valid JSON, renovate/ branchPrefix) and inaccurate Ultimate note removed" \
  "[ -f \"\$GL1/renovate.json\" ] && jq -e '.branchPrefix == \"renovate/\" and .semanticCommits == \"enabled\"' \"\$GL1/renovate.json\" >/dev/null && ! grep -q 'GitLab dependency scanning' \"\$GL1.init.log\""

# Upgrade stability on multi-component GitLab repo
commit_all "$GL1"
"$KIT" upgrade "$GL1" >"$GL1.up.log" 2>&1
check "kit upgrade keeps multi-component GitLab CI/CD and renovate.json stable (clean git status, no .kit-new)" \
  "[ -z \"\$(git -C \"\$GL1\" status --porcelain)\" ] && [ ! -e \"\$GL1/.gitlab-ci.yml.kit-new\" ] && [ ! -e \"\$GL1/.gitlab/ci/cd.yml.kit-new\" ]"

# 3b. kit:1201 — GitLab CD uses actual Dockerfile path (or skips ambiguous/missing with guidance)
GL2="$WORK/gl-actual-df"; fresh "$GL2"
(cd "$GL2" && git init -q -b main && mkdir -p ingestion/docker ambig/docker \
  && printf '[project]\nname="ing"\n' > ingestion/pyproject.toml \
  && printf 'FROM python:3.12-slim\n' > ingestion/docker/Dockerfile \
  && printf '[project]\nname="ambig"\n' > ambig/pyproject.toml \
  && printf 'FROM python:3.12-slim\n' > ambig/docker/Dockerfile.dev \
  && printf 'FROM python:3.12-slim\n' > ambig/docker/Dockerfile.prod)
"$KIT" init "$GL2" --stack python:ingestion,python:ambig --modules devops --forge gitlab --ci auto --harness none --yes --no-deps --no-setup --no-tools >"$GL2.init.log" 2>&1
check "kit:1201 GitLab CD uses actual ingestion/docker/Dockerfile, skips ambiguous ambig component, and guides user" \
  "[ ! -e \"\$GL2/ingestion/Dockerfile\" ] \
   && yaml_ok \"\$GL2/.gitlab/ci/cd.yml\" \
   && ruby -ryaml -e '
     d = YAML.load_file(ARGV[0])
     ing = d[\"build-ingestion\"] or exit(1)
     ok = ing[\"variables\"][\"COMP_CONTEXT\"] == \"ingestion\" &&
          ing[\"variables\"][\"COMP_DOCKERFILE\"] == \"ingestion/docker/Dockerfile\" &&
          !d.key?(\"build-ambig\") &&
          d[\"scan-images\"][\"variables\"][\"CD_SCAN_IMAGES\"] == \"ingestion\" &&
          d[\".build-image\"][\"script\"].join(\" \").include?(\"--file\")
     exit(ok ? 0 : 1)
   ' \"\$GL2/.gitlab/ci/cd.yml\" \
   && grep -q 'found multiple Dockerfiles.*skipped GitLab CD build job.*COMP_DOCKERFILE' \"\$GL2.init.log\""

# 3c. kit:1203 — GitLab CD allocates unique component IDs from full path (services/api vs tools/api)
GL3="$WORK/gl-nested-cd"; fresh "$GL3"
(cd "$GL3" && git init -q -b main && mkdir -p services/api tools/api \
  && printf '[project]\nname="svc-api"\n' > services/api/pyproject.toml \
  && printf '[project]\nname="tools-api"\n' > tools/api/pyproject.toml)
"$KIT" init "$GL3" --stack python:services/api,python:tools/api --modules devops --forge gitlab --ci auto --harness none --yes --no-deps --no-setup --no-tools >"$GL3.init.log" 2>&1
check "kit:1203 GitLab CD emits distinct build jobs, COMP_IMAGE, COMP_DOCKERFILE, and CD_SCAN_IMAGES for services/api and tools/api" \
  "yaml_ok \"\$GL3/.gitlab/ci/cd.yml\" \
   && [ \"\$(grep -c '^build-' \"\$GL3/.gitlab/ci/cd.yml\")\" = 2 ] \
   && ruby -ryaml -e '
     d = YAML.load_file(ARGV[0])
     s = d[\"build-services-api\"] or exit(1)
     t = d[\"build-tools-api\"] or exit(1)
     ok = s[\"variables\"][\"COMP_IMAGE\"] == \"services-api\" &&
          s[\"variables\"][\"COMP_CONTEXT\"] == \"services/api\" &&
          s[\"variables\"][\"COMP_DOCKERFILE\"] == \"services/api/Dockerfile\" &&
          t[\"variables\"][\"COMP_IMAGE\"] == \"tools-api\" &&
          t[\"variables\"][\"COMP_CONTEXT\"] == \"tools/api\" &&
          t[\"variables\"][\"COMP_DOCKERFILE\"] == \"tools/api/Dockerfile\" &&
          d[\"scan-images\"][\"variables\"][\"CD_SCAN_IMAGES\"] == \"services-api tools-api\"
     exit(ok ? 0 : 1)
   ' \"\$GL3/.gitlab/ci/cd.yml\""

# 3d. kit:1548 — GitLab quality jobs reserve kit-quality-gates and deduplicate all component job names
GL4="$WORK/gl-quality-uniq"; fresh "$GL4"
(cd "$GL4" && git init -q -b main && mkdir -p gates gates-2 web \
  && printf '[project]\nname="g1"\n' > gates/pyproject.toml \
  && printf 'module g2\ngo 1.22\n' > gates-2/go.mod \
  && printf '{"name":"web","version":"1.0.0"}\n' > web/package.json)
"$KIT" init "$GL4" --stack python:gates,go:gates-2,node:web --modules none --forge gitlab --ci auto --harness none --yes --no-deps --no-setup --no-tools >"$GL4.init.log" 2>&1
check "kit:1548 GitLab quality jobs reserve kit-quality-gates and allocate unique names for gates, gates-2, web" \
  "yaml_ok \"\$GL4/.gitlab-ci.yml\" \
   && [ \"\$(grep -c '^kit-quality-' \"\$GL4/.gitlab-ci.yml\")\" = 4 ] \
   && [ \"\$(grep '^kit-quality-' \"\$GL4/.gitlab-ci.yml\" | sort -u | wc -l | tr -d ' ')\" = 4 ] \
   && ruby -ryaml -e '
     d = YAML.load_file(ARGV[0])
     repo = d[\"kit-quality-gates\"] or exit(1)
     g1   = d[\"kit-quality-gates-2\"] or exit(1)
     g2   = d[\"kit-quality-gates-2-2\"] or exit(1)
     web  = d[\"kit-quality-web\"] or exit(1)
     ok = repo[\"script\"].join(\" \").include?(\"kit-ci task-gates\") &&
          g1[\"script\"].join(\" \").include?(\"kit-run --component gates \") &&
          g2[\"script\"].join(\" \").include?(\"kit-run --component gates-2 \") &&
          web[\"script\"].join(\" \").include?(\"kit-run --component web \")
     exit(ok ? 0 : 1)
   ' \"\$GL4/.gitlab-ci.yml\""

# 3e. kit:1216 — Exclude child component roots from every Dockerfile search (not only repo root)
GL5="$WORK/gl-child-prune"; fresh "$GL5"
(cd "$GL5" && git init -q -b main && mkdir -p services/api \
  && printf '[project]\nname="api"\n' > services/api/pyproject.toml \
  && printf 'print("ok")\n' > services/api/app.py \
  && printf 'FROM python:3.12-slim\nCOPY app.py /app.py\n' > services/api/Dockerfile)
"$KIT" init "$GL5" --stack generic:services,python:services/api --modules devops --forge gitlab --ci auto --harness none --yes --no-deps --no-setup --no-tools >"$GL5.init.log" 2>&1
check "kit:1216 GitLab CD prunes child component services/api when searching generic parent services (only build-services-api emitted)" \
  "yaml_ok \"\$GL5/.gitlab/ci/cd.yml\" \
   && [ \"\$(grep -c '^build-' \"\$GL5/.gitlab/ci/cd.yml\")\" = 1 ] \
   && ruby -ryaml -e '
     d = YAML.load_file(ARGV[0])
     api = d[\"build-services-api\"] or exit(1)
     ok = !d.key?(\"build-services\") &&
          api[\"variables\"][\"COMP_CONTEXT\"] == \"services/api\" &&
          api[\"variables\"][\"COMP_DOCKERFILE\"] == \"services/api/Dockerfile\" &&
          d[\"scan-images\"][\"variables\"][\"CD_SCAN_IMAGES\"] == \"services-api\"
     exit(ok ? 0 : 1)
   ' \"\$GL5/.gitlab/ci/cd.yml\""

GL6="$WORK/gl-child-prune-both"; fresh "$GL6"
(cd "$GL6" && git init -q -b main && mkdir -p services/docker services/api \
  && printf 'FROM alpine:3.20\n' > services/docker/Dockerfile \
  && printf '[project]\nname="api"\n' > services/api/pyproject.toml \
  && printf 'FROM python:3.12-slim\n' > services/api/Dockerfile)
"$KIT" init "$GL6" --stack generic:services,python:services/api --modules devops --forge gitlab --ci auto --harness none --yes --no-deps --no-setup --no-tools >"$GL6.init.log" 2>&1
check "kit:1216 parent services selects its own services/docker/Dockerfile without colliding with child services/api/Dockerfile" \
  "yaml_ok \"\$GL6/.gitlab/ci/cd.yml\" \
   && [ \"\$(grep -c '^build-' \"\$GL6/.gitlab/ci/cd.yml\")\" = 2 ] \
   && ruby -ryaml -e '
     d = YAML.load_file(ARGV[0])
     svc = d[\"build-services\"] or exit(1)
     api = d[\"build-services-api\"] or exit(1)
     ok = svc[\"variables\"][\"COMP_CONTEXT\"] == \"services\" &&
          svc[\"variables\"][\"COMP_DOCKERFILE\"] == \"services/docker/Dockerfile\" &&
          api[\"variables\"][\"COMP_CONTEXT\"] == \"services/api\" &&
          api[\"variables\"][\"COMP_DOCKERFILE\"] == \"services/api/Dockerfile\" &&
          d[\"scan-images\"][\"variables\"][\"CD_SCAN_IMAGES\"] == \"services services-api\"
     exit(ok ? 0 : 1)
   ' \"\$GL6/.gitlab/ci/cd.yml\""

# ---------------------------------------------------------------- 4. Auto .gitattributes for API apigen
printf '\n== 4. Auto .gitattributes linguist-generated=true for api module + cmd_apigen\n'
check "api module init adds commented linguist-generated=true line to .gitattributes" \
  "grep -q '^# .*linguist-generated=true' \"\$GL1/.gitattributes\" && ! grep -q '^[^#].*linguist-generated=true' \"\$GL1/.gitattributes\""
perl -pi -e 's|^cmd_apigen:.*|cmd_apigen: npx -y openapi-typescript\@7.4.4 docs/api/openapi.yaml -o frontend/src/shared/api/schema.d.ts|' "$GL1/.agent/project.yaml"
commit_all "$GL1"
"$KIT" upgrade "$GL1" >"$GL1.apigen.log" 2>&1
check "kit upgrade adds active linguist-generated=true entry matching cmd_apigen -o path" \
  "grep -qx 'frontend/src/shared/api/schema.d.ts linguist-generated=true' \"\$GL1/.gitattributes\""
commit_all "$GL1"
"$KIT" upgrade "$GL1" >"$GL1.apigen2.log" 2>&1
check "repeated kit upgrade does not duplicate .gitattributes linguist-generated line" \
  "[ \"\$(grep -cx 'frontend/src/shared/api/schema.d.ts linguist-generated=true' \"\$GL1/.gitattributes\")\" = 1 ]"

# 4b. Phase 2 opt-in upgrade keys: upgraded repos get disabled 0.29 gate defaults while new repos keep strict defaults
UPG="$WORK/upg-optin"; fresh "$UPG"
(cd "$UPG" && git init -q -b main && printf '{"name":"upg","version":"1.0.0"}\n' > package.json)
"$KIT" init "$UPG" --stack node --modules none --harness none --yes --no-deps --no-setup --no-tools >"$UPG.init.log" 2>&1
check "new kit init writes strict 0.29 gate defaults (size_files_m: 60, require_independent_review: true, max_manual_test_pct: 20)" \
  "grep -qE '^size_files_m:[[:space:]]*60\b' \"\$UPG/.agent/project.yaml\" \
   && grep -qE '^require_independent_review:[[:space:]]*true\b' \"\$UPG/.agent/project.yaml\" \
   && grep -qE '^max_manual_test_pct:[[:space:]]*20\b' \"\$UPG/.agent/project.yaml\""
perl -pi -e 's/^kit_version:.*/kit_version: 0.28.0/; s/^(size_files_m|require_independent_review|max_manual_test_pct):.*\n//' "$UPG/.agent/project.yaml"
perl -pi -e 's/^kit_version:.*/kit_version: 0.28.0/' "$UPG/.agent/kit.lock"
commit_all "$UPG"
"$KIT" upgrade "$UPG" >"$UPG.up.log" 2>&1
check "kit upgrade appends opt-in disabled 0.29 gate defaults (size_files_m: 0, require_independent_review: false, max_manual_test_pct: 0)" \
  "grep -qE '^size_files_m:[[:space:]]*0\b' \"\$UPG/.agent/project.yaml\" \
   && grep -qE '^require_independent_review:[[:space:]]*false\b' \"\$UPG/.agent/project.yaml\" \
   && grep -qE '^max_manual_test_pct:[[:space:]]*0\b' \"\$UPG/.agent/project.yaml\""

# ---------------------------------------------------------------- 5. kit-task finish <-> lib-forge.sh end-to-end (GitLab REST API v4)
printf '\n== 5. kit-task finish <-> lib-forge.sh end-to-end (fake-gitlab.py)\n'
GL_PORT_FILE="$WORK/gl.port"
GL_LOG="$WORK/gl.log"
rm -f "$GL_PORT_FILE" "$GL_LOG"
# fake-gitlab.py expects: <log-file> <port-file> with token "secret-token"
python3 "$ROOT/tests/lib/fake-gitlab.py" "$GL_LOG" "$GL_PORT_FILE" >/dev/null 2>&1 &
GLPID=$!
for _ in $(seq 1 50); do
  [ -s "$GL_PORT_FILE" ] && break
  sleep 0.1
done
GL_PORT="$(cat "$GL_PORT_FILE" 2>/dev/null || echo 0)"
check "fake-gitlab.py listening on localhost" "[ \"$GL_PORT\" -gt 0 ]"

FG="$WORK/fg-finish"; FGR="$WORK/fg-remote.git"; fresh "$FG"; rm -rf "$FGR"
git init -q --bare "$FGR"
(cd "$FG" && git init -q -b main && printf '{"name":"fg","version":"1.0.0"}\n' > package.json)
"$KIT" init "$FG" --stack node --modules none --forge gitlab --harness none --yes --no-deps --no-setup --no-tools >"$FG.init.log" 2>&1
perl -0pi -e 's/(<!--.*?-->)|\bTODO\b/defined $1 ? $1 : "done"/gse' "$FG/.agent/context/PROJECT.md"
perl -pi -e 's/^cmd_(format_check|lint|typecheck|arch|test|coverage|build):.*/cmd_$1:/' "$FG/.agent/project.yaml"
perl -pi -e "s|^gitlab_url:.*|gitlab_url: http://127.0.0.1:${GL_PORT}|; s|^gitlab_project:.*|gitlab_project: acme/demo|" "$FG/.agent/project.yaml"
(cd "$FG" && git remote add origin "$FGR" && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: init" --no-verify \
  && git branch -f develop && git -c core.hooksPath=/dev/null push -q origin main develop && git checkout -q develop)

fin1_rc=0
fin1_out="$(cd "$FG" && .agent/scripts/kit-task new "Wire forge MR" --type chore --size S >/dev/null \
  && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1 \
  && f="$(ls .agent/tasks/TASK-001-*.md)" \
  && perl -0pi -e 's/(## 1\. Understand\n(?:<!--.*?-->\n)?)/$1Source: forge integration test\n/s; s/^- \[ \] (.*)$/- [x] $1 — n\/a: chore/mg; s/(## 3\. Solution\n(?:<!--.*?-->\n)?)/$1Update README.\n/s; s/(## 7\. Result\n(?:<!--.*?-->\n)?)/$1Done.\n/s' "$f" \
  && printf 'hello\n' > README.md \
  && .agent/scripts/kit-task checkpoint "update readme" >/dev/null 2>&1 \
  && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token .agent/scripts/kit-task finish 2>&1)" || fin1_rc=$?
check "kit-task finish creates GitLab MR via lib-forge.sh REST API fallback" \
  "[ $fin1_rc -eq 0 ] && printf '%s\n' \"\$fin1_out\" | grep -q 'merge_requests/' && [ \"\$(jq -s '[.[] | select(.m==\"POST\" and (.p | contains(\"/merge_requests\")))] | length' \"\$GL_LOG\")\" = 1 ]"

fin2_rc=0
fin2_out="$(cd "$FG" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token .agent/scripts/kit-task finish 2>&1)" || fin2_rc=$?
check "kit-task finish re-run reuses existing open MR idempotently (no duplicate POST)" \
  "[ $fin2_rc -eq 0 ] && printf '%s\n' \"\$fin2_out\" | grep -q 'already open' && [ \"\$(jq -s '[.[] | select(.m==\"POST\" and (.p | contains(\"/merge_requests\")))] | length' \"\$GL_LOG\")\" = 1 ]"

printf '\nIntegration suite: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
