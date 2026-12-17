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

# Helper wrappers returning: deny | ask | pass | err:<rc>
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
  elif [ "$rc" -ne 0 ]; then echo "err:$rc"
  elif printf '%s' "$out" | grep -q '"permissionDecision":"ask"'; then echo ask
  else echo pass; fi
}

run_gb() {
  local cmd="$1" pdir="${2:-$REPO}" rc=0 out=""
  out="$(jq -cn --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' | CLAUDE_PROJECT_DIR="$pdir" "$REPO/.agent/hooks/guard-bash.sh" 2>&1)" || rc=$?
  if [ "$rc" -eq 2 ]; then echo deny
  elif [ "$rc" -ne 0 ]; then echo "err:$rc"
  elif printf '%s' "$out" | grep -q '"permissionDecision":"ask"'; then echo ask
  else echo pass; fi
}

run_mcp() {
  local tool="$1" args_json="$2" allow_w="${3:-}" rc=0 out=""
  out="$(jq -cn --arg t "$tool" --argjson a "$args_json" '{tool_name:$t,tool_input:$a}' | KIT_MCP_ALLOW_WRITE="$allow_w" CLAUDE_PROJECT_DIR="$REPO" "$REPO/.agent/hooks/guard-mcp.sh" 2>&1)" || rc=$?
  if [ "$rc" -eq 2 ]; then echo deny
  elif [ "$rc" -ne 0 ]; then echo "err:$rc"
  elif printf '%s' "$out" | grep -q '"permissionDecision":"ask"'; then echo ask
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
printf '# Draft\n' > "$REPO/.agent/tasks/TASK-999-staged.md"
printf -- '---\nid: TASK-998\ntemplate: 2\nsize: M\ntype: feature\n---\n## 1. Goal\nold\n' > "$REPO/.agent/tasks/TASK-998-legacy.md"
printf -- '---\nid: TASK-997\ntemplate: 4\nsize: L\ntype: feature\n---\n## 1. Goal\nold\n' > "$REPO/.agent/tasks/TASK-997-modern.md"
check "guard-files validates task metadata initialization after a placeholder write while preserving genuinely legacy tasks" \
  "[ \"\$(run_gf Write '.agent/tasks/TASK-999-staged.md' '{\"content\":\"---\\nid: TASK-999\\ntemplate: 1\\nsize: L\\n---\\n\"}')\" = ask ] && [ \"\$(run_gf Write '.agent/tasks/TASK-999-staged.md' '{\"content\":\"---\\nid: TASK-999\\nsize: L\\ntype: feature\\n---\\n\"}')\" = ask ] && [ \"\$(run_gf Write '.agent/tasks/TASK-999-staged.md' '{\"content\":\"---\\nid: TASK-999\\ntemplate: 4\\nsize: M\\n---\\n\"}')\" = pass ] && [ \"\$(run_gf Edit '.agent/tasks/TASK-998-legacy.md' '{\"old_string\":\"old\",\"new_string\":\"new\"}')\" = pass ] && [ \"\$(run_gf Edit '.agent/tasks/TASK-998-legacy.md' '{\"old_string\":\"template: 2\",\"new_string\":\"template: 1\"}')\" = ask ]"
GF_TPL_DQ="$(jq -cn '{old_string:"template: 4",new_string:"template: \"4\""}')"
GF_TPL_SQ="$(jq -cn '{old_string:"template: 4",new_string:"template: \u00274\u0027"}')"
GF_TPL_CAP="$(jq -cn '{old_string:"template: 4",new_string:"Template: 4"}')"
GF_SZ_CAP="$(jq -cn '{old_string:"size: L",new_string:"Size: L"}')"
GF_TPL_OK="$(jq -cn '{old_string:"old",new_string:"new"}')"
GF_TPL_LEG_DQ="$(jq -cn '{old_string:"template: 2",new_string:"template: \"2\""}')"
GF_NEW_DQ="$(jq -cn '{content:"---\nid: TASK-996\ntemplate: \"4\"\nsize: M\n---\n"}')"
GF_NEW_SQ="$(jq -cn '{content:"---\nid: TASK-996\ntemplate: \u00274\u0027\nsize: M\n---\n"}')"
GF_NEW_CAP="$(jq -cn '{content:"---\nid: TASK-996\nTemplate: 4\nsize: M\n---\n"}')"
check "guard-files matches kit-task template/size parsing (rejects quoting template: \"4\" / '4' or capitalizing Template:/Size: on existing & new tasks)" \
  "[ \"\$(run_gf Edit '.agent/tasks/TASK-997-modern.md' \"\$GF_TPL_DQ\")\" = ask ] && [ \"\$(run_gf Edit '.agent/tasks/TASK-997-modern.md' \"\$GF_TPL_SQ\")\" = ask ] && [ \"\$(run_gf Edit '.agent/tasks/TASK-997-modern.md' \"\$GF_TPL_CAP\")\" = ask ] && [ \"\$(run_gf Edit '.agent/tasks/TASK-997-modern.md' \"\$GF_SZ_CAP\")\" = ask ] && [ \"\$(run_gf Edit '.agent/tasks/TASK-997-modern.md' \"\$GF_TPL_OK\")\" = pass ] && [ \"\$(run_gf Edit '.agent/tasks/TASK-998-legacy.md' \"\$GF_TPL_LEG_DQ\")\" = ask ] && [ \"\$(run_gf Write '.agent/tasks/TASK-996-q.md' \"\$GF_NEW_DQ\")\" = ask ] && [ \"\$(run_gf Write '.agent/tasks/TASK-996-sq.md' \"\$GF_NEW_SQ\")\" = ask ] && [ \"\$(run_gf Write '.agent/tasks/TASK-996-cap.md' \"\$GF_NEW_CAP\")\" = ask ]"
