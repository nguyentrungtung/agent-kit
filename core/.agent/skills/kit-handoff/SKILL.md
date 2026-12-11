---
name: kit-handoff
description: End a session cleanly so the next session (fresh, small context) can continue — checkpoint work, write handoff notes, update STATE.md and the daily report. Use when a task is done, before /clear, when context is getting large, or when the user ends the session.
---
# kit-handoff

1. `.agent/scripts/kit-task checkpoint "handoff: <state>"` (if there are changes and the code compiles; otherwise note "WIP broken at …").
2. Task file → **Handoff notes** (replace, ≤ 15 lines): exact next step (file/function), what is done/not done,
   failing tests and why, decisions made, gotchas, open questions.
3. `.agent/memory/STATE.md` → overwrite (≤ 40 lines): updated date, active task + branch, next up (ordered), open questions for the human, watch-outs.
   Then run `.agent/scripts/kit-questions --state`: it writes what is waiting for a human into "Open questions for the human" —
   keep your own lines outside its markers. The scope is not the same for every kind: unanswered §2 questions and `ASSUMPTION:`
   lines **in task files** are collected from every open task on every branch, while `ASSUMPTION:` lines in `docs/` and `proposed`
   ADRs are read from **this checkout only**. An ADR proposed on another task branch is therefore not in the list — mention it
   yourself if this session knows about one.
4. New lessons → `.agent/memory/LESSONS.md` — every review BLOCKER/MAJOR, rework, and "Watch out" line of STATE.md that is a
   lasting lesson (STATE.md is overwritten each session; LESSONS.md is not). New decisions → kit-adr. Business rules the human
   decided this session → the module doc (`docs/modules/<module>.md`), not only the task file.
5. Run the **kit-daily** playbook, then `.agent/scripts/kit-daily --missing` so no day with commits is left without a report.
6. Commit memory/doc updates as part of the checkpoint (`kit-task checkpoint "handoff notes"`).
7. If the session hit repeated friction, record an enforceable rule in `.agent/rules/project/` and a 1-line lesson in `.agent/memory/LESSONS.md`.
8. Tell the human: "Safe to start a new session; it will resume from STATE.md + TASK-NNN." — and list what is waiting for them
   (the kit-questions output), so nothing they must decide stays buried in a file.
