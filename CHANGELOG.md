# Changelog — agent-kit

Lịch sử các thay đổi quan trọng và lưu ý khi nâng cấp qua `kit upgrade <dir>`.

## 0.30.1 — Quy tắc chịu lỗi khi gọi dịch vụ bên ngoài

- **Checklist review code:** không gọi mạng khi đang mở giao dịch DB; chỉ thử lại lỗi tạm thời trên thao tác idempotent, có giãn cách và giới hạn số lần, không thử lại chồng nhau ở nhiều lớp.
- **`kit-sa`:** kiến trúc microservices, hướng sự kiện hoặc có luồng quan trọng phụ thuộc hệ thống ngoài phải có ADR về timeout, thử lại, ngắt mạch và nhất quán dữ liệu; kịch bản lỗi ghi ở `SOLUTION.md` §7, `kit-plan` đưa vào tiêu chí chấp nhận của task.
- **Spring:** không gọi HTTP trong `@Transactional`; client HTTP cấu hình tập trung, có timeout; tách liveness và readiness, liveness không kiểm tra dịch vụ phụ thuộc.
- **Nâng cấp:** chỉ đổi tài liệu quy tắc, không thêm gate tự động. Lần review tiếp theo của task đang dở sẽ theo checklist mới. File đã sửa tay được giữ, bản mới ghi ra `.kit-new`.

## 0.30.0 — Module tuỳ chọn `ui-design`

- **Module mới `ui-design`** (không nằm trong preset nào, thêm bằng `kit add ui-design`): skill `apple-design` để rà soát và dựng màn hình theo hướng dẫn thiết kế của Apple, gồm Liquid Glass. Lấy từ `dickwu/apple-design-skill` (MIT), ghim commit trong `VENDORED.md`.
- **Không kèm các trang hướng dẫn của Apple**, vì giấy phép MIT không bao trùm phần đó; trong skill chỉ còn trích dẫn ngắn. Ai cần bản đầy đủ thì tự cài cho máy mình: `npx skills add dickwu/apple-design-skill -g`.

## 0.29.1 — Vá lỗi bảo mật & ổn định sau review đợt 2 (PR #25)

- **Guardrails & Multi-Harness Hooks:**
  - `guard-mcp.sh`: thu hẹp kiểm tra `prod`/`staging` về ranh giới host/segment (không còn chặn nhầm tên DB local như `/products`); chặn đường dẫn guardrail nằm trong ngoặc kép/đơn trên shell MCP tool đã allowlist.
  - `guard-bash.sh`: bỏ truyền command/code cỡ lớn qua biến môi trường cho các Perl parser (chuyển sang temp file/stdin) và fail-closed (`deny`) khi bất kỳ parser/extractor nào thoát lỗi bất thường.
  - `guard-files.sh` & `kit-ci`: đồng nhất phân tích `template:` (số nguyên không ngoặc kép) và khoá metadata phân biệt hoa thường (`type:`, `size:`, `template:`) với `kit-task`.
  - `harness-adapter.sh` & `.codex/hooks.json.kit`: chuẩn hoá đường dẫn tương đối theo `cwd` (kể cả `apply_patch` `*** Move to:`) và tìm ngược lên thư mục cài `agent-kit` khi cài trong thư mục con của repo.
- **MCP Sync & `kit-db`:**
  - `kit-mcp`: chặn xoá `.agent/mcp.json` khi có plugin lỗi JSON lúc chuyển profile; dùng `--slurpfile` từ chối file settings JSON rỗng; 2-phase commit cho `.claude/settings.local.json` (chỉ gỡ rule deny cũ sau khi ghi `.mcp.json` thành công, giữ nguyên deny rule do người dùng tự thêm); hợp nhất 1 parser CRLF-safe cho khối `# kit:mcp:start..end` của Codex; khai báo `variables` đúng chuẩn Antigravity cho `context7`.
  - `kit-db`: tuân thủ đúng cú pháp libpq cho `#` trong tên DB, tách danh sách host sau giải mã `%`, chỉ nhận dấu nháy đơn trong conninfo, và kiểm tra `PGHOST`/`PGHOSTADDR` độc lập khi `hostaddr` rỗng.
- **Forge, GitLab CI/CD & Installer `kit`:**
  - `lib-forge.sh`: truyền `-R <gitlab_project>` đồng nhất cho mọi lệnh `glab` (`mr list/create/merge`, `ci status`, `ci lint`); dừng merge nếu `gh pr view` không lấy được nhánh đích; kiểm `--sha` cả với numeric GitHub run ID.
  - `kit`: loại trừ component con khỏi mọi lượt tìm `Dockerfile` (kể cả component cha không phải gốc); giữ nguyên `errexit` trong `wire_harnesses` và kiểm tra lỗi tường minh trong `merge_settings`/`merge_gemini_settings`.
  - `kit-sec-scan`: hỗ trợ `zap-baseline.py` chạy độc lập ngoài container ZAP mà không yêu cầu quyền tạo `/zap/wrk`.

## 0.29.0 — Bảo mật & multi-harness runtime hooks, tăng tốc 20×, MCP profiles & GitLab Free CI/CD đầy đủ

Bản nâng cấp lớn tổng hợp từ thực chiến trên dự án monorepo (Spring Boot + React, đa worktree song song, nhiều AI harness và GitLab Free/CE):

- **Bảo mật, Guardrails & Native Runtime Hooks cho cả 4 harness:**
  - `guard-files.sh` & `guard-bash.sh`: khoá sửa `.agent/scripts/**`, các file hook đa harness (`.agents/hooks.json`, `.codex/hooks.json`, `.gemini/settings.json`), hỏi người khi sửa MCP config, GitLab CI (`.gitlab-ci*.yml`, `.gitlab/ci/*`) hoặc quality config (`pom.xml`, `tsconfig*.json`, `package.json`, `vite/vitest.config.*`, `pmd/spotbugs`); giới hạn kiểm tra `CONFIRMED:` đúng file `.md`; chặn tạo file mới giả mạo `plan_approved:` / `template < 4` / ADR `accepted`; phân tích heredoc và theo dõi `cd <dir> &&` (kể cả subshell) tránh chặn nhầm worktree nhưng vẫn bắt `cd <main> && git commit`; giảm false-positive trong commit message / prose; đưa `glab release create` và `kit-kb promote` vào danh sách hỏi người.
  - **`guard-mcp.sh` (mới):** chặn tool MCP ghi/shell (`write|edit|delete|execute_shell|drop|insert|update`, trừ allowlist `KIT_MCP_ALLOW_WRITE`), chặn đường dẫn secret lồng trong tham số JSON, và chặn SQL DDL/DML hoặc kết nối DB ngoài `localhost`/`127.0.0.1` (`staging`/`prod`).
  - **`harness-adapter.sh` + native hook templates (mới):** mở rộng runtime hooks (`PreToolUse`, `PostToolUse`, `Stop`, `SessionStart`) sang **Antigravity** (`.agents/hooks.json`), **Gemini CLI** (`.gemini/settings.json` — merge không ghi đè `context`/`mcpServers`), và **Codex CLI** (`.codex/hooks.json`), song song với Claude Code (`.claude/settings.json`). `kit-doctor` in ma trận trạng thái hook của cả 4 harness.
  - Sửa cắt chuỗi UTF-8 an toàn theo ký tự trong `lib-audit.sh` và bổ sung phát hiện/che mọi prefix GitLab token (`glpat-`, `glrt-`, `gldt-`, …) trong `kit-secrets-scan` và `lib-audit.sh`.
- **Workflow Quality Gates, tăng tốc 20× & Docs-as-Proof:**
  - `kit_tasks_meta_tsv` (1-pass Perl trong `lib.sh`): giảm thời gian `kit-board --json` (85 task) xuống `<1s` và `kit-context --brief` xuống `~2s`; sửa lỗi BSD `sed` trên tiếng Việt UTF-8 trong `kit-questions`.
  - `kit-task`: `code_fingerprint` theo feature-diff không bị lệch khi clean back-merge (và được kiểm trên CI qua `KIT_BASE_REF`); siết review độc lập (`require_independent_review`) + sharded lens cho diff lớn; kiểm `test-ref` bỏ qua comment/`@Disabled`/`.skip`; bổ sung `max_manual_test_pct`, `size_files_m`, semantic Docs impact checks (migration / OpenAPI / auth-RLS); thêm `kit-task sync-base` (thứ tự Flyway + tự chạy `apigen`), nâng cấp `kit-task cleanup` (cảnh báo Docker `working_dir`, dọn `.claude/settings.local.json`), revert squash 1-parent, và không tự commit `docs/daily` trong `finish`.
  - `kit-run --component <name>` chạy riêng từng component trong monorepo và tự export `TZ=UTC` (hoặc `test_tz`) cho bước test/coverage.
  - `kit-trace`: kiểm tra drift `CREATE TABLE` trong Flyway với `data-model.md`, đường dẫn được trích trong §3 Touches / `docs/modules/`, và `RTM.md`. Thêm `kit-adr supersede <OLD> --by <NEW>`.
  - `core/gitattributes.kit`: bỏ `docs/daily merge=union`; `kit` tự thêm `linguist-generated=true` vào `.gitattributes` cho file client sinh từ `cmd_apigen` khi bật module `api`.
  - `kit-kb`: che GitLab token, harvest từ `origin/develop` kèm content hash ADR + trích dòng Decision, tìm kiếm hỗ trợ dấu tiếng Việt NFD & alias stack, nhắc khi inbox `>= 10`.
