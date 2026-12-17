#!/usr/bin/env bash
# Workflow Track 2 regression tests (offline):
#   1. UTF-8 Vietnamese kit-questions (no byte-slice sed crash, valid JSON)
#   2. 1-pass Perl metadata perf (kit-board / kit-questions / kit-context --brief on 85 tasks)
#   3. kit-board --html generic/GitLab host issue links (/-/issues/<n>)
#   4. kit-context task line cap + Handoff preservation + obsidian inbox >= 10 reminder
#   5. branch_exempt_regex GitLab UI revert + unified branch_merged/is_merged (squash) + single-parent cmd_revert
#   6. kit-task start --worktree start_info (kit-kb) + LESSONS.md topic recall
#   7. kit-task sync-base (Flyway migration ordering + openapi apigen)
#   8. kit-task cleanup (Docker working_dir warning + .claude/settings.local.json pruning)
#   9. code_fingerprint feature-diff invariance across clean back-merges + CI verification (KIT_BASE_REF)
#  10. independent review enforcement + sharded lens on large diffs
#  11. hardened unresolved_test_refs (comments, @Disabled, it.skip/test.skip) + template 5 gates + max_manual_test_pct + size_files_m + TEST_RE
#  12. semantic Docs impact checks (migrations, openapi/Controller, auth/security/RLS)
#  13. kit-task finish (finish_checks, no docs/daily auto-commit, lib-forge.sh hook)
#  14. kit-run --component & TZ=UTC (and custom test_tz)
#  15. kit-trace (Flyway CREATE TABLE drift, cited paths in §3 Touches / docs/modules, RTM.md drift)
#  16. kit-adr supersede
#  17. core/gitattributes.kit (no docs/daily merge=union)
#  18. kit-diagrams (-u uid:gid for plantuml, native preference, DinD warning)
#  19. kit-kb (GitLab token redaction with zero-entropy fixture, origin/develop harvest + ADR content hash + Decision extract, Vietnamese diacritics + stack aliases, inbox >= 10 warning)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KIT="$ROOT/kit"
WORK="${1:-$(mktemp -d)}"
mkdir -p "$WORK"; WORK="$(cd "$WORK" && pwd -P)"
export GIT_AUTHOR_NAME=kit GIT_AUTHOR_EMAIL=kit@example.invalid
export GIT_COMMITTER_NAME=kit GIT_COMMITTER_EMAIL=kit@example.invalid
export KIT_HARNESS_DETECT=repo

fail=0; pass=0
check() {
  if eval "$2"; then
    printf '  ok   %s\n' "$1"
    pass=$((pass + 1))
  else
    printf '  FAIL %s\n' "$1"
    fail=$((fail + 1))
  fi
}