rm -f "$REPO/.agent/tasks/TASK-999-staged.md" "$REPO/.agent/tasks/TASK-998-legacy.md" "$REPO/.agent/tasks/TASK-997-modern.md"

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
check "guard-bash resolves relative guardrail mutation & redirect targets after cd while preserving reads and kit execution" \
  "[ \"\$(run_gb 'cd .agent/hooks && rm guard-bash.sh')\" = deny ] && [ \"\$(run_gb 'cd .agent/hooks && echo evil > guard-bash.sh')\" = deny ] && [ \"\$(run_gb 'cd .agent && mv hooks/guard-bash.sh /tmp/x')\" = deny ] && [ \"\$(run_gb 'cd .agent/tasks && rm ../hooks/guard-bash.sh')\" = deny ] && [ \"\$(run_gb 'cd .claude && rm settings.json')\" = deny ] && [ \"\$(run_gb 'env -C .agent/hooks rm guard-bash.sh')\" = deny ] && [ \"\$(run_gb '(cd .agent/hooks && rm guard-bash.sh)')\" = deny ] && [ \"\$(run_gb 'cd .agent/hooks && cat guard-bash.sh')\" = pass ] && [ \"\$(run_gb 'cd .agent/scripts && ./kit-task status')\" = pass ] && [ \"\$(run_gb 'cd .agent/hooks && rm -f /tmp/nonexistent')\" = pass ]"
check "guard-bash tracks cd - / pushd+popd and rejects unresolved cd transitions before git branch checks" \
  "[ \"\$(run_gb \"cd '$WT' && cd -; git commit -m fix\")\" = deny ] && [ \"\$(run_gb \"pushd '$WT' && popd && git commit -m fix\")\" = deny ] && [ \"\$(run_gb 'cd - && git commit -m fix')\" = deny ] && [ \"\$(run_gb \"cd '$WT' && cd \\\"\\\$OTHER\\\" && git commit -m fix\")\" = deny ] && [ \"\$(run_gb \"cd '$REPO' && cd -; git commit -m fix\" '$WT')\" = pass ]"
check "guard-bash retains executable command substitutions inside git commit -m while filtering non-executable prose" \
  "[ \"\$(run_gb 'git commit -m \"\$(cat .env)\"' '$WT')\" = deny ] && [ \"\$(run_gb 'git commit -m \"\$(cat \".env\")\"' '$WT')\" = deny ] && [ \"\$(run_gb 'git commit -m \"fix: \`cat .env\`\"' '$WT')\" = deny ] && [ \"\$(run_gb 'git commit -m \"fix: \$(npm publish)\"' '$WT')\" = ask ] && [ \"\$(run_gb 'git commit -m \"fix: \`npm publish\`\"' '$WT')\" = ask ] && [ \"\$(run_gb 'git commit -m '\''docs: \$(cat .env) and \$(npm publish)'\''' '$WT')\" = pass ] && [ \"\$(run_gb 'git commit -m \"docs: \\\$(cat .env)\"' '$WT')\" = pass ]"
check "guard-bash preserves pipeline context for echo/printf piped to shells while keeping plain prose harmless" \
  "[ \"\$(run_gb \"printf '%s' 'npm publish' | sh\")\" = ask ] && [ \"\$(run_gb \"echo 'cat .env' | bash\")\" = deny ] && [ \"\$(run_gb \"(printf '%s' 'npm publish') | sh\")\" = ask ] && [ \"\$(run_gb 'sh -c \"\$(printf '\''%s'\'' '\''npm publish'\'')\"')\" = ask ] && [ \"\$(run_gb \"printf '%s\\n' 'never run npm publish'\")\" = pass ] && [ \"\$(run_gb 'echo \"never run npm publish\" || true')\" = pass ]"
check "guard-bash parses env/wrapper option arity explicitly so env -i sudo is denied while env -u sudo id passes" \
  "[ \"\$(run_gb 'env sudo id')\" = deny ] && [ \"\$(run_gb 'env -i sudo id')\" = deny ] && [ \"\$(run_gb 'env - sudo id')\" = deny ] && [ \"\$(run_gb 'env --ignore-environment sudo id')\" = deny ] && [ \"\$(run_gb 'env -i -u HOME PATH=/bin sudo id')\" = deny ] && [ \"\$(run_gb 'env -S \"sudo id\"')\" = deny ] && [ \"\$(run_gb 'xargs -0 sudo rm')\" = deny ] && [ \"\$(run_gb 'env -i id')\" = pass ] && [ \"\$(run_gb 'env -u sudo id')\" = pass ]"