- **MCP Profiles, đồng bộ đa harness & bộ module mới:**
  - `kit-mcp`: hỗ trợ đủ `stdio` và `http` (`url`/`httpUrl`), metadata `mcp.meta.json` và profile (`core`, `lsp`, `ui-debug`, `db`) qua `kit-mcp profile list|use|reset`; đồng bộ tự động tới cả **Claude** (`.mcp.json` — sửa lỗi cũ bị bỏ qua khi `init`), **Gemini** (`.gemini/settings.json`), **Codex** (`.codex/config.toml` trong khối `# kit:mcp:start..end`), và **Antigravity** (`.agents/plugins/agent-kit-mcp/`); từ chối sync nếu phát hiện secret dạng literal thay vì `${ENV_VAR}`.
  - `serena` chạy mặc định `--context ide --mode planning` (chỉ đọc, loại bỏ tool chỉnh sửa).
  - Thêm 3 module tuỳ chọn read-only: **`context7`** (tra cứu docs thư viện qua Streamable HTTP), **`browser-qa`** (Chrome DevTools MCP headless slim cho `localhost`), và **`postgres-mcp`** (chế độ `restricted` chỉ đọc trên DB dev local).
  - **`kit-db` (mới):** CLI đọc schema/EXPLAIN cho Postgres local với `default_transaction_read_only=on`, `statement_timeout=5s`, chặn mọi DDL/DML/host ngoài localhost.
- **GitLab Free CI/CD Parity, Forge Abstraction & Guardrail Integrity Gates:**
  - **`lib-forge.sh` & `kit-forge` (mới):** lớp trừu tượng chung cho GitHub (`gh`) và GitLab (`glab` hỗ trợ `GITLAB_HOST` & `--description-file`, tự động fallback sang GitLab REST API v4 qua `GITLAB_TOKEN`), MR idempotent, `ci-watch`, `ci-lint`. `kit init` nhận thêm alias **`--forge`** cho `--provider`.
  - **GitLab CI/CD đa component cho GitLab Free/CE:** `kit init --forge gitlab --ci auto` sinh job riêng `kit-quality-<comp>` gọi `kit-run --component <comp>` với image/cache riêng từng stack (kèm `docker:27-dind` cho stack dùng Testcontainers như `java-maven`/`java-gradle` và JUnit/JaCoCo/Cobertura MR widgets), bộ template mô-đun `.gitlab/ci/{base,guard,quality,security}.yml`, CD `.gitlab/ci/cd.yml` (buildx + Trivy scan từ registry không mount docker socket + rollback web pipeline + hỗ trợ `DEPLOY_SSH_KEY` dạng File/base64/multiline), và `renovate.json`.
  - **Guardrail Integrity Gates:** kiểm tra inline trong cả GitHub `ci.yml` và GitLab CI trước khi chạy script trên nhánh PR/MR, cộng thêm `kit-ci guard-integrity` (chặn hạ cấp `size`/`template`/`type` task hoặc sửa guardrail/linter config) và kiểm thứ tự Flyway `V*.sql`.
  - Sửa bẫy `docker run -v` trong GitLab DinD ở `ci-api.sh`, `kit-sec-scan`, `kit-ops-lint`, `kit-diagrams` bằng cách ưu tiên binary native.
- **Quản lý vòng đời module (`kit remove`):**
  - Thêm lệnh **`kit remove <module…> [--dir <project>] [--force]`** gỡ sạch file module chưa chỉnh sửa theo `.agent/kit.manifest` (cảnh báo và giữ nguyên file người dùng đã sửa trừ khi truyền `--force`), dọn symlink skill treo, cập nhật `kit.lock`/`project.yaml`/`AGENTS.md`/`.claude/settings.json` và tự chạy `kit-mcp sync --target auto --prune`.

**Nâng cấp:** chạy `kit upgrade <dir>`. Dự án đang có task `template: 4` và pipeline single-stack GitLab giữ nguyên tương thích ngược; `kit upgrade` thêm `size_files_m: 0`, `require_independent_review: false`, `max_manual_test_pct: 0` ở chế độ tắt (opt-in cho repo cũ, trong khi dự án mới mặc định bật), tự nối native hooks cho các harness đã bật trong `kit.lock` và giữ mọi tuỳ biến của bạn.

## 0.28.0 — PR chỉ đổi tài liệu chạy CI nhanh, đóng task không cần PR riêng

Rút ra từ dự án thật (Spring Boot + React): một PR chỉ đổi file task/STATE vẫn chạy toàn bộ CI khoảng 10 phút, và việc đóng
task sau khi merge từng phải mở thêm một PR.

- **`kit-ci scope` (mới):** cho biết PR/MR có đổi code không (`code=true|false`, ghi cả vào `$GITHUB_OUTPUT`). Khi mọi file
  đổi khớp `ci_docs_only_regex` và không file nào khớp `ci_docs_code_regex`, CI bỏ qua install, format/lint/typecheck, arch,
  API, ops, test, dup và build. Guard, task gates, OpenSpec, render sơ đồ và job security vẫn chạy. Push lên develop/main
  luôn chạy đủ. Để trống `ci_docs_only_regex` để tắt.
  - Mặc định: `docs/`, `openspec/`, `.agent/{tasks,memory,context,rules,skills,checklists}/`, file `.md` ở thư mục gốc.
    `docs/api/` (OpenAPI → client sinh ra) tính là code. File `.md` trong thư mục component (ví dụ `frontend/README.md`)
    tính là code vì formatter của component có thể kiểm nó.
  - Template GitHub (`ci.yml`) và GitLab (`.gitlab-ci.kit.yml`) đã gọi `kit-ci scope`.
  - Đổi tên/di chuyển file được tính cả đường dẫn cũ (`--no-renames`): chuyển `src/x` vào `docs/x` vẫn là đổi code.
- **Đóng task:** merge task bằng **merge commit**; `kit-task merged` giờ nói rõ không cần PR đóng task (lần `kit-task start`
  sau tự đánh dấu done và archive). Nếu merge bằng squash, nó cảnh báo và hướng dẫn đóng tay trên nhánh task kế tiếp.
  Quy tắc git-workflow và playbook kit-task ghi theo.
- **`kit-ci task-gates`:** nhánh docs/chore mang mã của một task đã `review`/`done` trên nhánh đích (ví dụ
  `docs/TASK-012-close`) không còn bị verify lại rồi báo "Docs impact names files this branch did not change".
- **`kit-task start --worktree`:** task file tạo bằng `kit-task new` mà chưa commit không còn bị bỏ lại ở checkout chính.
  Trước đây bản thừa đó làm `git pull` develop sau khi merge báo "untracked working tree files would be overwritten".
- **`kit-task start`:** khi từ chối vì có file chưa commit (ví dụ file xlsx của người dùng), thông báo gợi ý
  `.git/info/exclude` hoặc `--worktree`.
- **`kit-task finish`:** chạy lại khi PR đã mở thì in đường dẫn PR đó, không còn báo "gh pr create failed".
- **`kit-task merged`** đọc cả tip nhánh trên remote, nên một checkpoint local làm sau khi merge không bị báo nhầm là squash.
- **Local `docs-only` (`kit-run check` & `pre-push`):** cùng dùng `ci_docs_only_regex` / `ci_docs_code_regex` để bỏ qua `format_check`, `lint`, `typecheck`, `arch`, `test` (và các bước code ở `pre-push`) khi nhánh hiện tại chỉ sửa tài liệu, chỉ giữ `specs`, `trace`, `secrets`. Đẩy thủ công một SHA không phải `HEAD` hoặc đẩy lên nhánh bảo vệ vẫn kiểm đủ.
- **Không chạy lặp test ở `checkpoint` / `finish`:** `kit-task finish` đã chạy `kit-run check` trước đó và `kit-task checkpoint` chỉ backup WIP, nên không kích hoạt lại `prepush_checks` khi push `HEAD` vừa kiểm. `git push` bằng tay vẫn chạy `prepush_checks` như cũ.
- **Xếp hàng bước nặng giữa các `git worktree` (`parallel_test_jobs`):** mặc định `1` trong `project.yaml` (bỏ qua trong CI, `0` để tắt) — khi nhiều worktree chạy `kit-run` cùng lúc, `test`/`coverage`/`build`/`audit`/`dup`/`e2e` chạy lần lượt qua slot lock dùng chung (tự thu hồi slot nếu PID chủ đã chết) và đặt mặc định `VITEST_MAX_WORKERS=2` ở local.

**Nâng cấp:** `kit upgrade <dir>` thêm `ci_docs_only_regex:` **để trống** (CI vẫn chạy đủ như cũ), `ci_docs_code_regex` và `parallel_test_jobs: 1`.
Muốn bật: điền `ci_docs_only_regex` theo mặc định trong `core/.agent/project.yaml.tpl` — bỏ `docs/` ra nếu build hay test của
bạn đọc nó (mkdocs, doctest). Nếu `ci.yml` của bạn đã sửa tay, kit ghi bản mới thành `ci.yml.kit-new`: chép bước `scope` và
các dòng `if: steps.scope.outputs.code != 'false'` sang. Không có thay đổi phá vỡ.

## 0.27.1 — Vá các góp ý review của 0.27: bảng Docs impact, daily, module doc

