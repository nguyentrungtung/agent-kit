# Sourced by kit-doctor (ok, bad, meh, cfg in scope)
if [ -n "${CONTEXT7_API_KEY:-}" ]; then
  ok "context7 HTTP MCP configured (CONTEXT7_API_KEY set for Claude/Gemini/Codex; in Antigravity, fill CONTEXT7_API_KEY on the agent-kit-mcp plugin page)"
else
  ok "context7 HTTP MCP configured (anonymous free tier; export CONTEXT7_API_KEY + re-sync for Claude/Gemini/Codex, or sync with CONTEXT7_API_KEY set and configure the plugin variable in Antigravity's Plugins UI)"
fi
return 0
