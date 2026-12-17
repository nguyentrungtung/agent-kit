# Sourced by kit-doctor (ok, bad, meh, cfg in scope)
if command -v playwright-cli >/dev/null 2>&1; then
  ok "playwright-cli available (primary low-token browser QA)"
else
  meh "playwright-cli not installed — npm install -g @playwright/cli@latest (recommended over heavy Playwright MCP)"
fi
if [ -n "$(cfg cmd_e2e)" ]; then
  ok "cmd_e2e configured in .agent/project.yaml"
else
  meh "cmd_e2e empty in .agent/project.yaml — set cmd_e2e to run Playwright/axe checks via kit-run e2e"
fi
return 0