- **Bảng Docs impact (`kit-task verify`):**
  - Đường dẫn trong backtick được so nguyên chuỗi, nên tên có dấu hay dấu cách (`docs/modules/tài-khoản.md`,
    `docs/My Guide.md`) không còn bị cắt thành mảnh rồi báo "nhánh không sửa".
  - Bản cài `--local`: dòng nêu `.agent/…` (ví dụ `.agent/memory/LESSONS.md`) được tính là đã xử lý. Trước đây dòng
    Lessons bị báo "không nêu file nào" dù đã ghi bài học.
  - Bảng bị xoá bớt mục (chỉ còn `ADR | n/a`) bị chặn: mọi mục của template phải còn, kể cả khi ghi `n/a — lý do`.
  - Tiêu đề hay bảng nằm trong khối ``` / ~~~ (ví dụ trong §7) không còn bị hiểu là cấu trúc của file task.
- **Daily:**
  - `kit-daily --missing 014` / `08` đọc là số thập phân (trước đây `014` thành bát phân, `08` báo lỗi).
  - Ngày chỉ có commit của stash không còn bị coi là "có commit" (dùng chung bộ lọc với phần Commits của báo cáo).
  - `kit-task finish` hiện cảnh báo những ngày `--missing` vừa viết bù, kèm ngày, để người điền Summary.
- **`kit-new module-doc`:**
  - Tên `readme` thành `docs/modules/readme-module.md`, không ghi đè lên file index `docs/modules/README.md`.
  - `title` trong front matter là chuỗi YAML có nháy và được escape (`"Orders: Billing"` không còn làm hỏng YAML).
    `kit-new` escape cả dấu `\` khi điền template.
- **Tài liệu:** README và CHANGELOG 0.27 ghi rõ hai gate mới chỉ áp cho task feature/fix/refactor, và bản `--local` chỉ cảnh
  báo phần LESSONS.

**Nâng cấp:** `kit upgrade <dir>`. Không có thay đổi phá vỡ. Task `template: 4` đang làm mà đã xoá bớt dòng của bảng Docs
impact sẽ bị `verify` yêu cầu thêm lại các dòng đó (ghi `n/a — <lý do>` nếu không liên quan).

## 0.27.0 — Mỗi task để lại tài liệu sống: bảng Docs impact, bài học từ review, tài liệu theo module, daily không bị sót

Rút ra từ một dự án thật (Spring Boot + React, 6 task tính năng đã merge). Sau 6 task:
- Không có tài liệu nào mô tả module đang làm gì. Dự án bỏ OpenSpec (một ADR), nên `openspec/specs/` không còn ai cập nhật,
  và cũng không có gì thay thế. Phần phân tích và quy tắc nghiệp vụ đã chốt chỉ nằm trong §1–§3 của file task. Task xong
  thì file bị lưu trữ, mà luật lại cấm đọc file lưu trữ để hiểu hệ thống.
- `LESSONS.md` trống, dù các review đã ghi 2 BLOCKER và 6 MAJOR. Bài học bị ghi vào mục "Watch out" của `STATE.md`, mà file
  này bị ghi đè mỗi phiên.
- Có 3 ngày làm việc (141 commit) nhưng chỉ có 1 báo cáo daily.
- Gate living docs vẫn qua, vì chỉ cần sửa `README.md` hoặc `openapi.yaml`.

- **Task `template: 4`:** §7 có bảng `### Docs impact` với 8 mục: tài liệu module, data model, API, bảo mật / dữ liệu cá
  nhân, glossary, kiến trúc, bài học, ADR. Mỗi dòng ghi file đã sửa trong nhánh, hoặc `n/a — <lý do>`. `kit-task verify`
  (và CI) chặn khi:
  - còn dòng trống;
  - ghi `n/a` mà không có lý do;
  - dòng không nêu file nào;
  - dòng nêu một file mà nhánh không sửa. Chữ như "and/or" không bị coi là đường dẫn: chỉ token mà nhánh đã sửa, hoặc repo
    đang có, mới được tính.

  Hai gate này (bảng Docs impact và bài học) chỉ áp cho task feature/fix/refactor; task chore/docs bỏ qua.
  Task size S (sửa nhỏ) được để trống cả bảng: verify bỏ qua và ghi "skipped". Đã điền một dòng thì cả bảng bị kiểm như M/L.
- **Bài học từ review:** dòng `Review:` nào có `BLOCKER n` hoặc `MAJOR n` với n > 0 thì `.agent/memory/LESSONS.md` phải đổi
  trong nhánh. Bản cài `--local` (`.agent/` không nằm trong git) chỉ nhận cảnh báo.
- **Bảng Docs impact không được tính là Result:** riêng khung bảng không làm gate "7 Result filled" qua. Phải có nội dung đã
  làm và cách kiểm, nằm phía trên bảng.
- **Tài liệu module:** `kit-new module-doc <name>` tạo `docs/modules/<name>.md` (mục đích, dữ liệu, API và quyền, sự kiện,
  quy tắc đã chốt, điểm dễ sai, nguồn) và thêm dòng vào `docs/modules/README.md`. `kit-new module` tự tạo file này.
  `docs/modules/` được tính là living doc.
- **Daily:** `kit-task finish` ghi daily hôm nay vào commit "ready for review". `kit-daily --missing [N]` viết báo cáo cho
  mọi ngày trong N ngày gần nhất (mặc định 14) có commit mà chưa có báo cáo. `kit-handoff` gọi lệnh này.
- **Luật & playbook:** `workflow.md` bước 7, `documentation.md` (tài liệu module, quy tắc 9), `definition-of-done.md`,
  `kit-task` §8, `kit-handoff` bước 4–5 (chuyển "Watch out" lâu dài sang LESSONS, quy tắc đã chốt sang tài liệu module),
  `kit-review` bước 5.

**Nâng cấp:** task đang làm (`template: 3` trở xuống) giữ nguyên gate cũ. Chỉ task tạo sau khi nâng cấp mới có bảng Docs
impact và các gate mới. Dự án đã tự sửa `.agent/tasks/_TEMPLATE.md` sẽ nhận file `_TEMPLATE.md.kit-new`: gộp bảng
`### Docs impact` vào và đổi thành `template: 4`.

## 0.26.0 — Ngân sách task lớn hơn và lấy từ `project.yaml`, đếm dòng sát thực tế hơn, bớt chặn nhầm

Rút ra từ một dự án thật (Spring Boot + React, 13 task). Một lát cắt dọc đầy đủ (DB + API + UI + test) thường thay đổi
1.500–2.000 dòng. Với ngân sách 500 dòng, agent tách task ngay giữa chừng rồi phải gộp lại: kế hoạch 37 task còn 20 sau
khi gộp 16 cặp. Dự án đã nâng `size_loc_m` lên 2000, nhưng playbook vẫn ghi cứng "150–350, budget 500", nên agent vẫn
lập kế hoạch task nhỏ.

- **Ngân sách mặc định:** `size_loc_m` 500 → **2000**, `size_loc_s` 150 → 300, `checkpoint_max_loc` 250 → 500.
- **Chỉ ghi số ở `project.yaml`.** `AGENTS.md`, `workflow.md`, `kit-plan`, `kit-task`, `_TEMPLATE.md`, `planner` và
  `tasks/README.md` nhắc tên khoá chứ không ghi số. `kit-context` in ra ngân sách thật của dự án ngay đầu phiên.
- **`kit-plan` ưu tiên ít task mà đủ lớn.** Gộp các story cùng aggregate hoặc màn hình. Ước lượng theo số dòng của các
  task đã xong. Chỉ tách ở ranh giới thật.
- **Không tự tách task giữa chừng.** Khi một task vượt ngân sách, hook Stop bảo agent làm xong lát đang dở rồi **hỏi
  người**: nâng ngân sách, hoặc chuyển phần còn lại sang task mới. Trước đây hook bảo agent tự "put the rest into new tasks".
- **Cách đếm dòng (`kit-task size`, hook Stop, `verify`):**
  - Mỗi file lấy số lớn hơn giữa dòng thêm và dòng xoá. Một dòng sửa tính là 1, không còn là 2.
  - File test chỉ tính `size_test_pct` phần trăm (mặc định 50). File test nhận diện theo `size_test_regex`.
  - File đánh dấu `linguist-generated` trong `.gitattributes` không được tính (client API sinh từ OpenAPI, file dump schema).
- **`kit-task checkpoint`:**
  - Bỏ tiền tố Conventional Commits mà agent tự viết trong message (`feat(x): …`, `chore(TASK-1): checkpoint 2 - docs(y): …`).
  - Subject dài hơn `commit_subject_max` được cắt theo byte, không cắt giữa ký tự UTF-8, thêm `...` ở cuối. Toàn bộ
    message gốc nằm trong body.
  - Trước đây hook commit-msg từ chối các commit này (6 lần trong một dự án).
- **guard-bash bớt chặn nhầm khi agent ghi tài liệu bằng heredoc.** Chỉ nới lỏng đúng một dạng lệnh; mọi dạng khác vẫn
  kiểm tra như trước:
  - `[cd <dir> &&] cat > <file> <<'EOF'`, `tee [-a] <file> <<'EOF'` hoặc `cat <<'EOF' > <file>`: thân là dữ liệu. Chữ `sudo`,
    `.env`, `kit-adr` trong văn bản không còn bị chặn hay hỏi.
  - `[cd <dir> &&] python3|node|ruby|perl - <<'EOF'`: thân là code.
    - `.env` và file khoá vẫn kiểm tra như với một lệnh shell.
    - `sudo` chỉ bị chặn khi đứng như một lệnh: `['sudo', …]`, `"sudo -u …"`, `"ls && sudo rm"`.
    - Câu văn có chữ "sudo" thì không bị chặn.
  - Điều kiện để được nới lỏng:
    - delimiter có nháy, nên bash không mở rộng gì trong thân;
    - heredoc mở ở dòng đầu và đóng ở dòng cuối.

    Vì vậy, ghi script rồi chạy nó trong cùng một lệnh vẫn bị kiểm tra chặt.
  - Liệt kê hoặc đọc `kit-adr` (`kit-adr 2>&1 | head`, `sed -n … kit-adr`) không còn bị hỏi như khi ra quyết định.

**Nâng cấp:** `kit upgrade <dir>` thêm `size_test_pct` và `size_test_regex` vào `project.yaml`. Giá trị bạn đang dùng cho
`size_loc_*` và `checkpoint_max_loc` được **giữ nguyên**: nếu chúng vẫn là mặc định cũ (150 / 500 / 250), hãy tự đổi trong
`.agent/project.yaml`. `AGENTS.md` và playbook đã sửa tay sẽ nhận bản mới qua `*.kit-new`.

## 0.25.1 — Duyệt kế hoạch ngay trong chat (cả từ điện thoại), vá các lỗ hổng của cổng kế hoạch và cổng kích thước

- **Duyệt kế hoạch trong chat.** Trước đây playbook bảo người tự chạy `kit-task plan-ok` trong terminal. Từ app điện thoại
  (Remote Control) hay ô chat VS Code, dòng `!lệnh` chỉ được gửi thành tin nhắn, không chạy shell, nên người không duyệt được.
  Luồng mới:
  1. Agent trình bày kế hoạch và hỏi "Approve this plan?".
  2. Người đồng ý trong chat.
  3. Ở lượt sau, agent chạy `kit-task plan-ok TASK-NNN --by "<tên>"`. Claude Code hiện hộp xin quyền (Remote Control chuyển
     hộp này sang điện thoại); người bấm **Allow** là duyệt.

  Rule `ask` của `.claude/settings.json` vẫn hỏi cả ở auto mode lẫn bypassPermissions. Những harness không có hộp xin quyền
  thì người vẫn chạy lệnh trong terminal. Đã cập nhật playbook `kit-task`, `AGENTS.md`, `workflow.md`, brief lúc mở phiên
  và các thông báo của hook.
