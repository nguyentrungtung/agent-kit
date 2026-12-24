# agent-kit — Harness chuẩn hoá quy trình cho AI Coding Agent

`agent-kit` là bộ khung **model-agnostic** (không phụ thuộc vào một model hay IDE cụ thể nào) giúp AI coding agent làm việc có kỷ luật, đúng convention ngôn ngữ và an toàn trên git/CI. Chạy `kit init` ở dự án của bạn để **chỉ cài đúng stack, module và harness bạn cần** — không nhồi rác từ các ngôn ngữ khác.

- Cẩm nang thực hành chi tiết từ A–Z: **[USER_GUIDE.md](USER_GUIDE.md)**
- Lịch sử phiên bản & lưu ý nâng cấp: **[CHANGELOG.md](CHANGELOG.md)**

---

## 1. Cài đặt nhanh

### Bước 1: Cài CLI một lần trên máy
```bash
git clone https://github.com/nguyentrungtung/agent-kit.git ~/agent-kit
sudo ln -sf ~/agent-kit/kit /usr/local/bin/kit
kit list
```

### Bước 2: Gắn vào dự án
```bash
# Menu tương tác (tự nhận diện stack, chọn module, Docker service, AI harness)
kit init /path/to/project

# Hoặc chạy thẳng không hỏi (--yes = mặc định, không cài global tools trừ --install-tools)
kit init . --stack php::laravel --modules ba,sa,devops,codegraph --services mysql,redis --yes
kit init . --stack java-maven:backend:spring,node:frontend:react --services postgres,redis --lang en --yes

# Chỉ cấu hình cho một số harness cụ thể (mặc định: auto — xem §2)
kit init . --harness claude,codex,gemini --yes

# Quản lý sau khi cài
kit add serena              # thêm module vào dự án đã cài
kit remove openspec         # gỡ module (giữ nguyên file bạn đã sửa trừ khi --force)
kit doctor . --run          # kiểm tra cấu hình, tool thiếu và chạy thử quality gates
kit tools . install         # chỉ cài các CLI tool còn thiếu (giữ nguyên tool đã có)
kit upgrade .               # nâng cấp bản kit mới (file bạn đã sửa giữ nguyên, bản mới ở *.kit-new)
```

---

## 2. Model-Agnostic: Dùng với mọi AI Agent / Harness

`agent-kit` giữ **một nguồn sự thật duy nhất** (`AGENTS.md` + `.agent/rules/` + `.agent/skills/` + `.agent/mcp.json`). Không có model hay công cụ nào bị chặn; mọi harness đều dùng chung quy trình, git hooks và CI gates như nhau.

| Harness | Đọc luật & ngữ cảnh từ | Playbook (Skills) | Hàng rào kiểm soát |
|---|---|---|---|
| **Claude Code** | `.claude/CLAUDE.md` → `AGENTS.md`, `.claude/rules/` | `.claude/skills/` + sub-agents `.claude/agents/` | Git hooks + CI + native runtime hooks (`.claude/settings.json` + `guard-mcp.sh`) |
| **Codex CLI** | `AGENTS.md` | `.agents/skills/` → `.agent/skills/` | Git hooks + CI + native runtime hooks (`.codex/hooks.json` via `harness-adapter.sh`) + CLI sandbox |
| **Gemini CLI** | `AGENTS.md` (qua `.gemini/settings.json`) | `.agent/skills/` (bật `/trust` cho thư mục dự án) | Git hooks + CI + native runtime hooks (`BeforeTool`/`AfterTool` trong `.gemini/settings.json`) |
| **Antigravity** | `AGENTS.md`, `.agents/rules/stack-*.md` (`trigger: glob`) | `.agents/skills/` → `.agent/skills/` | Git hooks + CI + native runtime hooks (`.agents/hooks.json` via `harness-adapter.sh`) |
| **dsh / Agent khác** | `AGENTS.md` hoặc output của `.agent/scripts/kit-context` | Mở trực tiếp `.agent/skills/<tên>/SKILL.md` | Git hooks + CI |

