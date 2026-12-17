#!/usr/bin/env bash
# Run agent-kit syntax checks and test suites concurrently in isolated temp dirs.
# Usage: tests/run-all.sh [--offline] [--jobs N]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

offline=0; jobs="${KIT_TEST_JOBS:-4}"
while [ $# -gt 0 ]; do
  case "$1" in
    --offline) offline=1; shift ;;
    --jobs) [ $# -ge 2 ] || { echo "--jobs requires a value" >&2; exit 2; }; jobs="$2"; shift 2 ;;
    -h|--help) sed -n '2,3p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

t0=$(date +%s)
for f in kit install.sh scripts/*.sh tests/*.sh \
         core/.agent/scripts/kit-* core/.agent/scripts/lib*.sh \
         core/.agent/hooks/*.sh core/.agent/githooks/* \
         modules/*/setup.sh modules/*/files/.agent/plugins/*/*.sh \
         modules/*/files/.agent/scripts/kit-* \
         stacks/*/snippets/*.sh; do
  [ -f "$f" ] || continue
  bash -n "$f"
done
python3 -m py_compile scripts/vendor-mattpocock.py tests/lib/fake-gitlab.py
if command -v jq >/dev/null 2>&1; then
  for jf in core/.claude/settings.json core/.agents/hooks.json.kit core/.codex/hooks.json.kit \
            core/.gemini/settings.json.kit modules/devops/renovate.json.tpl \
            modules/*/files/.agent/plugins/*/*.json; do
    [ -f "$jf" ] || continue
    jq empty "$jf"
  done
fi
printf '== syntax checks ok (%ss)\n' "$(( $(date +%s) - t0 ))"

TD="$(mktemp -d)"
p_reg="" p_smoke="" p_guard="" p_wf="" p_mcp="" p_gl="" p_int="" p_e2e=""
cleanup() { rm -rf "$TD"; }
abort() {
  for p in "$p_reg" "$p_smoke" "$p_guard" "$p_wf" "$p_mcp" "$p_gl" "$p_int" "$p_e2e"; do
    [ -n "$p" ] && kill "$p" 2>/dev/null || true
  done
  cleanup
  exit 130
}
trap cleanup EXIT
trap abort INT TERM

export KIT_TEST_JOBS="$jobs"
./tests/regressions.sh --jobs "$jobs" "$TD/reg" >"$TD/reg.log" 2>&1 & p_reg=$!
./tests/smoke.sh "$TD/smoke" >"$TD/smoke.log" 2>&1 & p_smoke=$!
./tests/regressions-guardrails.sh "$TD/guardrails" >"$TD/guardrails.log" 2>&1 & p_guard=$!
./tests/regressions-workflow.sh "$TD/workflow" >"$TD/workflow.log" 2>&1 & p_wf=$!
./tests/regressions-mcp.sh "$TD/mcp" >"$TD/mcp.log" 2>&1 & p_mcp=$!
./tests/regressions-gitlab.sh "$TD/gitlab" >"$TD/gitlab.log" 2>&1 & p_gl=$!
./tests/regressions-integration.sh "$TD/integration" >"$TD/integration.log" 2>&1 & p_int=$!
if [ $offline -eq 0 ]; then
  ./tests/e2e-workflow.sh "$TD/e2e" >"$TD/e2e.log" 2>&1 & p_e2e=$!
fi

rc=0
wait "$p_reg"   || { echo "FAIL: regressions.sh"; rc=1; }
wait "$p_smoke" || { echo "FAIL: smoke.sh"; rc=1; }
wait "$p_guard" || { echo "FAIL: regressions-guardrails.sh"; rc=1; }
wait "$p_wf"    || { echo "FAIL: regressions-workflow.sh"; rc=1; }
wait "$p_mcp"   || { echo "FAIL: regressions-mcp.sh"; rc=1; }
wait "$p_gl"    || { echo "FAIL: regressions-gitlab.sh"; rc=1; }
wait "$p_int"   || { echo "FAIL: regressions-integration.sh"; rc=1; }
if [ -n "$p_e2e" ]; then
  wait "$p_e2e" || { echo "FAIL: e2e-workflow.sh"; rc=1; }
fi

if [ $rc -ne 0 ]; then
  trap - EXIT
  printf '\n== matching FAIL lines ==\n'
  grep -nE '  FAIL |ERROR|^FAIL' \
    "$TD/reg.log" "$TD/smoke.log" "$TD/guardrails.log" "$TD/workflow.log" \
    "$TD/mcp.log" "$TD/gitlab.log" "$TD/integration.log" "$TD/e2e.log" 2>/dev/null || true
fi
printf '\n== regressions.sh summary ==\n'; tail -n 10 "$TD/reg.log"
printf '\n== smoke.sh summary ==\n'; tail -n 8 "$TD/smoke.log"
printf '\n== regressions-guardrails.sh summary ==\n'; tail -n 5 "$TD/guardrails.log"
printf '\n== regressions-workflow.sh summary ==\n'; tail -n 5 "$TD/workflow.log"
printf '\n== regressions-mcp.sh summary ==\n'; tail -n 5 "$TD/mcp.log"
printf '\n== regressions-gitlab.sh summary ==\n'; tail -n 5 "$TD/gitlab.log"
printf '\n== regressions-integration.sh summary ==\n'; tail -n 5 "$TD/integration.log"
if [ -n "$p_e2e" ]; then
  printf '\n== e2e-workflow.sh summary ==\n'; tail -n 10 "$TD/e2e.log"
fi
[ $rc -eq 0 ] || echo "Logs preserved in: $TD"
printf '\nAll suites completed in %ss (rc=%d)\n' "$(( $(date +%s) - t0 ))" "$rc"
exit "$rc"