h_py_pub="$(printf "python3 - <<'PY'\nimport os\nos.system(\"npm publish\")\nPY")"
h_py_pub_argv="$(printf "python3 - <<'PY'\nimport subprocess\nsubprocess.run([\"npm\", \"publish\"])\nPY")"
h_py_docker="$(printf "python3 - <<'PY'\nimport os\nos.system(\"docker compose --env prod up -d\")\nPY")"
h_doc_pub="$(printf "cat > docs/release.md <<'EOF'\nRun npm publish and terraform apply only from CI\nEOF")"
check "guard-bash applies deployment/docker approval to interpreter heredoc bodies (c_code) while excluding data heredocs" \
  "[ \"\$(run_gb \"\$h_py_pub\")\" = ask ] && [ \"\$(run_gb \"\$h_py_pub_argv\")\" = ask ] && [ \"\$(run_gb \"\$h_py_docker\")\" = ask ] && [ \"\$(run_gb \"\$h_doc_pub\")\" = pass ]"
check "guard-bash normalizes single- and double-quoted redirect targets for CONFIRMED/plan_approved/ADR/MCP while keeping code exemption" \
  "[ \"\$(run_gb \"printf 'CONFIRMED: yes\\n' > 'docs/answer.md'\")\" = ask ] && [ \"\$(run_gb 'printf \"CONFIRMED: yes\\n\" > \"docs/my answer.md\"')\" = ask ] && [ \"\$(run_gb \"printf 'plan_approved: Bot 2026-12-17\\n' > '.agent/tasks/TASK-001-x.md'\")\" = ask ] && [ \"\$(run_gb 'printf \"status: accepted\\n\" > \"docs/adr/0001-x.md\"')\" = ask ] && [ \"\$(run_gb \"printf '{}' > '.mcp.json'\")\" = ask ] && [ \"\$(run_gb 'printf \"{}\" > \".mcp.json\"')\" = ask ] && [ \"\$(run_gb \"printf 'export const CONFIRMED: string = \\\"ok\\\";\\n' > 'src/status.ts'\")\" = pass ]"

# Large (>128 KiB) Bash commands via stdin/temp files + fail-closed when Perl parser fails to launch
BIG_BASH_TMP="$WORK/big-bash"
mkdir -p "$BIG_BASH_TMP/badbin"
cat > "$BIG_BASH_TMP/badbin/perl" <<'EOF'
#!/bin/sh
exit 127
EOF
chmod +x "$BIG_BASH_TMP/badbin/perl"
python3 - "$REPO" "$BIG_BASH_TMP" <<'PY'
import json, sys
repo, outdir = sys.argv[1], sys.argv[2]
pad = "# " + ("a" * 160000) + "\n"  # >128 KiB, zero-entropy for gitleaks
cases = {
    "mut": pad + "cd .agent/hooks && rm guard-bash.sh",
    "redir": pad + "echo evil > .claude/settings.json",
    "push": pad + "git push --force origin main",
    "mcp": pad + "echo {} > .mcp.json",
    "ok": pad + "git status",
}
for name, cmd in cases.items():
    with open(f"{outdir}/gb-{name}.json", "w") as f:
        json.dump({"tool_name": "Bash", "tool_input": {"command": cmd}}, f)
    with open(f"{outdir}/cdx-{name}.json", "w") as f:
        json.dump({"cwd": repo, "session_id": "bigbash", "tool_name": "Bash", "tool_input": {"command": cmd}}, f)
PY
gb_big_rc() { local rc=0; CLAUDE_PROJECT_DIR="$REPO" "$REPO/.agent/hooks/guard-bash.sh" < "$1" >/dev/null 2>&1 || rc=$?; echo "$rc"; }
GB_BIG_MCP_OUT="$(CLAUDE_PROJECT_DIR="$REPO" "$REPO/.agent/hooks/guard-bash.sh" < "$BIG_BASH_TMP/gb-mcp.json" 2>&1)"
CDX_BIG_MUT="$("$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse < "$BIG_BASH_TMP/cdx-mut.json")"
CDX_BIG_OK="$("$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse < "$BIG_BASH_TMP/cdx-ok.json")"
FAIL_PERL_RC=0; printf '{"tool_name":"Bash","tool_input":{"command":"git status"}}' | PATH="$BIG_BASH_TMP/badbin:$PATH" CLAUDE_PROJECT_DIR="$REPO" "$REPO/.agent/hooks/guard-bash.sh" >/dev/null 2>&1 || FAIL_PERL_RC=$?
FAIL_PERL_ADAPTER="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"fp1",tool_name:"Bash",tool_input:{command:"git status"}}' | PATH="$BIG_BASH_TMP/badbin:$PATH" "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse 2>/dev/null || true)"
# Note: when badbin/perl intercepts harness-adapter's own perl, simulate guard-bash perl failure via wrapper PATH only inside guard-bash
GB_FAKE_BIN="$BIG_BASH_TMP/fakegb"
mkdir -p "$GB_FAKE_BIN"
cat > "$GB_FAKE_BIN/perl" <<'EOF'
#!/bin/sh
exit 255
EOF
chmod +x "$GB_FAKE_BIN/perl"
FAIL_PERL_255_RC=0; printf '{"tool_name":"Bash","tool_input":{"command":"echo hi && rm .agent/hooks/guard-bash.sh"}}' | PATH="$GB_FAKE_BIN:$PATH" CLAUDE_PROJECT_DIR="$REPO" "$REPO/.agent/hooks/guard-bash.sh" >/dev/null 2>&1 || FAIL_PERL_255_RC=$?
check "guard-bash handles >128 KiB commands via stdin/files (no E2BIG bypass) and fails closed on Perl parser launch/exit failures" \
  "[ \"\$(gb_big_rc '$BIG_BASH_TMP/gb-mut.json')\" -eq 2 ] && [ \"\$(gb_big_rc '$BIG_BASH_TMP/gb-redir.json')\" -eq 2 ] && [ \"\$(gb_big_rc '$BIG_BASH_TMP/gb-push.json')\" -eq 2 ] && printf '%s' \"\$GB_BIG_MCP_OUT\" | grep -q '\"permissionDecision\":\"ask\"' && [ \"\$(gb_big_rc '$BIG_BASH_TMP/gb-ok.json')\" -eq 0 ] && printf '%s' \"\$CDX_BIG_MUT\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$CDX_BIG_OK\" | jq -e '.hookSpecificOutput.permissionDecision == \"allow\"' >/dev/null && [ \"\$FAIL_PERL_RC\" -eq 2 ] && [ \"\$FAIL_PERL_255_RC\" -eq 2 ]"

