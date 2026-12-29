# Spid3rWeb Driver Support Matrix

**Runtime baseline:** Spid3r `v1.7.5+` · **Framework modules:** `framework/Database/{Driver,Connection,ServerConnections,MySqlConnection,ConnectionPool,DatabaseManager,Schema,ColumnDefinition}.mt` · **Config:** `config/database.mt`

Spid3rWeb routes all database queries and migrations through the uniform `Driver` interface (`quote_identifier`, `placeholder`, `limit_sql`, `begin_sql`/`commit_sql`/`rollback_sql`, `ping`, `query`, `run`, `exec`, `statement`, `close`).

---

## 1. Engine Capabilities & Compatibility

| Capability | SQLite 3 (Embedded) | YSBASE (Default engine) | PostgreSQL (14–16+) | MySQL (8.0+) | MariaDB (10.6+) |
|---|---|---|---|---|---|
| **Env driver value** | `sqlite` | `ysbase` (default) | `postgres` (`postgresql`, `pg`) | `mysql` | `mariadb` (MySQL wire) |
| **Native bindings** | Dynamic `sqlite3` (`db_open`) | pgwire v3 (`pg_connect`) + RESP cache | Native wire (`pg_connect`) | Native wire (`mysql_connect`) | Native wire (`mysql_connect`) |
| **Supported auth** | Local file permissions | cleartext / `trust`, `md5` | `trust`, `md5`, **`SCRAM-SHA-256`** | `mysql_native_password`, **`caching_sha2_password`** (TLS) | `mysql_native_password` (default) |
| **TLS to DB socket** | Local file only | `sslmode` (`prefer`/`require`/`disable`) | `sslmode` + optional `ca_cert` | `ssl`/`sslmode` + optional `ca_cert` | Same as MySQL |
| **TLS env overrides** | — | `SPID3R_YSBASE_SSLMODE`, `SPID3R_YSBASE_CA_CERT` | `SPID3R_PG_SSLMODE`, `SPID3R_PG_CA_CERT` | `SPID3R_MYSQL_SSLMODE`, `SPID3R_MYSQL_CA_CERT` | Same as MySQL |
| **Prepared statements** | Native `?` bind | Extended Query (`$1..$n`) | Extended Query (`$1..$n`, `pg_prepare`/`pg_exec_stmt`) | Binary `COM_STMT_PREPARE` (`?`) | Binary `COM_STMT_PREPARE` (`?`) |
| **Identifier quoting** | `"ident"` | `"ident"` | `"ident"` | `` `ident` `` | `` `ident` `` |
| **Placeholder syntax** | `?` | `$1, $2, ...` | `$1, $2, ...` | `?` | `?` |
| **Last insert ID** | `last_insert_rowid()` | `INSERT ... RETURNING id` | `INSERT ... RETURNING id` | `SELECT LAST_INSERT_ID()` | `SELECT LAST_INSERT_ID()` |
| **Transactional DDL** | Yes (`BEGIN`/`COMMIT`) | Yes (`BEGIN`/`COMMIT`) | Yes (`BEGIN`/`COMMIT`) | No (DDL implicitly commits) | No (DDL implicitly commits) |
| **1-shot reconnect** | Not applicable | Yes, outside active tx on transient disconnect | Yes, outside active tx on transient disconnect | Yes, outside active tx on transient disconnect | Yes, outside active tx on transient disconnect |
| **Connection pool** | `pool_size = 1` (`ConnectionPool` mutex) | `pool_size = 8` | `pool_size = 4` (`ConnectionPool` mutex + `ping()`) | `pool_size = 4` (`ConnectionPool` mutex + `ping()`) | `pool_size = 4` (`ConnectionPool` mutex + `ping()`) |
| **Default timeouts** | `busy_timeout = 5000` ms | `statement_timeout = 30000` ms | `statement_timeout = 30000` ms, `lock_timeout = 10000` ms | `max_execution_time = 30000` ms | Server session default (`30000` ms where supported) |