- **Cổng kích thước không còn bị tắt lặng lẽ.** Chỉ cần một file rỗng hoặc file nhị phân chưa track (một `__init__.py`
  rỗng, một ảnh), `kit-task size` thoát với mã 1 mà không in gì, và hook Stop cho qua.
- **Sau khi merge hoặc rebase nhánh gốc vào nhánh task:**
  - Số dòng tính từ restore point không còn gồm code của nhánh gốc.
  - `kit-task checkpoint` trên cây sạch mà HEAD chưa có restore point thì đặt restore point ngay tại HEAD. Trước đây lệnh
    trả lời "nothing to checkpoint", nên hook Stop chặn mãi.
- **Thêm các đường hạ cấp task phải hỏi người:**
  - đổi `type:` từ feature/fix/refactor sang loại khác;
  - xoá dòng `template:` (`sed '/^template:/d'`);
  - sửa qua đường dẫn tương đối (`cd .agent/tasks && sed …`);
  - tạo file task thứ hai cho cùng một TASK id.
- **Shell:**
  - `plan-ok` gọi qua biến (`$K plan-ok`), qua glob hay trong backtick vẫn bị hỏi.
  - Ghi `.agent/project.yaml` từ shell (`sed -i`, `cp`, `yq -i`, `git checkout -- …`) bị hỏi như khi sửa bằng Edit, vì
    các công tắc cổng (`plan_gate`, `require_plan_approval`, `checkpoint_max_loc`, ngân sách size) nằm ở đó.
  - Các câu hỏi này dựa vào **đích ghi** của lệnh, không dựa vào việc lệnh có nhắc tới chữ đó. Vì vậy các lệnh sau không
    còn bị hỏi oan: ghi code có nhắc `type:` cùng mã task, đọc `project.yaml` rồi ghi ra file khác, ghi thêm một dòng
    ghi chú vào file task.
- **Loại task được đọc thống nhất:** bỏ chú thích `#`, bỏ dấu nháy, không phân biệt hoa thường. Ghi `type: Feature # x`
  vẫn là feature, nên không làm rơi cổng duyệt.
- **AC:** một bộ đọc dùng chung cho `plan-check`, `verify` và `kit-new testplan`.
  - Nhận mọi kiểu danh sách: `* [ ]`, `1. [ ]`, `**AC-1**`, kể cả AC không có mã (khi đó báo theo vị trí `#3`).
  - Sub-bullet nằm dưới một AC là một phần của AC đó, không tính là AC riêng.
  - `verify` đếm `* [x]` và `1. [x]` là đã tick, và đối chiếu từng AC với test plan.
  - Task `template: 2` đang làm dở có AC không mã không còn bị báo "chưa có AC".
- **NotebookEdit:** lần sửa notebook đã được duyệt được nhớ như mọi lần sửa khác. Có thêm entry PostToolUse riêng cho
  NotebookEdit; entry cũ giữ nguyên, nên khi `kit upgrade` ghép settings không bị chạy hai lần.
- **Test:** `tests/regressions.sh` dùng đường dẫn đã giải symlink (`pwd -P`). Trên macOS, `/var` là symlink tới
  `/private/var`, khiến hai check của module obsidian fail khi chạy máy local.

**Nâng cấp:** `kit upgrade <dir>`. Không có thay đổi phá vỡ. Project có `.claude/settings.json` đã chỉnh tay sẽ được ghép
thêm entry NotebookEdit (có backup `settings.json.bak-kit`). Bật thông báo điện thoại: `/config` → *Push when actions required*.

## 0.25.0 — Phân tích trước, code sau: cổng kế hoạch, cổng kích thước, cài `--local` không còn push

Rút ra từ một task thật: agent viết khoảng 3.900 dòng trong một mạch, không hỏi lại người, không có test plan, không
checkpoint. `kit-task verify` bắt đủ các lỗi đó, nhưng chỉ khi đã viết xong. Bản này chặn sớm hơn, ngay lúc agent bắt đầu viết code.

- **Cài `--local` không còn push** (`kit.lock: local_only: true`). `kit-task checkpoint` giữ restore point ở máy, kể cả khi
  `push_checkpoints: true`. `kit-task finish` chạy đủ gate và `kit-run check`, rồi dừng: không push, không mở PR. Lệnh in ra
  câu push dưới tên nhánh của team (bỏ mã task, ví dụ `HEAD:feat/nguon-x`) và cách squash các commit checkpoint.
  Trước đây hai lệnh này đẩy nhánh `TASK-NNN` lên remote của team, nên dự án phải né chúng, và né luôn cả quy trình.
- **Cổng kế hoạch (plan gate, hook PreToolUse của Claude Code):** sửa file code khi chưa ở nhánh task, hoặc khi kế hoạch chưa
  xong, thì **hỏi** người, không chặn cứng. "Kế hoạch xong" gồm: §1 có nội dung, §2 tick đủ và mọi câu hỏi đã có trả lời,
  §3 đủ các mục, có AC, có `docs/qa/TASK-NNN.md` (file test được viết trước test plan), và với size M thì có thêm `plan_approved`.
  Một lần người duyệt được nhớ trong phiên cho tới khi trạng thái kế hoạch đổi; lần sửa bị từ chối thì lần sau vẫn hỏi.
  Tắt bằng `plan_gate: off`. Lệnh kiểm tay: `kit-task plan-check <path>`. Hook chỉ thấy Edit/Write; code ghi qua shell
  (`cat > file`) không bị hỏi, nhưng cổng kích thước vẫn đếm.
- **Người duyệt kế hoạch:** `kit-task plan-ok [TASK] [--by "<tên>"]` ghi `plan_approved: <ai> <ngày giờ>`. Lệnh từ chối
  kế hoạch còn thiếu. Agent chạy lệnh này, hoặc tự ghi `plan_approved:` (qua Edit/Write hay shell), thì hook hỏi người.
  `kit-task verify` đánh trượt task size M thiếu duyệt (`require_plan_approval`).
- **Cổng kích thước (hook Stop):** `kit-task size` đếm số dòng code đổi (thêm + xoá). Không tính tài liệu, `.md`, lock file
  và file dữ liệu (`size_exclude_regex`). Vượt `checkpoint_max_loc` (250) từ restore point gần nhất thì đòi checkpoint ngay.
  Vượt ngân sách của size (`size_loc_s` 150, `size_loc_m` 500) thì bắt agent dừng mở rộng phạm vi và báo người, mỗi bội số
  ngân sách một lần. Vẫn chạy khi `stop_checks: none`, và cả khi agent đã checkpoint hết trước khi dừng. Sau `rollback`,
  số dòng tính từ restore point gần nhất còn nằm trong lịch sử của HEAD.
- **Mẫu task `template: 3`:** có `size: S|M|L` (`kit-task new --size`) và `plan_approved:`. §3 chia thành Approach ·
  Alternatives considered · Touches · Risks · Slices; verify kiểm từng mục, nên một dòng trỏ sang tài liệu khác không còn qua.
  Size S và task `docs`/`chore`/… chỉ cần Approach. Size S không cần duyệt; test plan vẫn bắt buộc khi `verify`, chỉ là không
  cần có trước khi viết code. Agent hạ `size:` hay `template:` của task (qua Edit/Write hay shell) thì hook hỏi người. AC phải nói hành vi: có *When/Khi* và *Then/Thì*.
  `kit-task start` từ chối size L.
- **`verify` cảnh báo về thứ tự** (không đánh trượt): test commit sau code, duyệt kế hoạch sau khi code đã commit,
  số lần cổng kế hoạch phải hỏi (đọc từ audit log), task vượt ngân sách size.
- Playbook `kit-task` có bước **4b Plan review**: viết test plan, rồi kết thúc lượt bằng một bản tóm tắt kế hoạch (số liệu đã đo,
  câu trả lời và ASSUMPTION còn mở, phương án và phương án đã loại, rủi ro, slice, AC) và chờ người chạy `plan-ok`.
  Bước Understand yêu cầu đo trước khi giả định; nguồn dữ liệu mới thì profile trước (`kit-da` / `kit-analysis`).
  `kit-plan` có ví dụ tách một nguồn dữ liệu thành các task size M.

> **Lưu ý nâng cấp:** `kit upgrade` thêm khoá `plan_gate`, `require_plan_approval`, `checkpoint_max_loc`, `size_loc_s`,
> `size_loc_m`, `size_exclude_regex` vào `project.yaml`. Task file đang làm dở (`template: 2`) giữ luật cũ: không bị đòi
> `plan-ok`, đủ mục §3 hay AC dạng When/Then, và không có ngân sách size. Cổng kế hoạch chỉ **hỏi** những gì verify vốn đã đòi
> ở cuối task, còn cổng checkpoint áp dụng cho mọi task (chặn một lượt cho tới khi agent checkpoint — không làm hỏng việc
> đang dở). `_TEMPLATE.md` bạn đã sửa được giữ nguyên, bản mới nằm ở
> `_TEMPLATE.md.kit-new`: phải gộp tay thì task mới mới có `template: 3`. Muốn cổng hook chạy thì harness `claude` phải được
> bật (`kit upgrade --harness claude`); cài với `harnesses: none` thì không có hook nào.

## 0.24.1 — `kit-new module`: thư mục dùng chung không còn bị gán cho một module

- **README của thư mục dùng chung nói sai chủ sở hữu.** Dòng skeleton không có placeholder module
  (`crates/shared-kernel/src`, `apps/api/src`, `src/main/resources/db/migration` của spring) vẫn nhận
  câu *"Part of module **X**"*, với X là module nào chạy `kit-new module` trước. Với `shared-kernel` —
  thứ mọi module phụ thuộc vào — câu đó **ngược hẳn** kiến trúc mà chính skeleton đang dạy. Giờ các
  thư mục này ghi *"Shared by every module"*; thư mục của module vẫn ghi tên module như cũ.
  Ảnh hưởng cả `rust+axum` (0.24.0) lẫn `java-maven+spring` (có từ trước).

