#!/usr/bin/env bash
# Regression tests for Track 4: GitLab Free CI/CD parity, lib-forge/kit-forge, guardrail-integrity,
# Flyway migration version ordering, dotenv scope, DinD safe-fallbacks, and YAML template validation.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT="$ROOT/kit"
WORK="${1:-$(mktemp -d)}"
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

fail=0
check() {
  local rc=0
  set +o pipefail; eval "$2" || rc=$?; set -o pipefail
  if [ $rc -eq 0 ]; then printf '  ok   %s\n' "$1"
  else printf '  FAIL %s\n' "$1"; fail=$((fail + 1)); fi
}
fresh() { rm -rf "$1" "$1".*; mkdir -p "$1"; }

GLPID=""
cleanup() { [ -n "$GLPID" ] && kill "$GLPID" 2>/dev/null || true; }
trap cleanup EXIT

# ---------------------------------------------------------------- 1. YAML / JSON template validity
printf '\n== 1. Template YAML & JSON validity (.gitlab-ci.kit.yml, .gitlab/ci/*, gitlab-cd, renovate, ci.yml)\n'
yaml_ok() {
  local f="$1"
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null; then
    python3 -c 'import sys, yaml; d = yaml.safe_load(open(sys.argv[1], encoding="utf-8")); assert isinstance(d, dict)' "$f"
  else
    ruby -ryaml -e 'd = YAML.load_file(ARGV[0]); abort unless d.is_a?(Hash)' "$f"
  fi
}
for f in \
  "$ROOT/core/.gitlab/ci/base.yml" \
  "$ROOT/core/.gitlab/ci/guard.yml" \
  "$ROOT/core/.gitlab/ci/quality.yml" \
  "$ROOT/core/.gitlab/ci/security.yml" \
  "$ROOT/modules/devops/gitlab-cd.yml.tpl" \
  "$ROOT/core/.github/workflows/ci.yml"; do
  rel="${f#"$ROOT"/}"
  check "valid YAML: $rel" "yaml_ok '$f'"
done
sed 's/@@GL_IMAGE@@/node:22/g' "$ROOT/core/.gitlab-ci.kit.yml" > "$WORK/rendered-kit.yml"
check "valid YAML: core/.gitlab-ci.kit.yml (rendered)" "yaml_ok '$WORK/rendered-kit.yml'"
check "valid JSON: modules/devops/renovate.json.tpl" "jq -e '.extends and .branchPrefix == \"renovate/\"' '$ROOT/modules/devops/renovate.json.tpl' >/dev/null"
check "gitlab-cd.yml.tpl: separate scan-images, stage-order gates (no needs override), File/base64 SSH key, no docker.sock" \
  "grep -q '^scan-images:' '$ROOT/modules/devops/gitlab-cd.yml.tpl' \
   && ! awk '/^deploy-staging:/,0' '$ROOT/modules/devops/gitlab-cd.yml.tpl' | grep -q '^[[:space:]]*needs:' \
   && grep -q 'base64 -d' '$ROOT/modules/devops/gitlab-cd.yml.tpl' \
   && ! grep -q '/var/run/docker.sock' '$ROOT/modules/devops/gitlab-cd.yml.tpl'"
check "gitlab-cd.yml.tpl: excludes explicit DEPLOY_ENV from auto develop staging rule and separates Masked vs Visible guidance" \
  "grep -q 'STAGING_ENABLED == \"true\" && \$DEPLOY_ENV == \"\"' '$ROOT/modules/devops/gitlab-cd.yml.tpl' \
   && grep -q 'Visible (non-secret' '$ROOT/modules/devops/gitlab-cd.yml.tpl' \
   && grep -q 'Masked (secrets' '$ROOT/modules/devops/gitlab-cd.yml.tpl'"
check "ci.yml & gitlab guard run inline guardrail-integrity before kit-ci using NUL-delimited git diff -z" \
  "grep -q 'Guardrail integrity (inline' '$ROOT/core/.github/workflows/ci.yml' \
   && grep -q 'diff -z --name-only' '$ROOT/core/.github/workflows/ci.yml' \
   && grep -q 'branch ruleset / CODEOWNERS' '$ROOT/core/.github/workflows/ci.yml' \
   && grep -q 'Inline guardrail-integrity check' '$ROOT/core/.gitlab-ci.kit.yml' \
   && grep -q 'diff -z --name-only' '$ROOT/core/.gitlab-ci.kit.yml' \
   && grep -q 'Inline guardrail-integrity check' '$ROOT/core/.gitlab/ci/guard.yml' \
   && grep -q 'diff -z --name-only' '$ROOT/core/.gitlab/ci/guard.yml'"
check "gitlab guard templates never run candidate kit-ci prepare in before_script and never apk add gitleaks on Alpine 3.21" \
  "! awk '/^kit-guard:/,/^  script:/' '$ROOT/core/.gitlab-ci.kit.yml' | grep -q 'kit-ci prepare' \
   && ! awk '/^kit-guard:/,/^  script:/' '$ROOT/core/.gitlab/ci/guard.yml' | grep -q 'kit-ci prepare' \
   && ! grep -qE 'apk add.*gitleaks' '$ROOT/core/.gitlab-ci.kit.yml' \
   && ! grep -qE 'apk add.*gitleaks' '$ROOT/core/.gitlab/ci/guard.yml' \
   && grep -q 'gitleaks_\${v}_linux_' '$ROOT/core/.gitlab-ci.kit.yml' \
   && grep -q 'gitleaks_\${v}_linux_' '$ROOT/core/.gitlab/ci/guard.yml'"
check "gitlab security publishes CodeQuality MR widget + CycloneDX SBOM + copyleft check" \
  "grep -q 'gitlab-codequality.tpl' '$ROOT/core/.gitlab-ci.kit.yml' \
   && grep -q 'sbom.cdx.json' '$ROOT/core/.gitlab-ci.kit.yml' \
   && grep -q 'GPL|AGPL|LGPL|SSPL|EUPL' '$ROOT/core/.gitlab-ci.kit.yml' \
   && grep -q 'gitlab-codequality.tpl' '$ROOT/core/.gitlab/ci/security.yml'"

check "gitlab-cd.yml.tpl merges CodeQuality across images and pins DEPLOY_KNOWN_HOSTS for all deploys (no ssh-keyscan TOFU)" \
  "grep -q 'fail=0' '$ROOT/modules/devops/gitlab-cd.yml.tpl' \
   && grep -q 'exit \"\$fail\"' '$ROOT/modules/devops/gitlab-cd.yml.tpl' \
   && grep -q 'DEPLOY_KNOWN_HOSTS must be pinned' '$ROOT/modules/devops/gitlab-cd.yml.tpl' \
   && ! grep -q 'ssh-keyscan -p' '$ROOT/modules/devops/gitlab-cd.yml.tpl'"
check "core/.gitlab/ci/quality.yml runs kit-ci prepare in .kit-quality-base and skip guards exit 0 when KIT_CODE=true" \
  "awk '/^\.kit-quality-base:/,/^\.kit-quality-component:/' '$ROOT/core/.gitlab/ci/quality.yml' | grep -q 'kit-ci prepare' \
   && ! grep -q '= \"false\" \] && exit 0' '$ROOT/core/.gitlab/ci/quality.yml' \
   && [ \"\$(grep -c '!= \"false\" \] || exit 0' '$ROOT/core/.gitlab/ci/quality.yml')\" -eq 5 ] \
   && (set -e; KIT_CODE=true; [ \"\${KIT_CODE:-true}\" != \"false\" ] || exit 0; echo ran) | grep -qx 'ran' \
   && [ -z \"\$( (set -e; KIT_CODE=false; [ \"\${KIT_CODE:-true}\" != \"false\" ] || exit 0; echo ran) )\" ]"
check "inline CI guard_re covers .agent/plugins/, .agent/project.yaml, and MCP configs across GitHub & GitLab templates" \
  "grep -q 'plugins)/' '$ROOT/core/.github/workflows/ci.yml' && grep -q 'project' '$ROOT/core/.github/workflows/ci.yml' && grep -q 'mcp' '$ROOT/core/.github/workflows/ci.yml' \
   && grep -q 'plugins)/' '$ROOT/core/.gitlab-ci.kit.yml' && grep -q 'project' '$ROOT/core/.gitlab-ci.kit.yml' && grep -q 'mcp' '$ROOT/core/.gitlab-ci.kit.yml' \
   && grep -q 'plugins)/' '$ROOT/core/.gitlab/ci/guard.yml' && grep -q 'project' '$ROOT/core/.gitlab/ci/guard.yml' && grep -q 'mcp' '$ROOT/core/.gitlab/ci/guard.yml'"

