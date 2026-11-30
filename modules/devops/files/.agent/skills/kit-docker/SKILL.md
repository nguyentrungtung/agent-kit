---
name: kit-docker
description: Build and maintain the local runtime — multi-stage, non-root Dockerfiles per component and a compose.yaml assembled from the service catalog (.agent/docker/catalog — postgres, mysql, redis, rabbitmq, kafka, minio, mailpit, keycloak, observability), wired with healthchecks and env vars documented in .env.example. Use when the project needs docker compose, a dev environment, a new backing service, or after kit-sa decides the containers.
---
# kit-docker — runtime with Docker Compose profiles (`base` + `dev` / `staging` / `prod`)

Works like Spring `application-{profile}.yml`: one clean base (`compose.yaml` or multi-layer `compose_base`), merged with per-environment overlays via `.agent/scripts/kit-compose --env <dev|staging|prod> <cmd>`.

## Rules for profile layering (avoid editing shared base for prod vs dev)
- **Base (`compose.yaml` or `compose_base` layers):** ONLY invariants shared by all environments (`image`, internal `networks`, named `volumes`, `healthcheck`, `depends_on`, `${VAR}` env refs). **Never** hardcode host `ports:`, dev source bind-mounts, or dev mock containers in base (Compose appends arrays rather than replacing them).
- **Dev overlay (`compose/compose.dev.yaml`):** `build:` context, source bind-mounts, `127.0.0.1:` host ports, dev mock services, `compose/.env.dev.example`. The overlay is already dev-only, so a mock an app `depends_on` stays **unprofiled** — `kit-compose` selects overlays but passes no `--profile`, and Compose refuses to start a service that depends on a disabled one. Use `profiles:` only for genuinely optional services, and document the command that activates them (`COMPOSE_PROFILES=<name> .agent/scripts/kit-compose --env dev up`).
- **Staging / Prod overlays (`compose/compose.{staging,prod}.yaml`):** pinned registry `image:tag`, `restart: unless-stopped`, `deploy.resources.limits`, `security_opt: [no-new-privileges:true]`, log rotation, external/managed endpoint vars in `compose/.env.{staging,prod}.example` — **never** expose DB ports publicly.
- **Data Engineering multi-base repos:** list all shared layer files in `.agent/project.yaml` (`compose_dir`, `compose_base`), map local overrides (e.g. `local-serving.override.yml`) to `compose_override_dev`, and separate `staging`/`prod` differences into dedicated overlays without breaking existing runtime scripts.

## Steps
1. Read `docs/architecture/SOLUTION.md` (containers) and `.agent/project.yaml` (`components`, `compose_*`). Run `.agent/scripts/kit-compose profiles` to inspect active bases and overlays.
2. **Dockerfile per component**: multi-stage, pinned base image tags, dependency layer before source copy, cache mounts, prod deps only in runtime stage, **non-root user**, `EXPOSE` the app port, no secrets in `ARG`/`ENV`/layers. Keep `.dockerignore` tight.
3. **Backing services**: copy the invariant block from `.agent/docker/catalog/<service>.yml` (without `ports:`) into base `services:`, volumes into `volumes:`, and place host `ports:` in `compose/compose.dev.yaml` only.
4. **Configuration & env parity**: add every new variable to ALL `.env.<env>.example` templates (`dev`, `staging`, `prod` — empty values for secrets). Compose uses `${VAR:-local-default}` only for non-sensitive defaults. Never read or write real `.env` / `.env.<env>` files.
5. **Validate every profile**:
   ```bash
   .agent/scripts/kit-ops-lint   # validates dev/staging/prod config + .env.*.example key parity
   .agent/scripts/kit-run up     # dev only → check healthy → smoke test → kit-run down
   ```
   Agents must never mutate `staging` or `prod` without human approval (blocked/asked by guard hook).
6. **Brownfield single-file split (existing repos):** keep existing `compose*.yml` as `compose_base`, extract dev-only `ports:`/`build:`/`volumes:` into `compose/compose.dev.yaml` and prod limits/endpoints into `compose/compose.prod.yaml`, then verify all profiles pass `kit-compose --env <p> config -q`.
7. **Document** in `README.md`: `kit-run up` (`dev`), service URL/port table, how to switch `--env` on servers, and human-only volume resets.

## Rules
- Pin versions (`postgres:16-alpine`); never `latest` for stateful services. Expose only ports a developer needs.
- One process per container; logs to stdout/stderr; graceful shutdown on SIGTERM.
- Destroying volumes, pruning Docker or pushing images needs human approval (the guard hook asks).