> **Spid3r 1.7.5 connect contract:** `pg_connect`/`mysql_connect` return a bare `int` handle on success and an `err(...)` Result on auth/SSL failure. The framework defaults `sslmode` to `prefer` (opportunistic TLS, `insecure_skip_verify` only for `prefer`) so plaintext local/CI servers and self-signed MySQL 8 servers work; set `SPID3R_*_SSLMODE=require` plus `SPID3R_*_CA_CERT=/path/ca.pem` for verified TLS in production.

---

## 2. Auth & TLS Notes (Spid3r 1.7.5+)

Spid3r `v1.7.5` natively negotiates the modern auth plugins and TLS upgrades that earlier runtimes lacked:

1. **PostgreSQL `SCRAM-SHA-256` (PG 14+ default)** — supported natively by `pg_connect` (`SCRAM-SHA-256`, `md5`, cleartext) along with `SSLRequest` TLS upgrade (`sslmode=require|prefer|disable`). Legacy private-network setups using `md5`/`trust` still work unchanged.
2. **MySQL 8 `caching_sha2_password` (MySQL 8.0 default)** — supported over OS `native-tls`; `mysql_native_password` remains supported for legacy users (see `deploy/docker-compose.yml` for an automated setup). On servers with self-signed certificates the framework's default `sslmode=prefer` + `insecure_skip_verify` avoids handshake failures; use `require` + `ca_cert` for verified TLS.
   ```sql
   ALTER USER 'spid3r'@'%' IDENTIFIED WITH mysql_native_password BY 'your-strong-password';
   FLUSH PRIVILEGES;
   ```
3. `ServerConnections.mt` / `MySqlConnection.mt` (`enhance_db_auth_error`) still append explicit remediation hints when an auth failure occurs, and `magic doctor` reports DB reachability with the resolved driver.

---

## 3. SQLite Pragmas, File Placement & Windows OneDrive Warning

Default new installations place the SQLite database under `storage/database/database.sqlite` (`app.paths.state_dir = "storage"`, separating runtime state from version-controlled `database/{migrations,seeders}/`, while still honoring an existing legacy `database/database.sqlite` if present). `SqliteConnection` creates parent directories automatically.

On every open, `SqliteConnection` (`framework/Database/Connection.mt`) applies:

- `PRAGMA journal_mode = WAL;`
- `PRAGMA synchronous = NORMAL;` (configured in `config/database.mt`)
- `PRAGMA foreign_keys = ON;`
- `PRAGMA busy_timeout = 5000;`

### OneDrive / Network Filesystem Warning (Windows & NFS)

- SQLite `WAL` (`-wal` and `-shm`) uses shared-memory locks that can corrupt or throw `database is locked` inside **OneDrive-synced** folders or over **NFS/SMB** network shares, and synced folders can upload database state or `.env` to cloud storage.
- For Windows development or heavy local writes, keep the repository outside `OneDrive`, exclude `storage/`, or relocate runtime state (`SPID3R_STATE_DIR` / `SPID3R_DB_PATH`) outside synced paths:
  ```powershell
  $env:SPID3R_STATE_DIR = "$env:LOCALAPPDATA\Spid3rWeb"
  # or pinpoint the SQLite file directly:
  $env:SPID3R_DB_PATH = "$env:LOCALAPPDATA\Spid3rWeb\dev.sqlite"
  ```
- See [Upstream Feature Requests](UPSTREAM_REQUESTS.md) for tracked language runtime improvements (`SCRAM-SHA-256`, `caching_sha2_password`, DB TLS).
- `spid3r magic doctor` detects OneDrive workspaces automatically and emits an actionable warning.

---

## 4. Housekeeping & Multi-DB Local Testing

```bash
# Check database health & SQLite permissions
spid3r magic doctor

# Online SQLite backup (`VACUUM INTO`, with checkpoint + copy fallback)
spid3r magic db:backup [storage/backups/manual.sqlite]

# Checkpoint SQLite WAL and vacuum storage (PostgreSQL runs VACUUM)
spid3r magic db:vacuum

# Start local MySQL 8 + PostgreSQL 16 test services (ports stay internal in compose, or expose locally for test runs)
docker compose -f deploy/docker-compose.yml up -d mysql postgres
```
