#!/usr/bin/env bash
# Phase 2 integration regression tests (offline):
#   1. kit remove <module> (unmodified removal, modified preservation & --force, AGENTS.md, manifest, settings, dangling symlinks, MCP prune)
#   2. wire_harnesses across claude,antigravity,gemini,codex (native hooks, gemini merge preservation, auto MCP sync incl. .mcp.json, upgrade --harness none)
#   3. kit init --forge gitlab multi-component CI + CD (.gitlab/ci/cd.yml) + renovate.json + clean upgrade stability
#   4. auto .gitattributes linguist-generated=true for api module + cmd_apigen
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

# Re-add openspec, modify config.yaml again, and remove with --force
"$KIT" add openspec --dir "$R1" --yes >"$R1.readd.log" 2>&1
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
