# Sourced by kit-doctor (ok, bad, meh, cfg in scope)
if command -v uvx >/dev/null 2>&1; then
  ok "uvx available (postgres-mcp)"
else
  meh "uvx missing — brew install uv (needed for crystaldba/postgres-mcp)"
fi
if [ -n "${KIT_DEV_DB_RO_URI:-}" ]; then
  ok "KIT_DEV_DB_RO_URI set in env (postgres-mcp)"
else
  meh "KIT_DEV_DB_RO_URI not set — export a localhost kit_ai_ro URI when using profile 'db' (or use .agent/scripts/kit-db)"
fi
return 0