## 0.24.0 — Module `obsidian`: kho tri thức xuyên dự án (`kit-kb`)

Module tuỳ chọn (`kit add obsidian`, không nằm trong preset nào). Tài liệu dự án vẫn ở trong dự án; vault Obsidian cá nhân
(ngoài repo, cấu hình theo máy ở `~/.config/agent-kit/`) chỉ giữ tri thức dùng lại được ở nhiều dự án.

- **`kit-kb harvest`** (script, không LLM; chạy hằng đêm bằng `kit-kb schedule install` — launchd trên macOS, in dòng crontab
  ở nơi khác): dòng mới của `.agent/memory/LESSONS.md` và ADR `accepted` của mọi repo đã `kit-kb register` → `00-inbox/harvest-<ngày>.md`,
  mỗi mục kèm nguồn `repo@sha:path:Ldòng`. Chạy lại không thêm trùng; ghi inbox lỗi (vault không ghi được, đầy đĩa) thì không mất
  mục nào — chỉ đánh dấu "đã thu" sau khi ghi xong. Dòng có secret bị giữ lại; từ trong `kb-redact` (tên khách hàng, host) bị che
  cả trong tên repo và tên file ADR. Một dòng `kb-redact` sai cú pháp làm harvest/promote báo lỗi rõ (exit ≠ 0), không lặng lẽ bỏ qua.
- **`kit-kb promote`**: đường duy nhất ghi vào `20-knowledge/`, sinh frontmatter chuẩn (`type`, `tags`, `source`, `confidence`,
  `last_verified`), tên file ASCII từ tiêu đề tiếng Việt; từ chối secret và từ trong `kb-redact`; sửa note có sẵn chỉ khi có `--update`.
- **Nhớ lại**: `kit-task start` và `kit-context --topic <tag>` liệt kê tối đa 5 note khớp tag. Brief đầu phiên (`--brief`) không đổi.
- **Playbook `kit-kb`** (`/kit-kb`): chắt lọc inbox thành note, người duyệt từng note trước khi ghi; `kit-kb stale`/`verify` cho
  tri thức cũ; bài học lặp ở ≥ 3 dự án → đề xuất rule cho agent-kit qua PR.
- `kit doctor` báo vault, repo đã đăng ký chưa, và job đêm có đang chạy bản `kit-kb` cũ không.
- Core: `kit-context` có thêm hook plugin `topic <tags>` (plugin cũ không xử lý hook này thì bỏ qua, không ảnh hưởng).
  `tests/run-all.sh` kiểm tra cú pháp cả script của module (`modules/*/files/.agent/scripts/kit-*`).
## 0.23.0 — Stack `rust` đủ bộ: skeleton kiến trúc, framework `axum`, config theo Rust 2024

> **Lưu ý nâng cấp:** `kit upgrade` ghi lại `rustfmt.toml`, `clippy.toml`, `deny.toml` và `docker/Dockerfile`
> của stack rust nếu bạn chưa sửa chúng; file bạn đã sửa vẫn được giữ, bản mới nằm ở `*.kit-new`.
> `rustfmt.toml` giờ đặt `edition`/`style_edition` = **2024** — crate còn ở edition 2021 phải sửa cả hai về `"2021"`.
> `deny.toml` bỏ hai khoá `version = 2` (cargo-deny >= 0.17 đã loại bỏ) và thêm `unmaintained`, nên cần
> `cargo install cargo-deny --locked` bản mới. CI rust thêm cache + cài `cargo-llvm-cov` (trước đây
> `kit-run coverage` chạy trong CI là **thiếu tool**).

- **`kit-new module` dùng được cho rust.** Stack rust là stack duy nhất không có `skeletons/`, nên
  `kit-new module <name>` **chết** với `no 'modular' skeleton for stack rust` — tức là cả nhánh "tạo dự án mới"
  của kit không dùng được với Rust. Giờ có `modular.txt` (một crate cho mỗi module trong Cargo workspace:
  `crates/modules/<module>/{api,application,domain/ports,infrastructure}`) và `layered.txt` (một crate, chia theo
  layer), kèm README giải thích hướng phụ thuộc trong từng thư mục.
- **Placeholder `{{module_snake}}`.** Tên crate theo quy ước là `kebab-case` còn **module path trong Rust bắt buộc
  `snake_case`** — một placeholder không thể vừa cả hai. `kit-new module "order items"` giờ tạo
  `crates/modules/order-items/` nhưng `src/domain/order_items/`. Các stack khác không đổi.
- **Framework overlay `axum` 0.8** (`--framework axum`, tự nhận qua `Cargo.toml` hoặc `Cargo.lock`): rule riêng
  (state có kiểu, error là `IntoResponse`, thứ tự tower middleware, graceful shutdown, test bằng
  `ServiceExt::oneshot`), skeleton workspace `apps/api` + `crates/modules/*` + `shared-kernel`/`platform`, và
  snippet `AppState.rs` cho composition root.
- **Cổng kiến trúc cho Rust** (`snippets/arch-layers.sh`, bật bằng `cmd_arch`): đọc `cargo metadata` và chặn
  cạnh phụ thuộc sai giữa các crate (`*-domain` không được chạm `sqlx`/`axum`/`*-api`…), chỉ xét dependency
  thường — dev/build dependency được phép. Cùng kiểu opt-in như depguard (go) và import-linter (python).
- **Config theo hệ sinh thái hiện tại:** `clippy.toml` thêm `allow-*-in-tests` (thiếu chúng thì `unwrap_used = deny`
  làm mọi test đỏ), `Cargo-lints.toml` thêm `unused_must_use`, `print_stderr`, `indexing_slicing`,
  `mod_module_files` và hướng dẫn `[workspace.lints]` + `lints.workspace = true` cho từng member, thêm snippet
  `rust-toolchain.toml` và `Cargo-workspace.toml` (version dùng chung, `resolver = "3"`, profile release).
  `cmd_lint`/`cmd_typecheck`/`cmd_test`/`cmd_build` chạy theo `--workspace`. **Không** có gate `check_file`
  cho rust: `rustfmt` gọi trực tiếp (khác `cargo fmt`) đi theo `mod foo;` sang file con, nên sửa một module
  đang khai báo file con chưa viết sẽ lỗi "couldn't read" và chặn lượt vì một file agent không hề chạm.
  Format vẫn được chặn ở `cmd_format_check` (`kit-run check`).
- Dockerfile pin `rust:1-bookworm` (khớp glibc với `distroless/cc-debian12`; `rust:1` có thể nhảy sang trixie và
  sinh binary không chạy được) và build `--locked`.

## 0.22.2 — Mọi playbook phỏng vấn đều có chỗ ghi câu hỏi, và quét nhanh lại 32 lần

> **Lưu ý nâng cấp:** `kit upgrade` thêm mục *Clarifications Q&A* vào `docs/data/DATA-ARCHITECTURE.md`,
> `docs/data/catalog/README.md`, `docs/platform/PLATFORM.md`, `docs/security/THREAT-MODEL.md` và template báo cáo
> `kit-new analysis`. File bạn đã sửa được giữ nguyên, bản mới nằm ở `*.kit-new` — thêm mục đó bằng tay nếu muốn
> câu hỏi của các playbook này được `kit-questions` gom lại.

- **5/8 playbook phỏng vấn trước đây không có chỗ ghi Q&A được gom lại.** Rule 0.22.0 hứa *"mỗi playbook ghi Q&A vào
  bảng của tài liệu nó sở hữu, kit-questions đọc các bảng đó"*, nhưng chỉ `kit-inception`, `kit-ba`, `kit-sa` và
  OpenSpec proposal mới thật sự có bảng đó. Với `kit-data`, `kit-analysis`, `kit-catalog`, `kit-devops`, `kit-appsec`,
  câu đã hỏi mà đang chờ **không được lưu ở đâu cả** → mất khi hết phiên, đúng thứ tính năng này sinh ra để tránh.
  Năm tài liệu đó giờ đều có bảng *Clarifications*, và rule liệt kê bản đồ playbook → bảng để tài liệu khớp code.
- Gộp thành một pipeline đưa `grep` vào đường errexit (bản cũ nằm trong process substitution nên không bị):
  `grep` trả 1 khi không khớp, nên cây tài liệu không có bảng nào sẽ làm script thoát trước khi in gì. Đã chặn
  bằng `|| true` cho riêng `grep`; lỗi perl vẫn nổi lên. **0.22.1 không dính lỗi này** — nó chỉ xuất hiện trong
  lúc làm 0.22.2.
- **`ASSUMPTION:` trong `openspec/changes/*/proposal.md` được gom lại.** Trước đây chỉ quét file task và `docs/`,
  nên giả định chưa xác nhận trong một proposal không hiện ở đâu cả — dù cùng dòng đó nằm trong file task thì có.
- **`kit-questions` nhanh hơn 32 lần trên repo nhiều tài liệu.** Bản vá locale ở 0.22.1 làm bước lọc nhận mọi file có
  bảng markdown, mà mỗi file tốn 2 process perl (`blank_md` + parser). Đo với 215 file docs: **5.08s** — và
  `kit-context` chạy nó ở **đầu mỗi phiên**. Giờ cả danh sách đi qua **một** process perl (tự blank comment/fence):
  **0.16s**, nhanh hơn cả 0.40s trước khi có lỗi locale.

## 0.22.1 — Sửa bộ đọc bảng Q&A: không bỏ sót câu tiếng Việt viết hoa, không nhầm cột "Answered by"

Năm lỗi của 0.22.0, tái hiện được trước khi sửa:

- **Cột `Answered by / date` bị dùng làm cột đáp án.** 0.22.0 khớp tên cột theo *tiền tố*, mà `Answered by` bắt đầu bằng `Answer`.
  Kết quả **ngược hẳn**: câu chưa trả lời (nhưng đã điền người) bị bỏ qua, câu đã trả lời lại bị báo là còn nợ. Giờ khớp theo
  **ranh giới từ** nên `Answered by` / `Questions answered` là cột khác, không được dùng.
