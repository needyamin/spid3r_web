// framework/Database/MySqlConnection.mt
// MySQL / MariaDB driver (Spid3r 1.7.5 Result-returning connect + TLS opts).

import "framework/Database/Driver";
import "framework/Database/Connection";

fn mysql_env_or(key: string, fallback: string) -> string {
    let v = env(key);
    if v.is_some() {
        let val = string(v.unwrap());
        if val != "" {
            return val;
        }
    }
    return fallback;
}

public class MySqlConnection implements Driver {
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
        // Spid3r 1.7.5: mysql_connect returns ok(handle) and defaults to
        // sslmode=require when a password is set; default to "prefer" so
        // plaintext local/CI servers still work (override via env).
        let sslmode = mysql_env_or("SPID3R_MYSQL_SSLMODE", "prefer");
        let opts = {
            "sslmode": sslmode, "insecure_skip_verify": sslmode == "prefer"
        };
        let ca = mysql_env_or("SPID3R_MYSQL_CA_CERT", "");
        if ca != "" {
            opts["ca_cert"] = ca;
        }
        let r = null;
        try {
            r = mysql_connect(
                self.addr,
                self.user,
                self.password,
                self.database,
                opts
            );
        } catch (e) {
            let msg = enhance_db_auth_error("mysql", string(e));
            throw "mysql connect failed: {msg}";
        }
        if type_of(r) == "result" {
            if r.is_ok() {
                r = r.unwrap();
            } else {
                let msg = enhance_db_auth_error("mysql", string(r.unwrap_err()));
                throw "mysql connect failed: {msg}";
            }
        }
        self.handle = r;
        let mode_sql = "SET SESSION sql_mode = REPLACE(REPLACE(REPLACE(COALESCE(@@SESSION.sql_mode, ''), 'NO_BACKSLASH_ESCAPES,', ''), ',NO_BACKSLASH_ESCAPES', ''), 'NO_BACKSLASH_ESCAPES', '')";
        let r2 = mysql_exec(self.handle, mode_sql);
        if r2.is_err() {
            let err = enhance_db_auth_error("mysql", string(r2.unwrap_err()));
            throw "mysql session setup failed: {err}";
        }
        mysql_exec(self.handle, "SET SESSION max_execution_time = 30000");
    }

    public fn reconnect(self) {
        try {
            if self.handle != null {
                mysql_close(self.handle);
            }
        } catch (_e) {
        }
        self.connect();
    }

    public fn driver_name(self) -> string {
        let _ = self;
        return "mysql";
    }

    public fn quote_identifier(self, ident: string) -> string {
        let _ = self;
        return quote_sql_identifier(ident, "mysql");
    }

    public fn placeholder(self, _index: int) -> string {
        let _ = self;
        return "?";
    }

    public fn limit_sql(self, limit: int, offset: int) -> string {
        let _ = self;
        return format_limit_sql("mysql", limit, offset);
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
            let res = mysql_query(self.handle, "SELECT 1 AS ok");
            return res.is_ok();
        } catch (_e) {
            return false;
        }
    }

    public fn query(self, sql: string, params: any = null) -> list {
        let final_sql = sql_interpolate(sql, params, "mysql");
        let res = mysql_query(self.handle, final_sql);
        if res.is_err() {
            let err = string(res.unwrap_err());
            if not self.in_transaction and is_transient_db_error(err) {
                self.reconnect();
                let res2 = mysql_query(self.handle, final_sql);
                if res2.is_ok() {
                    return res2.unwrap();
                }
                err = string(res2.unwrap_err());
            }
            throw "mysql_query failed: {err}";
        }
        return res.unwrap();
    }

    public fn run(self, sql: string, params: any = null) -> map {
        let final_sql = sql_interpolate(sql, params, "mysql");
        let upper = final_sql.trim().upper();
        let res = self.exec(final_sql);

        if upper.starts_with("INSERT") {
            let lid = 0;
            let res2 = mysql_query(self.handle, "SELECT LAST_INSERT_ID() AS id");
            if res2.is_ok() {
                let rows = res2.unwrap();
                if rows.len() > 0 and rows[0].has("id") and rows[0]["id"] != null {
                    lid = int(rows[0]["id"]);
                }
            }
            return {
                "last_id": lid, "changes": 1
            };
        }

        if upper.starts_with("UPDATE") or upper.starts_with("DELETE") {
            let changes = 0;
            if res.is_ok() {
                let val = res.unwrap();
                if val != null {
                    changes = int(val);
                }
            }
            return {
                "last_id": 0, "changes": changes
            };
        }

        return {
            "last_id": 0, "changes": 0
        };
    }

    public fn exec(self, sql: string) -> any {
        let res = mysql_exec(self.handle, sql);
        if res.is_err() {
            let err = string(res.unwrap_err());
            if not self.in_transaction and is_transient_db_error(err) {
                self.reconnect();
                let res2 = mysql_exec(self.handle, sql);
                if res2.is_ok() {
                    return res2;
                }
                err = string(res2.unwrap_err());
            }
            throw "mysql_exec failed: {err}";
        }
        return res;
    }

    public fn statement(self, sql: string, params: any = null) -> any {
        return self.exec(sql_interpolate(sql, params, "mysql"));
    }

    public fn close(self) {
        if self.handle != null {
            mysql_close(self.handle);
        }
    }
}
