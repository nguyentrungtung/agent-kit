# Code intelligence (CodeGraph)

This repo is indexed by CodeGraph (`.codegraph/`, git-ignored; profile `core`, read-only). Use it BEFORE grep/find or opening files:
- MCP `codegraph_explore "<symbols or question>"` — verbatim source of relevant symbols + call paths + blast radius in one call (default 1-tool MCP surface keeps schema tokens minimal).
- CLI equivalents: `codegraph explore "<q>"`, `codegraph callers <symbol>`, `codegraph impact <symbol>`, `codegraph affected <files…>`.
- **Public API / shared contracts:** Before changing a public facade, exported module interface, or shared helper, run `codegraph impact <symbol>` and note affected callers/tests in the task's Progress log.
- **Fast test loop (`cmd_test_fast`):** Run `codegraph affected <changed-files…>` to narrow tests for fast inner-loop feedback (e.g. wire into `cmd_test_fast` or run before full `kit-run testcov`).
- **Parallel worktrees (`kit-task start --worktree`):** `.codegraph/` is git-ignored and is NOT automatically present in a fresh worktree. Pass `projectPath` to `codegraph_explore` (targeting the worktree after running `codegraph init` / `codegraph sync` there, or the main repo for read-only reference) and run `codegraph sync` whenever results look stale.
- **Compiler & LSP complement:** CodeGraph is AST-based (best-effort cross-file resolution) and does not replace live type/compiler diagnostics (`kit-run typecheck`, Claude native LSP plugins `typescript-lsp`/`jdtls-lsp`, or `serena --context ide --mode planning`).