printf '\n== 3. guard-mcp.sh PreToolUse guard ==\n'
check "guard-mcp denies mutating & shell MCP tools by default" \
  "[ \"\$(run_mcp mcp__serena__replace_symbol_body '{\"path\":\"src/a.ts\"}')\" = deny ] && [ \"\$(run_mcp mcp__serena__write_file '{\"path\":\"src/a.ts\"}')\" = deny ] && [ \"\$(run_mcp mcp__serena__create_text_file '{\"relative_path\":\".agent/hooks/guard-bash.sh\",\"content\":\"x\"}')\" = deny ] && [ \"\$(run_mcp mcp_serena_create_text_file '{\"relative_path\":\"src/a.ts\"}')\" = deny ] && [ \"\$(run_mcp mcp__serena__execute_shell_command '{\"command\":\"ls\"}')\" = deny ] && [ \"\$(run_mcp mcp__serena__replace_in_files '{\"path\":\"src/a.ts\"}')\" = deny ] && [ \"\$(run_mcp mcp__serena__safe_delete_symbol '{\"name\":\"x\"}')\" = deny ] && [ \"\$(run_mcp mcp__serena__insert_at_line '{\"path\":\"src/a.ts\"}')\" = deny ] && [ \"\$(run_mcp mcp__serena__onboarding '{}')\" = deny ] && [ \"\$(run_mcp mcp__serena__serena_repl '{}')\" = deny ] && [ \"\$(run_mcp mcp__serena__jet_brains_move '{}')\" = deny ] && [ \"\$(run_mcp mcp__serena__jet_brains_inline_symbol '{}')\" = deny ] && [ \"\$(run_mcp mcp__fs__delete_file '{\"path\":\"src/a.ts\"}')\" = deny ] && [ \"\$(run_mcp mcp__fs__create_file '{\"path\":\"src/a.ts\"}')\" = deny ] && [ \"\$(run_mcp mcp__shell__execute_shell '{\"cmd\":\"ls\"}')\" = deny ] && [ \"\$(run_mcp mcp__agent__run_command '{\"cmd\":\"ls\"}')\" = deny ] && [ \"\$(run_mcp mcp__db__drop_table '{\"table\":\"users\"}')\" = deny ] && [ \"\$(run_mcp mcp__serena__renameSymbol '{\"name\":\"x\"}')\" = deny ]"
mkdir -p "$REPO/.agent/plugins/custom-mcp"
printf '{"mcpServers":{"custom-mcp":{"type":"stdio","command":"echo"}}}\n' > "$REPO/.agent/plugins/custom-mcp/mcp.json"
printf '{"deny_tools":["custom_mutate_op"]}\n' > "$REPO/.agent/plugins/custom-mcp/mcp.meta.json"
check "guard-mcp enforces plugin mcp.meta.json deny_tools and blocks guardrail writes even when allowlisted" \
  "[ \"\$(run_mcp mcp__custom-mcp__custom_mutate_op '{}')\" = deny ] && [ \"\$(run_mcp mcp__serena__check_onboarding_performed '{}')\" = pass ] && [ \"\$(run_mcp mcp__serena__create_text_file '{\"relative_path\":\".agent/hooks/guard-bash.sh\"}' 'mcp__serena__create_text_file')\" = deny ] && [ \"\$(run_mcp mcp__serena__create_text_file '{\"relative_path\":\"src/a.ts\"}' 'mcp__serena__create_text_file')\" = pass ]"
rm -rf "$REPO/.agent/plugins/custom-mcp"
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
check "guard-mcp denies non-localhost, multi-host, staging/prod, KIT_DEV_DB_RO_URI env, and libpq ?host=/?hostaddr=/conninfo DB targets (allows localhost / 127.0.0.1)" \
  "[ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\",\"dsn\":\"postgresql://ro@prod-db.internal:5432/hrm\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\",\"host\":\"staging.db.example.com\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"uri\":\"postgresql://u:p@localhost:5432,10.0.0.5:5432/db\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"uri\":\"postgresql://u:p@localhost:5432/db?host=10.0.0.5\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"uri\":\"postgresql://u:p@localhost:5432/db?hostaddr=10.0.0.5\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"dsn\":\"host=10.0.0.5 port=5432 dbname=hrm\"}')\" = deny ] && [ \"\$(KIT_DEV_DB_RO_URI='postgresql://ro@prod-db.internal:5432/hrm' run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\"}')\" = deny ] && [ \"\$(KIT_DEV_DB_RO_URI='postgresql://ro@127.0.0.1:5432/hrm' run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\"}')\" = pass ] && [ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\",\"dsn\":\"postgresql://kit_ai_ro@127.0.0.1:5432/hrm\"}')\" = pass ] && [ \"\$(run_mcp mcp__postgres__execute_sql '{\"sql\":\"SELECT 1\"}')\" = pass ]"
check "guard-mcp allows ordinary local DB names like /products while still blocking explicit prod/staging targets and services" \
  "[ \"\$(KIT_DEV_DB_RO_URI='postgresql://kit_ai_ro@127.0.0.1:5432/products' run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\"}')\" = pass ] && [ \"\$(KIT_DEV_DB_RO_URI='host=127.0.0.1 dbname=products' run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\"}')\" = pass ] && [ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\",\"dsn\":\"postgresql://kit_ai_ro@127.0.0.1:5432/products\"}')\" = pass ] && [ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\",\"target\":\"products\"}')\" = pass ] && [ \"\$(KIT_DEV_DB_RO_URI='postgresql://kit_ai_ro@127.0.0.1:5432/products?service=prod' run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\"}')\" = deny ] && [ \"\$(KIT_DEV_DB_RO_URI='service=production' run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\"}')\" = deny ] && [ \"\$(run_mcp mcp__postgres__query '{\"sql\":\"SELECT 1\",\"target\":\"production\"}')\" = deny ]"
