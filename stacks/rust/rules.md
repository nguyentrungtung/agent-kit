# Rust rules (community standards)

Sources: **Rust API Guidelines**, Rust Style Guide (style edition 2024), Clippy lints, the Rust Book
error-handling chapter, Cargo Book (workspaces, features, profiles).

| Rule | Enforced by |
|---|---|
| Formatting | `cargo fmt --all --check` (`rustfmt.toml`: `edition`/`style_edition` = 2024) |
| Lints, zero warnings; `unwrap`/`panic`/`todo`/`dbg!` denied | `cargo clippy -D warnings` + `[lints]` in Cargo.toml |
| No `unsafe` (an ADR + a crate of its own is the only exception — `forbid` ignores local allows) | `unsafe_code = "forbid"` |
| Advisories, licenses, duplicate deps, git sources | `cargo deny check` |
| Layer direction between crates | the crate graph (+ `snippets/arch-layers.sh` as `cmd_arch`) |

Snippets in `.agent/stack/rust/snippets/`: `Cargo-lints.toml` (lint tables) · `Cargo-workspace.toml` (root
manifest: shared versions, release profile) · `rust-toolchain.toml` (pin the toolchain) · `arch-layers.sh`.

## Project shape
- **One workspace, one `Cargo.lock`, one `target/`.** A thin binary (`apps/<name>`) wires things together;
  everything testable lives in library crates (`cargo init --lib <dir>` — `init`, not `new`, because `kit-new module`
  already created the folder — then add it to `[workspace] members`).
- Versions in one place: `[workspace.dependencies]`, members write `dep = { workspace = true }`. Same for
  `[workspace.lints]` + `[lints] workspace = true` in **every** member — a member without it is unlinted.
- **The crate boundary is the module boundary**: only what `lib.rs` re-exports is reachable, so the compiler
  enforces the architecture instead of review. Keep `shared-kernel` tiny — everything depends on it.
- Module files: `foo.rs` + `foo/`, never `mod.rs` (`clippy::mod_module_files`). Crates/directories `kebab-case`.
- Commit `Cargo.lock` for services (not for published libraries); pin `rust-toolchain.toml` and set
  `rust-version` (MSRV) in `[workspace.package]`.

## Naming (RFC 430)
`snake_case` fns/vars/modules · `UpperCamelCase` types/traits/variants · `SCREAMING_SNAKE_CASE` consts ·
conversions `as_`/`to_`/`into_`, getters without `get_`.

## Errors
- Libraries: `thiserror`, one error enum per crate, `#[from]` only for sources it owns — never `anyhow` in a
  public API. Binaries: `anyhow` with `.context("…")` at each boundary.
- `?` to propagate; no `unwrap()`/`expect()` outside tests and provably-infallible cases (comment why).
  Never collapse an error into `Option` — a lost cause is a lost incident.

## Design
- Make illegal states unrepresentable: enums over booleans, newtypes over bare `String`/`u64`, parse don't validate.
- Borrow in parameters (`&str`, `&[T]`), own in returns; depend on ports (traits) declared by the calling layer.
- Implement `Debug`/`Clone`/`PartialEq`/`Default` where sensible; `#[must_use]` on builders and results.
- Features are additive and must compile in any combination (`--all-features` is a gate).

## Async & observability
- One runtime (tokio). No blocking call in an async fn (`spawn_blocking`); never hold a `std::sync::Mutex`
  across `.await`. Every outbound call gets a timeout; `select!` arms must be cancel-safe.
- `tracing` only (`print_stdout`/`print_stderr` denied): `#[instrument(skip(…))]` on use cases, JSON
  subscriber in production, no secrets or PII in fields.

## Tests
- Unit tests in `mod tests` beside pure domain code; integration tests in `tests/` through the public API only;
  doc tests for every public example. DB tests against a real Postgres (`#[sqlx::test]`/testcontainers), not a SQL mock.
