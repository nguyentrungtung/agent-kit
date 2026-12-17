#!/usr/bin/env bash
# Registers Context7 Streamable HTTP MCP server in .agent/mcp.json and active harness configs via kit-mcp.
set -eu
[ -x .agent/scripts/kit-mcp ] && .agent/scripts/kit-mcp sync --server context7 || true
if [ -z "${CONTEXT7_API_KEY:-}" ]; then
  echo "note: Context7 works on the free tier without a key; export CONTEXT7_API_KEY locally for higher rate limits (never hardcode keys in .mcp.json)" >&2
fi
