#!/usr/bin/env bash
# Unified forge access for GitHub (gh CLI) and GitLab (glab CLI with automatic REST API v4 fallback via GITLAB_TOKEN).
# Source after lib.sh; do not execute. Builds on lib-issues.sh (which provides gl_conn, gl_api and iss_*).
if [ -n "${_KIT_LIB_FORGE_LOADED:-}" ]; then return 0; fi
_KIT_LIB_FORGE_LOADED=1

_kit_forge_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$_kit_forge_dir/lib-issues.sh" ]; then
  # shellcheck source=lib-issues.sh
  source "$_kit_forge_dir/lib-issues.sh"
fi

if ! declare -F remote >/dev/null 2>&1; then
  remote() { printf '%s' "${KIT_REMOTE:-origin}"; }
fi
_forge_remote() { remote; }

forge_provider() { git_provider; }

# Parse remote URL into "<scheme>://<host>|<path>" (strips user@, .git, trailing /; keeps custom HTTP port, drops SSH port)
_forge_parse_remote() {
  local u scheme auth host path rest
  u="$(git remote get-url "$(_forge_remote)" 2>/dev/null || true)"
  [ -n "$u" ] || return 1
  case "$u" in
    http://*|https://*)
      scheme="${u%%://*}"; rest="${u#*://}"; auth="${rest%%/*}"
      host="${auth##*@}"; path="${rest#*/}" ;;
    ssh://*)
      scheme=https; rest="${u#ssh://}"; auth="${rest%%/*}"
      host="${auth##*@}"; host="${host%%:*}"; path="${rest#*/}" ;;
    *@*:*)
      scheme=https; rest="${u#*@}"
      host="${rest%%:*}"; path="${rest#*:}" ;;
    *) return 1 ;;
  esac
  path="${path%.git}"; path="${path%/}"
  printf '%s://%s|%s' "$scheme" "$host" "$path"
}

# Hostname for GITLAB_HOST (self-hosted gitlab_url takes precedence over git remote)
forge_gitlab_host() {
  local base parsed h
  base="$(cfg gitlab_url)"
  if [ -n "$base" ]; then
    h="${base#*://}"; h="${h%%/*}"; h="${h##*@}"
    printf '%s' "$h"; return 0
  fi
  parsed="$(_forge_parse_remote 2>/dev/null || true)"
  [ -n "$parsed" ] || return 0
  h="${parsed%%|*}"; h="${h#*://}"; h="${h%%/*}"; h="${h##*@}"
  printf '%s' "$h"
}

# Configured gitlab_project override (empty when unset, so glab keeps checkout-repo behavior)
_forge_glab_cfg_project() {
  local proj
  proj="$(cfg gitlab_project)"
  proj="${proj#/}"; proj="${proj%/}"
  printf '%s' "$proj"
}

# Project path ("group/subgroup/repo") for GitLab API endpoints (gitlab_project takes precedence over git remote)
forge_gitlab_project() {
  local proj parsed
  proj="$(_forge_glab_cfg_project)"
  if [ -n "$proj" ]; then
    printf '%s' "$proj"; return 0
  fi
  parsed="$(_forge_parse_remote 2>/dev/null || true)"
  [ -n "$parsed" ] || return 0
  proj="${parsed#*|}"
  proj="${proj#/}"; proj="${proj%/}"
  printf '%s' "$proj"
}

_forge_glab_proj_api() {
  local proj; proj="$(forge_gitlab_project)"
  if [ -n "$proj" ]; then printf 'projects/%s' "$(_forge_uri_enc "$proj")"
  else printf 'projects/:fullpath'; fi
}

