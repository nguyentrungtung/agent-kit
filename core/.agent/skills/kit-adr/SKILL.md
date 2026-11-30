---
name: kit-adr
description: Record an architecture/technical decision as an ADR in docs/adr and index it in .agent/memory/DECISIONS.md. Use whenever choosing a library, pattern, schema, protocol, or accepting a trade-off. The agent proposes; only the human accepts or rejects.
---
# kit-adr

1. Create the file: `.agent/scripts/kit-new adr "<title>" [--task TASK-NNN]` (numbers it, fills the template, indexes it in DECISIONS.md).
2. Fill: context (forces, constraints), ≥ 2 options with pros/cons, decision, consequences, **how it is enforced**
   (architecture test, lint rule, CI check — prefer enforceable over prose).
3. Leave it `status: proposed` and **ask the human** to decide: one short message with the options and your recommendation.
   The human runs `.agent/scripts/kit-adr accept <NNNN>` (or `reject`, optionally `--note "<why>"`). That writes `decided_by:` /
   `decided:`, updates the row in DECISIONS.md and logs the decision. Never set `accepted` / `rejected` yourself — the hooks ask the
   human, and `kit-task verify` fails an ADR the task accepted without `decided_by:`.
4. If it supersedes an older ADR, set the old one's status to `superseded by ADR-NNNN` (after the new one is accepted).
5. Link the ADR from the task file and, if structural, from `ARCHITECTURE.md`.
6. Proposed ADRs show up in `.agent/scripts/kit-questions` until the human decides; `kit-adr list` shows every ADR and who decided.
