# Sourced by kit-doctor (ok, bad, meh, cfg in scope)
if command -v docker >/dev/null 2>&1; then ok "docker available"; else meh "docker not installed — kit-run up/down and dockerised ops lint unavailable"; fi
for t in hadolint actionlint shellcheck; do command -v "$t" >/dev/null 2>&1 || meh "$t not installed — kit-ops-lint will use its Docker image"; done
if [ -x .agent/scripts/kit-compose ] && [ -n "$(cfg compose_base "")" ]; then
  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    .agent/scripts/kit-compose --env dev config -q >/dev/null 2>&1 && ok "compose profile 'dev' valid ($(cfg compose_base ""))" || meh "compose profile 'dev' did not validate (kit-compose --env dev config)"
  fi
elif [ -f compose.yaml ]; then
  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    docker compose config -q >/dev/null 2>&1 && ok "compose.yaml valid" || meh "compose.yaml did not validate (docker compose config)"
  fi
fi
return 0
