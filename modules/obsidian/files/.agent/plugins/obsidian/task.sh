# Sourced by kit-task (lib.sh + gate helpers in scope)
case "${1:-}" in
  start_info)   # start_info <id> <task file> <change>: what other projects learned about this task's tags
    f="${3:-}"; kb="$KIT_DIR/scripts/kit-kb"
    [ -f "$f" ] && [ -x "$kb" ] || return 0
    t="$(norm_tags_re "$(fm_get "$f" tags 2>/dev/null)")"
    [ -n "$t" ] || return 0
    out="$("$kb" search "$t" --limit 5 2>/dev/null || true)"
    if [ -n "$out" ]; then
      info "Knowledge from other projects (vault) — read before designing; it is a hint, check it still applies:"
      printf '%s\n' "$out" | sed 's/^/  /'
    fi ;;
esac
return 0
