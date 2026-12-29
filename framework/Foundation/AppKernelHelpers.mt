// framework/Foundation/AppKernelHelpers.mt
// Response coercion, normalization, finalization, and middleware resolution helpers for Application.

import "http";
import "framework/Http/Response";
import "framework/Http/Middleware";

public fn build_default_middleware_registry() -> map {
    let reg = {
    };
    reg["auth"] = fn(_args) {
        return new AuthMiddleware();
    };
    reg["guest"] = fn(_args) {
        return new GuestMiddleware();
    };
    reg["cors"] = fn(_args) {
        return new CorsMiddleware();
    };
    reg["logger"] = fn(_args) {
        return new LoggerMiddleware();
    };
    reg["etag"] = fn(_args) {
        return new EtagMiddleware();
    };
    reg["request_id"] = fn(_args) {
        return new RequestIdMiddleware();
    };
    reg["throttle"] = fn(args) {
        let max_attempts = if args.len() > 0 {
            int(args[0])
        } else {
            60
        };
        let decay_seconds = if args.len() > 1 {
            int(args[1])
        } else {
            60
        };
        return new ThrottleMiddleware(max_attempts, decay_seconds);
    };
    return reg;
}

public fn coerce_app_output(res: any) -> any {
    if res == null {
        let empty = response("", 200);
        empty.headers["content-type"] = "text/plain";
        return empty;
    }
    let t = type_of(res);
    if t == "Response" or t == "instance" {
        return res;
    }
    if t == "map" {
        if res.has("status") and res.has("headers") and res.has("body") {
            return res;
        }
        return json(res, 200);
    }
    if t == "list" {
        return json(res, 200);
    }
    if t == "string" {
        return html(res, 200);
    }
    let txt = response(string(res), 200);
    txt.headers["content-type"] = "text/plain; charset=utf-8";
    return txt;
}

public fn normalize_app_response(res: any) -> map {
    let coerced = coerce_app_output(res);
    if type_of(coerced) == "map" and coerced.has("status") and coerced.has("headers") {
        return coerced;
    }
    return coerced.to_http();
}

/// Attach permissive CORS headers to JSON and `/api/` responses when not already set.
public fn apply_auto_cors_headers(req_path: string, http_map: map) -> map {
    if type_of(http_map) != "map" or not http_map.has("headers") or http_map["headers"] == null {
        return http_map;
    }
    let hdrs = http_map["headers"];
    let ht = type_of(hdrs);
    if ht == "map" {
        if hdrs.has("access-control-allow-origin") {
            return http_map;
        }
        let ct = "";
        if hdrs.has("content-type") {
            ct = string(hdrs["content-type"]);
        }
        if not req_path.starts_with("/api/") and not ct.contains("application/json") {
            return http_map;
        }
        hdrs["access-control-allow-origin"] = "*";
        hdrs["access-control-allow-methods"] = "GET, POST, PUT, DELETE, PATCH, OPTIONS";
        hdrs["access-control-allow-headers"] = "content-type, authorization, x-requested-with, x-csrf-token";
        return http_map;
    }
    if ht == "list" {
        let has_acao = false;
        let is_json = false;
        for entry in hdrs {
            if type_of(entry) == "map" and entry.has("name") and entry.has("value") {
                let lk = string(entry["name"]).lower();
                if lk == "access-control-allow-origin" {
                    has_acao = true;
                } elif lk == "content-type" and string(entry["value"]).contains("application/json") {
                    is_json = true;
                }
            }
        }
        if not has_acao and (is_json or req_path.starts_with("/api/")) {
            append_http_header(http_map, "access-control-allow-origin", "*");
            append_http_header(
                http_map,
                "access-control-allow-methods",
                "GET, POST, PUT, DELETE, PATCH, OPTIONS"
            );
            append_http_header(
                http_map,
                "access-control-allow-headers",
                "content-type, authorization, x-requested-with, x-csrf-token"
            );
        }
    }
    return http_map;
}

/// Standard 204 preflight response for permissive CORS (`OPTIONS`).
public fn auto_cors_preflight_http() -> map {
    let hdrs = {
        "content-type": "text/plain; charset=utf-8",
        "access-control-allow-origin": "*",
        "access-control-allow-methods": "GET, POST, PUT, DELETE, PATCH, OPTIONS",
        "access-control-allow-headers": "content-type, authorization, x-requested-with, x-csrf-token"
    };
    return http_response(204, hdrs, "");
}

public fn finalize_app_http_response(
    req: any,
    http_map: map,
    is_prod: bool,
    auto_hsts: bool,
    hsts_val: string
) -> map {
    let has_dirty_session = req.session_store != null and req.session_store.is_dirty();
    let need_hsts = is_prod and auto_hsts;
    if not has_dirty_session and not need_hsts {
        return http_map;
    }
    let secure_req = req.is_secure();
    if has_dirty_session {
        req.session_store.commit_to_http(http_map, secure_req);
    }
    if need_hsts and secure_req and type_of(http_map) == "map" and http_map.has("headers") {
        let hdrs = http_map["headers"];
        let ht = type_of(hdrs);
        if ht == "map" {
            if not hdrs.has("strict-transport-security") {
                hdrs["strict-transport-security"] = hsts_val;
            }
        } elif ht == "list" {
            let has_hsts = false;
            for entry in hdrs {
                if type_of(entry) == "map" and entry.has("name") and string(entry["name"]).lower() == "strict-transport-security" {
                    has_hsts = true;
                    break;
                }
            }
            if not has_hsts {
                append_http_header(http_map, "strict-transport-security", hsts_val);
            }
        }
    }
    return http_map;
}

public fn resolve_app_middleware(registry: map, mw_names: list) -> list {
    let resolved = [];
    for name in mw_names {
        if type_of(name) != "string" {
            resolved.push(name);
            continue;
        }
        let raw = string(name).trim().lower();
        if raw == "" {
            continue;
        }
        let base = raw;
        let args = [];
        let colon = raw.index_of(":");
        if colon > 0 {
            base = raw.slice(0, colon).trim();
            let arg_str = raw.slice(colon + 1, raw.len()).trim();
            if arg_str != "" {
                for a in arg_str.split(",") {
                    args.push(a.trim());
                }
            }
        }
        if registry.has(base) {
            let factory = registry[base];
            resolved.push(factory(args));
        } else {
            throw "Unknown middleware alias '{raw}'. Register it via app.middleware(\"{base}\", factory).";
        }
    }
    return resolved;
}
