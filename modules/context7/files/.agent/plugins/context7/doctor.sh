# Sourced by kit-doctor (ok, bad, meh, cfg in scope)
if [ -n "${CONTEXT7_API_KEY:-}" ]; then
  ok "context7 HTTP MCP configured (CONTEXT7_API_KEY set in env)"
else
  ok "context7 HTTP MCP configured (anonymous free tier; export CONTEXT7_API_KEY for higher rate limits)"
fi
return 0
