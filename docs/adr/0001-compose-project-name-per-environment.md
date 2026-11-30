---
id: ADR-0001
title: One Docker Compose project per environment, named from the kit project name
status: accepted            # proposed | accepted | superseded by ADR-XXXX | rejected — only a human decides: kit-adr accept|reject
decided_by:  tungnt               # written by kit-adr accept|reject (the human who decided)
decided: 2026-11-30
date: 2026-11-30
task:
---
# ADR-0001: One Docker Compose project per environment, named from the kit project name

## Context
`kit-compose` merges a shared base with a per-environment overlay (`--env dev|staging|prod`), the way
`application-{profile}.yml` works in Spring. Until now every environment resolved to the **same** Compose
project: the generated base sets one top-level `name:` (the project slug, frozen at `kit init` time), no
overlay or env template overrides it, and the wrapper passed no `-p`.

Two consequences follow from Compose's own model, where the project name is the identity of a stack:

- `kit-compose --env staging up` while the dev stack runs **reconciles the dev containers** — same project,
  same service names, so Compose stops and recreates them.
- Named volumes declared in the shared base belong to the project, so staging and prod **read and write dev
  data**. For a `prod` overlay pointed at real endpoints this is a data-safety problem, not only a nuisance.

A second, smaller defect: the name is baked into `compose.yaml` at init time, so renaming the project in
`.agent/project.yaml` does not rename its stack.

Constraints that shaped the options:

- Projects adopted from an existing repo bring their own compose files, sometimes with their own `name:`.
- `kit upgrade` keeps files the user edited, so a fix that requires editing their compose files reaches only
  part of the installed base.
- Changing a project name leaves the previous containers running under the previous name; Docker does not
  migrate them. Any scheme has to make that visible rather than silent.

## Options considered
| Option | Pros | Cons | Cost / effort |
|---|---|---|---|
| **A. `-p <project>` computed by the wrapper** (chosen) | Works for every layout, including an env with no overlay and a repo with its own `name:` (`-p` has the highest precedence); reads `name:` on each run, so a rename follows; installed projects get it from `kit upgrade` with **no file edits** | A hand-typed `docker compose` without `-p` still uses the file's `name:`; needs a rename warning | S |
| B. `name:` written into each generated overlay | Declarative and visible in the files; plain `docker compose -f base -f overlay` is also correct | Breaks exactly where it matters: an env **without** an overlay falls back to the base name and keeps colliding; the name is frozen in the file, so a rename does not follow; needs edits to files `kit upgrade` will not touch | M |
| C. Interpolation in the base, `name: <slug>-${KIT_ENV}` | One place, declarative | A hand-typed `docker compose` with no `KIT_ENV` silently gets the wrong or an empty suffix; still frozen against a rename | S |
| D. Leave it, document the collision | No migration | The data-safety problem stays; the kit ships the staging/prod overlays that trigger it | — |

## Decision
`kit-compose` computes the Compose project name on every run and passes it as `-p`: `compose_project` from
`.agent/project.yaml` when set, otherwise the slug of `name:`. **`dev` keeps the bare name; every other
environment is suffixed** (`<project>-staging`, `<project>-prod`).

`dev` is deliberately not suffixed, for two reasons. No dev stack has to be torn down when a project
upgrades — the name people already have keeps working. And a hand-typed `docker compose` in the project root
resolves to that **same project name**, because it reads the base's `name:`, so it cannot create a second
stack competing with the one `kit-compose --env dev` manages.

That second point is about the project **name** only, not about `docker compose` being a supported way to run
dev: `build:`, the host `ports:` and the source mounts live in the dev overlay, which plain `docker compose`
does not merge (it merges only `compose.override.yaml`, which the kit generates for adopted repos, not for new
ones). `kit-run up` / `kit-compose --env dev` stays the way to run dev. Generating the dev overlay as
`compose.override.yaml` would make the hand-typed command work too; that is a change to the generated layout
and is left as a follow-up.

The asymmetry buys a zero-migration path for the only environment people already have running, while
isolating the two that caused the defect.

## Consequences
- Positive: staging and prod get their own containers and named volumes; a project rename renames the stack;
  adopted repos are covered without touching their compose files.
- Negative: the naming is asymmetric (`dev` has no suffix), and a renamed project leaves the old stack
  behind. `kit-compose` therefore records the name it used per environment in
  `.agent/local/compose-project.<env>` and prints the exact `docker compose -p <old> down` on a change;
  `kit-doctor` reports the same drift.
- Migration for existing projects: **none for dev**. A project that already ran `--env staging|prod` against
  the shared project should stop that stack once (`docker compose -p <project> down`) before using the new
  names, or it keeps two stacks.
- `kit-compose project` prints the effective name, so humans and scripts can check which stack they are about
  to touch.

## Enforcement
`tests/regressions.sh` asserts: dev resolves to the bare slug, staging/prod to the suffixed names, `-p`
precedes the `-f` flags in `kit-compose files`, the name follows a rename of `name:` in
`.agent/project.yaml`, and `compose_project` pins it when set. Review covers the rest; nothing here is
checkable by a linter.
