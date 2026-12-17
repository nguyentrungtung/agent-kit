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
check "gitlab-cd.yml.tpl fixes: separate scan-images, optional needs, File/base64 SSH key" \
  "grep -q '^scan-images:' '$ROOT/modules/devops/gitlab-cd.yml.tpl' \
   && grep -q 'optional: true' '$ROOT/modules/devops/gitlab-cd.yml.tpl' \
   && grep -q 'base64 -d' '$ROOT/modules/devops/gitlab-cd.yml.tpl' \
   && ! grep -q '/var/run/docker.sock' '$ROOT/modules/devops/gitlab-cd.yml.tpl'"
check "ci.yml & gitlab guard run inline guardrail-integrity before kit-ci" \
  "grep -q 'Guardrail integrity (inline' '$ROOT/core/.github/workflows/ci.yml' \
   && grep -q 'Inline guardrail-integrity check' '$ROOT/core/.gitlab-ci.kit.yml' \
   && grep -q 'Inline guardrail-integrity check' '$ROOT/core/.gitlab/ci/guard.yml'"
check "gitlab security publishes CodeQuality MR widget + CycloneDX SBOM + copyleft check" \
  "grep -q 'gitlab-codequality.tpl' '$ROOT/core/.gitlab-ci.kit.yml' \
   && grep -q 'sbom.cdx.json' '$ROOT/core/.gitlab-ci.kit.yml' \
   && grep -q 'GPL|AGPL|LGPL|SSPL|EUPL' '$ROOT/core/.gitlab-ci.kit.yml' \
   && grep -q 'gitlab-codequality.tpl' '$ROOT/core/.gitlab/ci/security.yml'"

check "gitlab-cd.yml.tpl merges CodeQuality across images before exiting and requires DEPLOY_KNOWN_HOSTS on prod" \
  "grep -q 'fail=0' '$ROOT/modules/devops/gitlab-cd.yml.tpl' \
   && grep -q 'exit \"\$fail\"' '$ROOT/modules/devops/gitlab-cd.yml.tpl' \
   && grep -q 'DEPLOY_KNOWN_HOSTS must be pinned for production deploys' '$ROOT/modules/devops/gitlab-cd.yml.tpl'"
check "core/.gitlab/ci/quality.yml runs kit-ci prepare in .kit-quality-base" \
  "awk '/^\.kit-quality-base:/,/^\.kit-quality-component:/' '$ROOT/core/.gitlab/ci/quality.yml' | grep -q 'kit-ci prepare'"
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

# 2b. Mock glab CLI (GITLAB_HOST, --description-file, idempotent mr-create, no-squash mr-merge, ci-watch)
MBIN="$WORK/mock-glab"; fresh "$MBIN"
cat > "$MBIN/glab" <<'MOCK'
#!/usr/bin/env bash
printf 'HOST=%s ARGS=%s\n' "${GITLAB_HOST:-}" "$*" >> "$GLAB_LOG"
case "$1 $2" in
  "auth status") exit 0 ;;
  "mr list")
    if [ -f "$GLAB_STATE" ]; then
      printf '[{"iid":55,"target_branch":"develop","web_url":"https://gitlab.selfhosted.example/team/sub/app/-/merge_requests/55"}]\n'
    else
      printf '[]\n'
    fi ;;
  "mr create")
    : > "$GLAB_STATE"
    echo "https://gitlab.selfhosted.example/team/sub/app/-/merge_requests/55" ;;
  "mr merge") echo "Merged" ;;
  "ci status") echo "success" ;;
  "ci lint") echo "Valid" ;;
esac
exit 0
MOCK
chmod +x "$MBIN/glab"
BODY="$WORK/mr-body.md"; printf 'Task: TASK-001\n\nSummary body\n' > "$BODY"
export GLAB_LOG="$WORK/glab.log" GLAB_STATE="$WORK/glab.created"
rm -f "$GLAB_LOG" "$GLAB_STATE"

url1="$(cd "$R_GL_CFG" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge mr-create --source feature/TASK-001-demo --target develop --title "feat(TASK-001): demo" --body-file "$BODY")"
url2="$(cd "$R_GL_CFG" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge mr-create --source feature/TASK-001-demo --target develop --title "feat(TASK-001): demo" --body-file "$BODY" 2>"$WORK/glab-idemp.err")"
check "mock glab: passes GITLAB_HOST and --description-file" \
  "grep -q 'HOST=gitlab.selfhosted.example ARGS=mr create .*--description-file ' '$GLAB_LOG'"
check "mock glab: mr-create is idempotent (reuses open MR without 2nd create)" \
  "[ '$url1' = 'https://gitlab.selfhosted.example/team/sub/app/-/merge_requests/55' ] \
   && [ '$url2' = '$url1' ] \
   && [ \"\$(grep -c 'ARGS=mr create ' '$GLAB_LOG')\" -eq 1 ]"
(cd "$R_GL_CFG" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge mr-merge 55 >/dev/null)
check "mock glab: mr-merge defaults to merge commit (no --squash)" \
  "grep -q 'ARGS=mr merge 55 --auto-merge --yes' '$GLAB_LOG' && ! grep -q -- '--squash' '$GLAB_LOG'"
