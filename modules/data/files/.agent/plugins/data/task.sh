case "${1:-}" in
  living_docs_re) printf '%s\n' 'docs/data/' ;;
  verify)   # analysis reports this task changed: every finding cites a query whose saved result comes from its current text
    id="${2:-}"; f="${3:-}"
    base="$(task_base_commit "$id" "$(fm_get "$f" type)" 2>/dev/null || true)"
    if [ -n "$base" ]; then
      reports=()
      while IFS= read -r r; do
        [ -n "$r" ] && [ -f "$KIT_ROOT/$r" ] && reports+=("$r")
      done < <( { git -c core.quotePath=false diff --name-only "$base" 2>/dev/null; git -c core.quotePath=false ls-files --others --exclude-standard; } \
        | sort -u | grep -E '^docs/data/analysis/.+\.md$' | grep -v '/README\.md$' || true )
      if [ ${#reports[@]} -gt 0 ]; then
        if (cd "$KIT_ROOT" && "$KIT_DIR/scripts/kit-dq" cite "${reports[@]}" >/dev/null 2>&1); then
          gate ok "analysis: every finding cites a query with a current result (${#reports[@]} report(s))"
        else
          gate no "analysis: a finding has no query, or a cited query is missing / not run / changed since — run: .agent/scripts/kit-dq cite ${reports[*]}"
          return 1
        fi
      fi
    fi ;;
esac
return 0
