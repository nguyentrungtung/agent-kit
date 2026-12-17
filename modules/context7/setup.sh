#!/usr/bin/env bash
# Registers Context7 Streamable HTTP MCP server in .agent/mcp.json and active harness configs via kit-mcp.
set -eu
[ -x .agent/scripts/kit-mcp ] && .agent/scripts/kit-mcp sync --server context7 || true
if [ -z "${CONTEXT7_API_KEY:-}" ]; then
  echo "note: Context7 works on the free tier without a key (never hardcode keys in MCP configs)." >&2
  echo "      - Claude Code / Gemini CLI / Codex: export CONTEXT7_API_KEY locally and re-run .agent/scripts/kit-mcp sync" >&2
  echo "      - Antigravity: plugin headers resolve declared variables (not OS env vars); run CONTEXT7_API_KEY=1 .agent/scripts/kit-mcp sync --target antigravity, then fill CONTEXT7_API_KEY in Antigravity's Plugins UI for agent-kit-mcp and enable the plugin" >&2
fi