- **Header tiếng Việt VIẾT HOA bị bỏ qua lặng lẽ.** Perl `/i` không fold được ký tự ngoài ASCII nếu chưa decode, nên `CÂU HỎI` /
  `TRẢ LỜI` không khớp — trong khi grep lọc file *có* khớp, nên file được mở rồi trả về 0 dòng. Đây là **đường mặc định**
  (`docs_language: vi`, header của `BRIEF.md`). Giờ decode UTF-8 nên hoa/thường đều đọc được.
- **Dòng của vòng sau, nối sau một dòng trống, bị mất.** Dòng trống không còn kết thúc bảng — đúng với điều rule dặn là cứ nối thêm dòng.
- **Bảng không có cột `#`**: mọi dòng đều hiện `#?`, không phân biệt được dòng nào. Giờ là `#row 1`, `#row 2`.
- **Bảng Q&A nằm ngay sau một bảng khác bị bỏ qua** (lỗi do chính bản vá "dòng trống" sinh ra): dòng trống giờ chỉ kết thúc bảng
  khi phía sau là một cặp header + dòng ngăn cách mới, nên vừa giữ được dòng nối của vòng sau, vừa nhận ra bảng mới.
- **Bước lọc file không còn phụ thuộc locale**: `grep -i` chỉ fold được ASCII dưới locale `C`/`POSIX`, nên `CÂU HỎI` bị loại
  trước khi parser kịp đọc. Giờ mọi file có bảng markdown đều đưa cho parser (đã decode UTF-8) quyết định — đo trên dự án
  thử: 0.40s, không chậm hơn trước.
- CHANGELOG 0.22.0 ghi "9 playbook" nhưng liệt kê 8; rule ghi bảng §2 của task có "three columns" trong khi template có 4
  (ba cột đầu mới là phần đọc theo vị trí). Đã sửa cả hai.

## 0.22.0 — Hỏi nhiều vòng: "hỏi tiếp" được, và nhớ xuyên phiên

> **Lưu ý nâng cấp:** `kit upgrade` thêm key `questions_per_round: 6` vào `.agent/project.yaml` và cài rule mới
> `.agent/rules/core/questions.md`. Template `docs/ba/BRIEF.md` và `docs/architecture/SOLUTION.md` §0 thêm cột `Vòng`/`Round`;
> file bạn đã sửa được giữ nguyên, bản mới nằm ở `*.kit-new` (bảng cũ vẫn chạy — `kit-questions` đọc theo **tên cột**, không theo vị trí).

Trước đây mỗi playbook hỏi **một lượt rồi dừng**, không có cách nào bảo "hỏi tiếp", và câu chưa trả lời trong
`docs/ba/BRIEF.md` / `SOLUTION.md` **không được ai gom lại** — hết phiên là mất dấu, phiên sau hỏi lại từ đầu.

- **Rule chung `.agent/rules/core/questions.md`** (mới): cỡ một vòng, câu đóng + đáp án đề xuất, **đánh số liên tục qua các vòng**
  (vòng 1 = 1…6, vòng 2 = 7…12), khi nào mở vòng mới, và **trigger của người**: *"hỏi tiếp" / "add more" / "thêm N câu"*.
  Không giới hạn số vòng — dừng khi đủ để viết tài liệu mà không phải đoán, không phải khi chạm một con số.
  Cấm hỏi lại câu đã có đáp án. 8 playbook (`kit-inception`, `kit-ba`, `kit-sa`, `kit-data`, `kit-analysis`, `kit-catalog`,
  `kit-devops`, `kit-appsec`) trỏ về rule này thay vì mỗi nơi chép một kiểu.
- **`questions_per_round` trong `.agent/project.yaml`** (mặc định 6): đổi một chỗ là mọi playbook đổi theo; người vẫn nói
  "thêm 10 câu" để ghi đè một lần.
- **`kit-questions` đọc bảng Q&A của tài liệu phỏng vấn** (`docs/ba/BRIEF.md`, `docs/architecture/SOLUTION.md` §0, và mọi bảng có
  cột câu hỏi + cột trả lời): dòng có câu hỏi mà chưa có đáp án giờ hiện ở `kit-context` đầu phiên và trong `STATE.md`
  (`--state`). Đây là phần làm nó **nhớ**: phiên mới biết còn nợ câu nào, hỏi tiếp thay vì hỏi lại.
  Nhận cột theo **tên** (`Câu hỏi`/`Question`, `Trả lời`/`Answer`) nên không phụ thuộc thứ tự cột, và không nhầm
  `Người trả lời / Ngày` thành cột đáp án.
- Playbook ghi câu hỏi vào bảng **ngay khi hỏi**, không đợi có đáp án — câu chỉ nằm trong chat là mất khi hết phiên.

## 0.21.0 — Mỗi môi trường là một Compose project riêng (ADR-0001)

> **Lưu ý nâng cấp:**
> - `kit-compose` giờ truyền `-p <project>`: **dev giữ tên trần**, `staging`/`prod` thành `<project>-staging` / `<project>-prod`.
>   Trước đây cả ba dùng chung một project, nên `--env staging up` **stop + recreate container của dev** và dùng chung named volume với dev.
> - **dev không cần migrate** — tên không đổi. `docker compose` gõ tay ở gốc repo đọc `name:` của base nên ra **đúng tên project đó**,
>   không sinh stack thứ hai; nhưng đó chỉ là chuyện tên: `build:`, `ports:` và mount nằm ở overlay dev mà `docker compose` trần không gộp,
>   nên **vẫn chạy dev bằng `kit-run up` / `kit-compose --env dev`**.
>   Nếu bạn từng chạy `--env staging|prod` trên project dùng chung thì nên `docker compose -p <project> down` một lần trước khi dùng tên mới,
>   nếu không sẽ tồn tại hai stack.
> - Tên project đọc từ `compose_project:` trong `.agent/project.yaml`, để trống thì lấy slug của `name:` — **đổi `name:` là stack đổi tên theo**.
>   Docker không tự migrate: `kit-compose` nhớ tên đã dùng ở `.agent/local/compose-project.<env>` và in sẵn lệnh `docker compose -p <tên-cũ> down`;
>   `kit-doctor` cũng báo. `kit upgrade` thêm key `compose_project:` (để trống) vào `project.yaml`.
> - `kit-compose project` in ra tên project đang hiệu lực; `kit-compose profiles` thêm cột `project=`.

- Quyết định và các phương án đã cân nhắc: **`docs/adr/0001-compose-project-name-per-environment.md`** (`-p` ở wrapper thay vì `name:` trong overlay —
  `-p` thắng mọi `name:` trong file nên đúng cả với repo mang compose sẵn có, với môi trường không có overlay, và dự án đã cài nhận fix qua
  `kit upgrade` mà không phải sửa file compose nào).
- **Nhật ký (`.agent/local/audit.jsonl`) che thêm 3 dạng secret không có `=`/`:` sau tên key:** cờ CLI tách bằng dấu cách
  (`mysql --password 'my db pass'`), `curl -u user:pass`, và tham số định danh (`aws configure set aws_secret_access_key 'AB CD EF'`).
  Chỉ nhận định danh **có `_` hoặc `-`**, nên `docker run -u 1000`, `kubectl get secret my-secret` và chữ "secret" trong câu văn giữ nguyên.

## 0.20.1 — Sửa theo review: giữ file người dùng đã sửa, che secret trong nhật ký, thống nhất phát hiện layout compose

> **Lưu ý nâng cấp:**
> - `kit init --local` **không còn sửa** `.claude/settings.json` nếu file đó đã được git theo dõi (`--local` hứa `git status` sạch, mà
>   `.git/info/exclude` không ẩn được file đã tracked). Kit in ra hướng dẫn merge tay; muốn có runtime hook của Claude Code thì cài lại không dùng `--local`.
> - Tắt một harness (`--harness none` …) giờ **chỉ xoá file còn y nguyên bản của kit**. File bạn đã sửa được giữ lại và liệt kê để tự xoá.
> - Khi repo có **nhiều Compose project độc lập** (ví dụ `compose.yaml` ở root và `platform/compose/core.yml`), `kit init` không còn đoán:
>   `compose_base` để trống kèm thông báo, bạn tự khai `compose_dir` / `compose_base` cho đúng một stack. File compose trong `tests/`,
>   `examples/`, `fixtures/`, `docs/` … không còn bị nhận vào `compose_base`.
> - `.agent/scripts/kit-compose --env dev` giờ tự nhận `compose.override.yaml` khi chưa khai `compose_override_dev` (đúng như `docker compose` vẫn làm);
>   `staging`/`prod` **không** kế thừa file này.
> - `require_project_context: true` giờ chặn task feature/fix cả khi `.agent/context/PROJECT.md` **không tồn tại** (trước đây chỉ chặn khi còn `TODO`).
> - `modules/openspec/setup.sh` báo lỗi khi `harnesses:` trong `kit.lock` không có harness nào được hỗ trợ; chỉ `harnesses: none` mới là bỏ qua có chủ ý.
> - `kit-doctor` báo ✗ khi dự án `--local` mất các dòng loại trừ trong `.git/info/exclude` (trước đây luôn báo OK).

- **An toàn file người dùng:** `kit upgrade`/`kit init` khi tắt harness chỉ xoá `.claude/*` khi so khớp **toàn bộ nội dung** với bản kit ship
  (trước đây một câu văn của kit trong `stack-*.md`, hoặc hình dạng `settings.json`, cũng đủ để xoá file đã có rule riêng của bạn).
- **Nhật ký (`.agent/local/audit.jsonl`):**
  - Secret trong ngoặc kép có dấu cách giờ bị che toàn bộ (`PASSWORD='hunter two three'`, `psql "password=my long secret"` — trước đây lọt nguyên văn);
    metadata bình thường của lệnh vẫn giữ.
  - `guard-bash` hỏi người cả khi agent ghi/xoá nhật ký bằng interpreter (`python3 -c …write_text()`, `node -e …writeFileSync`), xét theo từng
    đoạn pipeline nên đọc nhật ký (`tail audit.jsonl | python3 -m json.tool`, `cat`, `jq`, `kit-audit`) vẫn tự do.