fresh() { rm -rf "$1"; mkdir -p "$1"; }
fill_project() { perl -0pi -e 's/(<!--.*?-->)|\bTODO\b/defined $1 ? $1 : "x"/gse' "$1/.agent/context/PROJECT.md"; }
commit_all() { (cd "$1" && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: commit" --no-verify 2>/dev/null) || true; }

wf_project() { # wf_project <dir> [extra kit init args...] — cached base init per arg signature for fast isolated repos
  local d="$1"; shift
  local key; key="$(printf '%s' "$*" | tr -cs 'A-Za-z0-9' '_')"
  local cache="$WORK/.cache-tpl-${key:-default}"
  if [ ! -d "$cache" ]; then
    fresh "$cache"
    (cd "$cache" && git init -q -b main && printf '{"name":"x","version":"1.0.0"}\n' > package.json \
      && git add -A && git -c core.hooksPath=/dev/null commit -qm "chore: init" --no-verify)
    "$KIT" init "$cache" --stack node --modules none --harness claude --yes --no-deps --no-setup --no-tools "$@" >"$cache.log" 2>&1
    fill_project "$cache"
    perl -pi -e 's/^develop_branch:.*/develop_branch: develop/; s/^(cmd_(?:lint|test|test_fast|format_check|typecheck|build|arch|audit|dup|coverage|specs)):.*/$1:/; s/^stop_checks:.*/stop_checks: none/' "$cache/.agent/project.yaml"
    commit_all "$cache"
    (cd "$cache" && git branch develop && git checkout -q develop)
  fi
  rm -rf "$d"
  cp -a "$cache" "$d"
}

wf_fill() { # wf_fill <task file> [S]
  perl -0pi -e 's/(## 1\. Understand\n(?:<!--.*?-->\n)?)/$1Source: request (PO, 2026-12-17). Measured: verified.\n/s;
    s/^- \[ \] (Actor|Data|Edge|Errors|Numbers|State|Integrations|Scope)(.*)$/- [x] $1$2 — known/mg;
    s/(### Approach\n(?:<!--.*?-->\n)?)/$1Implement feature cleanly.\n/s;
    s/- \[ \] AC1 — Given … When … Then …/- [x] AC1 — Given valid input When called Then returns 200/' "$1"
  [ "${2:-}" = S ] || perl -0pi -e 's/(### (?:Alternatives considered|Touches|Risks|Slices)\n(?:<!--.*?-->\n)?)/$1filled\n/sg' "$1"
  perl -0pi -e 's/(## 7\. Result\n(?:<!--.*?-->\n)?)/$1Implemented and verified.\n/s' "$1"
}

wf_fill_docs_na() { # wf_fill_docs_na <task file> [module-doc-path]
  local f="$1" mdoc="${2:-n/a — internal}"
  MDOC="$mdoc" perl -0pi -e '
    my $m = $ENV{MDOC};
    s/^\| Module doc (.*?)\| \|$/| Module doc $1| $m |/m;
    s/^\| Data model (.*?)\| \|$/| Data model $1| n\/a — no schema change |/m;
    s/^\| API contract \| \|$/| API contract | n\/a — no API change |/m;
    s/^\| Security (.*?)\| \|$/| Security $1| n\/a — no security change |/m;
    s/^\| Glossary (.*?)\| \|$/| Glossary $1| n\/a — no new term |/m;
    s/^\| Architecture (.*?)\| \|$/| Architecture $1| n\/a — no boundary change |/m;
    s/^\| Lessons (.*?)\| \|$/| Lessons $1| n\/a — no major finding |/m;
    s/^\| ADR \| \|$/| ADR | n\/a — no architecture choice |/m;
  ' "$f"
}

# ==============================================================================
printf '\n== 1. UTF-8 Vietnamese kit-questions (no byte-slice crash)\n'
Q="$WORK/utf8-q"; wf_project "$Q"
(cd "$Q" && .agent/scripts/kit-task new "Kiểm thử tiếng Việt" >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
QF="$(ls "$Q"/.agent/tasks/TASK-001-*.md)"
# Build >160-byte Vietnamese ASSUMPTION strings where byte 160 falls mid-codepoint (3-byte UTF-8 chars)
python3 - "$QF" "$Q/docs/spec-vi.md" <<'PYUTF'
import pathlib, sys
vi_long = "Giả định hệ thống xử lý dữ liệu tiếng Việt có dấu đầy đủ như ế, ộ, ử, ữ, đ, Đ và chuỗi dài vượt ngưỡng một trăm sáu mươi byte liên tiếp để kiểm tra cắt ký tự hợp lệ không bị lỗi byte UTF-8 cuối chuỗi."
p1 = pathlib.Path(sys.argv[1])
s = p1.read_text()
s = s.replace("## Acceptance criteria", f"ASSUMPTION: {vi_long}\n\n## Acceptance criteria", 1)
p1.write_text(s)
p2 = pathlib.Path(sys.argv[2])
p2.parent.mkdir(parents=True, exist_ok=True)
p2.write_text(
    f"# Spec tiếng Việt\n\nASSUMPTION: {vi_long}\n\n"
    "| # | Câu hỏi | Trả lời |\n|---|---|---|\n"
    "| 1 | Câu hỏi một |  |\n"
    "| 2 | Câu hỏi hai |  |\n"
)
PYUTF
q_rc=0; q_out="$(cd "$Q" && .agent/scripts/kit-questions 2>&1)" || q_rc=$?
q_json="$(cd "$Q" && .agent/scripts/kit-questions --json 2>&1)"
q_st=0; (cd "$Q" && .agent/scripts/kit-questions --state >/dev/null 2>&1) || q_st=$?
check "kit-questions handles >160-byte Vietnamese UTF-8 without sed illegal byte sequence" \
  "[ $q_rc -eq 0 ] && ! printf '%s' \"\$q_out\" | grep -qi 'illegal byte sequence' && printf '%s' \"\$q_out\" | grep -q '4 item(s) waiting' && printf '%s' \"\$q_out\" | grep -q 'Câu hỏi hai'"
check "kit-questions --json outputs valid UTF-8 JSON with all 4 items" \
  "printf '%s' \"\$q_json\" | jq -e 'length == 4' >/dev/null && printf '%s' \"\$q_json\" | grep -q 'Câu hỏi một'"
check "kit-questions --state writes valid UTF-8 into STATE.md" \
  "[ $q_st -eq 0 ] && grep -q 'Câu hỏi hai' \"\$Q/.agent/memory/STATE.md\""

# ==============================================================================
printf '\n== 2. 1-pass Perl perf (85 tasks: kit-board, kit-questions, kit-context --brief)\n'
P85="$WORK/perf85"; wf_project "$P85"
python3 - "$P85" <<'PY85'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
arch = root / ".agent/tasks/archive/2026-12"
arch.mkdir(parents=True, exist_ok=True)
for i in range(1, 76):
    (arch / f"TASK-{i:03d}-done-{i}.md").write_text(
        f"---\nid: TASK-{i:03d}\ntitle: Archived task {i}\nstatus: done\ntype: feature\npriority: P2\n"
        f"tags: [api]\nsize: M\ntemplate: 4\nbranch: feature/TASK-{i:03d}-done-{i}\ndone: 2026-12-10\n---\n# TASK-{i:03d}\n"
    )
for i in range(76, 86):
    st = "todo" if i <= 80 else ("review" if i <= 83 else "in-progress")
    (root / f".agent/tasks/TASK-{i:03d}-open-{i}.md").write_text(
        f"---\nid: TASK-{i:03d}\ntitle: Open task {i}\nstatus: {st}\ntype: feature\npriority: P2\n"
        f"tags: [api]\nsize: M\ntemplate: 4\nbranch:\n---\n# TASK-{i:03d}\n"
    )
PY85
commit_all "$P85"
t0="$(date +%s)"; b_json="$(cd "$P85" && .agent/scripts/kit-board --json)"; dt_b=$(( $(date +%s) - t0 ))
t1="$(date +%s)"; ctx_out="$(cd "$P85" && .agent/scripts/kit-context --brief)"; dt_c=$(( $(date +%s) - t1 ))
check "kit-board --json scans 85 tasks accurately in <5s (actual: ${dt_b}s)" \
  "[ $dt_b -lt 5 ] && printf '%s' \"\$b_json\" | jq -e '(.tasks | length) == 85' >/dev/null"
check "kit-context --brief runs on 85 tasks in <5s (actual: ${dt_c}s)" \
  "[ $dt_c -lt 5 ] && printf '%s' \"\$ctx_out\" | grep -q 'TASK-076'"

# ==============================================================================
printf '\n== 3. kit-board --html issue links for GitLab & generic Git hosts\n'
GLB="$WORK/gl-board"; wf_project "$GLB"
(cd "$GLB" && git remote add origin "git@gitlab.corp.vn:platform/hrm/backend.git" \
  && perl -pi -e 's/^git_provider:.*/git_provider: gitlab/' .agent/project.yaml \
  && .agent/scripts/kit-task new "GitLab issue link" >/dev/null \
  && perl -pi -e 's/^issue:.*/issue: 42/' .agent/tasks/TASK-001-*.md)
glb_json="$(cd "$GLB" && .agent/scripts/kit-board --json)"
(cd "$GLB" && .agent/scripts/kit-board --html "$GLB/.agent/local/board.html" >/dev/null)
check "kit-board normalizes self-hosted GitLab SSH remote and records provider=gitlab" \
  "printf '%s' \"\$glb_json\" | jq -e '.provider == \"gitlab\" and .repo == \"https://gitlab.corp.vn/platform/hrm/backend\"' >/dev/null"
check "kit-board --html uses /-/issues/ for GitLab" \
  "grep -qF \"D.provider==='gitlab'?'/-/issues/':'/issues/'\" \"\$GLB/.agent/local/board.html\""

# ==============================================================================
printf '\n== 4. kit-context task cap + Handoff preservation + obsidian inbox >= 10 reminder\n'
CTX="$WORK/ctx-cap"; wf_project "$CTX" --modules obsidian
(cd "$CTX" && .agent/scripts/kit-task new "Huge task" >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
CF="$(ls "$CTX"/.agent/tasks/TASK-001-*.md)"
python3 - "$CF" <<'PYCTX'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text()
big_log = "\n".join(f"- 2026-12-17 10:{i%60:02d} — checkpoint cp-{i}: verbose log line {i}" for i in range(1, 260))
s = s.replace("## Progress log\n", f"## Progress log\n{big_log}\n", 1)
s = s.replace("## Handoff notes\n", "## Handoff notes\nNEXT_STEP_MARKER: resume database migration check\n", 1)
p.write_text(s)
PYCTX
ctx_full="$(cd "$CTX" && .agent/scripts/kit-context TASK-001)"
task_sec_lines="$(printf '%s\n' "$ctx_full" | awk '/^### ACTIVE TASK/{p=1; next} /^### /{p=0} p' | wc -l | tr -d ' ')"
check "kit-context caps huge task file output (<=155 lines), keeps Handoff notes, and prints pointer" \
  "[ \"\$task_sec_lines\" -le 155 ] && printf '%s' \"\$ctx_full\" | grep -q 'NEXT_STEP_MARKER' && printf '%s' \"\$ctx_full\" | grep -q 'truncated from' && ! printf '%s' \"\$ctx_full\" | grep -q 'verbose log line 200'"

KB_TMP="$WORK/ctx-kb"; fresh "$KB_TMP"
export KIT_KB_CONFIG_DIR="$KB_TMP/conf" KIT_KB_STATE_DIR="$KB_TMP/state" KIT_KB_DATA_DIR="$KB_TMP/data"
unset KIT_OBSIDIAN_VAULT
"$CTX/.agent/scripts/kit-kb" init "$KB_TMP/vault" >/dev/null
printf -- '- [ ] item %d\n' 1 2 3 4 5 6 7 8 9 > "$KB_TMP/vault/00-inbox/harvest-2026-12-17.md"
ctx_9="$(cd "$CTX" && .agent/scripts/kit-context --brief)"
echo '- [ ] item 10' >> "$KB_TMP/vault/00-inbox/harvest-2026-12-17.md"
ctx_10="$(cd "$CTX" && .agent/scripts/kit-context --brief)"
check "kit-context warns when obsidian 00-inbox/ has >= 10 items (quiet at 9)" \
  "! printf '%s' \"\$ctx_9\" | grep -q 'KNOWLEDGE INBOX' && printf '%s' \"\$ctx_10\" | grep -q 'KNOWLEDGE INBOX' && printf '%s' \"\$ctx_10\" | grep -q '10 unprocessed'"
unset KIT_KB_CONFIG_DIR KIT_KB_STATE_DIR KIT_KB_DATA_DIR

# ==============================================================================
printf '\n== 5. GitLab UI revert branch exemption + squash merge detection + single-parent revert\n'
SQ="$WORK/squash"; wf_project "$SQ"
check "branch_exempt accepts GitLab hex revert branches and rejects non-hex" \
  "bash -c 'source \"\$0\"; branch_exempt revert-a1b2c3d4 && branch_exempt revert-deadbeef-fix && branch_exempt revert-42-old && ! branch_exempt revert-nothex' \"\$SQ/.agent/scripts/lib.sh\""
(cd "$SQ" && .agent/scripts/kit-task new "Squash feature" --type fix --size S >/dev/null \
  && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1 \
  && mkdir -p src tests && echo 'export const sq = 1;' > src/sq.js && echo 't' > tests/sq.test.js \
  && f="$(ls .agent/tasks/TASK-001-*.md)" && wf_fill "$f" S \
  && .agent/scripts/kit-new testplan TASK-001 >/dev/null 2>&1 \
  && perl -pi -e 's/\| \| todo \|\s*$/| tests\/sq.test.js | automated |/' docs/qa/TASK-001.md \
  && .agent/scripts/kit-task checkpoint "impl" >/dev/null 2>&1 \
  && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 — by code-reviewer" >/dev/null \
  && .agent/scripts/kit-task checkpoint "reviewed" >/dev/null 2>&1 \
  && .agent/scripts/kit-task finish >/dev/null 2>&1 \
  && git checkout -q develop \
  && git merge --squash -q fix/TASK-001-squash-feature >/dev/null 2>&1 \
  && git -c core.hooksPath=/dev/null commit -qm "feat(TASK-001): squash feature (#42)" --no-verify)
sq_st="$(cd "$SQ" && .agent/scripts/kit-board --json | jq -r '.tasks[] | select(.id=="TASK-001") | .status')"
sq_bm_10=0; (cd "$SQ" && bash -c 'source .agent/scripts/lib.sh; branch_merged "feature/TASK-0010-other" "TASK-0010"') && sq_bm_10=1 || true
check "squash-merged TASK-001 is detected as done by kit-board/branch_merged without matching TASK-0010" \
  "[ \"\$sq_st\" = done ] && [ \"\$sq_bm_10\" = 0 ]"
(cd "$SQ" && .agent/scripts/kit-task new "After squash" --size S >/dev/null && .agent/scripts/kit-task start TASK-002 >/dev/null 2>&1)
sq_arch="$(ls "$SQ"/.agent/tasks/archive/*/TASK-001-*.md 2>/dev/null | head -n1 || true)"
check "next kit-task start archives squash-merged TASK-001 automatically" "[ -f \"\$sq_arch\" ] && grep -q '^status: done' \"\$sq_arch\""
rev_rc=0; rev_out="$(cd "$SQ" && git checkout -q develop && .agent/scripts/kit-task revert TASK-001 2>&1)" || rev_rc=$?
check "kit-task revert reverts single-parent squash commit without -m 1 error" \
  "[ $rev_rc -eq 0 ] && printf '%s' \"\$rev_out\" | grep -q 'revert commit created' && [ ! -e \"\$SQ/src/sq.js\" ]"

# ==============================================================================
printf '\n== 6. kit-task start --worktree runs kit-kb start_info & LESSONS.md recall\n'
WTR="$WORK/wt-recall"; rm -rf "$WTR-TASK-001"; wf_project "$WTR" --modules obsidian
KB_WT="$WORK/wt-kb"; fresh "$KB_WT"
export KIT_KB_CONFIG_DIR="$KB_WT/conf" KIT_KB_STATE_DIR="$KB_WT/state" KIT_KB_DATA_DIR="$KB_WT/data"
unset KIT_OBSIDIAN_VAULT
"$WTR/.agent/scripts/kit-kb" init "$KB_WT/vault" >/dev/null
printf 'Use @Transactional on public methods only.\n' | "$WTR/.agent/scripts/kit-kb" promote --type lesson --title "Spring proxy self-invocation" --tags spring --source hrm@abc >/dev/null
echo '- 2026-12-17 [spring] @Scheduled calling @Transactional skips proxy → extract bean' >> "$WTR/.agent/memory/LESSONS.md"
commit_all "$WTR"
wt_out="$(cd "$WTR" && .agent/scripts/kit-task new "Payroll job" --tags '[spring]' >/dev/null && .agent/scripts/kit-task start TASK-001 --worktree 2>&1)"
wt_last="$(printf '%s\n' "$wt_out" | tail -n1)"
check "start --worktree prints vault knowledge, LESSONS.md recall, and keeps worktree path on last line" \
  "printf '%s' \"\$wt_out\" | grep -q 'Knowledge from other projects' && printf '%s' \"\$wt_out\" | grep -q 'Spring proxy self-invocation' && printf '%s' \"\$wt_out\" | grep -q 'Relevant lessons' && printf '%s' \"\$wt_out\" | grep -q 'skips proxy' && [ \"\$wt_last\" = \"\$WTR-TASK-001\" ]"
unset KIT_KB_CONFIG_DIR KIT_KB_STATE_DIR KIT_KB_DATA_DIR

# ==============================================================================
printf '\n== 7. kit-task sync-base (Flyway migration ordering + openapi apigen)\n'
SBR="$WORK/sb-remote.git"; rm -rf "$SBR"; git init -q --bare "$SBR"
SB="$WORK/sb-repo"; wf_project "$SB"
perl -pi -e 's/^cmd_apigen:.*/cmd_apigen: echo APIGEN_RAN > .apigen.ran/' "$SB/.agent/project.yaml"
grep -q '^cmd_apigen:' "$SB/.agent/project.yaml" || echo 'cmd_apigen: echo APIGEN_RAN > .apigen.ran' >> "$SB/.agent/project.yaml"
mkdir -p "$SB/backend/src/main/resources/db/migration" "$SB/docs/api"
echo 'CREATE TABLE base_t (id INT);' > "$SB/backend/src/main/resources/db/migration/V20261215_01__init.sql"
echo 'openapi: 3.1.0' > "$SB/docs/api/openapi.yaml"
commit_all "$SB"
(cd "$SB" && git remote add origin "$SBR" && git -c core.hooksPath=/dev/null push -q origin main develop 2>/dev/null \
  && .agent/scripts/kit-task new "Add payroll table" --size S >/dev/null \
  && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1 \
  && echo 'CREATE TABLE payroll (id INT);' > backend/src/main/resources/db/migration/V20261215_02__payroll.sql \
  && .agent/scripts/kit-task checkpoint "add V02" >/dev/null 2>&1)
# Advance origin/develop with a HIGHER migration V20261215_03 and an OpenAPI update
SB_UP="$WORK/sb-upstream"; rm -rf "$SB_UP"; git clone -q "$SBR" "$SB_UP"
(cd "$SB_UP" && git checkout -q develop \
  && echo 'CREATE TABLE other_t (id INT);' > backend/src/main/resources/db/migration/V20261215_03__other.sql \
  && printf 'openapi: 3.1.0\ninfo:\n  version: "1.1"\n' > docs/api/openapi.yaml \
  && git add -A && git commit -qm "feat: add V03 and openapi" && git push -q origin develop)
sb_rc1=0; sb_out1="$(cd "$SB" && .agent/scripts/kit-task sync-base 2>&1)" || sb_rc1=$?
check "sync-base fails when branch Flyway migration version <= highest on origin/develop" \
  "[ $sb_rc1 -ne 0 ] && printf '%s' \"\$sb_out1\" | grep -q 'migration out of order' && printf '%s' \"\$sb_out1\" | grep -q 'V20261215_02__payroll.sql'"
# Rename to higher version V20261215_04 and push another openapi change on origin/develop
(cd "$SB" && git mv backend/src/main/resources/db/migration/V20261215_02__payroll.sql backend/src/main/resources/db/migration/V20261215_04__payroll.sql \
  && .agent/scripts/kit-task checkpoint "bump migration to V04" >/dev/null 2>&1)
(cd "$SB_UP" && printf 'openapi: 3.1.0\ninfo:\n  version: "1.2"\n' > docs/api/openapi.yaml \
  && git add -A && git commit -qm "feat: openapi 1.2" && git push -q origin develop)
sb_rc2=0; sb_out2="$(cd "$SB" && rm -f .apigen.ran && .agent/scripts/kit-task sync-base 2>&1)" || sb_rc2=$?
check "sync-base succeeds with ordered migration and runs apigen when openapi.yaml changed" \
  "[ $sb_rc2 -eq 0 ] && [ -f \"\$SB/.apigen.ran\" ] && printf '%s' \"\$sb_out2\" | grep -q 'running kit-run apigen'"

# ==============================================================================
printf '\n== 8. kit-task cleanup (Docker working_dir warning + .claude/settings.local.json pruning)\n'
CL="$WORK/cleanup-wt"; rm -rf "$CL-TASK-001"; wf_project "$CL"
(cd "$CL" && .agent/scripts/kit-task new "Cleanup test" --size S >/dev/null && .agent/scripts/kit-task start TASK-001 --worktree >/dev/null 2>&1)
CL_WT="$(cd "$CL-TASK-001" && pwd -P)"
mkdir -p "$CL/.claude" "$WORK/fakebin-docker"
cat > "$CL/.claude/settings.local.json" <<JSON
{
  "permissions": {
    "allow": [
      "Read(/${CL_WT}/**)",
      "Read(//other/project/**)"
    ]
  }
}
JSON
cat > "$WORK/fakebin-docker/docker" <<SH
#!/usr/bin/env bash
if [ "\$1" = ps ]; then
  printf 'hrm-wt-db\t%s/compose\n' "$CL_WT"
fi
SH
chmod +x "$WORK/fakebin-docker/docker"
cl_out="$(cd "$CL" && PATH="$WORK/fakebin-docker:$PATH" .agent/scripts/kit-task cleanup TASK-001 2>&1)"
check "cleanup warns about running Docker container with working_dir inside worktree" \
  "printf '%s' \"\$cl_out\" | grep -q \"Docker container 'hrm-wt-db' is running\""
check "cleanup prunes stale worktree Read(...) entry from .claude/settings.local.json and keeps others" \
  "! grep -q \"\$CL_WT\" \"\$CL/.claude/settings.local.json\" && grep -q '/other/project/' \"\$CL/.claude/settings.local.json\""

# ==============================================================================
printf '\n== 9. code_fingerprint feature-diff invariance across back-merges + CI verification\n'
FPR="$WORK/fp-remote.git"; rm -rf "$FPR"; git init -q --bare "$FPR"
FP="$WORK/fp-repo"; wf_project "$FP"
(cd "$FP" && git remote add origin "$FPR" && git -c core.hooksPath=/dev/null push -q origin main develop 2>/dev/null \
  && .agent/scripts/kit-task new "Feature fp" --size M >/dev/null \
  && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
FPF="$(ls "$FP"/.agent/tasks/TASK-001-*.md)"
wf_fill "$FPF"
mkdir -p "$FP/docs/modules" "$FP/src" "$FP/tests"
echo '# Orders' > "$FP/docs/modules/orders.md"
wf_fill_docs_na "$FPF" '`docs/modules/orders.md`'
(cd "$FP" && .agent/scripts/kit-new testplan TASK-001 >/dev/null 2>&1 \
  && perl -pi -e 's/\| \| todo \|\s*$/| tests\/feat.test.js::testFeat | automated |/' docs/qa/TASK-001.md \
  && .agent/scripts/kit-task plan-ok TASK-001 --by "Human" >/dev/null 2>&1 \
  && echo 'function testFeat() { return 1; }' > tests/feat.test.js \
  && echo 'export const feat = 1;' > src/feat.js \
  && .agent/scripts/kit-task checkpoint "feat + test" >/dev/null 2>&1 \
  && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 — by code-reviewer" >/dev/null \
  && .agent/scripts/kit-task checkpoint "reviewed" >/dev/null 2>&1)
# Advance origin/develop with an unrelated file and clean back-merge into feature branch
FP_UP="$WORK/fp-up"; rm -rf "$FP_UP"; git clone -q "$FPR" "$FP_UP"
(cd "$FP_UP" && git checkout -q develop && mkdir -p src && echo 'export const other = 2;' > src/other.js \
  && git add -A && git commit -qm "feat: unrelated base change" && git push -q origin develop)
(cd "$FP" && git fetch -q origin develop && git merge -q --no-edit origin/develop)
fp_loc_rc=0; fp_loc_out="$(cd "$FP" && .agent/scripts/kit-task verify 2>&1)" || fp_loc_rc=$?
fp_ci_rc=0; fp_ci_out="$(cd "$FP" && KIT_BASE_REF=origin/develop .agent/scripts/kit-task verify TASK-001 2>&1)" || fp_ci_rc=$?
check "clean back-merge of origin/develop does NOT invalidate review fingerprint (local & CI)" \
  "[ $fp_loc_rc -eq 0 ] && [ $fp_ci_rc -eq 0 ] && printf '%s' \"\$fp_ci_out\" | grep -q '6 code review recorded'"
# Now commit post-review code change without re-reviewing: CI MUST reject it!
(cd "$FP" && echo 'export const sneaky = 3;' >> src/feat.js && git add -A && git -c core.hooksPath=/dev/null commit -qm "feat: sneaky post-review edit" --no-verify)
fp_ci_bad_rc=0; fp_ci_bad_out="$(cd "$FP" && KIT_BASE_REF=origin/develop .agent/scripts/kit-task verify TASK-001 2>&1)" || fp_ci_bad_rc=$?
check "CI verify (KIT_BASE_REF) catches post-review code edits via [code <fp>]" \
  "[ $fp_ci_bad_rc -ne 0 ] && printf '%s' \"\$fp_ci_bad_out\" | grep -q 'code changed after the last review'"

# ==============================================================================
printf '\n== 10. Independent review gate & sharded lens\n'
IR="$WORK/ind-rev"; wf_project "$IR"
(cd "$IR" && .agent/scripts/kit-task new "Review gate" --size M >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
IRF="$(ls "$IR"/.agent/tasks/TASK-001-*.md)"
wf_fill "$IRF"; mkdir -p "$IR/docs/modules" "$IR/src" "$IR/tests"; echo '# m' > "$IR/docs/modules/m.md"
wf_fill_docs_na "$IRF" '`docs/modules/m.md`'
(cd "$IR" && .agent/scripts/kit-new testplan TASK-001 >/dev/null 2>&1 \
  && perl -pi -e 's/\| \| todo \|\s*$/| tests\/a.test.js::testA | automated |/' docs/qa/TASK-001.md \
  && .agent/scripts/kit-task plan-ok TASK-001 --by "Human" >/dev/null 2>&1 \
  && echo 'function testA() {}' > tests/a.test.js && seq 1 10 > src/a.js \
  && .agent/scripts/kit-task checkpoint "code" >/dev/null 2>&1)
ir_self="$(cd "$IR" && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 — self-review" >/dev/null && { .agent/scripts/kit-task verify 2>&1 || true; })"
ir_agent="$(cd "$IR" && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 — by agent" >/dev/null && { .agent/scripts/kit-task verify 2>&1 || true; })"
ir_ok_rc=0; ir_ok="$(cd "$IR" && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 — by code-reviewer" >/dev/null && .agent/scripts/kit-task verify 2>&1)" || ir_ok_rc=$?
check "independent review gate rejects self-review and 'by agent', accepts 'by code-reviewer'" \
  "printf '%s' \"\$ir_self\" | grep -q 'independent review required' && printf '%s' \"\$ir_agent\" | grep -q 'independent review required' && [ $ir_ok_rc -eq 0 ] && printf '%s' \"\$ir_ok\" | grep -q '6 code review recorded'"
# Sharded lens enforcement on template 5 when diff exceeds review_shard_loc
perl -pi -e 's/^template: 4/template: 5/' "$IRF"
perl -pi -e 's/^review_shard_loc:.*/review_shard_loc: 5/' "$IR/.agent/project.yaml"
(cd "$IR" && git add -A .agent/project.yaml && git -c core.hooksPath=/dev/null commit -qm "chore: set shard loc" --no-verify \
  && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 — by code-reviewer" >/dev/null)
ir_sh_bad="$(cd "$IR" && { .agent/scripts/kit-task verify 2>&1 || true; })"
ir_sh_ok_rc=0; ir_sh_ok="$(cd "$IR" && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 — sharded standards+spec by code-reviewer" >/dev/null && .agent/scripts/kit-task verify 2>&1)" || ir_sh_ok_rc=$?
check "template 5 requires sharded/fresh lens when diff exceeds review_shard_loc" \
  "printf '%s' \"\$ir_sh_bad\" | grep -q 'requires a sharded' && [ $ir_sh_ok_rc -eq 0 ]"

# ==============================================================================
printf '\n== 11. Hardened test refs (comments/@Disabled/.skip), template 5 gates, max_manual_test_pct, size_files_m\n'
TR="$WORK/test-refs"; wf_project "$TR"
(cd "$TR" && .agent/scripts/kit-task new "Test hardening" --size M >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
TRF="$(ls "$TR"/.agent/tasks/TASK-001-*.md)"
wf_fill "$TRF"; mkdir -p "$TR/docs/modules" "$TR/docs/qa" "$TR/src" "$TR/tests"; echo '# m' > "$TR/docs/modules/m.md"
wf_fill_docs_na "$TRF" '`docs/modules/m.md`'
cat > "$TR/tests/FakeTest.java" <<'JAVA'
// void commentSlashTest() {}
/*
 * void blockCommentTest() {}
 */
@Disabled("skip me")
@Test
void disabledJavaTest() {}

@Test
void realActiveJavaTest() {}
JAVA
cat > "$TR/tests/fake.test.js" <<'JS'
# fakeHashTest
it.skip('skippedJsIt', () => {});
test.skip('skippedJsTest', () => {});
describe.skip('suite', () => {
  it('nestedSkippedTest', () => {});
});
it('realActiveJsTest', () => {});
JS
cat > "$TR/docs/qa/TASK-001.md" <<'QA'
# Test plan
| ID | AC / scenario | Type | Level | Precondition / data | Steps / input | Expected | Automated in | Status |
|---|---|---|---|---|---|---|---|---|
| TC-01 | AC1 | positive | unit | | c1 | ok | tests/FakeTest.java::commentSlashTest | pass |
| TC-02 | AC1 | positive | unit | | c2 | ok | tests/FakeTest.java::blockCommentTest | pass |
| TC-03 | AC1 | positive | unit | | c3 | ok | tests/FakeTest.java::disabledJavaTest | pass |
| TC-04 | AC1 | positive | unit | | c4 | ok | tests/fake.test.js::skippedJsIt | pass |
| TC-05 | AC1 | positive | unit | | c5 | ok | tests/fake.test.js::skippedJsTest | pass |
| TC-06 | AC1 | positive | unit | | c6 | ok | tests/fake.test.js::nestedSkippedTest | pass |
| TC-07 | AC1 | positive | unit | | c7 | ok | tests/fake.test.js::fakeHashTest | pass |
QA
tr_bad="$(cd "$TR" && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "unresolved_test_refs rejects commented, @Disabled, and it.skip/test.skip/describe.skip tests" \
  "printf '%s' \"\$tr_bad\" | grep -q 'commentSlashTest' && printf '%s' \"\$tr_bad\" | grep -q 'blockCommentTest' && printf '%s' \"\$tr_bad\" | grep -q \"'disabledJavaTest' in tests/FakeTest.java is disabled/skipped\" && printf '%s' \"\$tr_bad\" | grep -q \"'skippedJsIt' in tests/fake.test.js is disabled/skipped\" && printf '%s' \"\$tr_bad\" | grep -q \"'skippedJsTest' in tests/fake.test.js is disabled/skipped\" && printf '%s' \"\$tr_bad\" | grep -q \"'nestedSkippedTest' in tests/fake.test.js is disabled/skipped\" && printf '%s' \"\$tr_bad\" | grep -q 'fakeHashTest'"
cat > "$TR/docs/qa/TASK-001.md" <<'QA'
# Test plan
| ID | AC / scenario | Type | Level | Precondition / data | Steps / input | Expected | Automated in | Status |
|---|---|---|---|---|---|---|---|---|
| TC-01 | AC1 | positive | unit | | active java | ok | tests/FakeTest.java::realActiveJavaTest | pass |
| TC-02 | AC1 | positive | unit | | active js | ok | tests/fake.test.js::realActiveJsTest | pass |
QA
tr_ok="$(cd "$TR" && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "unresolved_test_refs accepts real active Java & JS tests" \
  "printf '%s' \"\$tr_ok\" | grep -q 'every automated test case points to an existing test'"

# max_manual_test_pct (20%) + CONFIRMED waiver
cat > "$TR/docs/qa/TASK-001.md" <<'QA'
# Test plan
| ID | AC / scenario | Type | Level | Precondition / data | Steps / input | Expected | Automated in | Status |
|---|---|---|---|---|---|---|---|---|
| TC-01 | AC1 | positive | unit | | auto | ok | tests/fake.test.js::realActiveJsTest | pass |
| TC-02 | AC1 | positive | e2e | | manual | ok | | manual |
QA
tr_man_bad="$(cd "$TR" && { .agent/scripts/kit-task verify 2>&1 || true; })"
echo 'CONFIRMED: manual check for TC-02 approved (PO, 2026-12-17)' >> "$TR/docs/qa/TASK-001.md"
tr_man_ok="$(cd "$TR" && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "max_manual_test_pct rejects 50% manual (>20%) and accepts human CONFIRMED waiver" \
  "printf '%s' \"\$tr_man_bad\" | grep -q '50% manual test cases' && printf '%s' \"\$tr_man_ok\" | grep -q 'manual test ratio (1/2) waived'"

# template 5 hard errors: 0 TC-NN rows, 0 test files, late plan_approved, size_files_m
T5="$WORK/tpl5"; wf_project "$T5"
perl -pi -e 's/^size_files_m:.*/size_files_m: 2/' "$T5/.agent/project.yaml"
commit_all "$T5"
(cd "$T5" && .agent/scripts/kit-task new "Strict tpl5" --size M >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
T5F="$(ls "$T5"/.agent/tasks/TASK-001-*.md)"
perl -pi -e 's/^template: 4/template: 5/' "$T5F"
wf_fill "$T5F"; mkdir -p "$T5/src" "$T5/docs/qa"
printf '# Empty test plan\nAC1\n' > "$T5/docs/qa/TASK-001.md"
# Commit 3 code files with 0 test files BEFORE plan_approved timestamp
echo a > "$T5/src/a.js"; echo b > "$T5/src/b.js"; echo c > "$T5/src/c.js"
(cd "$T5" && git add -A && GIT_AUTHOR_DATE="2026-01-01 10:00:00" GIT_COMMITTER_DATE="2026-01-01 10:00:00" git -c core.hooksPath=/dev/null commit -qm "feat: code before plan" --no-verify)
perl -pi -e 's/^plan_approved:.*/plan_approved: Human 2026-01-02 10:00/' "$T5F"
t5_sz="$(cd "$T5" && .agent/scripts/kit-task size)"
t5_v="$(cd "$T5" && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "template 5 enforces 0 TC-NN rows, 0 test files, late plan_approved, and size_files_m as hard errors" \
  "printf '%s' \"\$t5_sz\" | grep -q 'files=3 files_budget=2' && printf '%s' \"\$t5_v\" | grep -q '✗.*0 TC-NN rows' && printf '%s' \"\$t5_v\" | grep -q '✗.*no test file in any commit' && printf '%s' \"\$t5_v\" | grep -q '✗.*plan approved 2026-01-02 10:00, after code' && printf '%s' \"\$t5_v\" | grep -q '✗.*exceeds size_files_m (2)'"

# ==============================================================================
printf '\n== 12. Semantic Docs impact checks (migration, API/Controller, auth/security/RLS)\n'
SD="$WORK/sem-docs"; wf_project "$SD"
(cd "$SD" && .agent/scripts/kit-task new "Semantic check" --size M >/dev/null && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1)
SDF="$(ls "$SD"/.agent/tasks/TASK-001-*.md)"
wf_fill "$SDF"; mkdir -p "$SD/docs/modules" "$SD/db/migration" "$SD/src/auth" "$SD/tests"
echo '# m' > "$SD/docs/modules/m.md"
echo 'CREATE TABLE orders (id INT);' > "$SD/db/migration/V1__orders.sql"
echo 'class OrderController {}' > "$SD/src/OrderController.java"
echo 'class JwtAuthFilter {}' > "$SD/src/auth/JwtAuthFilter.java"
echo 'class OrderControllerTest {}' > "$SD/tests/OrderControllerTest.java"
wf_fill_docs_na "$SDF" '`docs/modules/m.md`'
sd_bad="$(cd "$SD" && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "semantic Docs impact fails when migration, Controller, and auth files changed but rows say n/a" \
  "printf '%s' \"\$sd_bad\" | grep -q 'Docs impact contradicts diff' && printf '%s' \"\$sd_bad\" | grep -q 'Data model' && printf '%s' \"\$sd_bad\" | grep -q 'API contract' && printf '%s' \"\$sd_bad\" | grep -q 'Security / personal data'"
mkdir -p "$SD/docs/architecture" "$SD/docs/api" "$SD/docs/security"
echo '# DM' > "$SD/docs/architecture/data-model.md"
echo 'openapi: 3.1.0' > "$SD/docs/api/openapi.yaml"
echo '# Sec' > "$SD/docs/security/THREAT-MODEL.md"
perl -0pi -e '
  s/^\| Data model (.*?)\| .*$/| Data model $1| `docs\/architecture\/data-model.md` |/m;
  s/^\| API contract \| .*$/| API contract | `docs\/api\/openapi.yaml` |/m;
  s/^\| Security (.*?)\| .*$/| Security $1| `docs\/security\/THREAT-MODEL.md` |/m;
' "$SDF"
sd_ok="$(cd "$SD" && { .agent/scripts/kit-task verify 2>&1 || true; })"
check "semantic Docs impact passes once living docs are updated and named" \
  "printf '%s' \"\$sd_ok\" | grep -q '7 Docs impact: every area updated'"

# ==============================================================================
printf '\n== 13. kit-task finish (finish_checks, no docs/daily commit, lib-forge.sh delegation)\n'
FNR="$WORK/fin-remote.git"; rm -rf "$FNR"; git init -q --bare "$FNR"
FN="$WORK/fin-repo"; wf_project "$FN"
FIN_LOG="$WORK/fin.log" perl -pi -e 's|^cmd_coverage:.*|cmd_coverage: echo COV_RAN >> "$ENV{FIN_LOG}"|; s|^cmd_test:.*|cmd_test: echo TEST_RAN >> "$ENV{FIN_LOG}"|' "$FN/.agent/project.yaml"
commit_all "$FN"
# Mock lib-forge.sh beside kit-task
cat > "$FN/.agent/scripts/lib-forge.sh" <<FORGE
forge_ready() { return 0; }
forge_mr_find_open() {
  if [ -f "$WORK/fin-forge-open" ]; then cat "$WORK/fin-forge-open"; fi
}
forge_mr_create() {
  printf '%s|%s|%s\n' "\$1" "\$2" "\$3" > "$WORK/fin-forge-created"
  echo "https://gitlab.example.com/team/repo/-/merge_requests/99"
}
FORGE
commit_all "$FN"
(cd "$FN" && git remote add origin "$FNR" && git -c core.hooksPath=/dev/null push -q origin main develop 2>/dev/null \
  && .agent/scripts/kit-task new "Finish hooks" --type fix --size S >/dev/null \
  && .agent/scripts/kit-task start TASK-001 >/dev/null 2>&1 \
  && mkdir -p src tests && echo x > src/x.js && echo 'function testX(){}' > tests/x.test.js \
  && f="$(ls .agent/tasks/TASK-001-*.md)" && wf_fill "$f" S \
  && .agent/scripts/kit-new testplan TASK-001 >/dev/null 2>&1 \
  && perl -pi -e 's/\| \| todo \|\s*$/| tests\/x.test.js::testX | automated |/' docs/qa/TASK-001.md \
  && .agent/scripts/kit-task checkpoint "ready" >/dev/null 2>&1 \
  && .agent/scripts/kit-task review "BLOCKER 0 · MAJOR 0 — by code-reviewer" >/dev/null \
  && .agent/scripts/kit-task checkpoint "rev" >/dev/null 2>&1)
fn_out="$(cd "$FN" && rm -f "$WORK/fin.log" "$WORK/fin-forge-created" "$WORK/fin-forge-open" && .agent/scripts/kit-task finish 2>&1)"
check "finish defaults to testcov when cmd_coverage is set and does NOT auto-commit docs/daily/" \
  "grep -qx 'COV_RAN' \"\$WORK/fin.log\" && ! grep -qx 'TEST_RAN' \"\$WORK/fin.log\" && ! git -C \"\$FN\" log -1 --name-only | grep -q '^docs/daily/'"
check "finish delegates MR/PR creation to lib-forge.sh forge_mr_create" \
  "grep -q 'fix/TASK-001-finish-hooks|develop|fix(TASK-001): Finish hooks' \"\$WORK/fin-forge-created\" && printf '%s' \"\$fn_out\" | grep -q 'merge_requests/99'"
# Idempotent re-finish when forge_mr_find_open returns existing URL
echo "https://gitlab.example.com/team/repo/-/merge_requests/99" > "$WORK/fin-forge-open"
fn_out2="$(cd "$FN" && rm -f "$WORK/fin-forge-created" && .agent/scripts/kit-task finish 2>&1)"
check "finish delegates to forge_mr_find_open and skips duplicate MR creation" \
  "[ ! -e \"\$WORK/fin-forge-created\" ] && printf '%s' \"\$fn_out2\" | grep -q 'already open'"

# ==============================================================================
printf '\n== 14. kit-run --component & TZ=UTC\n'
KR="$WORK/krun"; wf_project "$KR"
mkdir -p "$KR/backend" "$KR/frontend"
cat >> "$KR/.agent/project.yaml" <<'YAML'
cmd_lint_custom: echo CUSTOM_LINT
YAML
perl -pi -e '
  s|^components:.*|components: backend=java-maven frontend=node|;
  s|^cmd_lint:.*|cmd_lint: (cd backend && echo BE_LINT) && (cd frontend && echo FE_LINT)|;
  s|^cmd_test:.*|cmd_test: (cd backend && echo "BE_TZ=\$TZ") && (cd frontend && echo "FE_TZ=\$TZ")|;
' "$KR/.agent/project.yaml"
kr_be="$(cd "$KR" && .agent/scripts/kit-run --component backend lint 2>&1)"
kr_fe="$(cd "$KR" && .agent/scripts/kit-run --component frontend lint 2>&1)"
kr_tz="$(cd "$KR" && TZ="Asia/Ho_Chi_Minh" .agent/scripts/kit-run --component backend test 2>&1)"
kr_bad_rc=0; (cd "$KR" && .agent/scripts/kit-run --component nonexistent lint >/dev/null 2>&1) || kr_bad_rc=$?
check "kit-run --component runs only the matching component segment" \
  "printf '%s' \"\$kr_be\" | grep -q 'BE_LINT' && ! printf '%s' \"\$kr_be\" | grep -q 'FE_LINT' && printf '%s' \"\$kr_fe\" | grep -q 'FE_LINT' && ! printf '%s' \"\$kr_fe\" | grep -q 'BE_LINT'"
check "kit-run exports TZ=UTC for test steps regardless of host TZ" \
  "printf '%s' \"\$kr_tz\" | grep -q 'BE_TZ=UTC'"
perl -pi -e 's/^test_tz:.*/test_tz: America\/New_York/' "$KR/.agent/project.yaml"
kr_tz2="$(cd "$KR" && TZ="Asia/Ho_Chi_Minh" .agent/scripts/kit-run --component backend test 2>&1)"
check "kit-run honours custom test_tz and rejects unknown --component" \
  "printf '%s' \"\$kr_tz2\" | grep -q 'BE_TZ=America/New_York' && [ $kr_bad_rc -ne 0 ]"
# Guarded multi-component commands (HRM-style `(if [ -f backend/pom.xml ]; then cd backend && ...; fi)`)
touch "$KR/backend/pom.xml"; mkdir -p "$KR/frontend/src"
perl -pi -e 's|^cmd_build:.*|cmd_build: (if [ -f backend/pom.xml ]; then cd backend && echo GUARDED_BE; else echo skip; fi) && (if [ -d frontend/src ]; then cd frontend && echo GUARDED_FE; else echo skip; fi)|' "$KR/.agent/project.yaml"
kr_gbe="$(cd "$KR" && .agent/scripts/kit-run --component backend build 2>&1)"
kr_gfe="$(cd "$KR" && .agent/scripts/kit-run --component frontend build 2>&1)"
check "kit-run --component extracts guarded (if ...; then cd <dir> && ...) segments cleanly" \
  "printf '%s' \"\$kr_gbe\" | grep -q 'GUARDED_BE' && ! printf '%s' \"\$kr_gbe\" | grep -q 'GUARDED_FE' && printf '%s' \"\$kr_gfe\" | grep -q 'GUARDED_FE' && ! printf '%s' \"\$kr_gfe\" | grep -q 'GUARDED_BE'"

# ==============================================================================
printf '\n== 15. kit-trace (Flyway tables, cited paths, RTM.md drift)\n'
KT="$WORK/ktrace"; wf_project "$KT"
mkdir -p "$KT/backend/src/main/resources/db/migration" "$KT/docs/architecture" "$KT/docs/modules" "$KT/docs/ba" "$KT/src" "$KT/.agent/tasks/archive/2026-12"
cat > "$KT/backend/src/main/resources/db/migration/V1__init.sql" <<'SQL'
-- CREATE TABLE commented_out (id INT);
CREATE TABLE IF NOT EXISTS public.orders (id BIGINT PRIMARY KEY);
CREATE TABLE invoices (id BIGINT PRIMARY KEY);
CREATE TABLE temp_drop (id INT);
SQL
echo 'DROP TABLE IF EXISTS temp_drop;' > "$KT/backend/src/main/resources/db/migration/V2__drop_temp.sql"
printf '# Data Model\n\n```mermaid\nerDiagram\n  orders { bigint id }\n```\n' > "$KT/docs/architecture/data-model.md"
echo 'export const ok = 1;' > "$KT/src/real.ts"
cat > "$KT/docs/modules/orders.md" <<'MD'
# Orders
Real file: `src/real.ts`
Ghost file: `src/ghost/missing.ts`
Planned file (new): `src/planned/future.ts`
MD
cat > "$KT/.agent/tasks/archive/2026-12/TASK-001-done.md" <<'TASK'
---
id: TASK-001
status: done
---
TASK
cat > "$KT/docs/ba/RTM.md" <<'RTM'
# RTM
| Goal | Requirement | Story | AC | Task | Test case | Status |
|---|---|---|---|---|---|---|
| G1 | | | AC1 | TASK-001 | TC-01 | planned |
RTM
kt_rc=0; kt_out="$(cd "$KT" && .agent/scripts/kit-trace 2>&1)" || kt_rc=$?
kt_strict_rc=0; (cd "$KT" && .agent/scripts/kit-trace --strict >/dev/null 2>&1) || kt_strict_rc=$?
check "kit-trace warns (default exit 0, --strict exit 1) on missing Flyway table, ghost cited path, and stale RTM status" \
  "[ $kt_rc -eq 0 ] && [ $kt_strict_rc -ne 0 ] && printf '%s' \"\$kt_out\" | grep -q \"table 'invoices'.*missing\" && ! printf '%s' \"\$kt_out\" | grep -q 'temp_drop' && ! printf '%s' \"\$kt_out\" | grep -q 'commented_out' && printf '%s' \"\$kt_out\" | grep -q \"'src/ghost/missing.ts' does not exist\" && ! printf '%s' \"\$kt_out\" | grep -q 'future.ts' && printf '%s' \"\$kt_out\" | grep -q 'TASK-001.*already done'"

# ==============================================================================
printf '\n== 16. kit-adr supersede\n'
AD="$WORK/adr-sup"; wf_project "$AD"
(cd "$AD" && .agent/scripts/kit-new adr "Use REST" >/dev/null && .agent/scripts/kit-new adr "Use GraphQL" >/dev/null \
  && .agent/scripts/kit-adr accept 0001 --by "Lead" >/dev/null)
sup_rc=0; (cd "$AD" && .agent/scripts/kit-adr supersede 0001 --by 0002 >/dev/null 2>&1) || sup_rc=$?
check "kit-adr supersede sets status=superseded, superseded_by=ADR-0002, and syncs DECISIONS.md" \
  "[ $sup_rc -eq 0 ] && grep -qx 'status: superseded' \"\$AD/docs/adr/0001-use-rest.md\" && grep -qx 'superseded_by: ADR-0002' \"\$AD/docs/adr/0001-use-rest.md\" && grep -q 'ADR-0001.*superseded by ADR-0002' \"\$AD/.agent/memory/DECISIONS.md\""

# ==============================================================================
printf '\n== 17. core/gitattributes.kit removes docs/daily merge=union\n'
check "core/gitattributes.kit has no docs/daily merge=union while keeping LESSONS & DECISIONS" \
  "! grep -q 'docs/daily' \"\$ROOT/core/gitattributes.kit\" && grep -q 'LESSONS.md merge=union' \"\$ROOT/core/gitattributes.kit\" && grep -q 'DECISIONS.md merge=union' \"\$ROOT/core/gitattributes.kit\""

# ==============================================================================
printf '\n== 18. kit-diagrams (-u uid:gid, native preference, DinD warning)\n'
DG="$WORK/diagrams"; wf_project "$DG" --modules ba
mkdir -p "$DG/docs/d" "$WORK/fakebin-dind" "$WORK/fakebin-native"
printf '# D\n```mermaid\ngraph LR\n  A-->B\n```\n```plantuml\nA -> B\n```\n' > "$DG/docs/d/arch.md"
cat > "$WORK/fakebin-dind/docker" <<'SH'
#!/usr/bin/env bash
echo "DOCKER_SHOULD_NOT_RUN_IN_DIND" >&2
exit 99
SH
chmod +x "$WORK/fakebin-dind/docker"
# Run with clean PATH containing fake docker + standard tools (no mmdc/plantuml) under GITLAB_CI + DOCKER_HOST=tcp://
dg_dind="$(cd "$DG" && GITLAB_CI=true DOCKER_HOST=tcp://docker:2375 PATH="$WORK/fakebin-dind:/usr/bin:/bin" .agent/scripts/kit-diagrams check docs/d 2>&1)"
check "kit-diagrams plantuml docker call includes -u uid:gid" \
  "grep -q 'docker run --rm -u \"\$(id -u):\$(id -g)\".*plantuml/plantuml' \"\$ROOT/modules/ba/files/.agent/scripts/kit-diagrams\""
check "kit-diagrams warns clearly under GITLAB_CI + DOCKER_HOST=tcp:// instead of calling docker run -v" \
  "printf '%s' \"\$dg_dind\" | grep -q 'DinD.*cannot bind-mount' && ! printf '%s' \"\$dg_dind\" | grep -q 'DOCKER_SHOULD_NOT_RUN_IN_DIND'"
cat > "$WORK/fakebin-native/mmdc" <<'SH'
#!/usr/bin/env bash
out=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; *) shift ;; esac; done
echo '<svg/>' > "$out"
SH
chmod +x "$WORK/fakebin-native/mmdc"
dg_nat="$(cd "$DG" && GITLAB_CI=true DOCKER_HOST=tcp://docker:2375 PATH="$WORK/fakebin-native:$WORK/fakebin-dind:/usr/bin:/bin" .agent/scripts/kit-diagrams check docs/d 2>&1)"
check "kit-diagrams prefers native mmdc even in GitLab DinD environment" \
  "printf '%s' \"\$dg_nat\" | grep -q '1 of 2 diagram(s) render OK'"

# ==============================================================================
printf '\n== 19. kit-kb (GitLab token redaction, origin/develop harvest + ADR hash/Decision, Vietnamese search + aliases, inbox >= 10)\n'
KBW="$WORK/kb-wf"; fresh "$KBW"
export KIT_KB_CONFIG_DIR="$KBW/conf" KIT_KB_STATE_DIR="$KBW/state" KIT_KB_DATA_DIR="$KBW/data"
unset KIT_OBSIDIAN_VAULT
KBR_REMOTE="$KBW/remote.git"; git init -q --bare "$KBR_REMOTE"
KBR="$KBW/proj"; wf_project "$KBR" --modules obsidian
kb="$KBR/.agent/scripts/kit-kb"
"$kb" init "$KBW/vault" >/dev/null
(cd "$KBR" && git remote add origin "$KBR_REMOTE" && git -c core.hooksPath=/dev/null push -q origin main develop 2>/dev/null)
# Push new lessons (including zero-entropy GitLab token fixture) and an accepted ADR with ## Decision to origin/develop from a separate clone
KBR_UP="$KBW/proj-up"; git clone -q "$KBR_REMOTE" "$KBR_UP"
(cd "$KBR_UP" && git checkout -q develop && git config user.name Test && git config user.email test@example.com)
mkdir -p "$KBR_UP/docs/adr"
# Zero-entropy GitLab token fixture (passes gitleaks 8.21.2 entropy check while matching glpat- regex)
cat >> "$KBR_UP/.agent/memory/LESSONS.md" <<'EOF'
- 2026-12-17 [spring] origin develop lesson harvested even when local checkout is stale
- 2026-12-17 [auth] leaked glpat-aaaaaaaaaaaaaaaaaaaa in CI logs → mask variables
EOF
cat > "$KBR_UP/docs/adr/0001-use-pg-rls.md" <<'EOF'
---
id: ADR-0001
title: Enforce PostgreSQL RLS
status: accepted
---
# ADR-0001: Enforce PostgreSQL RLS

## Decision
Enable FORCE ROW LEVEL SECURITY on all tenant tables and set app.company_id per transaction.
EOF
(cd "$KBR_UP" && git add -A && git commit -qm "docs: add lessons and adr" && git push -q origin develop)
# Fetch in local checkout WITHOUT fast-forwarding local develop (simulating stale local checkout!)
(cd "$KBR" && git fetch -q origin develop)
"$kb" register "$KBR" >/dev/null
"$kb" harvest >/dev/null 2>&1
kb_inbox="$(cat "$KBW/vault/00-inbox"/harvest-*.md)"
check "kit-kb harvests from origin/develop when local checkout is stale, extracts 1-line Decision, and withholds GitLab token" \
  "printf '%s' \"\$kb_inbox\" | grep -q 'origin develop lesson harvested' && printf '%s' \"\$kb_inbox\" | grep -q 'Enable FORCE ROW LEVEL SECURITY' && printf '%s' \"\$kb_inbox\" | grep -q 'withheld: possible secret' && ! printf '%s' \"\$kb_inbox\" | grep -q 'glpat-'"
# Amend ADR content on origin/develop -> content hash changes -> harvested again!
printf '\nAmended note for content hash.\n' >> "$KBR_UP/docs/adr/0001-use-pg-rls.md"
(cd "$KBR_UP" && git add -A && git commit -qm "docs: amend adr" && git push -q origin develop)
(cd "$KBR" && git fetch -q origin develop)
"$kb" harvest >/dev/null 2>&1
adr_cnt="$(grep -c 'ADR-0001: Enforce PostgreSQL RLS' "$KBW/vault/00-inbox"/harvest-*.md)"
check "kit-kb hashes ADR content so amended accepted ADRs are re-harvested" "[ \"\$adr_cnt\" = 2 ]"
# Promote refuses zero-entropy GitLab token
p_gl_rc=0; printf 'Use glpat-aaaaaaaaaaaaaaaaaaaa here\n' | "$kb" promote --type lesson --title "Bad gitlab token" --tags ci --source t >/dev/null 2>&1 || p_gl_rc=$?
check "kit-kb promote refuses GitLab tokens" "[ $p_gl_rc -ne 0 ]"
# Vietnamese diacritic folding & stack aliases in search
printf 'Kiểm tra dấu tiếng Việt và khóa giao dịch.\n' | "$kb" promote --type lesson --title "Bẫy giao dịch: trùng dòng" --tags java-maven,security --source hrm@abc >/dev/null
s_vi="$("$kb" search "trung dong")"
s_sp="$("$kb" search spring)"
s_au="$("$kb" search auth)"
check "kit-kb search strips Vietnamese diacritics and resolves stack aliases (spring<->java-maven, auth<->security)" \
  "printf '%s' \"\$s_vi\" | grep -q 'Bẫy giao dịch' && printf '%s' \"\$s_sp\" | grep -q 'Bẫy giao dịch' && printf '%s' \"\$s_au\" | grep -q 'Bẫy giao dịch'"
# status warns when inbox >= 10
printf -- '- [ ] extra %d\n' 1 2 3 4 5 6 7 8 9 10 >> "$KBW/vault/00-inbox/harvest-2026-12-17.md"
kb_st_out="$("$kb" status 2>&1)"
check "kit-kb status warns when inbox has >= 10 items" "printf '%s' \"\$kb_st_out\" | grep -q 'unprocessed item(s) (≥ 10)'"
unset KIT_KB_CONFIG_DIR KIT_KB_STATE_DIR KIT_KB_DATA_DIR

printf '\n%d passed, %d failed — workdir %s\n' "$pass" "$fail" "$WORK"
[ "$fail" -eq 0 ]
