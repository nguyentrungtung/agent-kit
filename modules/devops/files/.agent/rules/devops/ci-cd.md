# CI/CD & releases

| Rule | Enforced by |
|---|---|
| Pipeline order: guard (inline guardrail-integrity, secrets, branch, commits, migrations) → quality → security → build → scan images → deploy staging → smoke → approval → prod | workflow review |
| Required status checks + branch/tag protection on main/develop & `v*` tags; no direct pushes (GitHub: branch protection/rulesets; GitLab Free: Protected branches/tags + "Pipelines must succeed" + "All discussions must be resolved") | GitHub / GitLab settings, hooks |
| Pinned versions (action SHA/tag or container image tag); least-privilege `permissions:` / Deploy Tokens (`read_registry`); no `pull_request_target` with untrusted checkout; no archived Kaniko (use `docker buildx`, `moby/buildkit:rootless`, or `buildah`) | actionlint / `kit-ops-lint`, review |
| Never interpolate untrusted input (`github.event.*`, `head_ref`, `CI_MERGE_REQUEST_TITLE`, titles) into shell scripts — pass through `env:` / `variables:` | actionlint, review |
| Builds are reproducible: lockfiles committed, same artefact promoted across environments (build once, deploy many); tests run with `TZ=UTC` | review |
| Versioning: semver tags (`vX.Y.Z`); CHANGELOG from Conventional Commits | commit-msg hook, release checklist |
| Every deploy is reversible: previous artefact kept, DB migrations backward compatible & monotonically ordered, documented rollback (`workflow_dispatch` / GitLab `web` pipeline `DEPLOY_ENV` + `IMAGE_TAG`) | release checklist, `kit-ci` |
| Production deploy needs human approval (GitHub: environment required reviewers; GitLab Free: Protected Tag `v*` Maintainer-only + Protected/Masked/Env-scoped Project CI/CD Variables + `when: manual`) | GitHub environments / GitLab Protected Tags & manual gate |
