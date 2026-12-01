# Asking the human (question rounds)

Every playbook that interviews a human follows this: `kit-inception`, plus `kit-ba`, `kit-sa`, `kit-data`, `kit-analysis`, `kit-catalog`, `kit-devops` and `kit-appsec` when their plugin is installed.
The playbook owns **what** to ask — the dimensions in its own table; this file owns **how**, so one round never
silently becomes the only round.

## One round
- Read first. Cross out everything the code, the docs or an earlier round already answers — never ask what you can read.
- Ask **`questions_per_round` questions** (`.agent/project.yaml`, default 6) in ONE message, then **stop and wait**.
  A playbook may ask fewer when there is less to clarify; it never asks more in a single round.
- Each question: **numbered, closed** (options a/b/c or a number), with **your recommended answer** and a ≤ 1-line why,
  so the human can reply `1a 2 ok 3c`. Open questions only for goals.
- Highest risk of building the wrong thing first.

## More rounds — the default, not the exception
One round rarely settles a non-trivial feature. Open the next round when **any** of these holds:

1. The human asks: *"hỏi tiếp"*, *"add more"*, *"thêm N câu"*, or answers and then asks what else you need.
2. Their answers opened new unknowns (an exception, a state, a rule, a limit you did not know existed).
3. A dimension in the playbook's table is still untouched and matters for what you are about to write.

A new round:
- **Continues the numbering** (round 1 = 1…6, round 2 = 7…12). A number is never reused, so an answer given later
  still points at the right question.
- Records its round number in the `Round` / `Vòng` column of an **interview document** (`BRIEF.md`, `SOLUTION.md` §0,
  an OpenSpec proposal). A **task file's §2 table must not gain one** — `kit-task verify` and `kit-questions` read its
  `#`, `Question` and `Answer` columns **by position**, so a new column in front of them breaks both; there the
  continuous numbering is the round marker.
- **Never repeats an answered question.** Re-read the table first; a question already answered, or already marked
  `ASSUMPTION:`/`CONFIRMED:`, is closed. Asking it again wastes the human's time and is treated as a defect.
- Rounds have no limit. Stop when you can write the document without guessing, not when you hit a number.

## Where the answers live (this is the memory) — a row applies when that plugin is installed
Each playbook writes its Q&A into the *Clarifications* table of the document it owns. Write the question down
**when you ask it**, not when it is answered: a question that only exists in the chat is lost the moment the
session ends.

| Playbook | Table |
|---|---|
| `kit-inception`, and any task | the task file's `## 2. Clarifications` |
| `kit-ba` | `docs/ba/BRIEF.md` |
| `kit-sa` | `docs/architecture/SOLUTION.md` §0 |
| `kit-data` | `docs/data/DATA-ARCHITECTURE.md` |
| `kit-analysis` | the task's `## 2. Clarifications` — an analysis report is never archived, so rows left there would be listed for ever |
| `kit-catalog` | `docs/data/catalog/README.md` |
| `kit-devops` | `docs/platform/PLATFORM.md` |
| `kit-appsec` | `docs/security/THREAT-MODEL.md` |
| an OpenSpec change | its `proposal.md` › Clarifications |

`.agent/scripts/kit-questions` reads those tables — under `docs/` and `openspec/changes/`, archives excluded — and lists
every row that has a question and no answer yet, so a new session sees what is still owed instead of starting the
interview again. The same list appears at session start (`kit-context`) and in `STATE.md` (`kit-questions --state`).
A table it can read starts every row with `|` and names its columns in the **header row**: one that is `Question` /
`Câu hỏi` and one that is `Answer` / `Trả lời` (case does not matter; a longer name like `Answered by` or
`Questions answered` is a different column and is not used). Keep the respondent in its own column (`Who / date`,
`Người trả lời / Ngày`). Append the next round's rows to the same table — a blank line between them is fine.

## No human available
Write each unknown as `ASSUMPTION: <your recommended answer>` in the same row and keep going; the document stays a
draft. Only a human rewrites it as `CONFIRMED: <answer> (who, date)` — `kit-trace assumptions` lists them and
`kit-task verify` / `finish` block on the ones still open. See `.agent/rules/core/workflow.md` §2.
