# Proposal

## Source
<!-- Business analysis this change serves (docs/ba/): UC-.., US-.., BR-.. and the PROJECT.md goal (G..). Ask if missing. -->
- Goal:
- Use cases / stories:
- Business rules:

## Clarifications
<!-- Resolve ambiguity BEFORE specs: actors/permissions, data/validation, edge & error cases, volumes/NFR numbers, integrations, out of scope.
     Ask the human one round; open another when they ask or an answer opens a new unknown (.agent/rules/core/questions.md). A blocking question without an answer = stop. Non-blocking guesses are written as ASSUMPTION:. -->
| # | Question | Answer | Who / date |
|---|---|---|---|
| 1 | | | |

## Why

<!-- Explain the motivation for this change. What problem does this solve? Why now? -->

## What Changes

<!-- Describe what will change. Be specific about new capabilities, modifications, or removals. -->

## Capabilities

### New Capabilities
<!-- Capabilities being introduced. Name each capability for a cohesive system
     behavior that can own related requirements as the system evolves. Do not name
     implementation tasks or proposal sections. Avoid broad catch-all names. Use
     kebab-case for path segments you introduce (e.g., user-auth or identity/user-auth)
     that follow the project's existing spec organization. Each creates
     specs/<capability-path>/spec.md. -->
- `<capability-path>`: <brief description of what this capability covers>

### Modified Capabilities
<!-- Existing capabilities whose REQUIREMENTS are changing (not just implementation).
     Only list here if spec-level behavior changes. Each needs a delta spec file.
     Use the exact existing path under openspec/specs/. Leave empty if no requirement
     changes. A change with no capabilities at all (pure refactor, tooling, docs)
     must set `skip_specs: true` in its .openspec.yaml - openspec validate rejects
     a zero-delta change without that marker. Do not invent a requirement just to
     satisfy validation. -->
- `<existing-capability-path>`: <what requirement is changing>

## Impact

<!-- Affected code, APIs, dependencies, systems -->

## Out of scope

-

## Kit tasks
<!-- TASK-NNN ids implementing this change, one per tasks.md group (kit-task new "<title>" --change <change-name>) -->
-
