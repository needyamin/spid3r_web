// framework/Database/ServerConnections.mt
// PostgreSQL & YSBASE (pgwire) Drivers with Auth Diagnostics & 1-Shot Reconnect

import "framework/Database/Driver";
import "framework/Database/Connection";

fn pg_env_or(key: string, fallback: string) -> string {
    let v = env(key);
    if v.is_some() {
        let val = string(v.unwrap());
        if val != "" {
            return val;
        }
    }
    return fallback;
}

public class PgConnection implements Driver {
    public let handle;
    public let conn_info;
    public let in_transaction;
    private let addr;
    private let user;
    private let password;
    private let database;

    fn new (addr: string, user: string, password: string, database: string) {
        self.addr = addr;
        self.user = user;
        self.password = password;
        self.database = database;
        self.conn_info = addr;
        self.in_transaction = false;
        self.handle = null;
        self.connect();
    }

    private fn connect(self) {
        // Spid3r 1.7.5: pg_connect returns ok(handle) and defaults to
        // sslmode=require when a password is set; default to "prefer" so
        // plaintext local/CI servers still work (override via env).
        let sslmode = pg_env_or("SPID3R_PG_SSLMODE", "prefer");
        let opts = {
            "sslmode": sslmode, "insecure_skip_verify": sslmode == "prefer"
        };
        let ca = pg_env_or("SPID3R_PG_CA_CERT", "");
        if ca != "" {
            opts["ca_cert"] = ca;
        }
        let cr = null;
        try {
            cr = pg_connect(
                self.addr,
                self.user,
                self.password,
                self.database,
                opts
            );
        } catch (e) {
            let msg = enhance_db_auth_error("postgres", string(e));
            throw "pg connect failed: {msg}";
        }
        if type_of(cr) == "result" {
            if cr.is_ok() {
                cr = cr.unwrap();
            } else {
                let msg = enhance_db_auth_error("postgres", string(cr.unwrap_err()));
                throw "pg connect failed: {msg}";
            }
        }
        self.handle = cr;
        let r = pg_exec(self.handle, "SET standard_conforming_strings = on");
        if r.is_err() {
            let err = enhance_db_auth_error("postgres", string(r.unwrap_err()));
            throw "pg session setup failed: {err}";
        }
        pg_exec(self.handle, "SET statement_timeout = 30000");
        pg_exec(self.handle, "SET lock_timeout = 10000");
    }

    public fn reconnect(self) {
        try {
            if self.handle != null {
                pg_close(self.handle);
            }
        } catch (_e) {
        }
        self.connect();
    }

    public fn driver_name(self) -> string {
        let _ = self;
        return "postgres";
    }

    public fn quote_identifier(self, ident: string) -> string {
        let _ = self;
        return quote_sql_identifier(ident, "postgres");
    }

    public fn placeholder(self, index: int) -> string {
        let _ = self;
        return "$" + string(index);
    }

    public fn limit_sql(self, limit: int, offset: int) -> string {
        let _ = self;
        return format_limit_sql("postgres", limit, offset);
    }

    public fn begin_sql(self) -> string {
        let _ = self;
        return "BEGIN";
    }

    public fn commit_sql(self) -> string {
        let _ = self;
        return "COMMIT";
    }

    public fn rollback_sql(self) -> string {
        let _ = self;
        return "ROLLBACK";
    }

    public fn set_in_transaction(self, active: bool) {
        self.in_transaction = active;
    }

    public fn ping(self) -> bool {
        try {
            let res = pg_query(self.handle, "SELECT 1 AS ok");
            return res.is_ok();
        } catch (_e) {
            return false;
        }
    }

    private fn exec_query_once(self, final_sql: string) {
        let res = pg_query(self.handle, final_sql);
        if res.is_err() {
            let err = string(res.unwrap_err());
            if not self.in_transaction and is_transient_db_error(err) {
                self.reconnect();
                let res2 = pg_query(self.handle, final_sql);
                if res2.is_ok() {
                    return res2.unwrap();
                }
                err = string(res2.unwrap_err());
            }
            throw "pg_query failed: {err}";
        }
        return res.unwrap();
    }

    public fn query(self, sql: string, params: any = null) -> list {
        let final_sql = sql_interpolate(sql, params, "postgres");
        return self.exec_query_once(final_sql);
    }