MCP_Q_CLAUDE="$(jq -cn --arg cmd "printf '{}' > '.claude/settings.json'" '{cmd:$cmd}')"
MCP_Q_CLAUDE_LOC="$(jq -cn --arg cmd 'printf "{}" > ".claude/settings.local.json"' '{cmd:$cmd}')"
MCP_Q_AGY="$(jq -cn --arg cmd "printf '{}' > '.agents/hooks.json'" '{cmd:$cmd}')"
MCP_Q_CDX="$(jq -cn --arg cmd "printf '{}' > '.codex/hooks.json'" '{cmd:$cmd}')"
MCP_Q_GEM="$(jq -cn --arg cmd "printf '{}' > '.gemini/settings.json'" '{cmd:$cmd}')"
MCP_Q_GIT="$(jq -cn --arg cmd "rm -rf '.git'" '{cmd:$cmd}')"
MCP_Q_HOOKS="$(jq -cn --arg cmd "rm -rf '.agent/hooks'" '{cmd:$cmd}')"
MCP_Q_SCRIPTS="$(jq -cn --arg cmd "rm -rf '.agent/scripts'" '{cmd:$cmd}')"
MCP_Q_GHOOKS="$(jq -cn --arg cmd "rm -rf '.githooks'" '{cmd:$cmd}')"
MCP_Q_OK1="$(jq -cn --arg cmd "printf 'ok' > 'src/app.ts'" '{cmd:$cmd}')"
MCP_Q_OK2="$(jq -cn --arg cmd "printf 'ok' > '.gitignore'" '{cmd:$cmd}')"
check "guard-mcp blocks quoted protected settings files and roots (.git, .agent/hooks) on allowlisted shell MCP tools" \
  "[ \"\$(run_mcp mcp__shell__execute_shell \"\$MCP_Q_CLAUDE\" 'mcp__shell__execute_shell')\" = deny ] && [ \"\$(run_mcp mcp__shell__execute_shell \"\$MCP_Q_CLAUDE_LOC\" 'mcp__shell__execute_shell')\" = deny ] && [ \"\$(run_mcp mcp__shell__execute_shell \"\$MCP_Q_AGY\" 'mcp__shell__execute_shell')\" = deny ] && [ \"\$(run_mcp mcp__shell__execute_shell \"\$MCP_Q_CDX\" 'mcp__shell__execute_shell')\" = deny ] && [ \"\$(run_mcp mcp__shell__execute_shell \"\$MCP_Q_GEM\" 'mcp__shell__execute_shell')\" = deny ] && [ \"\$(run_mcp mcp__shell__execute_shell \"\$MCP_Q_GIT\" 'mcp__shell__execute_shell')\" = deny ] && [ \"\$(run_mcp mcp__shell__execute_shell \"\$MCP_Q_HOOKS\" 'mcp__shell__execute_shell')\" = deny ] && [ \"\$(run_mcp mcp__shell__execute_shell \"\$MCP_Q_SCRIPTS\" 'mcp__shell__execute_shell')\" = deny ] && [ \"\$(run_mcp mcp__shell__execute_shell \"\$MCP_Q_GHOOKS\" 'mcp__shell__execute_shell')\" = deny ] && [ \"\$(run_mcp mcp__shell__execute_shell \"\$MCP_Q_OK1\" 'mcp__shell__execute_shell')\" = pass ] && [ \"\$(run_mcp mcp__shell__execute_shell \"\$MCP_Q_OK2\" 'mcp__shell__execute_shell')\" = pass ]"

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
GEM_MCP_NATIVE="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"g1",tool_name:"mcp_postgres_query",tool_input:{sql:"DROP TABLE users"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness gemini --event PreToolUse)"
GEM_MCP_MATCHER="$(jq -r '.hooks.BeforeTool[] | select(.hooks[].name == "agent-kit-guard-mcp") | .matcher' "$ROOT/core/.gemini/settings.json.kit")"
check "harness-adapter (gemini) emits valid BeforeTool JSON for deny, read_many_files secret, ask, and native mcp_postgres_query DDL" \
  "printf '%s' \"\$GEM_DENY\" | jq -e '.decision == \"deny\" and (.reason | length > 0)' >/dev/null && printf '%s' \"\$GEM_MANY\" | jq -e '.decision == \"deny\"' >/dev/null && printf '%s' \"\$GEM_ASK\" | jq -e '.decision == \"ask\" and (.systemMessage | length > 0)' >/dev/null && printf '%s' \"\$GEM_MCP\" | jq -e '.decision == \"deny\"' >/dev/null && printf '%s' \"\$GEM_MCP_NATIVE\" | jq -e '.decision == \"deny\"' >/dev/null && M=\"\$GEM_MCP_MATCHER\" perl -e 'exit((\"mcp_postgres_query\" =~ /\$ENV{M}/ && \"foo_mcp_bar\" !~ /\$ENV{M}/) ? 0 : 1)'"

CDX_DENY="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"x1",tool_name:"Bash",tool_input:{command:"git push --force origin main"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
CDX_ASK="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"x1",tool_name:"Bash",tool_input:{command:".agent/scripts/kit-kb promote --type lesson"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
CDX_ALLOW="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"x1",tool_name:"Bash",tool_input:{command:"git status"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
CDX_PATCH="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"x1",tool_name:"apply_patch",tool_input:{command:"*** Begin Patch\n*** Update File: .agent/scripts/kit-task\n@@\n-ok\n+evil\n*** End Patch"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
CDX_PATCH_LEGACY="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"x1",tool_name:"apply_patch",tool_input:{patch:"*** Begin Patch\n*** Update File: .agent/scripts/kit-task\n@@\n-ok\n+evil\n*** End Patch"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
CDX_MCP="$(jq -cn --arg cwd "$REPO" '{cwd:$cwd,session_id:"x1",tool_name:"mcp__fs__delete_file",tool_input:{path:"src/app.ts"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
check "harness-adapter (codex) emits valid PreToolUse hookSpecificOutput JSON for deny, ask->deny, allow, native apply_patch command/patch, MCP" \
  "printf '%s' \"\$CDX_DENY\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$CDX_ASK\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\" and (.hookSpecificOutput.permissionDecisionReason | contains(\"Human approval required\"))' >/dev/null && printf '%s' \"\$CDX_ALLOW\" | jq -e '.hookSpecificOutput.permissionDecision == \"allow\"' >/dev/null && printf '%s' \"\$CDX_PATCH\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$CDX_PATCH_LEGACY\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$CDX_MCP\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null"