- **Phát hiện layout Compose dùng chung một nguồn sự thật** (`kit-compose profiles`): `kit-ops-lint` và `kit-adopt-scan` không còn giữ bản sao hẹp hơn,
  nên overlay nằm dưới `compose_dir` đã khai, hoặc base `compose.yaml` tự phát hiện, không còn bị bỏ qua / báo thiếu sai.
- **`kit.lock`:** chạy lại `kit init` trên dự án đã có `project.yaml` giờ vẫn ghi `harnesses:` đã chọn, nên `kit upgrade` sau đó không xoá adapter vừa cài.
- **Lệnh & gate:**
  - `kit-board --json --timeline TASK-NNN` trả JSON (trước đây mất `--json` nếu đặt trước `--timeline`).
  - `kit-adr` ghi/đọc `decided_by:` như một YAML scalar — tên có `#` không còn bị cắt.
  - `kit-doctor` không còn tách `&&` bên trong tham số đã trích dẫn (`bash -c 'true && true'` không còn bị báo thiếu lệnh).
  - `kit-daily` phân biệt "đọc nhật ký lỗi" với "0 sự kiện"; `kit-context` nói rõ khi danh sách việc chờ người bị cắt ở 8 dòng;
    `kit-questions --state` không còn chết vì SIGPIPE trước khi ghi `STATE.md`.
  - `session-start` đọc `source` bằng JSON parser (JSON có newline không còn bị ghi nhầm thành `startup`).
  - `kit-task start --worktree` mang `PROJECT.md` đã điền (chưa commit) sang worktree mới.
  - `kit-dq cite` xét trọn một list item (citation xuống dòng vẫn hợp lệ) và nhận cả bullet `+` lẫn `1)`; `kit-dq query` băm đúng bản SQL vừa chạy.
  - `kit-task verify` (module `data`) kiểm lại báo cáo phân tích khi query được trích dẫn thay đổi, không chỉ khi file báo cáo đổi.
  - Plugin doctor của `devops` báo rõ khi thiếu CLI `docker compose` thay vì im lặng.

## 0.20.0 — Harness tự nhận diện, phân tích đề bài cho dự án mới, người quyết + nhật ký agent, preset data dùng được ngay

> **Lưu ý nâng cấp:** dự án cài mới có gate `require_project_context: true` — `kit-task start` từ chối task feature/fix khi `.agent/context/PROJECT.md`
> còn `TODO` (chạy `kit-inception` hoặc `kit-onboard` trước; task `docs`/`chore` không bị chặn). `kit upgrade` thêm key này với giá trị `false`, nên việc đang dở không bị chặn.
> Mặc định `--harness` đổi sang `auto`.
> Gate thứ hai `require_human_decisions: true` (dự án nâng cấp nhận `false`): `kit-task verify` đánh trượt ADR mà task đổi sang `accepted`/`rejected` nhưng thiếu `decided_by:`.
> Template ADR có thêm `decided_by:` và `decided:`. `audit_log: true` bật nhật ký cục bộ `.agent/local/audit.jsonl`.

- **Playbook `kit-inception` (core, mọi preset):** dự án mới đi từ ý tưởng → một lượt câu hỏi đóng có đáp án đề xuất → `PROJECT.md` (mục tiêu đo được, phạm vi không làm, câu hỏi mở), `GLOSSARY`, ADR cho lựa chọn khó đảo ngược → bàn giao `kit-ba` / `kit-sa` / `kit-data` / `kit-plan` (cái nào đang cài). `AGENTS.md` §0, "Next steps" của `kit init`, `kit-plan`, `kit-doctor` đều trỏ tới nó.
- **Playbook `kit-analysis` (module `data`):** câu hỏi → định nghĩa metric (catalog) → giả thuyết → query chỉ-đọc ở `analysis/<topic>/` → báo cáo `docs/data/analysis/` (`kit-new analysis "<câu hỏi>"`). Chống bịa số: `kit-dq query` lưu kết quả kèm sha256 của query (từ chối lệnh ghi và kết quả dài hơn `analysis_max_rows`, mặc định 200 — chỉ số tổng hợp); `kit-dq cite` bắt mỗi bullet dưới `## Findings` trích ≥ 1 query tồn tại, đã chạy và chưa sửa sau khi chạy. `kit-task verify` chạy `cite` trên các báo cáo phân tích mà task thay đổi.
- **Người quyết, agent đề xuất:**
  - Hook (`guard-files`, `guard-bash`) hỏi người khi agent định tự ghi `CONFIRMED:` hoặc đổi ADR sang `accepted`/`rejected`, qua Edit/Write/MultiEdit hay shell (`sed -i`, `>`, `perl -i` …), và khi gọi `kit-adr accept|reject` dưới bất kỳ dạng nào.
  - Lệnh mới **`kit-adr list|accept|reject`** (người chạy) ghi `status`, `decided_by` (mặc định `git user.name`), `decided`, ghi chú tuỳ chọn, cập nhật DECISIONS.md và ghi sự kiện `adr`.
  - `kit-task verify` có gate "decisions" và cảnh báo ADR của task còn `proposed`.
  - Playbook `kit-adr` và `rules/core/workflow.md` viết lại theo quy tắc này.
- **`kit-questions`:** gom mọi việc chờ người (câu hỏi §2 chưa trả lời, `ASSUMPTION:` chưa xác nhận trong task và `docs/`, ADR `proposed`) từ mọi task đang mở trên mọi nhánh. Với task đang làm, phần chưa commit cũng được tính, kể cả trong worktree riêng.
  - `--state` ghi vào `STATE.md` giữa marker và giữ dòng người tự viết; `--check` trả exit 1 khi còn việc mở; `--json`.
  - `kit-context` (đầu phiên) in mục "WAITING FOR THE HUMAN"; `kit-handoff` chạy `--state`.
- **Nhật ký agent `.agent/local/audit.jsonl`** (git-ignore, mọi worktree ghi chung vào log của worktree chính, che giá trị giống secret, cắt giá trị dài, xoay vòng ở 2 MB) ghi các sự kiện:
  - lệnh bị chặn / phải hỏi người (`blocked` / `asked`);
  - git hook từ chối commit/push (`gate_blocked`, mọi harness);
  - gate `require_project_context`;
  - file agent sửa (`edited`), file check fail, stop gate chặn, phiên agent bắt đầu;
  - các bước `kit-task` (new / start / checkpoint / rollback / review / verify pass-fail / finish / merged / revert / abandon);
  - quyết định ADR.
- **`kit-audit`** đọc nhật ký:
  - lọc theo `--task` / `--event` / `--since` / `--last`, hoặc `--json`;
  - `summary` đếm theo loại và theo task;
  - `timeline TASK-NNN` (= `kit-board --timeline`) gộp progress log, restore point, commit trên nhánh task và sự kiện audit theo thời gian, gom các lần sửa file liên tiếp thành một dòng.
  - `kit-daily` thêm mục "Guardrails & decisions": chỉ số đếm và quyết định ADR, không có lệnh hay đường dẫn.