    public fn run(self, sql: string, params: any = null) -> map {
        let final_sql = sql_interpolate(sql, params, "postgres");
        let upper = final_sql.trim().upper();

        if upper.starts_with("INSERT") {
            let res = pg_query(self.handle, final_sql + " RETURNING id");
            if res.is_ok() {
                let rows = res.unwrap();
                let lid = 0;
                if rows.len() > 0 and rows[0].has("id") and rows[0]["id"] != null {
                    lid = int(rows[0]["id"]);
                }
                return {
                    "last_id": lid, "changes": 1
                };
            }
            if not self.in_transaction and is_transient_db_error(string(res.unwrap_err())) {
                self.reconnect();
                let res_retry = pg_query(self.handle, final_sql + " RETURNING id");
                if res_retry.is_ok() {
                    let rows = res_retry.unwrap();
                    let lid = 0;
                    if rows.len() > 0 and rows[0].has("id") and rows[0]["id"] != null {
                        lid = int(rows[0]["id"]);
                    }
                    return {
                        "last_id": lid, "changes": 1
                    };
                }
            }
            let r2 = pg_exec(self.handle, final_sql);
            if r2.is_err() {
                let err = string(r2.unwrap_err());
                throw "pg_insert failed: {err}";
            }
            return {
                "last_id": 0, "changes": 1
            };
        }

        if upper.starts_with("UPDATE") or upper.starts_with("DELETE") {
            let res = pg_query(self.handle, final_sql + " RETURNING 1");
            if res.is_ok() {
                let rows = res.unwrap();
                return {
                    "last_id": 0, "changes": rows.len()
                };
            }
            let r2 = self.exec(final_sql);
            if r2.is_err() {
                let err = string(r2.unwrap_err());
                throw "pg_statement failed: {err}";
            }
            return {
                "last_id": 0, "changes": 0
            };
        }

        let r3 = self.exec(final_sql);
        if r3.is_err() {
            let err = string(r3.unwrap_err());
            throw "pg_statement failed: {err}";
        }
        return {
            "last_id": 0, "changes": 0
        };
    }

    public fn exec(self, sql: string) -> any {
        let res = pg_exec(self.handle, sql);
        if res.is_err() {
            let err = string(res.unwrap_err());
            if not self.in_transaction and is_transient_db_error(err) {
                self.reconnect();
                let res2 = pg_exec(self.handle, sql);
                if res2.is_ok() {
                    return res2;
                }
                err = string(res2.unwrap_err());
            }
            throw "pg_exec failed: {err}";
        }
        return res;
    }

    public fn statement(self, sql: string, params: any = null) -> any {
        return self.exec(sql_interpolate(sql, params, "postgres"));
    }

    public fn close(self) {
        if self.handle != null {
            pg_close(self.handle);
        }
    }
}

/// Native YSBASE driver over pgwire v3 (default Spid3rWeb engine).
/// Supports SERIAL RETURNING id, MODE STRICT|TURBO|CACHE|COLUMN, TTL,
/// JSONB, vector (HNSW/IVFFlat), tsvector GIN FTS, point/box, and ys_status().
public class YsbaseConnection implements Driver {
    public let handle;
    public let conn_info;
    public let in_transaction;
    private let addr;
    private let user;
    private let password;
    private let database;

    fn new (addr: string, user: string, password: string, database: string) {
        self.addr = addr;
        self.user = user;
        self.password = password;
        self.database = database;
        self.conn_info = addr;
        self.in_transaction = false;
        self.handle = null;
        self.connect();
    }

    private fn connect(self) {
        let sslmode = pg_env_or("SPID3R_YSBASE_SSLMODE", "prefer");
        let opts = {
            "sslmode": sslmode, "insecure_skip_verify": sslmode == "prefer"
        };
        let ca = pg_env_or("SPID3R_YSBASE_CA_CERT", "");
        if ca != "" {
            opts["ca_cert"] = ca;
        }
        let cr = null;
        try {
            cr = pg_connect(
                self.addr,
                self.user,
                self.password,
                self.database,
                opts
            );
        } catch (e) {
            let msg = enhance_db_auth_error("ysbase", string(e));
            throw "ysbase connect failed: {msg}";
        }
        if type_of(cr) == "result" {
            if cr.is_ok() {
                cr = cr.unwrap();
            } else {
                let msg = enhance_db_auth_error("ysbase", string(cr.unwrap_err()));
                throw "ysbase connect failed: {msg}";
            }
        }
        self.handle = cr;
        let r = pg_exec(self.handle, "SET standard_conforming_strings = on");
        if r.is_err() {
            let err = enhance_db_auth_error("ysbase", string(r.unwrap_err()));
            throw "ysbase session setup failed: {err}";
        }
        pg_exec(self.handle, "SET statement_timeout = 30000");
        pg_exec(self.handle, "SET lock_timeout = 10000");
    }

    public fn reconnect(self) {
        try {
            if self.handle != null {
                pg_close(self.handle);
            }
        } catch (_e) {
        }
        self.connect();
    }