_forge_default_target() {
  case "$1" in
    release/*|hotfix/*) main_branch ;;
    *) develop_branch ;;
  esac
}

_forge_resolve_branch_sha() {
  local b="$1" sha=""
  [ -n "$b" ] || return 0
  sha="$(git rev-parse -q --verify "refs/heads/$b^{commit}" 2>/dev/null || true)"
  [ -n "$sha" ] || sha="$(git rev-parse -q --verify "refs/remotes/$(_forge_remote)/$b^{commit}" 2>/dev/null || true)"
  printf '%s' "$sha"
}

# HTTPS web URL of the repository for any forge (GitHub, GitLab.com, self-hosted GitLab)
forge_web_url() {
  local prov base proj parsed
  prov="$(forge_provider)"
  if [ "$prov" = gitlab ]; then
    base="$(cfg gitlab_url)"; proj="$(cfg gitlab_project)"
    if [ -n "$base" ] && [ -n "$proj" ]; then
      printf '%s/%s' "${base%/}" "${proj#/}"; return 0
    fi
    parsed="$(_forge_parse_remote 2>/dev/null || true)"
    if [ -n "$parsed" ]; then
      [ -n "$base" ] || base="${parsed%%|*}"
      [ -n "$proj" ] || proj="${parsed#*|}"
      printf '%s/%s' "${base%/}" "${proj#/}"; return 0
    fi
    return 1
  fi
  parsed="$(_forge_parse_remote 2>/dev/null || true)"
  [ -n "$parsed" ] || return 1
  printf '%s/%s' "${parsed%%|*}" "${parsed#*|}"
}

forge_issue_url() { # forge_issue_url <issue-number>
  local n="${1#\#}" url
  [ -n "$n" ] || return 1
  url="$(forge_web_url 2>/dev/null || true)"
  [ -n "$url" ] || return 1
  case "$(forge_provider)" in
    gitlab) printf '%s/-/issues/%s' "$url" "$n" ;;
    *)      printf '%s/issues/%s' "$url" "$n" ;;
  esac
}

_forge_have_glab() {
  [ "${KIT_FORGE_NO_GLAB:-0}" = 1 ] && return 1
  command -v glab >/dev/null 2>&1 || return 1
  local h; h="$(forge_gitlab_host)"
  if [ -n "$h" ]; then
    GITLAB_HOST="$h" glab auth status >/dev/null 2>&1
  else
    glab auth status >/dev/null 2>&1
  fi
}

_forge_glab() {
  local h; h="$(forge_gitlab_host)"
  if [ -n "$h" ]; then GITLAB_HOST="$h" glab "$@"
  else glab "$@"; fi
}

_forge_have_gl_api() {
  [ -n "${GITLAB_TOKEN:-${GITLAB_PRIVATE_TOKEN:-}}" ] \
    && command -v curl >/dev/null 2>&1 \
    && command -v jq >/dev/null 2>&1
}

_forge_uri_enc() {
  printf '%s' "$1" | jq -sRr '@uri'
}

forge_ready() {
  local prov; prov="$(forge_provider)"
  case "$prov" in
    github)
      command -v gh >/dev/null 2>&1 || die "GitHub CLI (gh) not installed"
      gh auth status >/dev/null 2>&1 || die "gh not authenticated — run: gh auth login" ;;
    gitlab)
      if _forge_have_glab; then return 0; fi
      if _forge_have_gl_api; then gl_conn; return 0; fi
      die "GitLab requires either authenticated glab (glab auth login) or GITLAB_TOKEN + curl + jq" ;;
    none)
      die "git_provider is 'none' — forge operations are disabled" ;;
    *)
      die "git_provider must be github, gitlab or none (got '$prov')" ;;
  esac
}

# forge_mr_find_open <source_branch> [target_branch] → prints existing OPEN PR/MR URL, or empty
forge_mr_find_open() {
  local src="$1" tgt="${2:-}" prov out
  [ -n "$src" ] || die "forge_mr_find_open requires a source branch"
  prov="$(forge_provider)"
  case "$prov" in
    github)
      command -v gh >/dev/null 2>&1 || return 0
      gh pr view "$src" --json url,state,baseRefName \
        -q "select(.state == \"OPEN\" and (\"$tgt\" == \"\" or .baseRefName == \"$tgt\")) | .url" 2>/dev/null || true ;;
    gitlab)
      if _forge_have_glab; then
        local gl_proj list_args=(mr list --source-branch "$src" -F json)
        gl_proj="$(_forge_glab_cfg_project)"
        [ -n "$gl_proj" ] && list_args+=(-R "$gl_proj")
        out="$(_forge_glab "${list_args[@]}" 2>/dev/null || true)"
        if [ -n "$out" ]; then
          printf '%s' "$out" | jq -r --arg t "$tgt" \
            '(if type == "array" then . else [] end) | [.[] | select((.state // "opened") == "opened" and ($t == "" or .target_branch == $t))][0].web_url // empty' 2>/dev/null || true
        fi
      elif _forge_have_gl_api; then
        local enc_src; enc_src="$(_forge_uri_enc "$src")"
        out="$(gl_api GET "/merge_requests?state=opened&source_branch=$enc_src" 2>/dev/null || true)"
        if [ -n "$out" ]; then
          printf '%s' "$out" | jq -r --arg t "$tgt" \
            '(if type == "array" then . else [] end) | [.[] | select((.state // "opened") == "opened" and ($t == "" or .target_branch == $t))][0].web_url // empty' 2>/dev/null || true
        fi
      fi ;;
    *) return 0 ;;
  esac
}

# forge_mr_create <source_branch> <target_branch> <title> <body_file> → idempotent, prints PR/MR URL on stdout
forge_mr_create() {
  local src="$1" tgt="$2" title="$3" body_file="$4" prov existing out url
  [ -n "$src" ] && [ -n "$tgt" ] && [ -n "$title" ] && [ -f "$body_file" ] \
    || die "usage: forge_mr_create <source> <target> <title> <body-file>"
  forge_ready
  prov="$(forge_provider)"
  existing="$(forge_mr_find_open "$src" "$tgt")"
  if [ -n "$existing" ]; then
    info "PR/MR already open — reusing existing: $existing" >&2
    printf '%s\n' "$existing"
    return 0
  fi
  case "$prov" in
    github)
      gh pr create --base "$tgt" --head "$src" --title "$title" --body-file "$body_file" ;;
    gitlab)
      if _forge_have_glab; then
        local gl_proj create_args=(mr create --target-branch "$tgt" --source-branch "$src" \
          --title "$title" --description-file "$body_file" --yes)
        gl_proj="$(_forge_glab_cfg_project)"
        [ -n "$gl_proj" ] && create_args+=(-R "$gl_proj")
        out="$(_forge_glab "${create_args[@]}" 2>&1)" || {
          warn "glab mr create failed: $out"
          return 1
        }
        url="$(printf '%s\n' "$out" | grep -Eo 'https?://[^[:space:]]+/merge_requests/[0-9]+' | tail -n1 || true)"
        if [ -n "$url" ]; then printf '%s\n' "$url"; else printf '%s\n' "$out"; fi
      else
        gl_api POST /merge_requests \
          --data-urlencode "source_branch=$src" \
          --data-urlencode "target_branch=$tgt" \
          --data-urlencode "title=$title" \
          --data-urlencode "description@$body_file" \
          --data-urlencode "remove_source_branch=false" | jq -er .web_url
      fi ;;
  esac
}

# forge_mr_merge <iid-or-branch> [--target <branch>] [--sha <commit-sha>] [--squash] [--delete-branch]
# Merge commit by default (always sends explicit squash=false unless --squash); binds target branch and expected source SHA.
forge_mr_merge() {
  local ref="" tgt="" expected_sha="" squash=0 del=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --squash) squash=1; shift ;;
      --delete-branch) del=1; shift ;;
      --target|-t) [ $# -ge 2 ] || die "forge_mr_merge: $1 requires a target branch"; tgt="$2"; shift 2 ;;
      --sha) [ $# -ge 2 ] || die "forge_mr_merge: --sha requires a commit SHA"; expected_sha="$2"; shift 2 ;;
      -*) die "forge_mr_merge: unknown option '$1'" ;;
      *) ref="$1"; shift ;;
    esac
  done
  [ -n "$ref" ] || die "usage: forge_mr_merge <pr-or-mr-id-or-branch> [--target <branch>] [--sha <sha>] [--squash] [--delete-branch]"
  forge_ready
  case "$(forge_provider)" in
    github)
      case "$ref" in
        ''|*[!0-9]*)
          [ -n "$tgt" ] || tgt="$(_forge_default_target "$ref")"
          [ -n "$expected_sha" ] || expected_sha="$(_forge_resolve_branch_sha "$ref")" ;;
      esac
      if [ -n "$tgt" ]; then
        local pr_base
        if ! pr_base="$(gh pr view "$ref" --json baseRefName -q '.baseRefName // empty' 2>/dev/null)" || [ -z "$pr_base" ]; then
          die "cannot verify target branch '$tgt' for GitHub PR '$ref'"
        fi
        if [ "$pr_base" != "$tgt" ]; then
          die "GitHub PR '$ref' targets '$pr_base', not expected '$tgt'"
        fi
      fi
      local args=(pr merge "$ref")
      if [ $squash -eq 1 ]; then args+=(--squash); else args+=(--merge); fi
      if [ $del -eq 1 ]; then args+=(--delete-branch); else args+=(--delete-branch=false); fi
      [ -n "$expected_sha" ] && args+=(--match-head-commit "$expected_sha")
      gh "${args[@]}" ;;
    gitlab)
      # Non-squash merges MUST send explicit squash=false so GitLab does not honor a stored MR squash flag.
      # Prefer REST API when available for non-squash; otherwise use `glab api` to pass explicit squash=false.
      local use_rest=0
      if [ $squash -eq 0 ] && _forge_have_gl_api; then
        use_rest=1
      elif ! _forge_have_glab; then
        use_rest=1
      fi
      local iid="$ref" src_branch="" api_base="" gl_proj="" mrs_json match_count mr_json mr_tgt
      if [ $use_rest -eq 0 ]; then
        api_base="$(_forge_glab_proj_api)"
        gl_proj="$(_forge_glab_cfg_project)"
      fi
      case "$iid" in
        ''|*[!0-9]*)
          src_branch="$ref"
          [ -n "$tgt" ] || tgt="$(_forge_default_target "$ref")"
          if [ $use_rest -eq 1 ]; then
            local enc_src enc_tgt
            enc_src="$(_forge_uri_enc "$ref")"
            enc_tgt="$(_forge_uri_enc "$tgt")"
            mrs_json="$(gl_api GET "/merge_requests?state=opened&source_branch=$enc_src&target_branch=$enc_tgt")"
          else
            local list_args=(mr list --source-branch "$ref" -F json)
            [ -n "$gl_proj" ] && list_args+=(-R "$gl_proj")
            mrs_json="$(_forge_glab "${list_args[@]}")"
          fi
          match_count="$(printf '%s' "$mrs_json" | jq -r --arg t "$tgt" \
            '(if type == "array" then . else [] end) | [.[] | select((.state // "opened") == "opened" and .target_branch == $t)] | length')"
          [ "${match_count:-0}" -gt 0 ] || die "no open GitLab merge request found for branch '$ref' targeting '$tgt'"
          [ "$match_count" -eq 1 ] || die "multiple open GitLab merge requests found for branch '$ref' targeting '$tgt' — pass the MR IID explicitly"
          iid="$(printf '%s' "$mrs_json" | jq -r --arg t "$tgt" \
            '[.[] | select((.state // "opened") == "opened" and .target_branch == $t)][0].iid // empty')" ;;
        *)
          if [ -n "$tgt" ] || [ -z "$expected_sha" ]; then
            if [ $use_rest -eq 1 ]; then
              mr_json="$(gl_api GET "/merge_requests/$iid" 2>/dev/null || true)"
            else
              mr_json="$(_forge_glab api "${api_base}/merge_requests/$iid" 2>/dev/null || true)"
            fi
            if [ -n "$mr_json" ]; then
              mr_tgt="$(printf '%s' "$mr_json" | jq -r '.target_branch // empty' 2>/dev/null || true)"
              src_branch="$(printf '%s' "$mr_json" | jq -r '.source_branch // empty' 2>/dev/null || true)"
              if [ -n "$tgt" ]; then
                [ -n "$mr_tgt" ] || die "cannot verify target branch '$tgt' for GitLab MR !$iid"
                [ "$mr_tgt" = "$tgt" ] || die "GitLab MR !$iid targets '$mr_tgt', not expected '$tgt'"
              fi
            elif [ -n "$tgt" ]; then
              die "cannot verify target branch '$tgt' for GitLab MR !$iid"
            fi
          fi ;;
      esac
      [ -n "$expected_sha" ] || [ -z "$src_branch" ] || expected_sha="$(_forge_resolve_branch_sha "$src_branch")"
      local sq=false rm_br=false
      [ $squash -eq 1 ] && sq=true
      [ $del -eq 1 ] && rm_br=true
      if [ $use_rest -eq 1 ]; then
        local merge_args=(--data-urlencode "squash=$sq" --data-urlencode "should_remove_source_branch=$rm_br")
        [ -n "$expected_sha" ] && merge_args+=(--data-urlencode "sha=$expected_sha")
        gl_api PUT "/merge_requests/$iid/merge" "${merge_args[@]}" >/dev/null
        info "merged GitLab MR !$iid (squash=$sq, remove_source_branch=$rm_br${expected_sha:+, sha=${expected_sha:0:12}})"
      elif [ $squash -eq 1 ]; then
        local args=(mr merge "$iid" --auto-merge --yes --squash)
        [ $del -eq 1 ] && args+=(--remove-source-branch)
        [ -n "$expected_sha" ] && args+=(--sha "$expected_sha")
        [ -n "$gl_proj" ] && args+=(-R "$gl_proj")
        _forge_glab "${args[@]}"
      else
        local api_args=(api -X PUT "${api_base}/merge_requests/$iid/merge" -F "squash=false" -F "should_remove_source_branch=$rm_br")
        [ -n "$expected_sha" ] && api_args+=(-f "sha=$expected_sha")
        _forge_glab "${api_args[@]}" >/dev/null
        info "merged GitLab MR !$iid (squash=false, remove_source_branch=$rm_br${expected_sha:+, sha=${expected_sha:0:12}})"
      fi ;;
  esac
}

# forge_ci_watch [branch-or-run-id] [--sha <commit-sha>] — wait for pipeline / workflow run bound to commit SHA
forge_ci_watch() {
  local target="" expected_sha=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --sha) [ $# -ge 2 ] || die "forge_ci_watch: --sha requires a commit SHA"; expected_sha="$2"; shift 2 ;;
      -*) die "forge_ci_watch: unknown option '$1'" ;;
      *) target="$1"; shift ;;
    esac
  done
  [ -n "$target" ] || target="$(current_branch)"
  [ -n "$target" ] || die "forge_ci_watch requires a branch or run/pipeline id"
  case "$target" in
    ''|*[!0-9]*) [ -n "$expected_sha" ] || expected_sha="$(_forge_resolve_branch_sha "$target")" ;;
  esac
  forge_ready
  case "$(forge_provider)" in
    github)
      local run_id="$target"
      case "$run_id" in
        *[!0-9]*)
          local gh_args=(run list --branch "$target" --limit 1 --json databaseId -q '.[0].databaseId')
          [ -n "$expected_sha" ] && gh_args=(run list --branch "$target" --commit "$expected_sha" --limit 1 --json databaseId -q '.[0].databaseId')
          run_id="$(gh "${gh_args[@]}" 2>/dev/null || true)"
          [ -n "$run_id" ] || die "no GitHub Actions run found for branch '$target'${expected_sha:+ at commit ${expected_sha:0:12}}" ;;
        *)
          if [ -n "$expected_sha" ]; then
            local got_sha
            if ! got_sha="$(gh run view "$run_id" --json headSha -q '.headSha // empty' 2>/dev/null)" || [ -z "$got_sha" ]; then
              die "cannot verify commit SHA '$expected_sha' for GitHub Actions run $run_id"
            fi
            [ "$got_sha" = "$expected_sha" ] || die "GitHub Actions run $run_id is for commit '$got_sha', expected '$expected_sha'"
          fi ;;
      esac
      gh run watch "$run_id" --exit-status ;;
    gitlab)
      if _forge_have_glab; then
        local gl_proj status_args
        gl_proj="$(_forge_glab_cfg_project)"
        case "$target" in
          *[!0-9]*)
            if [ -n "$expected_sha" ]; then
              local api_base enc_ref enc_sha pid
              api_base="$(_forge_glab_proj_api)"
              enc_ref="$(_forge_uri_enc "$target")"
              enc_sha="$(_forge_uri_enc "$expected_sha")"
              pid="$(_forge_glab api "${api_base}/pipelines?ref=${enc_ref}&sha=${enc_sha}&per_page=1" \
                | jq -r --arg s "$expected_sha" '(if type == "array" then . else [] end) | [.[] | select(.sha == $s)][0].id // empty')"
              [ -n "$pid" ] || die "no GitLab pipeline found for '$target' at commit ${expected_sha:0:12}"
              status_args=(ci status --pipeline-id "$pid" --wait)
              [ -n "$gl_proj" ] && status_args+=(-R "$gl_proj")
              _forge_glab "${status_args[@]}"
            else
              status_args=(ci status --branch "$target" --wait)
              [ -n "$gl_proj" ] && status_args+=(-R "$gl_proj")
              _forge_glab "${status_args[@]}"
            fi ;;
          *)
            if [ -n "$expected_sha" ]; then
              local api_base got_sha
              api_base="$(_forge_glab_proj_api)"
              got_sha="$(_forge_glab api "${api_base}/pipelines/$target" | jq -r '.sha // empty')"
              [ "$got_sha" = "$expected_sha" ] || die "GitLab pipeline $target is for commit '${got_sha:-unknown}', expected '$expected_sha'"
            fi
            status_args=(ci status --pipeline-id "$target" --wait)
            [ -n "$gl_proj" ] && status_args+=(-R "$gl_proj")
            _forge_glab "${status_args[@]}" ;;
        esac
      else
        local poll="${KIT_FORGE_POLL_SECS:-5}" max="${KIT_FORGE_POLL_MAX:-120}" i=0 st got_sha resp enc_ref enc_sha q
        enc_ref="$(_forge_uri_enc "$target")"
        while [ "$i" -lt "$max" ]; do
          case "$target" in
            *[!0-9]*)
              q="/pipelines?ref=$enc_ref&per_page=1"
              if [ -n "$expected_sha" ]; then
                enc_sha="$(_forge_uri_enc "$expected_sha")"
                q="/pipelines?ref=$enc_ref&sha=$enc_sha&per_page=1"
              fi
              resp="$(gl_api GET "$q")"
              if [ -n "$expected_sha" ]; then
                st="$(printf '%s' "$resp" | jq -r --arg s "$expected_sha" '(if type == "array" then . else [] end) | [.[] | select(.sha == $s)][0].status // empty')"
                got_sha="$(printf '%s' "$resp" | jq -r --arg s "$expected_sha" '(if type == "array" then . else [] end) | [.[] | select(.sha == $s)][0].sha // empty')"
              else
                st="$(printf '%s' "$resp" | jq -r '(if type == "array" then . else [] end) | .[0].status // empty')"
                got_sha="$(printf '%s' "$resp" | jq -r '(if type == "array" then . else [] end) | .[0].sha // empty')"
              fi ;;
            *)
              resp="$(gl_api GET "/pipelines/$target")"
              st="$(printf '%s' "$resp" | jq -r '.status // empty')"
              got_sha="$(printf '%s' "$resp" | jq -r '.sha // empty')"
              if [ -n "$expected_sha" ] && [ "$got_sha" != "$expected_sha" ]; then
                die "GitLab pipeline $target is for commit '${got_sha:-unknown}', expected '$expected_sha'"
              fi ;;
          esac
          case "$st" in
            success) info "GitLab pipeline ($target${got_sha:+ @ ${got_sha:0:12}}): success"; return 0 ;;
            failed|canceled|skipped) die "GitLab pipeline ($target${got_sha:+ @ ${got_sha:0:12}}) ended with status: $st" ;;
            "") die "no GitLab pipeline found for '$target'${expected_sha:+ at commit ${expected_sha:0:12}}" ;;
          esac
          i=$((i + 1))
          sleep "$poll"
        done
        die "timed out waiting for GitLab pipeline ($target); last status: ${st:-unknown}"
      fi ;;
  esac
}

# forge_ci_lint [file] — validate CI config (GitHub: actionlint; GitLab: glab ci lint / REST /ci/lint / offline YAML check)
forge_ci_lint() {
  local file="${1:-}" prov; prov="$(forge_provider)"
  case "$prov" in
    github)
      if command -v actionlint >/dev/null 2>&1; then
        if [ -n "$file" ]; then actionlint "$file"; else actionlint; fi
      else
        die "actionlint is not installed (brew install actionlint)"
      fi ;;
    gitlab)
      [ -n "$file" ] || { [ -f "$KIT_ROOT/.gitlab-ci.yml" ] && file="$KIT_ROOT/.gitlab-ci.yml" || file="$KIT_ROOT/.gitlab-ci.kit.yml"; }
      [ -f "$file" ] || die "GitLab CI file not found: $file"
      if _forge_have_glab; then
        local gl_proj lint_args=(ci lint --dry-run "$file")
        gl_proj="$(_forge_glab_cfg_project)"
        [ -n "$gl_proj" ] && lint_args+=(-R "$gl_proj")
        _forge_glab "${lint_args[@]}"
      elif _forge_have_gl_api; then
        local payload resp valid
        payload="$(jq -Rs '{content: .}' "$file")"
        resp="$(gl_api POST /ci/lint -H 'Content-Type: application/json' --data-binary "$payload")"
        valid="$(printf '%s' "$resp" | jq -r '.valid // false')"
        if [ "$valid" = true ]; then
          info "GitLab CI lint OK ($file)"
          return 0
        fi
        printf '%s\n' "$resp" | jq -r '.errors[]? // "invalid GitLab CI YAML"' >&2
        return 1
      else
        if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null; then
          python3 -c 'import sys, yaml
class _GitLabLoader(yaml.SafeLoader): pass
def _ref(loader, node):
    if not isinstance(node, yaml.SequenceNode):
        raise yaml.constructor.ConstructorError(None, None, "expected a sequence for !reference", node.start_mark)
    return loader.construct_sequence(node)
_GitLabLoader.add_constructor("!reference", _ref)
with open(sys.argv[1], encoding="utf-8") as fh:
    doc = yaml.load(fh, Loader=_GitLabLoader)
if not isinstance(doc, dict):
    sys.stderr.write("GitLab CI YAML must be a mapping\n")
    sys.exit(1)' "$file"
        elif command -v ruby >/dev/null 2>&1; then
          ruby -ryaml -rdate -e 'd = YAML.safe_load(File.read(ARGV[0]), permitted_classes: [Date, Time], aliases: true); abort("GitLab CI YAML must be a mapping") unless d.is_a?(Hash)' "$file"
        else
          die "GitLab CI lint needs glab, GITLAB_TOKEN, python3+PyYAML, or ruby"
        fi
        info "GitLab CI YAML syntax OK ($file; offline check only)"
      fi ;;
    *)
      die "forge_ci_lint requires git_provider github or gitlab (got '$prov')" ;;
  esac
}
