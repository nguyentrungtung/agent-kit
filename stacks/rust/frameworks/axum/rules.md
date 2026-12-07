# axum rules (0.8)

- **axum stops at the `api/` layer.** A module's `api/` owns its handlers and `pub fn routes()`; `Router`
  assembly, config, pool and shutdown belong to `apps/api`. `application/` and `domain/` take and return
  domain types — never `State`/`Json`/`Path`/`StatusCode` — so they stay testable without HTTP.
- **State is typed:** one `AppState` (cheap to clone: `Arc` inside) via `Router::with_state`; `FromRef` to hand
  a sub-state to a module. No `Extension` for things that are always present, no global statics.
- **Extractors are the validation boundary:** `Json<CreateX>` → validated domain type in the handler's first
  lines; reject with 422 before any use case runs. Argument order matters — body extractors come last.
- **One error type per API surface** implementing `IntoResponse`: map domain errors to status + a stable JSON
  envelope (code, message, request id). Never `unwrap()` in a handler, never leak an internal message to a client.
- **Middleware stack (outermost first):** `TraceLayer` → `RequestIdLayer` → `TimeoutLayer` →
  `RequestBodyLimitLayer` → compression → auth. Order is the behaviour; put it in one place and comment it.
- **Startup is a checklist:** load config (fail fast on a missing var), init `tracing`, build the pool
  (`max_connections`, `acquire_timeout`), run migrations, serve with
  `axum::serve(..).with_graceful_shutdown(..)` on SIGTERM.
- `/health` (liveness, no dependencies) and `/ready` (checks the pool) outside auth; metrics on a separate port.
- **Tests:** build the `Router` and drive it with `tower::ServiceExt::oneshot` — no network, no live server.
  One integration test per use case against a real Postgres; `wiremock` for outbound HTTP.
- Long work does not happen in a handler: hand it to a task/queue and return 202 with a status location.