> [!NOTE]
> **Bảo vệ đồng nhất đa harness (từ 0.29):**
> Toàn bộ luật cứng (chặn secret, cấm push/commit vào nhánh bảo vệ, Conventional Commits, format/lint/typecheck/arch/test, `kit-trace`, `kit-task verify`) đều chạy bằng **Git Hooks (`.agent/githooks/`) + CLI scripts + CI (`kit-ci`)**, áp dụng bình đẳng cho **mọi model và mọi lập trình viên**.
> Bên cạnh đó, cả 4 harness chính (**Claude Code**, **Antigravity**, **Gemini CLI**, **Codex CLI**) đều có **native runtime hooks** (`guard-bash.sh`, `guard-files.sh`, `guard-mcp.sh`, `post-edit.sh`, `stop-gate.sh` nối qua `.agent/hooks/harness-adapter.sh`) — chạy `kit doctor` để xem ma trận bảo vệ của từng harness.
>
> Mặc định `kit init` dùng **`--harness auto`**: bật adapter cho harness mà repo đã có (`.claude/`, `CLAUDE.md`, `.gemini/`, `GEMINI.md`, `.codex/`, `.agents/rules/`) hoặc có CLI trên máy (`claude`, `gemini`, `codex`; đặt `KIT_HARNESS_DETECT=repo` để bỏ qua PATH). Không thấy gì → `none`: root gọn chỉ `.agent/` + `AGENTS.md`, và `kit doctor` cảnh báo nếu sau này máy có Claude Code / Gemini CLI mà thiếu adapter. Chỉ định rõ bằng `--harness claude`, `--harness claude,antigravity,gemini,codex`, `--harness all` hoặc `--harness none`; thêm/gỡ sau bằng `kit upgrade . --harness <list>`.

---

## 3. Kiến trúc & Quy trình làm việc

### 4 lớp bảo vệ độc lập chat memory
```
1. NGỮ CẢNH & BỘ NHỚ  │ AGENTS.md · .agent/context/ · .agent/memory/ (STATE, DECISIONS, LESSONS) · .agent/tasks/
2. QUY TRÌNH PLAYBOOK   │ .agent/skills/*/SKILL.md (inception | onboard → ba → sa → plan → task → testcases → review → security → handoff)
3. HÀNG RÀO MÁY CHẶN    │ .agent/githooks/ (mọi harness) · runtime hooks (Claude) · CI .agent/scripts/kit-ci
4. GITFLOW & ROLLBACK   │ nhánh theo task · checkpoint tag (cp-N) + backup branch · revert PR
```

### Vòng đời 1 task chuẩn (`.agent/rules/core/workflow.md`)
```
Ý tưởng / Code có sẵn
   │
   ▼
kit-inception (dự án mới) hoặc kit-onboard (repo cũ) ─▶ kit-ba ─▶ kit-sa ─▶ kit-plan (OpenSpec change + TASK-NNN)
   │
   ▼  ┌─────────────── 1 session = 1 Vertical Slice (≤ size_loc_m, mặc định 2000) ───────────────┐
kit-task start TASK-NNN [--worktree]  ──▶ nhánh <type>/TASK-NNN-slug + restore point base      │
   │  1 Hiểu & Hỏi rõ (ASSUMPTION → CONFIRMED) → 2 Giải pháp → DỪNG: người duyệt (plan-ok)      │
   │  3 Test trước (đỏ)                                                                         │
   │  4 Code + kit-run check + kit-task checkpoint "…"   (sai hướng → kit-task rollback)        │
   │  5 kit-testcases → kit-review → kit-security → kit-task verify → kit-task finish (PR)      │
   └────────────────────────────────────────────────────────────────────────────────────────────┘
   ▼
Người review & merge PR ─▶ kit-task merged TASK-NNN  (archive vào .agent/tasks/archive/ & openspec/specs/)
```

