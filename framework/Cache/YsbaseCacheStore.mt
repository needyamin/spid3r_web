// framework/Cache/YsbaseCacheStore.mt
// Native RESP2/RESP3 Cache Store targeting YSBASE (`--resp-listen 127.0.0.1:6379`).
// Zero external dependencies: speaks RESP2 arrays over Spid3r's stdlib TCP sockets.

import "framework/Foundation/Env";
import "framework/Cache/CacheStore";

fn resp_encode_cmd(args_list: list) -> string {
    let out = "*" + string(args_list.len()) + "\r\n";
    let i = 0;
    let n = args_list.len();
    while i < n {
        let s = string(args_list[i]);
        let blen = len(bytes(s));
        out = out + "$" + string(blen) + "\r\n" + s + "\r\n";
        i += 1;
    }
    return out;
}

fn resp_read_line(sock: int) -> string {
    let out = "";
    let one = iobuf(1);
    let prev_cr = false;
    while true {
        let rr = tcp_read_into(sock, one, 0, 1);
        if rr.is_err() {
            throw "YsbaseCacheStore read error: " + string(rr.unwrap_err());
        }
        let n = int(rr.unwrap());
        if n <= 0 {
            break;
        }
        let ch = one.get(0);
        if prev_cr and ch == 10 {
            return out.slice(0, out.len() - 1);
        }
        prev_cr = (ch == 13);
        out = out + chr(ch);
    }
    return out;
}

fn resp_read_exact(sock: int, length: int) -> string {
    if length <= 0 {
        let _cr = resp_read_line(sock);
        return "";
    }
    let buf = iobuf(length);
    let got = 0;
    while got < length {
        let rr = tcp_read_into(sock, buf, got, length - got);
        if rr.is_err() {
            throw "YsbaseCacheStore read bulk error: " + string(rr.unwrap_err());
        }
        let n = int(rr.unwrap());
        if n <= 0 {
            throw "YsbaseCacheStore unexpected EOF reading bulk string";
        }
        got += n;
    }
    let _crlf = resp_read_line(sock);
    return buf.slice(0, length).to_bytes().utf8();
}

fn resp_read_reply(sock: int) -> any {
    let line = resp_read_line(sock);
    if line == "" {
        throw "YsbaseCacheStore empty RESP reply";
    }
    let pfx = line.slice(0, 1);
    let rest = line.slice(1, line.len());
    if pfx == "+" {
        return rest;
    }
    if pfx == "-" {
        throw "YSBASE RESP error: " + rest;
    }
    if pfx == ":" {
        return int(rest);
    }
    if pfx == "$" {
        let blen = int(rest);
        if blen < 0 {
            return null;
        }
        return resp_read_exact(sock, blen);
    }
    if pfx == "*" {
        let count = int(rest);
        if count < 0 {
            return null;
        }
        let items = [];
        let i = 0;
        while i < count {
            items.push(resp_read_reply(sock));
            i += 1;
        }
        return items;
    }
    return line;
}

public class YsbaseCacheStore {
    private let addr;
    private let password;
    private let prefix;
    private let sock;
    private let mu;

    fn new () {
        let host = env("SPID3R_YSBASE_RESP_HOST").unwrap_or(
            env("SPID3R_YSBASE_HOST").unwrap_or("127.0.0.1")
        ).trim();
        if host == "" {
            host = "127.0.0.1";
        }
        let port = env("SPID3R_YSBASE_RESP_PORT").unwrap_or("6379").trim();
        if port == "" {
            port = "6379";
        }
        self.addr = host + ":" + port;
        self.password = env("SPID3R_YSBASE_RESP_PASSWORD").unwrap_or("");
        self.prefix = env("SPID3R_CACHE_PREFIX").unwrap_or("spid3r:");
        self.sock = -1;
        self.mu = mutex(true);
    }

    public fn driver_name(self) -> string {
        let _ = self;
        return "ysbase";
    }

    private fn k(self, key: string) -> string {
        return self.prefix + string(key);
    }

