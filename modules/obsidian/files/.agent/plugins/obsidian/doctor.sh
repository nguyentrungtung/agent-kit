# Sourced by kit-doctor (ok, bad, meh, cfg in scope)
kb=.agent/scripts/kit-kb
if [ -x "$kb" ]; then
  if v="$("$kb" vault 2>/dev/null)"; then
    ok "knowledge vault: $v"
    if "$kb" registered . 2>/dev/null; then ok "this repo is registered for the lessons harvest"
    else meh "this repo is not in the lessons harvest — run: $kb register"; fi
    s_rc=0; s_out="$("$kb" schedule status 2>/dev/null)" || s_rc=$?
    case $s_rc in
      0) ok "nightly harvest: $s_out" ;;
      2) meh "nightly harvest runs an older kit-kb — run: $kb schedule install" ;;
      *) meh "no nightly harvest — run: $kb schedule install [--at 02:30] (or harvest by hand: $kb harvest)" ;;
    esac
  else
    meh "no knowledge vault on this machine — run: $kb init <vault-dir> && $kb register"
  fi
fi
return 0