- **`kit-doctor`** không còn báo "PROJECT.md still has TODOs" chỉ vì comment của template có chữ TODO.
- **`--harness auto` là mặc định** (thay cho `none` của bản đang phát triển và `all` của 0.19.0): nhận harness mà repo đã có (`.claude/`, `CLAUDE.md`, `.gemini/`, `GEMINI.md`, `.codex/`, `.agents/rules/`) hoặc CLI có trên PATH (`claude`, `gemini`, `codex`; `KIT_HARNESS_DETECT=repo` để bỏ qua PATH); không thấy gì → `none`. `kit upgrade --harness auto` thêm adapter cho dự án đã cài. `kit doctor` cảnh báo khi Claude Code / Gemini CLI có trên máy mà dự án thiếu adapter.
- **Preset:** `data` = `data`; `platform` = `devops security eng-skills`; `minimal` = chỉ core; `codegraph` không còn nằm trong preset nào (thêm bằng `--modules`/`kit add codegraph`). README cập nhật theo, và `regressions.sh` so bảng preset trong README với `kit list`.
- **Preset `data` không còn trỏ vào lệnh không tồn tại:** `kit-data`, `kit-da`, agent `data-engineer`, `rules/data/governance.md`, `data-deploy.md` và `release.md` chỉ nhắc `kit-new change`, `mp-grilling`, `docs/ba/`, `PII-REGISTER.md`, `kit-sec-scan`, `kit-new runbook` kèm điều kiện "when the … plugin is installed", và nêu cách làm khi thiếu plugin (task + `docs/data/` mang scope/AC; PII ghi trong data contract).
- **`kit add openspec` mang theo schema của module đã cài** (ví dụ `data-flow` của `data`) — trước đây chỉ có `kit-flow`.
- **`kit init --yes` không còn `pip install` vào Python toàn cục:** dev deps qua pip (stack `python`, `dbt`, framework `airflow`/`pyspark`) chỉ cài khi đang ở trong virtualenv; ngoài venv thì bỏ qua và in lệnh để chạy sau.
- **Siết guardrail (rà soát trước phát hành):**
  - `kit-dq` chỉ chạy **một** câu lệnh: `;` được kiểm trên SQL thô, nên cú pháp quote riêng của từng dialect (MySQL/Spark `` ` ``, Postgres `$$`, T-SQL `[…]`) không còn giấu được câu lệnh ghi thứ hai. Một `;` nằm trong string literal cũng bị từ chối. Comment `/* … */` và `''` trong string được chấp nhận.
  - `guard-files` so cả dòng chứa `CONFIRMED:`: đổi câu trả lời, hoặc đổi câu hỏi mà câu trả lời đó trả lời, đều phải hỏi người; dời dòng, tick checkbox, căn lại bảng thì không.
  - `guard-bash` hỏi cả khi ghi qua `perl -0pi` / `-p -i`, `sed -n -i`, `[g]awk -i inplace`, `| sponge`, `dd of=`, và với mọi lời gọi `kit-adr` không phải `list` / `--help` (kể cả có quote hay wrapper). Đọc file (`cat` / `ls` / `grep` …/kit-adr) và `2>/dev/null`, `2>&1` không còn bị hỏi.
  - Lệnh `.agent/scripts/kit-…` có tham số trong quote lại được tin cậy như trước. Trước đó `kit-new adr "… .env …"` bị chặn và `kit-task checkpoint "deploy …"` bị hỏi, vì biến `$1` bị reset.
  - Status ADR viết có quote (`status: "accepted"`) vẫn được tính là một quyết định ở hook, `kit-task verify`, `kit-questions` và `kit-adr`.
  - Nhật ký `.agent/local/audit.jsonl`: agent không được Edit/Write; xoá, cắt cụt hay ghi đè từ shell phải hỏi người.
  - `kit-task finish` chạy được với `--local` (khi `.agent/` nằm trong `.git/info/exclude`).
  - Trên repo không có remote, `kit init` giữ gitflow khi develop chỉ chậm hơn main do một lần merge release/hotfix `--no-ff`; chỉ commit làm thẳng trên main mới bị coi là develop đã cũ.
  - `kit-adr` ghi đúng cột Status trong DECISIONS.md khi title có `|`. `kit-dq cite` không còn nhận nhầm `docs/data/analysis/x.sql` là `analysis/x.sql`.
  - `kit-audit` / `kit-adr` báo lỗi rõ khi option thiếu giá trị; `kit-audit timeline` vẫn hiện commit của task đã merge và xoá nhánh (qua tag `kit/<id>/merged`); log xoay vòng dưới khoá.
  - `kit-dq cite` và `kit-questions` bỏ qua nội dung trong fenced code block; `kit-dq cite` nhận tiêu đề `## 1. Findings`.
- **Test:** `regressions.sh` quét mọi playbook/rule/checklist đã cài của preset `data`, `platform`, `minimal` — mọi `.agent/scripts/…`, `kit-new <kind>`, `kit-…`/`mp-…` phải tồn tại hoặc nằm trên dòng/mục có điều kiện.

## 0.19.0 — Model-Agnostic Defaults, Lean DE Preset, CI Opt-In & Compose Profiles
- **Model-agnostic mặc định:** `kit init` đổi mặc định `--harness` sang `all` (kèm chọn trong menu tương tác, kiểm tra hợp lệ `--harness`, không cài `.claude/` khi không chọn `claude`, xử lý đúng `harnesses: none` trong `openspec` và `kit-mcp`). Cảnh báo rõ khi tạo nhiều thư mục harness ở root.
- **CI/CD mặc định tắt (`--ci none|auto`):** mặc định `none` giữ sạch repo khỏi workflow/template CI sinh thêm mà vẫn giữ `git_provider` cho `kit-task`; truyền `--ci auto` để bật.
- **Preset `data` tinh gọn cho DE:** chỉ cài `data`, `openspec`, `codegraph` (bỏ `ba`, `sa`, `devops`, `security`, `eng-skills` thiên về app/software).
- **Cải tiến `kit-adopt-scan` / `kit-migrate` / `kit-onboard`:** bổ sung §10 kiểm tra trùng lặp (`Overwrite/Keep · Merge all · Kit-only`), audit độ tươi của docs so với codebase, và bước hỏi xác nhận trước khi xoá cấu trúc cũ.
- **Docker Compose theo Profile (`kit-compose`):** hỗ trợ cơ chế `base` + overlay `dev`/`staging`/`prod` (giống `application-{profile}.yml` của Spring) cho cả single-file Web (`compose.yaml` + `compose/compose.{dev,staging,prod}.yaml`) lẫn multi-base DE (`compose_dir`, `compose_base` trong `project.yaml`). Kèm whitelist `.env.*.example`, guard hook hỏi duyệt khi đụng `staging`/`prod`, và `kit-ops-lint` kiểm tra `config` đủ 3 profile + env key parity.
- **Tài liệu:** rút gọn `README.md` theo nhóm trọng tâm và tách lịch sử nâng cấp sang `CHANGELOG.md`.

## 0.18.0 — Core-Plugin Decoupling, Unified MCP & Parallel Execution
- **Tách lõi khỏi plugin (`core/` vs `modules/`):** `core/` không còn phụ thuộc cứng vào module tuỳ chọn. Mỗi module tự khai báo qua extension slots trong `.agent/plugins/<module>/` (`tools.tsv`, `doctor.sh`, `task.sh`, `context.sh`, `new-*.sh`, `ci-*.sh`, `claude-permissions.json`, `guard-files.rules`, `trace-paths`, `mcp.json`, `agent-summary.md`).
- **Dynamic `AGENTS.md`:** `kit init`, `kit add`, `kit upgrade` tự render mục plugin và playbook đang bật vào `AGENTS.md` theo đúng danh sách module đã cài (cài tối thiểu `--modules none` sẽ không còn nhắc tới skill/lệnh không tồn tại).
- **Unified MCP Registry:** chuẩn hoá khai báo MCP vào `.agent/mcp.json` và quản lý đồng bộ sang harness (`.mcp.json`, `.gemini/settings.json`) qua `.agent/scripts/kit-mcp status|sync`.
- **Thực thi song song:** thêm `kit-board --ready` (lọc task hết phụ thuộc, sẵn sàng chạy song song), playbook `kit-parallel`, và test runner song song `tests/run-all.sh`.

## 0.17.0 — Clean Root Layout & Multi-Harness
- **Làm sạch thư mục gốc dự án:** gom toàn bộ file nội bộ của kit vào `.agent/` (`.agent/githooks/`, `.agent/skills/`, `.agent/config/`, `.agent/context/agents/`) và `.claude/` (`.claude/CLAUDE.md` import `@../AGENTS.md`, `docs/GLOSSARY.md`). `kit upgrade` tự động di chuyển bố cục cũ từ bản < 0.17 và không tạo `.kit-new` giả.
- **Hỗ trợ đa harness (`--harness`):** cấu hình đồng bộ cho `claude`, `gemini` (`.gemini/settings.json`), `codex` / `antigravity` (`.agents/skills`, `.agents/rules/`), `dsh`, hoặc `all`.

## 0.16.0 — Vòng phản hồi nhanh (Inner-loop Hooks)
- Thêm hook `PostToolUse` (`.agent/hooks/post-edit.sh`) kiểm tra từng file ngay khi agent sửa; `kit upgrade` gộp hook vào `.claude/settings.json` và thêm khoá `check_file_<đuôi>` trống (in gợi ý — điền theo công cụ của dự án; dự án mới nhận sẵn giá trị mặc định).
- Thêm bước `test_fast` (`cmd_test_fast`, trống = bỏ qua); dự án mới có `stop_checks: format_check lint test_fast`, dự án nâng cấp giữ giá trị cũ; thêm `stop_repeat_max` (mặc định `3`).
- Sub-agent `code-reviewer`, `qa-engineer`, `data-engineer`, `devops-engineer` dùng `model: inherit` thay vì ghim `sonnet`.
- `kit-task new --help` in hướng dẫn dùng thay vì tạo nhầm file task.

## 0.15.0 — Deploy an toàn
- Không có gate mới.
- Module `data` thêm `.agent/checklists/data-deploy.md` (ngưỡng rollback, tạm dừng lịch, baseline, đối soát trước/sau).
- Mẫu runbook (module `devops`) thêm mục **Prerequisites and access** và **Stop and roll back when**; `release.md` yêu cầu chốt ngưỡng rollback trước khi deploy.

## 0.14.0 — Gitflow Guard & Nhánh chuẩn
- CI (`kit-ci guard`) kiểm tên nhánh theo `<type>/<TASK-NNN>-<kebab-case>` và hướng merge (vào `main` chỉ từ `release/*`, `hotfix/*`).
- Thêm loại nhánh `bugfix/`, `feat/`, `ci/`, `perf/`…; thêm `staging_branch`, `branch_types`, `branch_max_len` vào `project.yaml`.
- Project nâng cấp nhận `gitflow_enforce: warn` (cảnh báo) để tránh làm kẹt nhánh đang mở; project mới mặc định `block`. Nhánh từ bot (Dependabot, Renovate, nút Revert) được miễn qua `branch_exempt_regex`.

## 0.13.0 — Áp dụng vào repo có sẵn (`--mode existing`)
- `kit init` trên repo đã có commit mặc định chạy chế độ `--mode existing` (`--mode new` để cài đầy đủ) và lưu `mode:` vào `kit.lock`.
- `kit upgrade` nhớ lệnh kit đã sinh trong `.agent/kit.cmds`: `cmd_*` chưa chỉnh sửa sẽ cập nhật theo kit mới, `cmd_*` đã sửa được giữ nguyên.
- Thêm `kit upgrade --mode existing`, playbook `kit-migrate` và `.agent/scripts/kit-adopt-scan`.

## 0.12.0 — Hỗ trợ GitLab & Tích hợp hook manager có sẵn
- Tự nhận Git host (`--provider github|gitlab|none|auto`), hỗ trợ `.gitlab-ci.yml` / `.gitlab-ci.kit.yml`, MR/issue templates, `glab mr create`, và `kit-task sync` / `pull` với `GITLAB_TOKEN`.
- Tách logic CI chung vào `.agent/scripts/kit-ci` để GitHub Actions và GitLab CI dùng chung một bộ luật.
- Hỗ trợ `--hooks auto|kit|keep` (giữ Husky, lefthook, pre-commit framework và chain qua `.agent/scripts/kit-hook`).
- Tách module `perf` khỏi `devops`. Repo có sẵn chưa có `develop` mặc định dùng trunk-based.

## 0.11.0 — Anti-drift Gates & Traceability
- Thêm versioning cho task (`template: 2` trong frontmatter) để không làm kẹt task đang làm dở trước nâng cấp.
- Thêm `.agent/scripts/kit-trace` (bắt id UC/US/BR/FR/ADR bị bịa, story thiếu AC, `ASSUMPTION:` chưa thành `CONFIRMED:`).
- Chuyển skeleton framework sang `.agent/stack/<stack>/skeletons/<framework>/`.