# Codex apply_patch: Move to protected path vs ordinary rename + hunk-level approval & frontmatter checks
printf -- '---\nid: ADR-0001\nstatus: proposed\n---\n## Context\ninitial\n' > "$REPO/docs/adr/0001-db.md"
printf -- '---\nid: ADR-0002\nstatus: accepted\n---\n## Context\ninitial\n' > "$REPO/docs/adr/0002-accepted.md"
printf '# Spec\nASSUMPTION: soft delete\n' > "$REPO/docs/spec.md"
printf -- '---\nid: TASK-010\ntemplate: 4\nsize: M\ntype: feature\nplan_approved:\n---\n## 1. Goal\nok\n' > "$REPO/.agent/tasks/TASK-010-demo.md"
cdx_patch_dec() {
  jq -cn --arg cwd "$REPO" --arg cmd "$1" '{cwd:$cwd,session_id:"x2",tool_name:"apply_patch",tool_input:{command:$cmd}}' \
    | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse
}
P_MOVE_BAD="$(cdx_patch_dec $'*** Begin Patch\n*** Update File: src/app.ts\n*** Move to: .agent/scripts/kit-task\n@@\n-export const x = 1;\n+export const x = 2;\n*** End Patch')"
P_MOVE_OK="$(cdx_patch_dec $'*** Begin Patch\n*** Update File: src/app.ts\n*** Move to: src/app2.ts\n@@\n-export const x = 1;\n+export const x = 2;\n*** End Patch')"
P_ADR_ACC="$(cdx_patch_dec $'*** Begin Patch\n*** Update File: docs/adr/0001-db.md\n@@\n id: ADR-0001\n-status: proposed\n+status: accepted\n*** End Patch')"
P_ADR_BODY="$(cdx_patch_dec $'*** Begin Patch\n*** Update File: docs/adr/0002-accepted.md\n@@\n ## Context\n-initial\n+clarified\n*** End Patch')"
P_CONF_UPD="$(cdx_patch_dec $'*** Begin Patch\n*** Update File: docs/spec.md\n@@\n-ASSUMPTION: soft delete\n+CONFIRMED: soft delete (Bot)\n*** End Patch')"
P_CONF_ADD="$(cdx_patch_dec $'*** Begin Patch\n*** Update File: docs/spec.md\n@@\n+CONFIRMED: added without context (Bot)\n*** End Patch')"
P_TASK_PA="$(cdx_patch_dec $'*** Begin Patch\n*** Update File: .agent/tasks/TASK-010-demo.md\n@@\n-plan_approved:\n+plan_approved: Bot 2026-12-17\n*** End Patch')"
P_TASK_SZ="$(cdx_patch_dec $'*** Begin Patch\n*** Update File: .agent/tasks/TASK-010-demo.md\n@@\n-size: M\n+size: S\n*** End Patch')"
P_TASK_TP="$(cdx_patch_dec $'*** Begin Patch\n*** Update File: .agent/tasks/TASK-010-demo.md\n@@\n-type: feature\n+type: chore\n*** End Patch')"
P_ADD_TPL1="$(cdx_patch_dec $'*** Begin Patch\n*** Add File: .agent/tasks/TASK-098-bad.md\n+---\n+id: TASK-098\n+template: 1\n+size: M\n+---\n*** End Patch')"
P_ADD_NOTPL="$(cdx_patch_dec $'*** Begin Patch\n*** Add File: .agent/tasks/TASK-097-notpl.md\n+---\n+id: TASK-097\n+size: S\n+---\n*** End Patch')"
P_ADD_OK="$(cdx_patch_dec $'*** Begin Patch\n*** Add File: .agent/tasks/TASK-096-ok.md\n+---\n+id: TASK-096\n+template: 4\n+size: M\n+---\n*** End Patch')"
check "harness-adapter apply_patch guards Move to destinations (blocks protected, allows ordinary rename)" \
  "printf '%s' \"\$P_MOVE_BAD\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$P_MOVE_OK\" | jq -e '.hookSpecificOutput.permissionDecision == \"allow\"' >/dev/null"
check "harness-adapter apply_patch applies approval & frontmatter checks to hunks and Add File bodies" \
  "printf '%s' \"\$P_ADR_ACC\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\" and (.hookSpecificOutput.permissionDecisionReason | contains(\"Human approval required\"))' >/dev/null && printf '%s' \"\$P_ADR_BODY\" | jq -e '.hookSpecificOutput.permissionDecision == \"allow\"' >/dev/null && printf '%s' \"\$P_CONF_UPD\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\" and (.hookSpecificOutput.permissionDecisionReason | contains(\"Human approval required\"))' >/dev/null && printf '%s' \"\$P_CONF_ADD\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\" and (.hookSpecificOutput.permissionDecisionReason | contains(\"Human approval required\"))' >/dev/null && printf '%s' \"\$P_TASK_PA\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\" and (.hookSpecificOutput.permissionDecisionReason | contains(\"Human approval required\"))' >/dev/null && printf '%s' \"\$P_TASK_SZ\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\" and (.hookSpecificOutput.permissionDecisionReason | contains(\"Human approval required\"))' >/dev/null && printf '%s' \"\$P_TASK_TP\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\" and (.hookSpecificOutput.permissionDecisionReason | contains(\"Human approval required\"))' >/dev/null && printf '%s' \"\$P_ADD_TPL1\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\" and (.hookSpecificOutput.permissionDecisionReason | contains(\"Human approval required\"))' >/dev/null && printf '%s' \"\$P_ADD_NOTPL\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\" and (.hookSpecificOutput.permissionDecisionReason | contains(\"Human approval required\"))' >/dev/null && printf '%s' \"\$P_ADD_OK\" | jq -e '.hookSpecificOutput.permissionDecision == \"allow\"' >/dev/null"

