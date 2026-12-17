#!/usr/bin/env bash
# Registers chrome-devtools (--headless --slim, profile ui-debug) via kit-mcp.
set -eu
[ -x .agent/scripts/kit-mcp ] && .agent/scripts/kit-mcp sync --server chrome-devtools || true
echo "note: prefer @playwright/cli + cmd_e2e for low-token E2E; enable live DevTools on demand with: .agent/scripts/kit-mcp profile use core,ui-debug" >&2
