# Sourced by kit-context: context.sh <hook> [args...]   (section in scope)
case "${1:-}" in
  topic)   # topic <tags regex> <tags as shown>: notes from the vault for these tags (kit-context without --brief, or --topic)
    kb="$KIT_DIR/scripts/kit-kb"
    [ -x "$kb" ] || return 0
    out="$("$kb" search "${2:-}" --limit 5 2>/dev/null || true)"
    if [ -n "$out" ]; then
      section "VAULT KNOWLEDGE (tags: [${3:-$2}] — other projects; read a note before reusing it: kit-kb search)"
      printf '%s\n' "$out"
    fi
    return 0 ;;
  refs)
    "$KIT_DIR/scripts/kit-kb" vault >/dev/null 2>&1 && echo "Cross-project knowledge: .agent/scripts/kit-kb search <tags>" ;;
esac
return 0