- **Chống trôi / ảo giác (`kit-task verify` & `kit-trace`):** kiểm tra đủ các mục trong file task, mọi AC đã có test thật trỏ tới `path::tên_test`, không có ID bịa (`UC/US/BR/FR/ADR`), không còn `ASSUMPTION:` chưa được người xác nhận thành `CONFIRMED:`.
- **Phân tích trước, code sau (từ 0.25):** task mới (`template: 3`) có `size: S|M|L`. Size M: agent viết §1 (kèm số liệu đã đo, có nguồn), §2, §3 đủ năm mục (Approach · Alternatives considered · Touches · Risks · Slices), AC dạng *Given/When/Then* (hoặc *Cho/Khi/Thì*) và test plan, rồi **dừng** và hỏi "Approve this plan?". Người đồng ý trong chat → agent chạy `kit-task plan-ok TASK-NNN --by "<tên>"` → Claude Code hiện hộp xin quyền, người bấm **Allow** là duyệt (ghi ai, lúc nào). Người cũng có thể tự chạy lệnh trong terminal. Trên Claude Code, sửa code khi chưa có task hoặc kế hoạch chưa xong thì hook hỏi người (`plan_gate: ask|off`). Hook Stop đếm số dòng đổi: vượt `checkpoint_max_loc` (mặc định 500) từ restore point gần nhất thì đòi checkpoint, vượt ngân sách size (`size_loc_s` 300 · `size_loc_m` 2000, từ 0.26; chỉnh trong `.agent/project.yaml`) thì bắt dừng mở rộng phạm vi và hỏi người. Task size L không `start` được, phải tách bằng `kit-plan`. Harness không có hook thì dùng `kit-task plan-check <file>` và `kit-task size`.
- **Tài liệu sống sau mỗi task (từ 0.27):** task mới (`template: 4`) có bảng **Docs impact** ở §7: tài liệu module (`docs/modules/<module>.md`, tạo bằng `kit-new module-doc`), data model, API, bảo mật, glossary, kiến trúc, bài học, ADR. Mỗi dòng ghi file đã sửa trong nhánh, hoặc `n/a — <lý do>`. Task size S được để trống cả bảng. Với task feature/fix/refactor, `kit-task verify` chặn khi còn dòng trống, thiếu mục, khi dòng ghi tên file mà nhánh không sửa, và khi review có BLOCKER/MAJOR mà `LESSONS.md` không đổi (bản cài `--local` chỉ cảnh báo phần LESSONS, vì `.agent/` không nằm trong git). Task chore/docs không bị hai gate này kiểm. `kit-task finish` tự ghi daily hôm nay vào PR; `kit-daily --missing` viết bù những ngày có commit mà chưa có báo cáo.
- **Duyệt từ điện thoại (Remote Control):** dòng `!lệnh` gửi từ app điện thoại hay ô chat VS Code chỉ thành tin nhắn, không chạy shell — nên đừng bảo người "tự chạy lệnh". Luồng trên dùng hộp xin quyền: Remote Control chuyển hộp đó sang điện thoại, và rule `ask` của `.claude/settings.json` vẫn hỏi cả ở auto mode lẫn bypassPermissions. Bật thông báo: `/config` → *Push when actions required*.
- **Cách giao việc cho agent:** giao từng task một, nói rõ điểm dừng, ví dụ *"TASK-012: thêm nguồn X lên Bronze. Làm theo kit-task, dừng sau bước 3 để tôi duyệt."* Prompt kiểu *"làm hết"* là việc size L: bảo agent chạy `kit-plan` trước.
- **Người quyết, agent đề xuất:** chỉ người mới được ghi `CONFIRMED:` hay chấp nhận / từ chối ADR. Hook hỏi người khi agent định tự ghi, dù qua Edit/Write hay shell. Người quyết bằng `.agent/scripts/kit-adr accept|reject <NNNN>`: lệnh này ghi `decided_by:` / `decided:` và cập nhật DECISIONS.md. `kit-task verify` đánh trượt ADR mà task đổi sang `accepted` nhưng thiếu `decided_by:` (`require_human_decisions`).
- **Việc đang chờ người:** `.agent/scripts/kit-questions` gom câu hỏi §2 chưa trả lời, `ASSUMPTION:` chưa xác nhận và ADR `proposed` từ mọi task đang mở trên mọi nhánh. Danh sách hiện ngay đầu mỗi phiên (`kit-context`), và `kit-handoff` ghi nó vào `STATE.md` (`--state`).
- **Nhật ký & lịch sử:** `.agent/local/audit.jsonl` (git-ignore, theo máy) ghi lệnh bị chặn, lệnh phải hỏi người, git hook từ chối commit/push, file agent sửa, các bước của task và quyết định ADR; giá trị giống secret được che. Xem bằng `.agent/scripts/kit-audit [--task ID] [--event blocked,asked]`, `kit-audit summary`, hoặc `kit-audit timeline TASK-NNN` (= `kit-board --timeline`), là dòng thời gian gộp progress log, restore point, commit và sự kiện của một task.
- **Chạy song song an toàn:** dùng `.agent/scripts/kit-board --ready --json` lọc các task không phụ thuộc nhau và chạy mỗi agent trên một worktree riêng (`kit-task start TASK-NNN --worktree`), theo playbook `kit-parallel`.