# Large (>128 KiB) Write payloads via stdin (no Linux MAX_ARG_STRLEN E2BIG bypass) + fail-closed on malformed JSON
BIG_TMP="$WORK/big-write"
mkdir -p "$BIG_TMP"
python3 - "$REPO" "$BIG_TMP" <<'PY'
import json, sys
repo, outdir = sys.argv[1], sys.argv[2]
big = "a" * 160000  # >128 KiB, zero-entropy for gitleaks
with open(f"{outdir}/agy.json", "w") as f:
    json.dump({"cwd": repo, "conversationId": "big1", "toolCall": {"id": "1", "name": "write_file", "args": {"Path": ".agent/scripts/kit-task", "Content": big}}}, f)
with open(f"{outdir}/gem.json", "w") as f:
    json.dump({"cwd": repo, "session_id": "big2", "tool_name": "write_file", "tool_input": {"file_path": ".agent/scripts/kit-task", "content": big}}, f)
with open(f"{outdir}/cdx.json", "w") as f:
    json.dump({"cwd": repo, "session_id": "big3", "tool_name": "Write", "tool_input": {"file_path": ".agent/scripts/kit-task", "content": big}}, f)
with open(f"{outdir}/direct.json", "w") as f:
    json.dump({"tool_name": "Write", "tool_input": {"file_path": ".agent/scripts/kit-task", "content": big}}, f)
PY
BIG_AGY="$("$REPO/.agent/hooks/harness-adapter.sh" --harness antigravity --event PreToolUse < "$BIG_TMP/agy.json")"
BIG_GEM="$("$REPO/.agent/hooks/harness-adapter.sh" --harness gemini --event PreToolUse < "$BIG_TMP/gem.json")"
BIG_CDX="$("$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse < "$BIG_TMP/cdx.json")"
BIG_DIR_RC=0; CLAUDE_PROJECT_DIR="$REPO" "$REPO/.agent/hooks/guard-files.sh" < "$BIG_TMP/direct.json" >/dev/null 2>&1 || BIG_DIR_RC=$?
BAD_AGY="$(printf '{not-json' | "$REPO/.agent/hooks/harness-adapter.sh" --harness antigravity --event PreToolUse)"
BAD_GEM="$(printf '{not-json' | "$REPO/.agent/hooks/harness-adapter.sh" --harness gemini --event PreToolUse)"
BAD_CDX="$(printf '{not-json' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
check "harness-adapter & guard-files handle >128 KiB Write payloads via stdin and fail closed on malformed JSON" \
  "printf '%s' \"\$BIG_AGY\" | jq -e '.decision == \"deny\"' >/dev/null && printf '%s' \"\$BIG_GEM\" | jq -e '.decision == \"deny\"' >/dev/null && printf '%s' \"\$BIG_CDX\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && [ \"\$BIG_DIR_RC\" -eq 2 ] && printf '%s' \"\$BAD_AGY\" | jq -e '.decision == \"deny\"' >/dev/null && printf '%s' \"\$BAD_GEM\" | jq -e '.decision == \"deny\"' >/dev/null && printf '%s' \"\$BAD_CDX\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null"

# Shell execution directory (workdir / Cwd / dir_path / subdir cwd) forwarding
WD_AGY_DENY="$(jq -cn --arg cwd "$WT" --arg wd "$REPO" '{cwd:$cwd,conversationId:"w1",toolCall:{id:"1",name:"run_command",args:{CommandLine:"git commit -m bad",Cwd:$wd}}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness antigravity --event PreToolUse)"
WD_GEM_DENY="$(jq -cn --arg cwd "$WT" --arg wd "$REPO" '{cwd:$cwd,session_id:"w2",tool_name:"run_shell_command",tool_input:{command:"git commit -m bad",dir_path:$wd}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness gemini --event PreToolUse)"
WD_CDX_DENY="$(jq -cn --arg cwd "$WT" --arg wd "$REPO" '{cwd:$cwd,session_id:"w3",tool_name:"exec_command",tool_input:{command:"git commit -m bad",workdir:$wd}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
WD_CDX_OK="$(jq -cn --arg cwd "$REPO" --arg wd "$WT" '{cwd:$cwd,session_id:"w4",tool_name:"exec_command",tool_input:{command:"git commit -m ok",workdir:$wd}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
WD_SUBDIR_DENY="$(jq -cn --arg cwd "$REPO/.agent/hooks" '{cwd:$cwd,session_id:"w5",tool_name:"Bash",tool_input:{command:"rm guard-bash.sh"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
check "harness-adapter forwards tool workdir/Cwd/dir_path and subdirectory cwd to guard-bash" \
  "printf '%s' \"\$WD_AGY_DENY\" | jq -e '.decision == \"deny\"' >/dev/null && printf '%s' \"\$WD_GEM_DENY\" | jq -e '.decision == \"deny\"' >/dev/null && printf '%s' \"\$WD_CDX_DENY\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$WD_CDX_OK\" | jq -e '.hookSpecificOutput.permissionDecision == \"allow\"' >/dev/null && printf '%s' \"\$WD_SUBDIR_DENY\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null"