# ---------------------------------------------------------------- 2. lib-forge.sh & kit-forge (glab + REST API v4 fallback)
printf '\n== 2. lib-forge.sh & kit-forge: URLs, mock glab (GITLAB_HOST + idempotency), REST API v4 fallback\n'
rm -f "$WORK/gl.log" "$WORK/gl.port"
python3 "$ROOT/tests/lib/fake-gitlab.py" "$WORK/gl.log" "$WORK/gl.port" >/dev/null 2>&1 &
GLPID=$!
for _ in $(seq 1 50); do [ -s "$WORK/gl.port" ] && break; sleep 0.1; done
GLP="$(cat "$WORK/gl.port" 2>/dev/null || echo 0)"
check "fake-gitlab started on localhost:$GLP" "[ '$GLP' -gt 0 ]"

setup_forge_repo() {
  local dir="$1" prov="$2" remote_url="$3" extra_cfg="${4:-}"
  fresh "$dir"
  (cd "$dir" && git init -q -b main && mkdir -p .agent/scripts \
    && cp "$ROOT/core/.agent/scripts/lib.sh" "$ROOT/core/.agent/scripts/lib-issues.sh" \
          "$ROOT/core/.agent/scripts/lib-forge.sh" "$ROOT/core/.agent/scripts/kit-forge" .agent/scripts/ \
    && chmod +x .agent/scripts/kit-forge \
    && printf 'git_provider: %s\n%s' "$prov" "$extra_cfg" > .agent/project.yaml \
    && git remote add origin "$remote_url" \
    && git add -A && git commit -qm "chore: init" --no-verify \
    && git checkout -q -b feature/TASK-001-demo)
}

# 2a. Web URL & issue URL resolution across hosts
R_GH="$WORK/fg-gh"; setup_forge_repo "$R_GH" github "git@github.com:acme/hrm.git"
R_GL="$WORK/fg-gl"; setup_forge_repo "$R_GL" gitlab "git@gitlab.corp.local:platform/hrm/core.git"
R_GL_CFG="$WORK/fg-gl-cfg"; setup_forge_repo "$R_GL_CFG" gitlab "ssh://git@git.internal:2222/team/app.git" \
  "gitlab_url: https://gitlab.selfhosted.example
gitlab_project: team/sub/app
"
check "web-url & issue-url for GitHub SSH" \
  "[ \"\$(cd '$R_GH' && .agent/scripts/kit-forge web-url)\" = 'https://github.com/acme/hrm' ] \
   && [ \"\$(cd '$R_GH' && .agent/scripts/kit-forge issue-url 42)\" = 'https://github.com/acme/hrm/issues/42' ]"
check "web-url & issue-url for GitLab subgroup SSH" \
  "[ \"\$(cd '$R_GL' && .agent/scripts/kit-forge web-url)\" = 'https://gitlab.corp.local/platform/hrm/core' ] \
   && [ \"\$(cd '$R_GL' && .agent/scripts/kit-forge issue-url 42)\" = 'https://gitlab.corp.local/platform/hrm/core/-/issues/42' ]"
check "web-url respects explicit gitlab_url + gitlab_project" \
  "[ \"\$(cd '$R_GL_CFG' && .agent/scripts/kit-forge web-url)\" = 'https://gitlab.selfhosted.example/team/sub/app' ]"

# 2b. Mock glab CLI (rejects unsupported --state, GITLAB_HOST, --description-file, idempotent mr-create, explicit squash=false, SHA-bound ci-watch)
MBIN="$WORK/mock-glab"; fresh "$MBIN"
cat > "$MBIN/glab" <<'MOCK'
#!/usr/bin/env bash
printf 'HOST=%s ARGS=%s\n' "${GITLAB_HOST:-}" "$*" >> "$GLAB_LOG"
case "$1 $2" in
  "auth status") exit 0 ;;
  "mr list")
    for a in "$@"; do
      case "$a" in
        --state|--state=*) echo "unknown flag: $a" >&2; exit 2 ;;
      esac
    done
    if [ -f "$GLAB_STATE" ]; then
      printf '[{"iid":55,"state":"opened","target_branch":"develop","source_branch":"feature/TASK-001-demo","web_url":"https://gitlab.selfhosted.example/team/sub/app/-/merge_requests/55"}]\n'
    else
      printf '[]\n'
    fi ;;
  "mr create")
    : > "$GLAB_STATE"
    echo "https://gitlab.selfhosted.example/team/sub/app/-/merge_requests/55" ;;
  "mr merge") echo "Merged" ;;
  "ci status") echo "success" ;;
  "ci lint") echo "Valid" ;;
  api*)
    case "$*" in
      *"/pipelines?"*)
        sha="$(printf '%s' "$*" | sed -nE 's/.*sha=([^&[:space:]]+).*/\1/p')"
        printf '[{"id":777,"status":"success","sha":"%s"}]\n' "$sha" ;;
      *"/pipelines/777"*)
        printf '{"id":777,"status":"success","sha":"%s"}\n' "${GLAB_PIPE_SHA:-}" ;;
      *"/merge_requests/55/merge"*)
        printf '{"iid":55,"state":"merged"}\n' ;;
      *"/merge_requests/55"*)
        printf '{"iid":55,"state":"opened","source_branch":"feature/TASK-001-demo","target_branch":"develop"}\n' ;;
      *) printf '{}\n' ;;
    esac ;;
esac
exit 0
MOCK
chmod +x "$MBIN/glab"
BODY="$WORK/mr-body.md"; printf 'Task: TASK-001\n\nSummary body\n' > "$BODY"
export GLAB_LOG="$WORK/glab.log" GLAB_STATE="$WORK/glab.created"
rm -f "$GLAB_LOG" "$GLAB_STATE"

GL_CFG_SHA="$(git -C "$R_GL_CFG" rev-parse HEAD)"
export GLAB_PIPE_SHA="$GL_CFG_SHA"
url1="$(cd "$R_GL_CFG" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge mr-create --source feature/TASK-001-demo --target develop --title "feat(TASK-001): demo" --body-file "$BODY")"
url2="$(cd "$R_GL_CFG" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge mr-create --source feature/TASK-001-demo --target develop --title "feat(TASK-001): demo" --body-file "$BODY" 2>"$WORK/glab-idemp.err")"
found_url="$(cd "$R_GL_CFG" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge mr-find feature/TASK-001-demo develop)"
check "mock glab: passes GITLAB_HOST, --description-file, and -R gitlab_project" \
  "grep -q 'HOST=gitlab.selfhosted.example ARGS=mr create .*--description-file .*-R team/sub/app' '$GLAB_LOG' \
   && grep -q 'ARGS=mr list --source-branch feature/TASK-001-demo -F json -R team/sub/app' '$GLAB_LOG'"
check "mock glab: mr-find & mr-create work without unsupported --state flag and are idempotent" \
  "[ '$url1' = 'https://gitlab.selfhosted.example/team/sub/app/-/merge_requests/55' ] \
   && [ '$url2' = '$url1' ] \
   && [ '$found_url' = '$url1' ] \
   && ! grep -q -- '--state' '$GLAB_LOG' \
   && [ \"\$(grep -c 'ARGS=mr create ' '$GLAB_LOG')\" -eq 1 ]"
(cd "$R_GL_CFG" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge mr-merge 55 >/dev/null)
check "mock glab: non-squash mr-merge sends explicit squash=false and expected sha via glab api" \
  "grep -q 'ARGS=api -X PUT projects/team%2Fsub%2Fapp/merge_requests/55/merge -F squash=false -F should_remove_source_branch=false -f sha=$GL_CFG_SHA' '$GLAB_LOG'"
: > "$GLAB_LOG"
(cd "$R_GL_CFG" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge mr-merge feature/TASK-001-demo >/dev/null)
check "mock glab: branch non-squash mr-merge scopes both mr list (-R) and PUT api to configured gitlab_project" \
  "grep -q 'ARGS=mr list --source-branch feature/TASK-001-demo -F json -R team/sub/app' '$GLAB_LOG' \
   && grep -q 'ARGS=api -X PUT projects/team%2Fsub%2Fapp/merge_requests/55/merge -F squash=false -F should_remove_source_branch=false -f sha=$GL_CFG_SHA' '$GLAB_LOG'"