(cd "$R_GL_CFG" && PATH="$MBIN:$PATH" .agent/scripts/kit-forge ci-watch feature/TASK-001-demo >/dev/null)
check "mock glab: ci-watch invokes glab ci status --wait" \
  "grep -q 'ARGS=ci status --branch feature/TASK-001-demo --wait' '$GLAB_LOG'"
unset GLAB_LOG GLAB_STATE

# 2c. REST API v4 fallback when glab is unavailable (KIT_FORGE_NO_GLAB=1)
R_API="$WORK/fg-api"; setup_forge_repo "$R_API" gitlab "http://127.0.0.1:$GLP/acme/app.git"
: > "$WORK/gl.log"
api_u1="$(cd "$R_API" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge mr-create --source feature/TASK-001-demo --target develop --title "feat(TASK-001): api" --body-file "$BODY")"
api_u2="$(cd "$R_API" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge mr-create --source feature/TASK-001-demo --target develop --title "feat(TASK-001): api" --body-file "$BODY" 2>/dev/null)"
check "GitLab REST fallback: creates MR and 2nd call is idempotent" \
  "[ '$api_u1' = 'http://127.0.0.1:$GLP/acme/app/-/merge_requests/101' ] \
   && [ '$api_u2' = '$api_u1' ] \
   && [ \"\$(jq -s '[.[] | select(.m==\"POST\" and (.p|endswith(\"/merge_requests\")))] | length' '$WORK/gl.log')\" -eq 1 ]"
(cd "$R_API" && KIT_FORGE_NO_GLAB=1 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge mr-merge feature/TASK-001-demo >/dev/null)
check "GitLab REST fallback: mr-merge resolves branch -> IID and sends squash=false" \
  "jq -s -e '[.[] | select(.m==\"PUT\" and (.p|endswith(\"/merge_requests/101/merge\")) and .form.squash==\"false\")] | length == 1' '$WORK/gl.log' >/dev/null"
rc=0; (cd "$R_API" && KIT_FORGE_NO_GLAB=1 KIT_FORGE_POLL_SECS=0 GITLAB_TOKEN=secret-token .agent/scripts/kit-forge ci-watch feature/TASK-001-demo >/dev/null 2>&1) || rc=$?
check "GitLab REST fallback: ci-watch returns 0 on success pipeline" "[ $rc -eq 0 ]"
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

# When oasdiff missing in GitLab DinD, warns cleanly instead of broken docker run -v
out="$(cd "$API_R" && PATH="/usr/bin:/bin" GITLAB_CI=true DOCKER_HOST=tcp://docker:2375 \
  CI_MERGE_REQUEST_IID=2 CI_MERGE_REQUEST_SOURCE_BRANCH_NAME=feature/TASK-002-api CI_MERGE_REQUEST_TARGET_BRANCH_NAME=develop \
  .agent/scripts/kit-ci api 2>&1 || true)"
check "ci-api.sh warns cleanly in GitLab DinD when oasdiff binary missing" \
  "printf '%s' \"\$out\" | grep -q 'docker run -v mounts empty dirs under GitLab DinD'"

# kit-sec-scan sbom prefers native trivy when syft is absent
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
chmod +x "$TBIN/trivy"
rc=0; (cd "$SEC_R" && PATH="$TBIN:/usr/bin:/bin" .agent/scripts/kit-sec-scan sbom >/dev/null 2>&1) || rc=$?
check "kit-sec-scan sbom uses native trivy when syft is absent" \
  "[ $rc -eq 0 ] && [ -s '$SEC_R/.agent/local/sbom.cdx.json' ]"

# kit-ops-lint validates GitLab CI YAML (passes valid, fails invalid) and avoids DinD docker run -v
OPS_R="$WORK/ops-repo"; fresh "$OPS_R"
(cd "$OPS_R" && git init -q -b main && mkdir -p .agent/scripts \
  && cp "$ROOT/core/.agent/scripts/lib.sh" "$ROOT/modules/devops/files/.agent/scripts/kit-ops-lint" .agent/scripts/ \
  && chmod +x .agent/scripts/kit-ops-lint \
  && sed 's/@@GL_IMAGE@@/node:22/g' "$ROOT/core/.gitlab-ci.kit.yml" > .gitlab-ci.yml \
  && git add -A && git commit -qm "chore: ci" --no-verify)
rc=0; out="$(cd "$OPS_R" && GITLAB_CI=true DOCKER_HOST=tcp://docker:2375 .agent/scripts/kit-ops-lint 2>&1)" || rc=$?
check "kit-ops-lint validates valid .gitlab-ci.yml" "[ $rc -eq 0 ] && printf '%s' \"\$out\" | grep -qiE 'gitlab-ci|yamllint'"
printf 'bad:\n  - [unclosed\n' > "$OPS_R/.gitlab-ci.yml"
rc=0; out="$(cd "$OPS_R" && .agent/scripts/kit-ops-lint 2>&1)" || rc=$?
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

printf '\n%d failure(s) — workdir %s\n' "$fail" "$WORK"
[ "$fail" -eq 0 ]