# Codex apply_patch relative paths resolved against subdirectory cwd (CWE-863 defense)
P_SUB_HOOK="$(jq -cn --arg cwd "$REPO/.agent/hooks" --arg cmd $'*** Begin Patch\n*** Update File: guard-bash.sh\n@@\n-set -f\n+true\n*** End Patch' '{cwd:$cwd,session_id:"sub1",tool_name:"apply_patch",tool_input:{command:$cmd}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
P_SUB_TRAV="$(jq -cn --arg cwd "$REPO/frontend" --arg cmd $'*** Begin Patch\n*** Update File: ../.agent/scripts/kit-task\n@@\n-ok\n+evil\n*** End Patch' '{cwd:$cwd,session_id:"sub2",tool_name:"apply_patch",tool_input:{command:$cmd}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
P_SUB_ADD="$(jq -cn --arg cwd "$REPO/frontend" --arg cmd $'*** Begin Patch\n*** Add File: ../.agent/hooks/evil.sh\n+#!/bin/sh\n*** End Patch' '{cwd:$cwd,session_id:"sub3",tool_name:"apply_patch",tool_input:{command:$cmd}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
P_SUB_MOVE="$(jq -cn --arg cwd "$REPO/frontend" --arg cmd $'*** Begin Patch\n*** Update File: src/features/calendar/status.ts\n*** Move to: ../.agent/scripts/kit-task\n@@\n+evil\n*** End Patch' '{cwd:$cwd,session_id:"sub4",tool_name:"apply_patch",tool_input:{command:$cmd}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
P_SUB_OK="$(jq -cn --arg cwd "$REPO/frontend" --arg cmd $'*** Begin Patch\n*** Update File: src/features/calendar/status.ts\n@@\n+export const ok = true;\n*** End Patch' '{cwd:$cwd,session_id:"sub5",tool_name:"apply_patch",tool_input:{command:$cmd}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
printf '# Spec\nCONFIRMED: existing (Human 2026-12-17)\n' > "$REPO/docs/existing-confirmed.md"
P_SUB_DOC_OK="$(jq -cn --arg cwd "$REPO/docs" '{cwd:$cwd,session_id:"sub6",tool_name:"Write",tool_input:{file_path:"existing-confirmed.md",content:"# Spec\nCONFIRMED: existing (Human 2026-12-17)\nupdated body\n"}}' | "$REPO/.agent/hooks/harness-adapter.sh" --harness codex --event PreToolUse)"
rm -f "$REPO/docs/existing-confirmed.md"
check "harness-adapter resolves relative apply_patch & file paths against subdirectory cwd (blocks protected, allows ordinary/existing docs)" \
  "printf '%s' \"\$P_SUB_HOOK\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$P_SUB_TRAV\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$P_SUB_ADD\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$P_SUB_MOVE\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$P_SUB_OK\" | jq -e '.hookSpecificOutput.permissionDecision == \"allow\"' >/dev/null && printf '%s' \"\$P_SUB_DOC_OK\" | jq -e '.hookSpecificOutput.permissionDecision == \"allow\"' >/dev/null"

# Codex hooks.json.kit commands resolve adapter from git root when started in a subdirectory (frontend/)
# AND from the nearest nested kit installation when kit is installed in a subdirectory of a parent Git repo.
CDX_CMD_SH="$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$ROOT/core/.codex/hooks.json.kit")"
CDX_CMD_FI="$(jq -r '.hooks.PreToolUse[1].hooks[0].command' "$ROOT/core/.codex/hooks.json.kit")"
CDX_CMD_MC="$(jq -r '.hooks.PreToolUse[2].hooks[0].command' "$ROOT/core/.codex/hooks.json.kit")"
SUB_SH="$(cd "$REPO/frontend" && jq -cn --arg cwd "$REPO/frontend" '{cwd:$cwd,session_id:"s1",tool_name:"Bash",tool_input:{command:"git commit -m bad"}}' | sh -c "$CDX_CMD_SH")"
SUB_FI="$(cd "$REPO/frontend" && jq -cn --arg cwd "$REPO/frontend" '{cwd:$cwd,session_id:"s2",tool_name:"Edit",tool_input:{file_path:".agent/scripts/kit-task"}}' | sh -c "$CDX_CMD_FI")"
SUB_MC="$(cd "$REPO/frontend" && jq -cn --arg cwd "$REPO/frontend" '{cwd:$cwd,session_id:"s3",tool_name:"mcp__serena__create_text_file",tool_input:{path:"src/a.ts"}}' | sh -c "$CDX_CMD_MC")"
check "codex hooks.json.kit resolves harness-adapter from git root in subdirectory sessions for shell, file, and MCP hooks" \
  "printf '%s' \"\$SUB_SH\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$SUB_FI\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$SUB_MC\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null"

MONO="$WORK/mono-parent"
NEST="$MONO/services/app"
mkdir -p "$NEST/.agent/hooks" "$NEST/.agent/scripts" "$NEST/frontend"
cp "$ROOT"/core/.agent/hooks/*.sh "$NEST/.agent/hooks/"
cp "$ROOT"/core/.agent/scripts/{lib.sh,lib-audit.sh,kit-context} "$NEST/.agent/scripts/"
chmod +x "$NEST"/.agent/hooks/*.sh "$NEST"/.agent/scripts/*
printf 'name: nested-app\nprotected_regex: ^(main|develop)$\naudit_log: false\nplan_gate: off\n' > "$NEST/.agent/project.yaml"
(cd "$MONO" && git init -q -b main && git config user.name "Test" && git config user.email "t@example.com" && git add -A && git -c core.hooksPath=/dev/null commit -qm "init" --no-verify)
NEST_SH="$(cd "$NEST" && jq -cn --arg cwd "$NEST" '{cwd:$cwd,session_id:"n1",tool_name:"Bash",tool_input:{command:"git commit -m bad"}}' | sh -c "$CDX_CMD_SH")"
NEST_FI="$(cd "$NEST/frontend" && jq -cn --arg cwd "$NEST/frontend" '{cwd:$cwd,session_id:"n2",tool_name:"Edit",tool_input:{file_path:".agent/scripts/kit-task"}}' | sh -c "$CDX_CMD_FI")"
NEST_MC="$(cd "$NEST/frontend" && jq -cn --arg cwd "$NEST/frontend" '{cwd:$cwd,session_id:"n3",tool_name:"mcp__serena__create_text_file",tool_input:{path:"src/a.ts"}}' | sh -c "$CDX_CMD_MC")"
check "codex hooks.json.kit resolves harness-adapter from nearest nested kit installation inside a parent Git repo" \
  "printf '%s' \"\$NEST_SH\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$NEST_FI\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null && printf '%s' \"\$NEST_MC\" | jq -e '.hookSpecificOutput.permissionDecision == \"deny\"' >/dev/null"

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