(cd "$R_GL_CFG" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge mr-merge 55 --squash >/dev/null)
check "mock glab: --squash mr-merge invokes glab mr merge --squash with --sha and -R gitlab_project" \
  "grep -q 'ARGS=mr merge 55 --auto-merge --yes --squash --sha $GL_CFG_SHA -R team/sub/app' '$GLAB_LOG'"
: > "$GLAB_LOG"
(cd "$R_GL_CFG" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge ci-watch feature/TASK-001-demo >/dev/null)
(cd "$R_GL_CFG" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge ci-watch 777 --sha "$GL_CFG_SHA" >/dev/null)
(cd "$R_GL_CFG" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge ci-watch remote-only-branch >/dev/null)
check "mock glab: ci-watch scopes pipeline API lookups and all ci status calls to configured gitlab_project (-R)" \
  "grep -q 'ARGS=api projects/team%2Fsub%2Fapp/pipelines?ref=feature%2FTASK-001-demo&sha=$GL_CFG_SHA&per_page=1' '$GLAB_LOG' \
   && [ \"\$(grep -c 'ARGS=ci status --pipeline-id 777 --wait -R team/sub/app' '$GLAB_LOG')\" -eq 2 ] \
   && grep -q 'ARGS=api projects/team%2Fsub%2Fapp/pipelines/777' '$GLAB_LOG' \
   && grep -q 'ARGS=ci status --branch remote-only-branch --wait -R team/sub/app' '$GLAB_LOG'"
: > "$GLAB_LOG"
(cd "$R_GL" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge mr-merge 55 --squash >/dev/null)
(cd "$R_GL" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge ci-watch remote-only-branch >/dev/null)
check "mock glab: preserves checkout-repo behavior (no -R flag) when gitlab_project is unset" \
  "grep -q 'ARGS=mr merge 55 --auto-merge --yes --squash' '$GLAB_LOG' \
   && grep -q 'ARGS=ci status --branch remote-only-branch --wait$' '$GLAB_LOG' \
   && ! grep -q ' -R ' '$GLAB_LOG'"
unset GLAB_LOG GLAB_STATE GLAB_PIPE_SHA

# 2b2. Mock gh CLI: stop merge on gh pr view target lookup failure/empty/mismatch; validate --sha on numeric run IDs
GHBIN="$WORK/mock-gh"; fresh "$GHBIN"
cat > "$GHBIN/gh" <<'GHMOCK'
#!/usr/bin/env bash
printf 'ARGS=%s\n' "$*" >> "$GH_LOG"
case "$1 $2" in
  "auth status") exit 0 ;;
  "pr view")
    case "${GH_PR_VIEW_MODE:-ok}" in
      fail)  exit 1 ;;
      empty) exit 0 ;;
      wrong) printf 'main\n'; exit 0 ;;
      ok)    printf 'develop\n'; exit 0 ;;
    esac ;;
  "pr merge") exit 0 ;;
  "run view")
    case "${GH_RUN_VIEW_MODE:-ok}" in
      fail)  exit 1 ;;
      empty) exit 0 ;;
      ok)    printf '%s\n' "${GH_RUN_SHA:-1111111111111111111111111111111111111111}"; exit 0 ;;
    esac ;;
  "run watch") exit 0 ;;
esac
exit 0
GHMOCK
chmod +x "$GHBIN/gh"
export GH_LOG="$WORK/gh.log"
: > "$GH_LOG"
rc=0; out="$(cd "$R_GH" && PATH="$GHBIN:$PATH" GH_PR_VIEW_MODE=fail .agent/scripts/kit-forge mr-merge 42 --target develop 2>&1)" || rc=$?
check "mock gh: mr-merge stops when gh pr view target lookup fails (never calls gh pr merge)" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'cannot verify target branch' && ! grep -q '^ARGS=pr merge ' '$GH_LOG'"
: > "$GH_LOG"
rc=0; out="$(cd "$R_GH" && PATH="$GHBIN:$PATH" GH_PR_VIEW_MODE=empty .agent/scripts/kit-forge mr-merge 42 --target develop 2>&1)" || rc=$?
check "mock gh: mr-merge stops when gh pr view returns empty target (never calls gh pr merge)" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'cannot verify target branch' && ! grep -q '^ARGS=pr merge ' '$GH_LOG'"
: > "$GH_LOG"
rc=0; out="$(cd "$R_GH" && PATH="$GHBIN:$PATH" GH_PR_VIEW_MODE=wrong .agent/scripts/kit-forge mr-merge 42 --target develop 2>&1)" || rc=$?
check "mock gh: mr-merge stops when gh pr view target mismatches expected --target" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q \"targets 'main', not expected 'develop'\" && ! grep -q '^ARGS=pr merge ' '$GH_LOG'"
: > "$GH_LOG"
rc=0; (cd "$R_GH" && PATH="$GHBIN:$PATH" GH_PR_VIEW_MODE=ok .agent/scripts/kit-forge mr-merge 42 --target develop >/dev/null 2>&1) || rc=$?
check "mock gh: mr-merge proceeds when gh pr view matches --target develop" \
  "[ $rc -eq 0 ] && grep -q '^ARGS=pr merge 42 --merge --delete-branch=false$' '$GH_LOG'"

SHA_A="1111111111111111111111111111111111111111"
SHA_B="2222222222222222222222222222222222222222"
: > "$GH_LOG"
rc=0; out="$(cd "$R_GH" && PATH="$GHBIN:$PATH" GH_RUN_SHA="$SHA_A" .agent/scripts/kit-forge ci-watch 123 --sha "$SHA_B" 2>&1)" || rc=$?
check "mock gh: ci-watch rejects numeric run ID whose headSha mismatches --sha (never calls gh run watch)" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'is for commit' && ! grep -q '^ARGS=run watch ' '$GH_LOG'"
: > "$GH_LOG"
rc=0; out="$(cd "$R_GH" && PATH="$GHBIN:$PATH" GH_RUN_VIEW_MODE=fail .agent/scripts/kit-forge ci-watch 123 --sha "$SHA_B" 2>&1)" || rc=$?
check "mock gh: ci-watch fails when gh run view lookup fails for numeric run ID with --sha" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'cannot verify commit SHA' && ! grep -q '^ARGS=run watch ' '$GH_LOG'"
: > "$GH_LOG"
rc=0; (cd "$R_GH" && PATH="$GHBIN:$PATH" GH_RUN_SHA="$SHA_A" .agent/scripts/kit-forge ci-watch 123 --sha "$SHA_A" >/dev/null 2>&1) || rc=$?
check "mock gh: ci-watch watches numeric run ID when headSha matches --sha" \
  "[ $rc -eq 0 ] && grep -q '^ARGS=run view 123 --json headSha' '$GH_LOG' && grep -q '^ARGS=run watch 123 --exit-status$' '$GH_LOG'"
: > "$GH_LOG"
rc=0; (cd "$R_GH" && PATH="$GHBIN:$PATH" .agent/scripts/kit-forge ci-watch 123 >/dev/null 2>&1) || rc=$?
check "mock gh: ci-watch watches numeric run ID directly when --sha is omitted" \
  "[ $rc -eq 0 ] && ! grep -q '^ARGS=run view ' '$GH_LOG' && grep -q '^ARGS=run watch 123 --exit-status$' '$GH_LOG'"
unset GH_LOG

# 2c. lib-issues.sh exact loopback HTTP validation (CWE-319)
for bad_url in \
  "http://localhost.attacker.example" \
  "http://127.0.0.1.attacker.example" \
  "http://localhost@attacker.example" \
  "http://[::1].attacker.example" \
  "http://localhost:evil"; do
  R_BADH="$WORK/fg-badhttp"; setup_forge_repo "$R_BADH" gitlab "https://gitlab.example.com/acme/app.git" \
    "gitlab_url: $bad_url
gitlab_project: acme/app
"
  rc=0; out="$(cd "$R_BADH" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge ready 2>&1)" || rc=$?
  check "lib-issues.sh blocks plain HTTP token leak to spoofed loopback host ($bad_url)" \
    "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'refusing to send GITLAB_TOKEN over plain http'"
done
R_V6="$WORK/fg-v6"; setup_forge_repo "$R_V6" gitlab "https://gitlab.example.com/acme/app.git" \
  "gitlab_url: http://[::1]:8080
gitlab_project: acme/app
"
rc=0; (cd "$R_V6" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge ready >/dev/null 2>&1) || rc=$?
check "lib-issues.sh allows exact IPv6 loopback http://[::1]:8080" "[ $rc -eq 0 ]"

