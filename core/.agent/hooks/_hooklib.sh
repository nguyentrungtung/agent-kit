#!/usr/bin/env bash
# Helpers for Claude Code hooks (PreToolUse etc.). Reads hook JSON from stdin once.
# Exit 2 + stderr  => tool call blocked, reason shown to the agent.
# JSON "ask"       => user must confirm in the UI.
HOOK_INPUT="$(cat)"

# json_get <dotted.path>  — jq if available, else perl JSON::PP (core module on macOS/Linux)
json_get() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$HOOK_INPUT" | jq -r ".$1 // empty" 2>/dev/null
  else
    printf '%s' "$HOOK_INPUT" | P="$1" perl -MJSON::PP -e '
      local $/; my $raw = <STDIN> // "";
      my $d = eval { JSON::PP->new->decode($raw) } or exit 0;
      for my $k (split /\./, $ENV{P}) { $d = (ref $d eq "HASH") ? $d->{$k} : undef; last unless defined $d }
      print $d if defined $d && !ref $d;'
  fi
}

# re <perl-regex> <text> — portable regex test (BSD grep lacks -P); passes text via stdin to avoid Linux MAX_ARG_STRLEN
re() { printf '%s' "$2" | P="$1" perl -e 'local $/; my $t = <STDIN> // ""; exit(($t =~ /$ENV{P}/) ? 0 : 1)'; }

# audit trail (.agent/local/audit.jsonl, read with .agent/scripts/kit-audit) — a missing library never breaks a hook
_hook_lib_audit="$(dirname "${BASH_SOURCE[0]}")/../scripts/lib-audit.sh"
if [ -f "$_hook_lib_audit" ]; then source "$_hook_lib_audit"; else audit_event() { :; }; fi
hook_audit() { # hook_audit <blocked|asked> <reason> — what the agent tried (tool + command / path) and why it was stopped
  local tool target
  tool="$(json_get tool_name)"; target="$(json_get tool_input.command)"
  [ -n "$target" ] || target="$(json_get tool_input.file_path)"
  [ -n "$target" ] || target="$(json_get tool_input.notebook_path)"
  [ -n "$target" ] || target="$(json_get tool_input.path)"
  audit_event "$1" actor=agent hook="$(basename "$0" .sh)" tool="$tool" target="$target" reason="$2" || true
}

deny() {
  printf 'BLOCKED by agent-kit guardrail: %s\n' "$1" >&2
  [ -n "${2:-}" ] && printf 'Do this instead: %s\n' "$2" >&2
  hook_audit blocked "$1"
  exit 2
}

ask() {
  local reason="$1"
  hook_audit asked "$reason"
  if command -v jq >/dev/null 2>&1; then
    jq -cn --arg r "agent-kit: $reason" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:$r}}'
  else
    printf 'agent-kit: %s' "$reason" | perl -MJSON::PP -e 'local $/; my $r = <STDIN> // ""; print JSON::PP->new->encode({hookSpecificOutput=>{hookEventName=>"PreToolUse",permissionDecision=>"ask",permissionDecisionReason=>$r}})'
  fi
  exit 0
}

PROJECT_DIR="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
cfg_hook() { sed -n "s/^$1:[[:space:]]*//p" "$PROJECT_DIR/.agent/project.yaml" 2>/dev/null | head -n1 | sed -E 's/(^|[[:space:]]+)#([[:space:]].*)?$//; s/[[:space:]]+$//'; }   # "# comment" only: a # inside a command stays
PROTECTED_RE="$(cfg_hook protected_regex)"
PROTECTED_RE="${PROTECTED_RE:-^(main|master|develop|release/.*|hotfix/.*)$}"
_stg="$(cfg_hook staging_branch)"; [ -z "$_stg" ] || PROTECTED_RE="(${PROTECTED_RE})|^${_stg}\$"   # same list as the git hooks (lib.sh)
