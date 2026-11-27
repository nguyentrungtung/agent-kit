# Changelog — agent-kit

Lịch sử các thay đổi quan trọng và lưu ý khi nâng cấp qua `kit upgrade <dir>`.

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