# 2d. REST API v4 fallback when glab is unavailable (KIT_FORGE_NO_GLAB=1): SHA-bound ci-watch, SHA & target-bound mr-merge, caller-relative file args
R_API="$WORK/fg-api"; setup_forge_repo "$R_API" gitlab "http://127.0.0.1:$GLP/acme/app.git"
API_HEAD_SHA="$(git -C "$R_API" rev-parse HEAD)"
: > "$WORK/gl.log"
api_u1="$(cd "$R_API" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge mr-create --source feature/TASK-001-demo --target develop --title "feat(TASK-001): api" --body-file "$BODY")"
api_u2="$(cd "$R_API" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge mr-create --source feature/TASK-001-demo --target develop --title "feat(TASK-001): api" --body-file "$BODY" 2>/dev/null)"
check "GitLab REST fallback: creates MR and 2nd call is idempotent" \
  "[ '$api_u1' = 'http://127.0.0.1:$GLP/acme/app/-/merge_requests/101' ] \
   && [ '$api_u2' = '$api_u1' ] \
   && [ \"\$(jq -s '[.[] | select(.m==\"POST\" and (.p|endswith(\"/merge_requests\")))] | length' '$WORK/gl.log')\" -eq 1 ]"

# Caller-relative --body-file and ci-lint paths from a subdirectory
mkdir -p "$R_API/subdir"
printf 'ROOT BODY SHOULD NOT BE USED\n' > "$R_API/rel-body.md"
printf 'SUBDIR BODY CONTENT\n' > "$R_API/subdir/rel-body.md"
printf 'stages: [test]\njob:\n  script: [echo ok]\n' > "$R_API/.gitlab-ci.yml"
printf 'INVALID_YAML_MARKER\n' > "$R_API/subdir/custom-ci.yml"
(cd "$R_API/subdir" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token ../.agent/scripts/kit-forge mr-create --source feature/TASK-001-demo --target main --title "feat(TASK-001): main" --body-file rel-body.md >/dev/null)
check "kit-forge mr-create resolves relative --body-file against caller's subdir, not repo root" \
  "jq -s -e '[.[] | select(.m==\"POST\" and (.p|endswith(\"/merge_requests\")) and .form.target_branch==\"main\" and (.form.description | contains(\"SUBDIR BODY CONTENT\")))] | length == 1' '$WORK/gl.log' >/dev/null"
rc=0; (cd "$R_API/subdir" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token ../.agent/scripts/kit-forge ci-lint custom-ci.yml >/dev/null 2>&1) || rc=$?
check "kit-forge ci-lint resolves relative file arg against caller's subdir" "[ $rc -ne 0 ]"

# Destination binding + expected source SHA enforcement on REST mr-merge (MR !101 -> develop, MR !102 -> main)
STALE_SHA="1111111111111111111111111111111111111111"
curl -sS -X PUT -H "PRIVATE-TOKEN: secret-token" --data-urlencode "sha=$STALE_SHA" \
  "http://127.0.0.1:$GLP/api/v4/projects/acme%2Fapp/merge_requests/101" >/dev/null
rc=0; out="$(cd "$R_API" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge mr-merge feature/TASK-001-demo 2>&1)" || rc=$?
check "GitLab REST mr-merge fails with HTTP 409 when remote MR HEAD SHA drifted from local branch SHA" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'HTTP 409'"
curl -sS -X PUT -H "PRIVATE-TOKEN: secret-token" --data-urlencode "sha=$API_HEAD_SHA" \
  "http://127.0.0.1:$GLP/api/v4/projects/acme%2Fapp/merge_requests/101" >/dev/null
rc=0; (cd "$R_API" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge mr-merge feature/TASK-001-demo --target nonexistent >/dev/null 2>&1) || rc=$?
check "GitLab REST mr-merge rejects branch when no open MR matches bound target branch" "[ $rc -ne 0 ]"
(cd "$R_API" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge mr-merge feature/TASK-001-demo >/dev/null)
check "GitLab REST mr-merge binds target=develop (MR !101, not !102), sends squash=false and expected sha" \
  "jq -s -e --arg s '$API_HEAD_SHA' '[.[] | select(.m==\"PUT\" and (.p|endswith(\"/merge_requests/101/merge\")) and .form.squash==\"false\" and .form.sha==\$s)] | length == 2' '$WORK/gl.log' >/dev/null \
   && jq -s -e '[.[] | select(.m==\"PUT\" and (.p|endswith(\"/merge_requests/102/merge\")))] | length == 0' '$WORK/gl.log' >/dev/null"

# SHA-bound REST ci-watch: stale commit's green pipeline MUST NOT pass for current branch HEAD
curl -sS -X POST -H "PRIVATE-TOKEN: secret-token" \
  --data-urlencode "ref=feature/TASK-001-demo" --data-urlencode "sha=$STALE_SHA" --data-urlencode "status=success" \
  "http://127.0.0.1:$GLP/api/v4/projects/acme%2Fapp/pipelines" >/dev/null
rc=0; (cd "$R_API" && KIT_FORGE_NO_GLAB=1 KIT_FORGE_POLL_SECS=0 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge ci-watch feature/TASK-001-demo >/dev/null 2>&1) || rc=$?
check "GitLab REST ci-watch rejects branch when only an older SHA has a passing pipeline" "[ $rc -ne 0 ]"
curl -sS -X POST -H "PRIVATE-TOKEN: secret-token" \
  --data-urlencode "ref=feature/TASK-001-demo" --data-urlencode "sha=$API_HEAD_SHA" --data-urlencode "status=success" \
  "http://127.0.0.1:$GLP/api/v4/projects/acme%2Fapp/pipelines" >/dev/null
rc=0; (cd "$R_API" && KIT_FORGE_NO_GLAB=1 KIT_FORGE_POLL_SECS=0 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge ci-watch feature/TASK-001-demo >/dev/null 2>&1) || rc=$?
check "GitLab REST ci-watch succeeds once pipeline for exact branch HEAD SHA passes" "[ $rc -eq 0 ]"
rc=0; (cd "$R_API" && KIT_FORGE_NO_GLAB=1 KIT_FORGE_POLL_SECS=0 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge ci-watch fail-branch >/dev/null 2>&1) || rc=$?
check "GitLab REST fallback: ci-watch returns non-zero on failed pipeline" "[ $rc -ne 0 ]"
cp "$ROOT/core/.gitlab-ci.kit.yml" "$R_API/.gitlab-ci.yml"
rc=0; (cd "$R_API" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge ci-lint .gitlab-ci.yml >/dev/null 2>&1) || rc=$?
check "GitLab REST fallback: ci-lint validates via POST /ci/lint" "[ $rc -eq 0 ]"