---

## 4. Stack, Module & Lệnh chính

### Stack được hỗ trợ
Mỗi stack cài đúng file config tool chuẩn cộng đồng vào component (monorepo: `path=stack+framework`, ví dụ `java-maven:backend:spring,node:frontend:react`).

| Stack | Format / Lint / Typecheck | Architecture Test (`kit-run arch`) | Framework overlay |
|---|---|---|---|
| `php` | PHP-CS-Fixer `@PER-CS2.0`, PHPStan lv 8 | deptrac | `laravel` (Pint, Larastan), `symfony` |
| `java-maven` / `java-gradle` | Spotless (google-java-format), Checkstyle | ArchUnit (`ArchitectureTest`) | `spring` |
| `node` | Prettier, ESLint `strict-type-checked`, `tsc --noEmit` | dependency-cruiser | `react`, `nestjs` |
| `python` | Ruff (format + lint), mypy `--strict` | import-linter | `fastapi`, `django`, `airflow`, `pyspark` |
| `go` | `gofmt` / `gofumpt` / `goimports`, `golangci-lint`, `-race` | depguard (snippet) | — |
| `rust` | `rustfmt` (style edition 2024), `clippy -D warnings`, `cargo check` | layer gate theo crate graph (`arch-layers.sh` snippet) | `axum` |
| `dotnet` | `dotnet format`, Roslyn analyzers | NetArchTest (snippet) | — |
| `dbt` | SQLFluff, `dbt parse`, `dbt build --target ci` (DuckDB) | `dbt_project_evaluator` | contract `enforced` |
| `generic` | Điền trong `kit-onboard` | — | — |

#### Khung kiến trúc cho dự án Rust (stack `rust` + framework `axum`)
Khác Java/Spring, axum **không** cho sẵn DI, ORM hay cấu trúc theo convention — nó chỉ là routing trên tower/hyper. Nên khung
thư mục và hướng phụ thuộc phải do bạn dựng, và `kit-new module` dựng sẵn theo một trong hai kiểu:

| `--style` | Cây thư mục | Dùng khi |
|---|---|---|
| `modular` (mặc định) | Một **crate cho mỗi module** trong Cargo workspace: `crates/modules/<m>/src/{api,application,domain/ports,infrastructure}` + `apps/api` (binary mỏng giữ Router) + `crates/shared-kernel`, `crates/platform` | Mặc định cho service thật. Ranh giới module = ranh giới crate, nên **compiler** chặn vi phạm thay vì review |
| `layered` | Một crate, chia theo tầng: `src/{api,application,domain/ports,infrastructure}/<module>` | Service nhỏ vài module. Chuyển sang `modular` khi hai module bắt đầu với vào ruột nhau |

Tên crate là `kebab-case`, còn module path Rust là `snake_case` — `kit-new module "order items"` tạo `crates/modules/order-items/`
nhưng `src/domain/order_items/`.

**Sau `kit init` cần làm một lần** (`kit-doctor` liệt kê các snippet còn phải merge):
0. `kit-new module` chỉ tạo **thư mục**. Tạo manifest cho từng crate bằng `cargo init --lib <dir>` (`init`, không phải `new` —
   thư mục đã tồn tại), `cargo init --bin apps/api` cho binary, rồi khai báo chúng trong `[workspace] members`. Thiếu bước này
   thì mọi lệnh cargo đều lỗi vì workspace trỏ tới member không có manifest. Xoá luôn `println!` mà `cargo init --bin` sinh ra:
   bảng lint đặt `print_stdout = "deny"` nên để nguyên là không biên dịch được (log bằng `tracing`).
1. Merge `.agent/stack/rust/snippets/Cargo-lints.toml` vào `Cargo.toml`. Workspace thì đổi thành `[workspace.lints.*]` **và thêm
   `[lints] workspace = true` vào TỪNG member** — member nào thiếu dòng này sẽ **không được lint** mà không báo gì.
2. Dùng `.agent/stack/rust/snippets/Cargo-workspace.toml` cho `Cargo.toml` gốc (version dùng chung, `resolver = "3"`, profile release).
3. Ghim toolchain: copy `.agent/stack/rust/snippets/rust-toolchain.toml` ra gốc repo.
4. Cài tool: `cargo install cargo-deny cargo-llvm-cov --locked`.

