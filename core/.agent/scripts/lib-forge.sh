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
  local u scheme host path rest
  u="$(git remote get-url "$(_forge_remote)" 2>/dev/null || true)"
  [ -n "$u" ] || return 1
  case "$u" in
    http://*|https://*)
      scheme="${u%%://*}"; rest="${u#*://}"; rest="${rest#*@}"
      host="${rest%%/*}"; path="${rest#*/}" ;;
    ssh://*)
      scheme=https; rest="${u#ssh://}"; rest="${rest#*@}"
      host="${rest%%/*}"; host="${host%%:*}"; path="${rest#*/}" ;;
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
    h="${base#*://}"; h="${h%%/*}"
    printf '%s' "$h"; return 0
  fi
  parsed="$(_forge_parse_remote 2>/dev/null || true)"
  [ -n "$parsed" ] || return 0
  h="${parsed%%|*}"; h="${h#*://}"; h="${h%%/*}"
  printf '%s' "$h"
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
        out="$(_forge_glab mr list --source-branch "$src" --state opened -F json 2>/dev/null || true)"
        if [ -n "$out" ]; then
          printf '%s' "$out" | jq -r --arg t "$tgt" \
            '(if type == "array" then . else [] end) | [.[] | select($t == "" or .target_branch == $t)][0].web_url // empty' 2>/dev/null || true
        fi
      elif _forge_have_gl_api; then
        local enc_src; enc_src="$(_forge_uri_enc "$src")"
        out="$(gl_api GET "/merge_requests?state=opened&source_branch=$enc_src" 2>/dev/null || true)"
        if [ -n "$out" ]; then
          printf '%s' "$out" | jq -r --arg t "$tgt" \
            '(if type == "array" then . else [] end) | [.[] | select($t == "" or .target_branch == $t)][0].web_url // empty' 2>/dev/null || true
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
        out="$(_forge_glab mr create --target-branch "$tgt" --source-branch "$src" \
          --title "$title" --description-file "$body_file" --yes 2>&1)" || {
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

# forge_mr_merge <iid-or-branch> [--squash] [--delete-branch] — merge commit by default (never squashes unless --squash)
forge_mr_merge() {
  local ref="" squash=0 del=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --squash) squash=1; shift ;;
      --delete-branch) del=1; shift ;;
      -*) die "forge_mr_merge: unknown option '$1'" ;;
      *) ref="$1"; shift ;;
    esac
  done
  [ -n "$ref" ] || die "usage: forge_mr_merge <pr-or-mr-id-or-branch> [--squash] [--delete-branch]"
  forge_ready
  case "$(forge_provider)" in
    github)
      local args=(pr merge "$ref")
      if [ $squash -eq 1 ]; then args+=(--squash); else args+=(--merge); fi
      if [ $del -eq 1 ]; then args+=(--delete-branch); else args+=(--delete-branch=false); fi
      gh "${args[@]}" ;;
    gitlab)
      if _forge_have_glab; then
        local args=(mr merge "$ref" --auto-merge --yes)
        [ $squash -eq 1 ] && args+=(--squash)
        [ $del -eq 1 ] && args+=(--remove-source-branch)
        _forge_glab "${args[@]}"
      else
        local iid="$ref"
        case "$iid" in
          ''|*[!0-9]*)
            local enc_src; enc_src="$(_forge_uri_enc "$ref")"
            iid="$(gl_api GET "/merge_requests?state=opened&source_branch=$enc_src" | jq -r '.[0].iid // empty')"
            [ -n "$iid" ] || die "no open GitLab merge request found for branch '$ref'" ;;
        esac
        local sq=false rm_br=false
        [ $squash -eq 1 ] && sq=true
        [ $del -eq 1 ] && rm_br=true
        gl_api PUT "/merge_requests/$iid/merge" \
          --data-urlencode "squash=$sq" \
          --data-urlencode "should_remove_source_branch=$rm_br" >/dev/null
        info "merged GitLab MR !$iid (squash=$sq, remove_source_branch=$rm_br)"
      fi ;;
  esac
}

# forge_ci_watch [branch-or-run-id] — wait for latest pipeline / workflow run to complete
forge_ci_watch() {
  local target="${1:-$(current_branch)}"
  [ -n "$target" ] || die "forge_ci_watch requires a branch or run/pipeline id"
  forge_ready
  case "$(forge_provider)" in
    github)
      local run_id="$target"
      case "$run_id" in
        *[!0-9]*)
          run_id="$(gh run list --branch "$target" --limit 1 --json databaseId -q '.[0].databaseId' 2>/dev/null || true)"
          [ -n "$run_id" ] || die "no GitHub Actions run found for branch '$target'" ;;
      esac
      gh run watch "$run_id" --exit-status ;;
    gitlab)
      if _forge_have_glab; then
        case "$target" in
          *[!0-9]*) _forge_glab ci status --branch "$target" --wait ;;
          *)        _forge_glab ci status --pipeline-id "$target" --wait ;;
        esac
      else
        local poll="${KIT_FORGE_POLL_SECS:-5}" max="${KIT_FORGE_POLL_MAX:-120}" i=0 st enc_ref
        enc_ref="$(_forge_uri_enc "$target")"
        while [ "$i" -lt "$max" ]; do
          case "$target" in
            *[!0-9]*) st="$(gl_api GET "/pipelines?ref=$enc_ref&per_page=1" | jq -r '.[0].status // empty')" ;;
            *)        st="$(gl_api GET "/pipelines/$target" | jq -r '.status // empty')" ;;
          esac
          case "$st" in
            success) info "GitLab pipeline ($target): success"; return 0 ;;
            failed|canceled|skipped) die "GitLab pipeline ($target) ended with status: $st" ;;
            "") die "no GitLab pipeline found for '$target'" ;;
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
        _forge_glab ci lint --dry-run "$file"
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
          python3 -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1], encoding="utf-8"))' "$file"
        elif command -v ruby >/dev/null 2>&1; then
          ruby -ryaml -e 'YAML.load_file(ARGV[0])' "$file"
        else
          die "GitLab CI lint needs glab, GITLAB_TOKEN, python3+PyYAML, or ruby"
        fi
        info "GitLab CI YAML syntax OK ($file; offline check only)"
      fi ;;
    *)
      die "forge_ci_lint requires git_provider github or gitlab (got '$prov')" ;;
  esac
}
