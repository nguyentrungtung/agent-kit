---
name: kit-kb
description: Cross-project knowledge base in the developer's Obsidian vault (outside the repo) — recall what other projects learned before solving a problem, distill the nightly harvest of lessons/ADRs into reusable notes, promote one lesson, review stale notes, turn repeated lessons into kit rules. Use when asked to learn / distill / "promote to the vault" / "/kit-kb", at task start for prior knowledge, or at handoff when a lesson would help other projects.
---
# kit-kb

Two layers, never mixed:
- **The project** keeps its own truth: `.agent/memory/` (STATE, LESSONS, DECISIONS), `docs/adr/`, `docs/`. It is committed and shared with the team.
- **The vault** (`kit-kb vault`) keeps only knowledge that holds **beyond one project**: lessons, patterns, runbooks, harness tips.
  It is personal, per machine. Never copy specs, analyses or client documents into it.

Hard rules: write to the vault **only with the human's OK for that note**. Never bypass a `promote` refusal (secret or
redact-list term): rewrite the note in generic terms. The obsidian app need not run — everything is plain Markdown.

## 1. Recall (any time, read-only)
`.agent/scripts/kit-kb search <tags or words>` lists the best matching notes (`kit-task start` and `kit-context --topic` do
this for the task's tags). Read a note before relying on it. It comes from another project: check versions, APIs and context
still match, and name the note you used in the task's §3 / the PR.

## 2. Distill — turn the harvest into knowledge ("learn")
The nightly `kit-kb harvest` (a plain script, no LLM) appends new `LESSONS.md` lines and newly accepted ADRs of every
registered repo to `<vault>/00-inbox/harvest-<date>.md`, one `- [ ]` item each, with its source `repo@sha:path:Lline`.
1. `kit-kb status` → how many items wait. Open the harvest files with unticked items (oldest first).
2. Read each item; for an ADR or a terse lesson open its source in that repo for the cause. Withheld items: read the repo line,
   keep the secret out. A source shown as `‹redacted›-…` is a repo named after a client: `kit-kb status` lists the repo paths.
   An ADR is harvested once, when it is first seen accepted (by file name): a later edit to it is not harvested again.
3. Group items that describe the **same failure mode or the same decision**, across repos.
4. Keep a group only if it is **reusable**: it names a technology and a failure mode (or a design choice with its trade-off),
   and would change what someone does in another project. Otherwise tick its items `- [x] … — not reusable`.
5. For each kept group: `kit-kb search <tags>` — an existing note? Revise it (`--update`); else draft a new one.
6. Draft in the vault's language (match its existing notes), generic: no client / agency / system names, hosts, IPs, real data.
   Shape:
   ```
   ## Problem      — the symptom someone would search for
   ## Cause
   ## What to do   — the fix, or the rule to follow instead
   ## Evidence     — versions, the sources (repo@sha:path), how it was confirmed
   ## Applies when / does not apply when
   ```
   `type`: `lesson` (a trap and its fix) · `pattern` (a reusable design) · `runbook` (steps to operate / recover) · `harness`
   (how agents / this kit should work). Tags: technology + failure mode (`dbt`, `incremental`, `idempotency`), never a client.
7. Show the human ALL drafts in one round (title · type · tags · body). Promote only what they accept, as they edited it:
   `kit-kb promote --type <t> --title "<title>" --tags a,b --source <repo@sha:path> [--source …] [--confidence high|medium|low] [--update] --body-file <draft.md>`
   (`--update` keeps `created`, merges tags and sources, replaces the body.)
8. Tick the processed items `- [x] … → [[<note file name>]]` in the harvest file.
9. `kit-kb lint` must pass.

## 3. Promote one lesson now (handoff, end of task)
When a lesson of this task would help other projects: say so, draft it as in §2.6, ask, then `kit-kb promote`. A lesson
that only concerns this project stays in `.agent/memory/LESSONS.md`.

## 4. Upgrade the knowledge (weekly / monthly, on request)
- `kit-kb stale [--days 180]` → for each note ask the human whether it still holds; then `kit-kb verify <note>`, revise it, or
  mark it superseded in its body and link the replacement.
- A lesson whose sources span **3 or more projects** is a rule candidate: propose a rule (`.agent/rules/…` or a stack rule,
  enforced by a tool where possible) as a change to **agent-kit** itself — reviewed like any other PR, never edited in place
  in a project. Link the vault note from the PR.

## 5. Set up (once per machine — the human runs these)
```
.agent/scripts/kit-kb init <vault-dir>          # creates 00-inbox/ and 20-knowledge/{lessons-learned,patterns,runbooks,harness}/
.agent/scripts/kit-kb register [--from-now]     # in every project to harvest (--from-now: skip what it already has)
$EDITOR ~/.config/agent-kit/kb-redact           # client / agency names, hosts: masked in the inbox, refused by promote
.agent/scripts/kit-kb schedule install --at 02:30   # macOS launchd (catches up after sleep); prints a crontab line elsewhere
```
Repos or vault under `~/Desktop`, `~/Documents` or iCloud: the scheduled job needs Full Disk Access for `/bin/bash`
(System Settings › Privacy & Security), or it cannot read them — `kit-kb status` and the harvest log show `cannot read`.
After a kit upgrade, run `kit-kb schedule install` again (`kit doctor` says so).