**Cổng kiến trúc (tuỳ chọn):** copy `.agent/stack/rust/snippets/arch-layers.sh` thành `scripts/arch-layers.sh`, sửa `RULES`, rồi đặt
`cmd_arch: bash scripts/arch-layers.sh` trong `.agent/project.yaml`. Nó đọc `cargo metadata` và chặn cạnh phụ thuộc sai giữa các
crate (ví dụ `crates/shared-kernel` không được chạm `sqlx`/`axum`), chỉ xét dependency thường — dev/build dependency được phép.

**Hai điểm dễ nhầm:** `rustfmt.toml` đặt `edition`/`style_edition` = `2024`; crate còn ở edition 2021 phải sửa **cả hai** về `"2021"`.
Và stack này **không** có gate `check_file` — `rustfmt` gọi trực tiếp đi theo `mod foo;` sang file con, nên sửa một module đang khai
báo file con chưa viết sẽ lỗi "couldn't read" và chặn lượt vì một file agent không hề chạm; format vẫn được chặn ở `kit-run check`.

### Module (Plugin) & Preset
Preset chọn sẵn bộ module: **`app`** (mặc định), **`data`**, **`platform`**, **`minimal`**. Có thể thêm/bớt bằng `--modules`, `kit add <module>`, hoặc `kit remove <module>`.

| Module | Preset có sẵn | Chức năng chính |
|---|---|---|
| `ba` | `app` | `kit-ba` theo BABOK (use case, story, wireframe, RTM), `kit-diagram`, kiểm tra render Mermaid/PlantUML (`kit-run docs`) |
| `sa` | `app` | `kit-sa` & `kit-datamodel`: chất lượng kiến trúc, ADR, C4, thiết kế DB & skeleton module (`kit-new module`) |
| `devops` | `app`, `platform` | `kit-devops`, Dockerfile/compose catalog (`kit-run up\|down\|logs`), lint hạ tầng (`kit-run ops`), GitHub & GitLab Free CD (`.gitlab/ci/cd.yml`, `renovate.json`) & runbook |
| `security` | `app`, `platform` | `kit-appsec`: threat model (STRIDE), ASVS, PII (Luật 91/2025/QH15), SBOM (`kit-run sbom`), ZAP baseline |
| `codegraph` | Tuỳ chọn | Index code & đăng ký MCP CodeGraph (`profile: core`, read-only) vào `.agent/mcp.json` |
| `context7` | Tuỳ chọn | Tra cứu tài liệu thư viện cập nhật qua Context7 MCP Streamable HTTP (`profile: core`, read-only) |
| `browser-qa` | Tuỳ chọn | Chrome DevTools MCP (`--headless --slim`, `profile: ui-debug`, chỉ `localhost`) + quy tắc E2E nhẹ token |
| `postgres-mcp` | Tuỳ chọn | Postgres MCP chế độ `restricted` read-only (`profile: db`, yêu cầu `KIT_DEV_DB_RO_URI` localhost); bổ trợ CLI đọc schema/explain `kit-db` |
| `openspec` | `app` | OpenSpec 2.1.1 + schema `kit-flow`, archive cùng PR; dự án `data` thêm bằng `kit add openspec` (mang theo schema `data-flow`) |
| `eng-skills` | `app`, `platform` | 13 engineering skill (`mp-*` từ mattpocock/skills v1.3.2): grill, domain-modeling, TDD, debug, code-review, retro |
| `api` | `app` | `kit-api`: OpenAPI 3.1 contract-first, Spectral (`kit-run api`), `cmd_apigen` + auto `.gitattributes` `linguist-generated=true`, oasdiff chặn breaking change |
| `perf` | `app` | Test tải k6 (`perf/smoke.js`, `kit-run perf`) theo ngưỡng SLO |
| `data` | `data` (gọn cho DE) | `kit-data`, `kit-da`, `kit-catalog`, `kit-analysis`: schema `data-flow`, Kimball, data contract, SQL DQ check (`kit-dq`), phân tích mà mọi con số trích query đã chạy (`kit-dq query`/`cite`), đo độ phủ docs dbt (`kit-doc-coverage`) |
| `serena` | Tuỳ chọn | Đăng ký Serena LSP qua MCP ở chế độ chỉ đọc (`--context ide --mode planning`, `profile: lsp`) |
| `obsidian` | Tuỳ chọn | Kho tri thức **xuyên dự án** trong Obsidian vault (ngoài repo): `kit-kb search` khi bắt đầu task, thu bài học hằng đêm, chắt lọc có người duyệt (`/kit-kb`) |
| `ui-design` | Tuỳ chọn | Skill `apple-design`: rà soát và dựng giao diện theo hướng dẫn của Apple, gồm Liquid Glass (từ dickwu/apple-design-skill, MIT) |