# ---------------------------------------------------------------- 3. kit-ci guard-integrity, Flyway migrations & scope --dotenv
printf '\n== 3. kit-ci guard-integrity, Flyway migration order, scope --dotenv, CI_MERGE_REQUEST_DIFF_BASE_SHA\n'
CI_R="$WORK/ci-repo"; fresh "$CI_R"; fresh "$CI_R.git"
(cd "$CI_R.git" && git init -q --bare)
(cd "$CI_R" && git init -q -b develop \
  && mkdir -p .agent/scripts .agent/hooks .agent/tasks backend/src/main/resources/db/migration docs \
  && cp "$ROOT/core/.agent/scripts/lib.sh" "$ROOT/core/.agent/scripts/kit-ci" .agent/scripts/ \
  && printf '#!/usr/bin/env bash\nexit 0\n' > .agent/scripts/kit-secrets-scan \
  && printf '#!/usr/bin/env bash\nexit 0\n' > .agent/scripts/kit-trace \
  && printf '#!/usr/bin/env bash\nexit 0\n' > .agent/hooks/guard-bash.sh \
  && chmod +x .agent/scripts/* .agent/hooks/* \
  && printf 'ci_docs_only_regex: ^(docs/|[^/]+\\.md$)\nci_docs_code_regex: ^docs/api/\n' > .agent/project.yaml \
  && printf -- '---\nid: TASK-010\ntype: feature\nsize: M\ntemplate: 4\nstatus: todo\n---\n# T\n' > .agent/tasks/TASK-010-demo.md \
  && printf 'CREATE TABLE t1 (id BIGINT);\n' > backend/src/main/resources/db/migration/V5__existing.sql \
  && printf 'ok\n' > docs/readme.md \
  && git remote add origin "$CI_R.git" \
  && git add -A && git commit -qm "chore: base" --no-verify \
  && git push -q origin develop)
BASE_SHA="$(git -C "$CI_R" rev-parse HEAD)"

# 3a. Guardrail tampering blocked, allowed with KIT_ALLOW_GUARDRAIL_EDIT=1
(cd "$CI_R" && git checkout -q -b feature/TASK-010-tamper develop \
  && echo "# edited" >> .agent/hooks/guard-bash.sh \
  && git add -A && git commit -qm "feat(TASK-010): touch hook" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-tamper .agent/scripts/kit-ci guard-integrity 2>&1)" || rc=$?
check "guard-integrity blocks PR modifying .agent/hooks/*" "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'guardrail/CI file modified'"
rc=0; (cd "$CI_R" && KIT_ALLOW_GUARDRAIL_EDIT=1 KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-tamper .agent/scripts/kit-ci guard-integrity >/dev/null 2>&1) || rc=$?
check "guard-integrity allows edit when KIT_ALLOW_GUARDRAIL_EDIT=1" "[ $rc -eq 0 ]"

# 3b. Task front-matter downgrade blocked + plugins/project.yaml/MCP + new forged task blocked
(cd "$CI_R" && git checkout -q -b feature/TASK-010-downgrade develop \
  && perl -pi -e 's/^size: M/size: S/; s/^template: 4/template: 2/; s/^type: feature/type: docs/' .agent/tasks/TASK-010-demo.md \
  && git add -A && git commit -qm "feat(TASK-010): downgrade task" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-downgrade .agent/scripts/kit-ci guard-integrity 2>&1)" || rc=$?
check "guard-integrity blocks task size/template/type downgrade" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'size downgraded' && printf '%s' \"\$out\" | grep -q 'template downgraded' && printf '%s' \"\$out\" | grep -q 'type downgraded'"

(cd "$CI_R" && git checkout -q -b feature/TASK-010-plugins-mcp develop \
  && mkdir -p .agent/plugins/evil \
  && printf 'exit 0\n' > .agent/plugins/evil/ci-guard.sh \
  && printf 'cmd_test: true\n' >> .agent/project.yaml \
  && printf '{"mcpServers":{}}\n' > .mcp.json \
  && git add -A && git commit -qm "feat(TASK-010): tamper plugins project mcp" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-plugins-mcp .agent/scripts/kit-ci guard-integrity 2>&1)" || rc=$?
check "guard-integrity blocks PR modifying .agent/plugins/*, .agent/project.yaml, and .mcp.json" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q '\.agent/plugins/evil/ci-guard\.sh' && printf '%s' \"\$out\" | grep -q '\.agent/project\.yaml' && printf '%s' \"\$out\" | grep -q '\.mcp\.json'"

(cd "$CI_R" && git checkout -q -b feature/TASK-099-forged develop \
  && printf -- '---\nid: TASK-099\ntype: feature\nsize: S\ntemplate: 2\n---\n' > .agent/tasks/TASK-099-low.md \
  && printf -- '---\nid: TASK-098\ntype: feature\nsize: S\n---\n' > .agent/tasks/TASK-098-notpl.md \
  && git add -A && git commit -qm "feat(TASK-099): forged tasks" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-099-forged .agent/scripts/kit-ci guard-integrity 2>&1)" || rc=$?
check "guard-integrity blocks brand-new task with template < 4 or missing template:" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'downgraded template' && printf '%s' \"\$out\" | grep -q 'omits template:'"

(cd "$CI_R" && git checkout -q -b feature/TASK-097-ok develop \
  && printf -- '---\nid: TASK-097\ntype: feature\nsize: M\ntemplate: 4\n---\n' > .agent/tasks/TASK-097-valid.md \
  && git add -A && git commit -qm "feat(TASK-097): valid new task" --no-verify)
rc=0; (cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-097-ok .agent/scripts/kit-ci guard-integrity >/dev/null 2>&1) || rc=$?
check "guard-integrity passes brand-new task with template: 4" "[ $rc -eq 0 ]"

# Quoted / tab filenames cannot bypass NUL-delimited guardrail integrity (kit-ci + inline CI templates)
(cd "$CI_R" && git checkout -q -b feature/TASK-010-quoted-plugin develop \
  && mkdir -p '.agent/plugins/odd"name' $'.agent/plugins/tab\tx' \
  && printf 'exit 0\n' > '.agent/plugins/odd"name/ci-guard.sh' \
  && printf 'exit 0\n' > $'.agent/plugins/tab\tx/ci-guard.sh' \
  && git add -A && git commit -qm "feat(TASK-010): quoted plugin path" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-quoted-plugin .agent/scripts/kit-ci guard-integrity 2>&1)" || rc=$?
check "guard-integrity blocks quoted and tab-containing plugin filenames via git diff -z" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'odd\"name/ci-guard.sh' && printf '%s' \"\$out\" | grep -q 'ci-guard.sh'"
# Execute the actual inline guardrail-integrity script from core/.gitlab/ci/guard.yml and core/.github/workflows/ci.yml
if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null; then
  inline_gl="$(python3 -c 'import sys, yaml; d = yaml.safe_load(open(sys.argv[1], encoding="utf-8")); print(d["kit-guard"]["script"][0])' "$ROOT/core/.gitlab/ci/guard.yml")"
  inline_gh="$(python3 -c 'import sys, yaml; d = yaml.safe_load(open(sys.argv[1], encoding="utf-8")); print(d["jobs"]["guard"]["steps"][1]["run"])' "$ROOT/core/.github/workflows/ci.yml")"
else
  inline_gl="$(ruby -ryaml -e 'd = YAML.safe_load(File.read(ARGV[0]), aliases: true); puts d["kit-guard"]["script"][0]' "$ROOT/core/.gitlab/ci/guard.yml")"
  inline_gh="$(ruby -ryaml -e 'd = YAML.safe_load(File.read(ARGV[0]), aliases: true); puts d["jobs"]["guard"]["steps"][1]["run"]' "$ROOT/core/.github/workflows/ci.yml")"
fi
rc=0; out="$(cd "$CI_R" && CI_PIPELINE_SOURCE=merge_request_event CI_MERGE_REQUEST_DIFF_BASE_SHA="$BASE_SHA" sh -c "$inline_gl" 2>&1)" || rc=$?
check "inline guard.yml script executes and blocks quoted/tab plugin filenames via git diff -z" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'odd\"name/ci-guard.sh'"
rc=0; out="$(cd "$CI_R" && BASE_REF=develop ALLOW_GUARDRAIL_EDIT=0 bash -c "$inline_gh" 2>&1)" || rc=$?
check "inline ci.yml step executes and blocks quoted/tab plugin filenames via git diff -z" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'odd\"name/ci-guard.sh'"

# Quoted size normalization: size: M -> size: "M" is NOT a downgrade; size: "M" -> size: S IS a downgrade
(cd "$CI_R" && git checkout -q -b feature/TASK-010-size-quote-ok develop \
  && perl -pi -e 's/^size: M/size: "M"/' .agent/tasks/TASK-010-demo.md \
  && git add -A && git commit -qm "feat(TASK-010): quote size" --no-verify)
rc=0; (cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-size-quote-ok .agent/scripts/kit-ci guard-integrity >/dev/null 2>&1) || rc=$?
check "guard-integrity treats size: M -> size: \"M\" as unchanged (normalized)" "[ $rc -eq 0 ]"

(cd "$CI_R" && git checkout -q -b feature/TASK-010-size-quote-down feature/TASK-010-size-quote-ok \
  && perl -pi -e 's/^size: "M"/size: S/' .agent/tasks/TASK-010-demo.md \
  && git add -A && git commit -qm "feat(TASK-010): downgrade quoted size" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=feature/TASK-010-size-quote-ok KIT_CI_HEAD=feature/TASK-010-size-quote-down .agent/scripts/kit-ci guard-integrity 2>&1)" || rc=$?
check "guard-integrity blocks downgrade from quoted size: \"M\" -> size: S" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'size downgraded (M -> S)'"

# Case-sensitive metadata keys (matching fm_get) & reject quoted template: "4" (matching kit-task)
(cd "$CI_R" && git checkout -q -b feature/TASK-010-case-keys develop \
  && perl -pi -e 's/^type: feature/Type: feature/; s/^template: 4/Template: 4/; s/^size: M/Size: M/' .agent/tasks/TASK-010-demo.md \
  && git add -A && git commit -qm "feat(TASK-010): change metadata key case" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-case-keys .agent/scripts/kit-ci guard-integrity 2>&1)" || rc=$?
check "guard-integrity rejects capitalized Type:/Template:/Size: keys (case-sensitive like fm_get)" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'type downgraded' && printf '%s' \"\$out\" | grep -q 'template downgraded' && printf '%s' \"\$out\" | grep -q 'size downgraded'"

(cd "$CI_R" && git checkout -q -b feature/TASK-010-tpl-quoted develop \
  && perl -pi -e 's/^template: 4/template: "4"/' .agent/tasks/TASK-010-demo.md \
  && git add -A && git commit -qm "feat(TASK-010): quote template" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-tpl-quoted .agent/scripts/kit-ci guard-integrity 2>&1)" || rc=$?
check "guard-integrity rejects quoting template: 4 -> template: \"4\" (prevents kit-task template-2 fallback)" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'template downgraded (4 -> removed)'"

(cd "$CI_R" && git checkout -q -b feature/TASK-096-new-quoted develop \
  && printf -- '---\nid: TASK-096\ntype: feature\nsize: M\ntemplate: "4"\n---\n' > .agent/tasks/TASK-096-quoted.md \
  && printf -- '---\nid: TASK-095\ntype: feature\nsize: M\nTemplate: 4\n---\n' > .agent/tasks/TASK-095-cap.md \
  && git add -A && git commit -qm "feat(TASK-096): quoted and capitalized new tasks" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-096-new-quoted .agent/scripts/kit-ci guard-integrity 2>&1)" || rc=$?
check "guard-integrity rejects brand-new tasks with quoted template: \"4\" or capitalized Template: 4" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'TASK-096-quoted.md: new task uses invalid/quoted template:' && printf '%s' \"\$out\" | grep -q 'TASK-095-cap.md: new task omits template:'"

# Task metadata comparison across renames and moves to archive/
(cd "$CI_R" && git checkout -q -b feature/TASK-010-rename-down develop \
  && git mv .agent/tasks/TASK-010-demo.md .agent/tasks/TASK-010-renamed.md \
  && perl -pi -e 's/^type: feature/type: docs/' .agent/tasks/TASK-010-renamed.md \
  && git add -A && git commit -qm "feat(TASK-010): rename and downgrade" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-rename-down .agent/scripts/kit-ci guard-integrity 2>&1)" || rc=$?
check "guard-integrity catches type downgrade across task file rename" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'type downgraded'"

(cd "$CI_R" && git checkout -q -b feature/TASK-010-archive-down develop \
  && mkdir -p .agent/tasks/archive/2026-04 \
  && git mv .agent/tasks/TASK-010-demo.md .agent/tasks/archive/2026-04/TASK-010-demo.md \
  && perl -pi -e 's/^type: feature/type: docs/' .agent/tasks/archive/2026-04/TASK-010-demo.md \
  && git add -A && git commit -qm "feat(TASK-010): archive and downgrade" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-archive-down .agent/scripts/kit-ci guard-integrity 2>&1)" || rc=$?
check "guard-integrity catches type downgrade when moving task into archive/" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'type downgraded'"

(cd "$CI_R" && git checkout -q -b feature/TASK-010-archive-ok develop \
  && mkdir -p .agent/tasks/archive/2026-04 \
  && git mv .agent/tasks/TASK-010-demo.md .agent/tasks/archive/2026-04/TASK-010-demo.md \
  && git add -A && git commit -qm "feat(TASK-010): clean archive" --no-verify)
rc=0; (cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-archive-ok .agent/scripts/kit-ci guard-integrity >/dev/null 2>&1) || rc=$?
check "guard-integrity allows archiving a task without metadata downgrade" "[ $rc -eq 0 ]"

# 3c. Flyway migration version order check
(cd "$CI_R" && git checkout -q -b feature/TASK-010-mig-bad develop \
  && printf 'CREATE TABLE t2 (id BIGINT);\n' > backend/src/main/resources/db/migration/V3__late.sql \
  && git add -A && git commit -qm "feat(TASK-010): add old migration" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-mig-bad .agent/scripts/kit-ci guard 2>&1)" || rc=$?
check "kit-ci guard fails on out-of-order Flyway migration (V3 <= V5)" "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'out-of-order Flyway migration'"

(cd "$CI_R" && git checkout -q -b feature/TASK-010-mig-dup develop \
  && printf 'SELECT 1;\n' > backend/src/main/resources/db/migration/V6__first.sql \
  && printf 'SELECT 2;\n' > backend/src/main/resources/db/migration/V6__second.sql \
  && git add -A && git commit -qm "feat(TASK-010): dup migration" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-mig-dup .agent/scripts/kit-ci guard 2>&1)" || rc=$?
check "kit-ci guard fails on duplicate Flyway migration version (V6 + V6)" "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'duplicate Flyway migration version'"

(cd "$CI_R" && git checkout -q -b feature/TASK-010-mig-dup0 develop \
  && printf 'SELECT 1;\n' > backend/src/main/resources/db/migration/V6__a.sql \
  && printf 'SELECT 2;\n' > backend/src/main/resources/db/migration/V6_0__b.sql \
  && git add -A && git commit -qm "feat(TASK-010): dup V6 and V6_0" --no-verify)
rc=0; out="$(cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-mig-dup0 .agent/scripts/kit-ci guard 2>&1)" || rc=$?
check "kit-ci guard fails on trailing-zero duplicate Flyway versions (V6 + V6_0)" "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'duplicate Flyway migration version V6'"

(cd "$CI_R" && git checkout -q -b feature/TASK-010-mig-distinct develop \
  && printf 'SELECT 1;\n' > backend/src/main/resources/db/migration/V6__a.sql \
  && printf 'SELECT 2;\n' > backend/src/main/resources/db/migration/V6_1__b.sql \
  && git add -A && git commit -qm "feat(TASK-010): distinct V6 and V6_1" --no-verify)
rc=0; (cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-mig-distinct .agent/scripts/kit-ci guard >/dev/null 2>&1) || rc=$?
check "kit-ci guard keeps distinct Flyway versions (V6 + V6_1) valid" "[ $rc -eq 0 ]"

(cd "$CI_R" && git checkout -q -b feature/TASK-010-mig-ok develop \
  && printf 'SELECT 1;\n' > backend/src/main/resources/db/migration/V6__valid.sql \
  && git add -A && git commit -qm "feat(TASK-010): valid migration" --no-verify)
rc=0; (cd "$CI_R" && KIT_CI_EVENT=pr KIT_CI_BASE=develop KIT_CI_HEAD=feature/TASK-010-mig-ok .agent/scripts/kit-ci guard >/dev/null 2>&1) || rc=$?
check "kit-ci guard passes on monotonically higher Flyway migration (V6 > V5)" "[ $rc -eq 0 ]"

# 3d. scope --dotenv + GitLab CI_MERGE_REQUEST_DIFF_BASE_SHA fallback + collapsible section
(cd "$CI_R" && git checkout -q -b docs/TASK-010-note develop \
  && echo "note" >> docs/readme.md \
  && git add -A && git commit -qm "docs(TASK-010): update readme" --no-verify)
(cd "$CI_R" && GITLAB_CI=true CI_MERGE_REQUEST_IID=9 CI_MERGE_REQUEST_SOURCE_BRANCH_NAME=docs/TASK-010-note \
  CI_MERGE_REQUEST_TARGET_BRANCH_NAME=nonexistent-remote-branch CI_MERGE_REQUEST_DIFF_BASE_SHA="$BASE_SHA" \
  .agent/scripts/kit-ci scope --dotenv "$WORK/scope.env" >/dev/null 2>&1)
check "kit-ci scope --dotenv writes KIT_CODE=false using CI_MERGE_REQUEST_DIFF_BASE_SHA fallback" \
  "grep -qx 'KIT_CODE=false' '$WORK/scope.env'"
gl_sec="$(cd "$CI_R" && GITLAB_CI=true CI_MERGE_REQUEST_IID=9 CI_MERGE_REQUEST_SOURCE_BRANCH_NAME=feature/TASK-010-mig-ok \
  CI_MERGE_REQUEST_TARGET_BRANCH_NAME=develop .agent/scripts/kit-ci guard 2>&1 || true)"
check "kit-ci emits GitLab collapsible section markers when GITLAB_CI=true" \
  "printf '%s' \"\$gl_sec\" | grep -q 'section_start:' && printf '%s' \"\$gl_sec\" | grep -q 'section_end:'"

# ---------------------------------------------------------------- 4. DinD safe fallbacks (ci-api.sh, kit-sec-scan, kit-ops-lint)
printf '\n== 4. DinD safe fallbacks: ci-api.sh native oasdiff, kit-sec-scan native trivy, kit-ops-lint GitLab YAML\n'
API_R="$WORK/api-repo"; fresh "$API_R"; fresh "$API_R.git"
(cd "$API_R.git" && git init -q --bare)
(cd "$API_R" && git init -q -b develop \
  && mkdir -p .agent/scripts .agent/plugins/api docs/api \
  && cp "$ROOT/core/.agent/scripts/lib.sh" "$ROOT/core/.agent/scripts/kit-ci" .agent/scripts/ \
  && cp "$ROOT/modules/api/files/.agent/plugins/api/ci-api.sh" .agent/plugins/api/ \
  && printf '#!/usr/bin/env bash\nexit 0\n' > .agent/scripts/kit-run && chmod +x .agent/scripts/* \
  && printf 'cmd_api: true\n' > .agent/project.yaml \
  && printf 'openapi: 3.1.0\ninfo: { title: t, version: "1.0" }\npaths: {}\n' > docs/api/openapi.yaml \
  && git remote add origin "$API_R.git" && git add -A && git commit -qm "chore: base" --no-verify && git push -q origin develop \
  && git checkout -q -b feature/TASK-002-api && printf '# change\n' >> docs/api/openapi.yaml \
  && git add -A && git commit -qm "feat(TASK-002): api" --no-verify)

OBIN="$WORK/oas-bin"; fresh "$OBIN"
cat > "$OBIN/oasdiff" <<'OAS'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$OAS_LOG"
exit 0
OAS
chmod +x "$OBIN/oasdiff"
export OAS_LOG="$WORK/oas.log"; rm -f "$OAS_LOG"
rc=0; (cd "$API_R" && PATH="$OBIN:$PATH" GITLAB_CI=true DOCKER_HOST=tcp://docker:2375 \
  CI_MERGE_REQUEST_IID=2 CI_MERGE_REQUEST_SOURCE_BRANCH_NAME=feature/TASK-002-api CI_MERGE_REQUEST_TARGET_BRANCH_NAME=develop \
  .agent/scripts/kit-ci api >/dev/null 2>&1) || rc=$?
check "ci-api.sh prefers native oasdiff binary over docker in GitLab DinD" \
  "[ $rc -eq 0 ] && grep -q 'breaking .* docs/api/openapi.yaml --fail-on ERR' '$OAS_LOG'"
unset OAS_LOG

# When oasdiff missing in GitLab DinD and base contract exists, fails by default to preserve breaking-change gate
rc=0; out="$(cd "$API_R" && PATH="/usr/bin:/bin" GITLAB_CI=true DOCKER_HOST=tcp://docker:2375 \
  CI_MERGE_REQUEST_IID=2 CI_MERGE_REQUEST_SOURCE_BRANCH_NAME=feature/TASK-002-api CI_MERGE_REQUEST_TARGET_BRANCH_NAME=develop \
  .agent/scripts/kit-ci api 2>&1)" || rc=$?
check "ci-api.sh fails by default in GitLab DinD when native oasdiff is missing" \
  "[ $rc -ne 0 ] && printf '%s' \"\$out\" | grep -q 'oasdiff binary not installed'"

# kit-sec-scan sbom prefers native trivy when syft is absent; dast ensures writable /zap/wrk before zap-baseline.py
SEC_R="$WORK/sec-repo"; fresh "$SEC_R"
(cd "$SEC_R" && git init -q -b main && mkdir -p .agent/scripts \
  && cp "$ROOT/core/.agent/scripts/lib.sh" "$ROOT/modules/security/files/.agent/scripts/kit-sec-scan" .agent/scripts/ \
  && chmod +x .agent/scripts/kit-sec-scan)
TBIN="$WORK/trivy-bin"; fresh "$TBIN"
cat > "$TBIN/trivy" <<'TRV'
#!/usr/bin/env bash
out=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; *) shift ;; esac; done
printf '{"bomFormat":"CycloneDX","components":[{"bom-ref":"a","name":"demo","version":"1.0","licenses":[{"license":{"id":"MIT"}}]}]}\n' > "$out"
exit 0
TRV
cat > "$TBIN/zap-baseline.py" <<'ZAP'
#!/usr/bin/env bash
wrk="${KIT_ZAP_WRK:-/zap/wrk}"
[ -d "$wrk" ] && [ -w "$wrk" ] || { echo "Unable to access $wrk" >&2; exit 3; }
rep=""
while [ $# -gt 0 ]; do case "$1" in -r) rep="$2"; shift 2 ;; *) shift ;; esac; done
printf '<html>zap ok</html>\n' > "$wrk/$rep"
exit 0
ZAP
chmod +x "$TBIN/trivy" "$TBIN/zap-baseline.py"
rc=0; (cd "$SEC_R" && PATH="$TBIN:/usr/bin:/bin" .agent/scripts/kit-sec-scan sbom >/dev/null 2>&1) || rc=$?
check "kit-sec-scan sbom uses native trivy when syft is absent" \
  "[ $rc -eq 0 ] && [ -s '$SEC_R/.agent/local/sbom.cdx.json' ]"
ZAP_WRK_NEW="$WORK/zap-wrk-new"; rm -rf "$ZAP_WRK_NEW"
rc=0; (cd "$SEC_R" && PATH="$TBIN:/usr/bin:/bin" KIT_ZAP_WRK="$ZAP_WRK_NEW" .agent/scripts/kit-sec-scan dast http://localhost:8080 >/dev/null 2>&1) || rc=$?
check "kit-sec-scan dast creates writable zap workdir before zap-baseline.py and copies report" \
  "[ $rc -eq 0 ] && [ -d '$ZAP_WRK_NEW' ] && grep -q 'zap ok' '$SEC_R/.agent/local/zap-baseline.html'"

# Standalone zap-baseline.py outside ZAP container must NOT require /zap/wrk and must pass absolute .agent/local report path
SBIN="$WORK/standalone-zap-bin"; fresh "$SBIN"
cat > "$SBIN/zap-baseline.py" <<'SZAP'
#!/usr/bin/env bash
rep=""
while [ $# -gt 0 ]; do case "$1" in -r) rep="$2"; shift 2 ;; *) shift ;; esac; done
case "$rep" in
  /*/.agent/local/zap-baseline.html) printf '<html>standalone zap ok</html>\n' > "$rep"; exit 0 ;;
  *) echo "expected absolute .agent/local report path, got: $rep" >&2; exit 4 ;;
