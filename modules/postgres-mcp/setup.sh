#!/usr/bin/env bash
# Registers crystaldba/postgres-mcp (--access-mode=restricted, profile db) via kit-mcp.
set -eu
[ -x .agent/scripts/kit-mcp ] && .agent/scripts/kit-mcp sync --server postgres-mcp || true
command -v uvx >/dev/null 2>&1 || echo "note: uvx not found — install uv (brew install uv) before using postgres-mcp" >&2
if [ -z "${KIT_DEV_DB_RO_URI:-}" ]; then
  echo "note: export KIT_DEV_DB_RO_URI (localhost read-only kit_ai_ro role) before enabling profile 'db'; never commit credentials to .mcp.json" >&2
fi