#### Kho tri thức xuyên dự án (module `obsidian`)
Tài liệu dự án **vẫn ở trong dự án** (`.agent/memory/`, `docs/adr/`, `docs/`). Vault Obsidian cá nhân chỉ giữ tri thức dùng được ở
**nhiều** dự án: bài học, pattern, runbook. Vault là Markdown thuần, nên không cần mở app Obsidian.

| Bước | Ai / khi nào | Lệnh | Kết quả |
|---|---|---|---|
| Thu gom | Script, hằng đêm (launchd, chạy bù khi Mac thức) hoặc tay | `kit-kb harvest` | Dòng mới của `LESSONS.md` + ADR `accepted` của mọi repo đã `register` → `00-inbox/harvest-<ngày>.md`. Không dùng LLM; secret bị giữ lại, tên khách hàng (`kb-redact`) bị che |
| Chắt lọc | Agent + **bạn duyệt** | `/kit-kb` (playbook) | Gộp bài học trùng giữa các repo, viết thành note chung chung, chỉ ghi vào `20-knowledge/` khi bạn đồng ý |
| Nhớ lại | Tự động | `kit-task start`, `kit-context --topic <tag>` | Liệt kê tối đa 5 note khớp tag của task (không chèn vào brief đầu phiên) |
| Nâng cấp | Định kỳ | `kit-kb stale` · `kit-kb verify` | Note quá 180 ngày chưa kiểm lại; bài học lặp ở ≥ 3 dự án → đề xuất rule cho agent-kit qua PR |

Cài một lần trên máy: `kit add obsidian` → `.agent/scripts/kit-kb init <vault>` → `kit-kb register` (mỗi dự án) →
`kit-kb schedule install --at 02:30`. Repo hoặc vault nằm trong `~/Desktop`, `~/Documents` hay iCloud thì job chạy đêm cần cấp
**Full Disk Access** cho `/bin/bash`, nếu không sẽ không đọc được (`kit-kb status` báo `cannot read`).

### Lệnh hay dùng

| Nhóm | Lệnh chính | Mục đích |
|---|---|---|
| **Dự án** | `kit init` · `kit add` · `kit remove` · `kit doctor [--run]` · `kit upgrade` | Cài đặt, thêm/gỡ module, khám bệnh môi trường, nâng cấp |
| **Compose Profiles** | `.agent/scripts/kit-compose [--env dev\|staging\|prod] <cmd\|profiles\|project>` | Ghép `base` + overlay môi trường (`Application-{profile}` style); mỗi env là một Compose project riêng (dev tên trần, `staging`/`prod` có hậu tố) nên không đụng container/volume của dev |
| **Task & Song song** | `.agent/scripts/kit-task new\|start\|sync-base\|checkpoint\|rollback\|verify\|finish\|merged\|cleanup` | Vòng đời task, worktree (`--worktree`), đồng bộ base + Flyway/apigen, backup & mở PR/MR |
| **Forge & CI/CD** | `.agent/scripts/kit-forge mr\|ci-watch\|ci-lint\|web-url` · `kit-ci guard-integrity\|guard\|scope\|task-gates` | Làm việc thống nhất trên GitHub (`gh`) và GitLab Free/CE (`glab` / REST API v4) |
| **Board & Sync** | `.agent/scripts/kit-board [--ready] [--json\|--html]` · `kit-task sync\|pull` | Kanban từ các nhánh task, đồng bộ GitHub/GitLab Issues |
| **Kiểm soát & Lịch sử** | `.agent/scripts/kit-questions [--state]` · `kit-adr list\|accept\|reject\|supersede` · `kit-audit [summary\|timeline TASK-NNN]` | Việc chờ người trả lời, người quyết ADR, nhật ký lệnh bị chặn / hỏi người / bước task |
| **Chất lượng & Truy vết** | `.agent/scripts/kit-run [--component <c>] check\|ci\|coverage\|dup\|docs\|sbom` · `kit-trace [--strict]` | Chạy quality gate (cả repo hoặc riêng từng component, mặc định `TZ=UTC`) và kiểm tra chéo tài liệu/ID/Flyway |
| **Ngữ cảnh, MCP & DB** | `.agent/scripts/kit-context [--topic <t>]` · `kit-mcp status\|sync\|profile` · `kit-db schema\|explain` · `kit-daily` | Nạp context, quản lý profile MCP đa harness, tra cứu schema/EXPLAIN Postgres chỉ đọc, báo cáo ngày/tuần |
| **Tài liệu & Phát hành** | `.agent/scripts/kit-new <task\|change\|testplan\|adr\|usecase\|story\|doc>` · `kit-release` | Sinh tài liệu theo template, plan/tag bản phát hành |

