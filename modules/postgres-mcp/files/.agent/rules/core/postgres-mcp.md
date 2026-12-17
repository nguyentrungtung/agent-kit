# PostgreSQL Read-Only Diagnostics (`postgres-mcp` & `kit-db`)

- **Prefer zero-token CLI first:** For routine table inspection and query plans, use `.agent/scripts/kit-db schema [table]` and `.agent/scripts/kit-db explain "<SELECT ...>"` (0 MCP schema tokens, enforces `default_transaction_read_only=on` and `statement_timeout=5000`, rejects DDL/DML and non-local hosts).
- **On-demand `crystaldba/postgres-mcp` (profile `db`):** Enable only when deeper diagnostics (`explain_query`, `analyze_db_health`, `pg_stat_statements`, hypothetical index simulation) are needed:
  - `.agent/scripts/kit-mcp profile use core,db`
  - Return to lean defaults after tuning: `.agent/scripts/kit-mcp profile reset`.
- **Forbidden legacy package:** **NEVER** install or configure `@modelcontextprotocol/server-postgres` — it is deprecated/archived and had a multi-statement `COMMIT; DROP TABLE` read-only bypass. Only `crystaldba/postgres-mcp` with `--access-mode=restricted` (`pglast` SQL AST validation) is allowed.
- **Mandatory defense-in-depth (DB-enforced least privilege, localhost dev ONLY):**
  Application-level `--access-mode=restricted` is never sufficient on its own. Always create a dedicated read-only PostgreSQL role `kit_ai_ro` on your **local development database (`127.0.0.1` / `localhost`) only**:
  ```sql
  CREATE ROLE kit_ai_ro LOGIN PASSWORD '<set-local-dev-password>';
  GRANT CONNECT ON DATABASE app TO kit_ai_ro;
  GRANT USAGE ON SCHEMA public TO kit_ai_ro;
  GRANT SELECT ON ALL TABLES IN SCHEMA public TO kit_ai_ro;
  ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO kit_ai_ro;
  ALTER ROLE kit_ai_ro SET default_transaction_read_only = on;
  ALTER ROLE kit_ai_ro SET statement_timeout = '5s';
  ```
- **Credential & environment hygiene:**
  - Export `KIT_DEV_DB_RO_URI` locally in your shell (e.g. `postgresql://kit_ai_ro:<local-dev-password>@127.0.0.1:5432/app`); `.agent/plugins/postgres-mcp/mcp.json` references `"${KIT_DEV_DB_RO_URI}"` — **never** commit literal passwords into `.mcp.json` or git.
  - **NEVER** point `KIT_DEV_DB_RO_URI` or `kit-db` at staging or production databases.