    public fn driver_name(self) -> string {
        let _ = self;
        return "ysbase";
    }

    public fn quote_identifier(self, ident: string) -> string {
        let _ = self;
        return quote_sql_identifier(ident, "ysbase");
    }

    public fn placeholder(self, index: int) -> string {
        let _ = self;
        return "$" + string(index);
    }

    public fn limit_sql(self, limit: int, offset: int) -> string {
        let _ = self;
        return format_limit_sql("ysbase", limit, offset);
    }

    public fn begin_sql(self) -> string {
        let _ = self;
        return "BEGIN";
    }

    public fn commit_sql(self) -> string {
        let _ = self;
        return "COMMIT";
    }

    public fn rollback_sql(self) -> string {
        let _ = self;
        return "ROLLBACK";
    }

    public fn set_in_transaction(self, active: bool) {
        self.in_transaction = active;
    }

    public fn ping(self) -> bool {
        try {
            let res = pg_query(self.handle, "SELECT 1 AS ok");
            return res.is_ok();
        } catch (_e) {
            return false;
        }
    }

    public fn ys_status(self) -> list {
        return self.query("SELECT * FROM ys_status");
    }

    private fn exec_query_once(self, final_sql: string) {
        let res = pg_query(self.handle, final_sql);
        if res.is_err() {
            let err = string(res.unwrap_err());
            if not self.in_transaction and is_transient_db_error(err) {
                self.reconnect();
                let res2 = pg_query(self.handle, final_sql);
                if res2.is_ok() {
                    return res2.unwrap();
                }
                err = string(res2.unwrap_err());
            }
            throw "ysbase query failed: {err}";
        }
        return res.unwrap();
    }

    public fn query(self, sql: string, params: any = null) -> list {
        let final_sql = sql_interpolate(sql, params, "ysbase");
        return self.exec_query_once(final_sql);
    }

    public fn run(self, sql: string, params: any = null) -> map {
        let final_sql = sql_interpolate(sql, params, "ysbase");
        let upper = final_sql.trim().upper();

        if upper.starts_with("INSERT") {
            let res = pg_query(self.handle, final_sql + " RETURNING id");
            if res.is_ok() {
                let rows = res.unwrap();
                let lid = 0;
                if rows.len() > 0 and rows[0].has("id") and rows[0]["id"] != null {
                    lid = int(rows[0]["id"]);
                }
                return {
                    "last_id": lid, "changes": 1
                };
            }
            if not self.in_transaction and is_transient_db_error(string(res.unwrap_err())) {
                self.reconnect();
                let res_retry = pg_query(self.handle, final_sql + " RETURNING id");
                if res_retry.is_ok() {
                    let rows = res_retry.unwrap();
                    let lid = 0;
                    if rows.len() > 0 and rows[0].has("id") and rows[0]["id"] != null {
                        lid = int(rows[0]["id"]);
                    }
                    return {
                        "last_id": lid, "changes": 1
                    };
                }
            }
            let r2 = pg_exec(self.handle, final_sql);
            if r2.is_err() {
                let err = string(r2.unwrap_err());
                throw "ysbase insert failed: {err}";
            }
            return {
                "last_id": 0, "changes": 1
            };
        }

        if upper.starts_with("UPDATE") or upper.starts_with("DELETE") {
            let res = pg_query(self.handle, final_sql + " RETURNING 1");
            if res.is_ok() {
                let rows = res.unwrap();
                return {
                    "last_id": 0, "changes": rows.len()
                };
            }
            let r2 = self.exec(final_sql);
            if r2.is_err() {
                let err = string(r2.unwrap_err());
                throw "ysbase statement failed: {err}";
            }
            return {
                "last_id": 0, "changes": 0
            };
        }

        let r3 = self.exec(final_sql);
        if r3.is_err() {
            let err = string(r3.unwrap_err());
            throw "ysbase statement failed: {err}";
        }
        return {
            "last_id": 0, "changes": 0
        };
    }

    public fn exec(self, sql: string) -> any {
        let res = pg_exec(self.handle, sql);
        if res.is_err() {
            let err = string(res.unwrap_err());
            if not self.in_transaction and is_transient_db_error(err) {
                self.reconnect();
                let res2 = pg_exec(self.handle, sql);
                if res2.is_ok() {
                    return res2;
                }
                err = string(res2.unwrap_err());
            }
            throw "ysbase exec failed: {err}";
        }
        return res;
    }

    public fn statement(self, sql: string, params: any = null) -> any {
        return self.exec(sql_interpolate(sql, params, "ysbase"));
    }

    public fn close(self) {
        if self.handle != null {
            pg_close(self.handle);
        }
    }
}