---

## 5. Đưa vào dự án thực tế & Tuỳ biến

- **Áp dụng vào repo có sẵn (`--mode existing`, tự động khi repo đã có commit):**
  - Không ghi đè file của bạn (bản của kit đặt cạnh là `*.kit-new`).
  - **Không áp đặt công cụ repo chưa dùng:** thiếu mypy, sqlfluff, eslint hay `profiles.yml` target `ci` thì để trống `cmd_*`, không tự nhồi file config rác; lấy đúng cờ CI sẵn có (như `pytest --ignore=...`).
  - Tự nhận **trunk-based** nếu repo chưa có nhánh `develop`; nhận diện config ở thư mục cha để không đặt bản trùng gây đè cấu hình; cảnh báo nếu `.gitignore` của bạn đang ẩn file kit.
  - **Docker Compose sẵn có:** kit chỉ nhận một stack — file trong `tests/`, `examples/`, `fixtures/`, `docs/` bị bỏ qua, và nếu thấy **nhiều Compose project độc lập** thì để trống `compose_base` kèm thông báo để bạn tự khai `compose_dir` / `compose_base` (ghép lẫn nhau sẽ khiến service trùng tên đè nhau). `compose.override.yaml` theo quy ước vẫn được dùng làm overlay `dev` (như `docker compose`), không áp cho `staging`/`prod`.
  - **`--local` (giữ kit trên máy bạn):** file kit đã được git theo dõi thì không bị sửa — ví dụ `.claude/settings.json` có sẵn trong repo sẽ được giữ nguyên và kit in hướng dẫn merge tay, vì `.git/info/exclude` không ẩn được file đã tracked.
  - Sau khi cài, yêu cầu agent chạy **`kit-migrate`** (quét qua `kit-adopt-scan` để gộp luật agent cũ) rồi **`kit-onboard`** (đọc CI và điền ngữ cảnh).
- **Git Host, CI/CD & Hook Manager có sẵn:**
  - Tự nhận **GitHub** hoặc **GitLab** cho `git_provider` (chỉ định bằng `--provider` hoặc alias `--forge`, dùng chung qua `lib-forge.sh` / `kit-forge` cho `kit-task sync/pull/finish`). **Mặc định `--ci none` (tắt sinh file CI/CD)** để không đụng pipeline sẵn có; truyền `--ci auto` để sinh đầy đủ pipeline GitHub Actions hoặc **GitLab Free/CE** (job riêng `kit-quality-<comp>` theo từng component với image/cache/DinD + MR widgets, bộ template `.gitlab/ci/{base,guard,quality,security,cd}.yml`, `renovate.json`, và cổng `guard-integrity` chạy inline trước script trên PR/MR).
  - Giữ **Husky / lefthook / pre-commit framework** sẵn có qua `--hooks auto|keep`, chỉ gọi nối `.agent/scripts/kit-hook`.
  - **Bắt buộc trên server:** Bật **Branch Protection / Ruleset** (`main`, `develop`, yêu cầu PR/MR + required status checks `guard`, `quality`, `security`, cấm force push) và **Secret scanning + Push protection**, vì git hook cục bộ luôn có thể bị vượt qua bằng `--no-verify`. **Lưu ý về cổng `guard-integrity` inline trên CI:** với `pull_request` (GitHub) hoặc MR pipeline (GitLab), file workflow được nạp từ nhánh PR/MR nên bước inline giúp kiểm sớm khi workflow còn nguyên vẹn, nhưng **chỉ** required status check theo tên không chặn được một PR/MR tự sửa `.github/workflows/` hoặc `.gitlab-ci*.yml` để xoá bước đó — hãy bổ sung **branch ruleset / org required workflow được quản trị độc lập** hoặc quy tắc **CODEOWNERS** bắt buộc Maintainer duyệt mọi thay đổi trên `.github/workflows/`, `.gitlab-ci*.yml`, `.gitlab/ci/` và `.agent/`.