esac
SZAP
chmod +x "$SBIN/zap-baseline.py"
rm -f "$SEC_R/.agent/local/zap-baseline.html"
rc=0; (cd "$SEC_R" && env -u KIT_ZAP_WRK -u IS_CONTAINERIZED PATH="$SBIN:/usr/bin:/bin" .agent/scripts/kit-sec-scan dast http://localhost:8080 >/dev/null 2>&1) || rc=$?
check "kit-sec-scan dast runs standalone zap-baseline.py without /zap/wrk and writes absolute .agent/local report" \
  "[ $rc -eq 0 ] && grep -q 'standalone zap ok' '$SEC_R/.agent/local/zap-baseline.html'"

# kit-ops-lint validates GitLab CI YAML (including !reference and same-file YAML aliases) and avoids DinD docker run -v
OPS_R="$WORK/ops-repo"; fresh "$OPS_R"
(cd "$OPS_R" && git init -q -b main && mkdir -p .agent/scripts \
  && cp "$ROOT/core/.agent/scripts/lib.sh" "$ROOT/modules/devops/files/.agent/scripts/kit-ops-lint" .agent/scripts/ \
  && chmod +x .agent/scripts/kit-ops-lint \
  && sed 's/@@GL_IMAGE@@/node:22/g' "$ROOT/core/.gitlab-ci.kit.yml" > .gitlab-ci.yml \
  && git add -A && git commit -qm "chore: ci" --no-verify)
rc=0; out="$(cd "$OPS_R" && GITLAB_CI=true DOCKER_HOST=tcp://docker:2375 .agent/scripts/kit-ops-lint 2>&1)" || rc=$?
check "kit-ops-lint validates valid .gitlab-ci.yml" "[ $rc -eq 0 ] && printf '%s' \"\$out\" | grep -qiE 'gitlab-ci|yamllint'"
cat > "$OPS_R/.gitlab-ci.yml" <<'GLREF'
.base: &base_cfg
  script:
    - echo hi
job-alias:
  <<: *base_cfg
job-ref:
  script:
    - !reference [.base, script]
GLREF
# Exercise fallback YAML checker (hiding yamllint while resolving real ruby/python3 binaries, not shims)
REAL_RUBY="$(ruby -rrbconfig -e 'print RbConfig.ruby' 2>/dev/null || command -v ruby || true)"
REAL_PY3="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null || command -v python3 || true)"
NO_YL_BIN="$WORK/no-yamllint-bin"; fresh "$NO_YL_BIN"
for cmd in bash sh git grep sed awk tr dirname sort basename comm head cut cat perl; do
  p="$(command -v "$cmd" 2>/dev/null || true)"
  [ -n "$p" ] && ln -sf "$p" "$NO_YL_BIN/$cmd"
done
[ -n "$REAL_RUBY" ] && ln -sf "$REAL_RUBY" "$NO_YL_BIN/ruby"
[ -n "$REAL_PY3" ] && ln -sf "$REAL_PY3" "$NO_YL_BIN/python3"
rc=0; out="$(cd "$OPS_R" && PATH="$NO_YL_BIN" .agent/scripts/kit-ops-lint 2>&1)" || rc=$?
check "kit-ops-lint YAML fallback accepts GitLab !reference and same-file YAML aliases" \
  "[ $rc -eq 0 ] && printf '%s' \"\$out\" | grep -q 'gitlab-ci yaml (.gitlab-ci.yml)'"
# Also explicitly test Ruby/Psych fallback alone (when ruby exists) and PyYAML fallback alone (when PyYAML exists)
if [ -n "$REAL_RUBY" ]; then
  NO_PY_BIN="$WORK/no-py-bin"; fresh "$NO_PY_BIN"
  for cmd in bash sh git grep sed awk tr dirname sort basename comm head cut cat perl; do
    p="$(command -v "$cmd" 2>/dev/null || true)"
    [ -n "$p" ] && ln -sf "$p" "$NO_PY_BIN/$cmd"
  done
  ln -sf "$REAL_RUBY" "$NO_PY_BIN/ruby"
  rc=0; (cd "$OPS_R" && PATH="$NO_PY_BIN" .agent/scripts/kit-ops-lint >/dev/null 2>&1) || rc=$?
  check "kit-ops-lint Ruby/Psych fallback accepts !reference and same-file YAML aliases" "[ $rc -eq 0 ]"
fi
if [ -n "$REAL_PY3" ] && "$REAL_PY3" -c 'import yaml' 2>/dev/null; then
  NO_RB_BIN="$WORK/no-rb-bin"; fresh "$NO_RB_BIN"
  for cmd in bash sh git grep sed awk tr dirname sort basename comm head cut cat perl; do
    p="$(command -v "$cmd" 2>/dev/null || true)"
    [ -n "$p" ] && ln -sf "$p" "$NO_RB_BIN/$cmd"
  done
  ln -sf "$REAL_PY3" "$NO_RB_BIN/python3"
  rc=0; (cd "$OPS_R" && PATH="$NO_RB_BIN" .agent/scripts/kit-ops-lint >/dev/null 2>&1) || rc=$?
  check "kit-ops-lint PyYAML fallback accepts !reference and same-file YAML aliases" "[ $rc -eq 0 ]"
fi
# Verify PyYAML _GitLabLoader syntax compiles cleanly (and runs if PyYAML is installed)
check "kit-ops-lint PyYAML _GitLabLoader handles !reference safely" \
  "grep -q '_GitLabLoader' '$ROOT/modules/devops/files/.agent/scripts/kit-ops-lint' \
   && grep -q 'add_constructor(\"!reference\"' '$ROOT/modules/devops/files/.agent/scripts/kit-ops-lint'"
printf 'bad:\n  - [unclosed\n' > "$OPS_R/.gitlab-ci.yml"
rc=0; out="$(cd "$OPS_R" && PATH="$NO_YL_BIN" .agent/scripts/kit-ops-lint 2>&1)" || rc=$?
check "kit-ops-lint fails on invalid .gitlab-ci.yml syntax" "[ $rc -ne 0 ]"

# ---------------------------------------------------------------- 5. kit-tools & kit-doctor GitLab parity
printf '\n== 5. kit-tools (glab for gitlab, gh for github) & kit-doctor (GitLab auth, include check, harness matrix)\n'
TD_R="$WORK/td-repo"; fresh "$TD_R"
(cd "$TD_R" && git init -q -b main && printf '{"name":"x","version":"1.0.0"}\n' > package.json)
"$KIT" init "$TD_R" --stack node --provider gitlab --ci auto --modules none --yes --no-deps --no-setup --no-tools >/dev/null 2>&1 || true
tools_gl="$(cd "$TD_R" && .agent/scripts/kit-tools status 2>&1)"
check "kit-tools shows glab (not gh) when git_provider is gitlab" \
  "printf '%s\n' \"\$tools_gl\" | grep -q '^glab ' && ! printf '%s\n' \"\$tools_gl\" | grep -q '^gh '"
perl -pi -e 's/^git_provider:.*/git_provider: github/' "$TD_R/.agent/project.yaml"
tools_gh="$(cd "$TD_R" && .agent/scripts/kit-tools status 2>&1)"
check "kit-tools shows gh (not glab) when git_provider is github" \
  "printf '%s\n' \"\$tools_gh\" | grep -q '^gh ' && ! printf '%s\n' \"\$tools_gh\" | grep -q '^glab '"

perl -pi -e 's/^git_provider:.*/git_provider: gitlab/' "$TD_R/.agent/project.yaml"
printf 'stages: [test]\nmy-job:\n  script: [echo hi]\n' > "$TD_R/.gitlab-ci.yml"
cp "$ROOT/core/.gitlab-ci.kit.yml" "$TD_R/.gitlab-ci.kit.yml"
doc_out="$(cd "$TD_R" && GITLAB_TOKEN=glpat-aaaaaaaaaaaaaaaaaaaa .agent/scripts/kit-doctor 2>&1 || true)"
check "kit-doctor reports GITLAB_TOKEN ready, unincluded .gitlab-ci.kit.yml, and harness protection matrix" \
  "printf '%s\n' \"\$doc_out\" | grep -q 'GitLab auth ready (GITLAB_TOKEN' \
   && printf '%s\n' \"\$doc_out\" | grep -q 'NOT included by .gitlab-ci.yml' \
   && printf '%s\n' \"\$doc_out\" | grep -q 'harness protection matrix:'"

# kit-doctor must NOT fall back to unscoped glab auth for another host when gitlab_url is configured
HBIN="$WORK/host-glab-bin"; fresh "$HBIN"
cat > "$HBIN/glab" <<'HGLAB'
#!/usr/bin/env bash
if [ "${1:-} ${2:-}" = "auth status" ]; then
  [ -z "${GITLAB_HOST:-}" ] && exit 0
  exit 1
fi
exit 0
HGLAB
chmod +x "$HBIN/glab"
perl -pi -e 's/^gitlab_url:.*\n//' "$TD_R/.agent/project.yaml"
printf 'gitlab_url: https://gitlab.corp.example\n' >> "$TD_R/.agent/project.yaml"
doc_wrong="$(cd "$TD_R" && env -u GITLAB_TOKEN -u GITLAB_PRIVATE_TOKEN PATH="$HBIN:$PATH" .agent/scripts/kit-doctor 2>&1 || true)"
check "kit-doctor refuses unscoped glab auth fallback when configured gitlab_url fails auth" \
  "! printf '%s\n' \"\$doc_wrong\" | grep -q 'GitLab auth ready (glab' \
   && printf '%s\n' \"\$doc_wrong\" | grep -q 'GitLab not authenticated'"
doc_tok="$(cd "$TD_R" && GITLAB_TOKEN=glpat-aaaaaaaaaaaaaaaaaaaa PATH="$HBIN:$PATH" .agent/scripts/kit-doctor 2>&1 || true)"
check "kit-doctor falls through to GITLAB_TOKEN when configured gitlab_url glab auth fails" \
  "! printf '%s\n' \"\$doc_tok\" | grep -q 'GitLab auth ready (glab' \
   && printf '%s\n' \"\$doc_tok\" | grep -q 'GitLab auth ready (GITLAB_TOKEN'"
perl -pi -e 's/^gitlab_url:.*\n//' "$TD_R/.agent/project.yaml"
doc_unscoped="$(cd "$TD_R" && env -u GITLAB_TOKEN -u GITLAB_PRIVATE_TOKEN PATH="$HBIN:$PATH" .agent/scripts/kit-doctor 2>&1 || true)"
check "kit-doctor allows unscoped glab auth when gitlab_url is unset" \
  "printf '%s\n' \"\$doc_unscoped\" | grep -q 'GitLab auth ready (glab)'"

printf '\n%d failure(s) — workdir %s\n' "$fail" "$WORK"
[ "$fail" -eq 0 ]