    private fn write_all(self, sock: int, text: string) {
        let _ = self;
        let raw = bytes(text);
        let total = len(raw);
        let buf = iobuf(total);
        if total > 0 {
            buf.copy_from(raw, 0, 0, total);
        }
        let off = 0;
        while off < total {
            let wr = tcp_write_from(sock, buf, off, total - off);
            if wr.is_err() {
                throw "YsbaseCacheStore write error: " + string(wr.unwrap_err());
            }
            let n = int(wr.unwrap());
            if n <= 0 {
                throw "YsbaseCacheStore short write";
            }
            off += n;
        }
    }

    private fn ensure_conn(self) -> int {
        if self.sock >= 0 {
            return self.sock;
        }
        let cr = tcp_connect(self.addr);
        if cr.is_err() {
            throw "YsbaseCacheStore connect failed (" + self.addr + "): " + string(cr.unwrap_err());
        }
        let s = int(cr.unwrap());
        let _nd = tcp_set_nodelay(s, true);
        let _to = tcp_set_timeout(s, 5000);
        if self.password != "" {
            self.write_all(s, resp_encode_cmd(["AUTH", self.password]));
            let _ar = resp_read_reply(s);
        }
        self.sock = s;
        return s;
    }

    private fn close_locked(self) {
        if self.sock >= 0 {
            try {
                let _c = tcp_close(self.sock);
            } catch (_e) {
            }
            self.sock = -1;
        }
    }

    public fn cmd(self, args_list: list) -> any {
        let _g = self.mu.lock();
        try {
            let s = self.ensure_conn();
            let payload = resp_encode_cmd(args_list);
            try {
                self.write_all(s, payload);
                return resp_read_reply(s);
            } catch (_e1) {
                // 1-shot reconnect on dropped loopback socket
                self.close_locked();
                let s2 = self.ensure_conn();
                self.write_all(s2, payload);
                return resp_read_reply(s2);
            }
        } finally {
            self.mu.unlock();
        }
    }

    public fn ping(self) -> bool {
        try {
            let r = self.cmd(["PING"]);
            return string(r).upper() == "PONG";
        } catch (_e) {
            return false;
        }
    }

    public fn get(self, key: string, default_val: any = null) -> any {
        let raw = self.cmd(["GET", self.k(key)]);
        if raw == null {
            return default_val;
        }
        let parsed = cache_json_parse(string(raw), null);
        if parsed == null {
            return raw;
        }
        return parsed;
    }

    public fn put(self, key: string, value: any, seconds: any) -> bool {
        let encoded = json_write(value);
        let ttl = if seconds == null {
            0 } else {
            int(seconds)
        };
        if ttl < 0 {
            return self.forget(key);
        }
        if ttl > 0 {
            let r = self.cmd(["SET", self.k(key), encoded, "EX", string(ttl)]);
            return string(r).upper() == "OK";
        }
        let r2 = self.cmd(["SET", self.k(key), encoded]);
        return string(r2).upper() == "OK";
    }

    public fn add(self, key: string, value: any, seconds: any) -> bool {
        let encoded = json_write(value);
        let ttl = if seconds == null {
            0 } else {
            int(seconds)
        };
        let r = null;
        if ttl > 0 {
            r = self.cmd(["SET", self.k(key), encoded, "NX", "EX", string(ttl)]);
        } else {
            r = self.cmd(["SET", self.k(key), encoded, "NX"]);
        }
        return r != null and string(r).upper() == "OK";
    }

    public fn increment(self, key: string, by: int = 1, ttl_seconds: int = 0) -> int {
        let next = int(self.cmd(["INCRBY", self.k(key), string(by)]));
        if ttl_seconds > 0 {
            let _e = self.cmd(["EXPIRE", self.k(key), string(ttl_seconds)]);
        }
        return next;
    }

    public fn forget(self, key: string) -> bool {
        let _r = self.cmd(["DEL", self.k(key)]);
        return true;
    }

    public fn flush(self) -> bool {
        let r = self.cmd(["FLUSHDB"]);
        return string(r).upper() == "OK";
    }

    public fn has(self, key: string) -> bool {
        let r = self.cmd(["EXISTS", self.k(key)]);
        return int(r) > 0;
    }

    public fn seconds_left(self, key: string) -> int {
        let t = int(self.cmd(["TTL", self.k(key)]));
        if t < 1 {
            return 0;
        }
        return t;
    }

    public fn gc(self) -> int {
        let _ = self;
        return 0;
    }
}