- **Tuỳ biến nhanh:** Chỉnh lệnh, `protected_regex`, `prepush_checks`, `stop_checks`, `coverage_min` trong `.agent/project.yaml`; thêm luật riêng dự án ở `AGENTS.md` §7 hoặc `.agent/context/CONVENTIONS.md`.

---

## 6. Cấu trúc dự án & Mở rộng `agent-kit`

### Cấu trúc sau khi chạy `kit init`
Thư mục gốc dự án được giữ gọn tối đa — phần vận hành nằm trong `.agent/`:
```
AGENTS.md  .env.example  .gitignore(+)  .gitattributes(+)
<file config tool của riêng stack bạn chọn>
.agent/
  project.yaml · kit.lock · mcp.json   Cấu hình lệnh, lựa chọn init, MCP registry chuẩn
  plugins/<module>/                    Extension slots của các module đang bật
  rules/ (core · stack · project)      Bộ luật ưu tiên: project > stack > core (tool thắng văn bản)
  skills/ · checklists/ · templates/   Playbook Agent Skills, checklist review/release, mẫu docs
  context/ · memory/ · tasks/          Ngữ cảnh dự án, STATE/DECISIONS/LESSONS, nhật ký từng task
  scripts/ · hooks/ · githooks/        CLI vận hành, runtime hook adapter, git hooks
.claude/ · .gemini/ · .codex/ · .agents/  Pointer & native hooks tự sinh theo --harness
.github/ (hoặc .gitlab/ + .gitlab-ci + renovate.json)  CI/CD workflow & PR/MR template theo Git host
docs/                                  ba/ · architecture/ · plan/ · adr/ · qa/ · security/ · daily/ · GLOSSARY.md
```

### Mở rộng `agent-kit`
- **Thêm Stack:** `stacks/<tên>/stack.yaml` (+ `rules.md`, `files/`, `ci.yml`, `docker/Dockerfile`), đăng ký vào `DETECT_ORDER` trong `kit`.
- **Thêm Framework:** `stacks/<stack>/frameworks/<fw>/framework.yaml` (+ `rules.md`, `files/`), liệt kê vào `frameworks:` của stack.
- **Thêm Module (Plugin):** `modules/<tên>/module.yaml` + `files/.agent/plugins/<tên>/` (dùng extension slots; core không phụ thuộc cứng vào module).
- **Thêm Docker Service:** `modules/devops/catalog/<tên>.yml`.

### Giới hạn cần biết
- Bộ quét secret dựng sẵn chỉ bắt các mẫu độ tin cậy cao — nên cài `gitleaks` (`kit tools install`) để quét đầy đủ hơn.
- Hai lớp **hỏi người trước** khi agent tự ghi `CONFIRMED:`/chấp nhận ADR và **ghi lệnh bị chặn/hỏi người** vào audit log hoạt động qua native runtime hooks (Claude Code, Antigravity, Gemini CLI, Codex CLI). Harness không bật hook vẫn được bảo vệ bằng git hooks, các bước `kit-task`, `kit-adr`, và cổng `guard-integrity` + `decided_by:` trên CI. Không gate nào phân biệt được người hay agent gõ một dòng: ai có quyền ghi file vẫn ghi được, nên PR/MR review vẫn là chốt cuối. Audit log nằm cục bộ trên từng máy; bản ghi lâu dài của task là file task, commit và tag.
- Với Java, Rust, Go và `.NET`, một phần cấu hình nằm ở `.agent/stack/<stack>/snippets/` để `kit-onboard` merge vào build file (`pom.xml`, `Cargo.toml`…).
- Config mặc định giả định bố cục phổ biến (`src/`, `tests/`, `app/`); nếu khác, sửa đường dẫn trong config tool thay vì nới lỏng rule.
