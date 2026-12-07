#!/usr/bin/env bash
# agent-kit: layer gate for a Cargo workspace — the crate graph IS the architecture, this proves it.
# Copy to scripts/arch-layers.sh, edit RULES, then in .agent/project.yaml set:
#     cmd_arch: bash scripts/arch-layers.sh
# Needs cargo + jq. Only normal dependencies are checked; dev/build dependencies may point anywhere.
#
# One rule per line:   <crate glob> | <forbidden dependency glob> …
# Both sides are shell globs matched against the crate NAME and, for workspace members, against their
# directory relative to the workspace root — so `crates/modules/*` and `orders-domain` both work.
set -euo pipefail

# Defaults for the skeletons in .agent/stack/rust/skeletons/ (crate per module, thin apps/api binary).
RULES='
crates/shared-kernel  | apps/* crates/platform crates/modules/* sqlx sea-orm axum tower* reqwest
crates/platform       | apps/* crates/modules/*
crates/modules/*      | apps/*
'
# Layer-per-crate naming instead (orders-domain, orders-infrastructure, …)? Use these:
# *-domain         | *-api *-application *-infrastructure axum tower* sqlx sea-orm reqwest tokio
# *-application    | *-api *-infrastructure axum tower* sqlx sea-orm reqwest
# *-infrastructure | *-api *-application

command -v jq >/dev/null || { echo "arch: jq is required" >&2; exit 2; }

meta="$(cargo metadata --format-version 1 --no-deps)"
root="$(printf '%s' "$meta" | jq -r '.workspace_root')"
# name<TAB>relative directory, for every workspace member
paths="$(printf '%s' "$meta" | jq -r --arg root "$root/" \
  '.packages[] | [.name, ((.manifest_path | rtrimstr("/Cargo.toml")) | ltrimstr($root))] | @tsv')"
# crate<TAB>dependency, normal dependencies only
edges="$(printf '%s' "$meta" | jq -r \
  '.packages[] | .name as $p | .dependencies[] | select(.kind == null) | [$p, .name] | @tsv')"

dir_of() { printf '%s\n' "$paths" | awk -F'\t' -v n="$1" '$1 == n { print $2; exit }'; }
glob_hits() { # glob_hits <glob> <name> — matches the crate name or its workspace directory
  local g="$1" n="$2" d
  # shellcheck disable=SC2254  # the glob is meant to expand inside case
  case "$n" in $g) return 0 ;; esac
  d="$(dir_of "$n")"
  [ -n "$d" ] || return 1
  # shellcheck disable=SC2254
  case "$d" in $g) return 0 ;; esac
  return 1
}

# No pathname expansion from here on: the rule globs are match patterns, and a repo file named
# "tower-notes.md" must not turn the `tower*` rule into a no-op (the gate would then pass silently).
set -f

fail=0
while IFS= read -r rule; do
  rule="${rule%%#*}"
  [ -n "${rule// /}" ] || continue
  case "$rule" in *\|*) ;; *) echo "arch: rule without '|': $rule" >&2; exit 2 ;; esac
  crate_glob="$(printf '%s' "${rule%%|*}" | tr -d '[:space:]')"
  forbidden="${rule#*|}"
  while IFS=$'\t' read -r crate dep; do
    [ -n "${crate:-}" ] || continue
    glob_hits "$crate_glob" "$crate" || continue
    for g in $forbidden; do
      if glob_hits "$g" "$dep"; then
        printf 'arch: %s must not depend on %s (rule: %s | %s)\n' "$crate" "$dep" "$crate_glob" "$g" >&2
        fail=1
      fi
    done
  done <<< "$edges"
done <<< "$RULES"

[ $fail -eq 0 ] && echo "arch: crate layering ok"
exit $fail
