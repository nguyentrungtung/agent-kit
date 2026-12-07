#!/usr/bin/env bash
# Registers this repo for the nightly harvest when this machine already has a vault (kit-kb init <vault-dir>).
set -eu
kb=.agent/scripts/kit-kb
[ -x "$kb" ] || exit 0
if "$kb" vault >/dev/null 2>&1; then "$kb" register
else echo "note: no knowledge vault on this machine yet — run: .agent/scripts/kit-kb init <vault-dir> && .agent/scripts/kit-kb register" >&2; fi
