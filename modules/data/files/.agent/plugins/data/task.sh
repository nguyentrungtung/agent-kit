case "${1:-}" in
  living_docs_re) printf '%s\n' 'docs/data/' ;;
  verify)   # analysis reports this task changed: every finding cites a query whose saved result comes from its current text
    id="${2:-}"; f="${3:-}"
    base="$(task_base_commit "$id" "$(fm_get "$f" type)" 2>/dev/null || true)"
    if [ -n "$base" ]; then
      changed="$( { git -c core.quotePath=false diff --name-only "$base" 2>/dev/null; git -c core.quotePath=false ls-files --others --exclude-standard; } | sort -u )"
      sel="$(printf '%s\n' "$changed" | grep -E '^docs/data/analysis/.+\.md$' || true)"
      # Editing a query invalidates the saved result every report citing it was written from, even when no report
      # file changed: kit-dq cite compares the query sha, so those reports are re-checked too.
      if printf '%s\n' "$changed" | grep -qE '(^|/)analysis/.+\.sql$'; then
        sel="$sel
$(ls docs/data/analysis/*.md 2>/dev/null || true)"
      fi
      reports=()
      while IFS= read -r r; do
        [ -n "$r" ] && [ -f "$KIT_ROOT/$r" ] && reports+=("$r")
      done < <(printf '%s\n' "$sel" | grep -v '/README\.md$' | awk 'NF && !seen[$0]++' || true)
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
