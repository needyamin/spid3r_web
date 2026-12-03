<div align="center">
<pre>
███████╗██████╗ ██╗██████╗ ██████╗ ██████╗   ██╗    ██╗███████╗██████╗&nbsp;
██╔════╝██╔══██╗██║██╔══██╗╚════██╗██╔══██╗  ██║    ██║██╔════╝██╔══██╗
███████╗██████╔╝██║██║  ██║ █████╔╝██████╔╝  ██║ █╗ ██║█████╗  ██████╔╝
╚════██║██╔═══╝ ██║██║  ██║ ╚═══██╗██╔══██╗  ██║███╗██║██╔══╝  ██╔══██╗
███████║██║     ██║██████╔╝██████╔╝██║  ██║  ╚███╔███╔╝███████╗██████╔╝
╚══════╝╚═╝     ╚═╝╚═════╝ ╚═════╝ ╚═╝  ╚═╝   ╚══╝╚══╝ ╚══════╝╚═════╝&nbsp;
</pre>

</div>

**Spid3rWeb v2.0.0** — An ultra-fast, lightweight, modular MVC, REST API, and Microservice framework for **Spid3r** (`.mt` sources) with zero external dependencies. Built around a pay-only-for-what-you-use micro-kernel (`Core`, `Mvc`, `Api`, `Microservice`, and full-stack `Web`), featuring a flat O(1) pre-parsed router, pre-compiled Onion middleware, idle-aware DB connection pooling, bulk/cursor/cached ORM, SpiderBD v3 compiled AST templates, built-in `HttpClient`, automatic OpenAPI 3.1 docs, and zero-rewrite Monolith ↔ Microservice `ModuleBus`.

## Quick Start

```bash
sh install.sh --serve       # install pinned Spid3r, configure .env + APP_KEY, migrate, serve
```

Or manually (with Spid3r `v1.5.6+` / `v1.1.1+`):

```bash
cp .env.example .env
spid3r magic key:generate
spid3r magic migrate
spid3r magic serve          # http://127.0.0.1:8000 (health: /health)
```

### Clean MVC & REST API (`framework/Api` or `framework/Web`)

```spid3r
import "framework/Api";
import "framework/Database/ModelRepository";

let app = api_app();
let Post = define_model("posts", {"fillable": ["title", "body", "published"], "casts": {"published": "bool"}});

app.api("v1", fn(api) {
    api.get("/posts", fn(req) {
        return api_ok(Post.cursor_paginate(req.query("cursor"), req.per_page(20)));
    }).summary("List posts").tags(["Posts"]);

    api.post("/posts", fn(req) {
        let data = req.validate_or_fail({"title": "required|min:3", "body": "required|min:10"});
        return api_created(Post.create(data).to_map());
    }).middleware(["auth", "role:editor", "throttle:60,60"]);
});

enable_openapi(app, "/api/openapi.json", "/api/docs", {"title": "Blog API", "version": "2.0.0"});
app.listen(8000);
```

### Lightweight Microservice (`framework/Microservice` — 100% Opt-In)

```spid3r
import "framework/Microservice";

let svc = service("orders", {
    "version": "2.0.0",
    "port": 8002,
    "auth": "hmac",
    "discovery": {"users": env("SERVICE_USERS_URL").unwrap_or("http://127.0.0.1:8001")}
});

svc.post("/api/v1/orders", fn(req) {
    // Runs in-process in monolith mode or over HMAC-signed HTTP RPC when split!
    let user = svc.call_rpc("users", "get_profile", {"id": req.int("user_id")}, req);
    svc.publish("order.created", {"user_id": user["id"]});
    return api_created({"customer": user["name"]});
});

svc.listen(); // Auto-serves /health/live, /health/ready, /metrics
```

> [!TIP]
> Try the runnable zero-setup demos without opening a persistent server:
> - MVC REST API: `SPID3R_PATH=. spid3r run examples/task-api/main.mt`
> - Monolith ↔ Microservice toggle: `SPID3R_PATH=. spid3r run examples/microservice-demo/main.mt`

## Layered Modular Entrypoints

| Import Barrel | Purpose | Loaded Overhead |
|---|---|---|
| `framework/Core` | Ultra-fast micro-kernel (`core_app`, `Router`, lazy `Request`/`Response`, `Middleware`) | Minimal (no DB, Views, Mail, Queue, Storage) |
| `framework/Api` | REST APIs (`api_app`, versioning, RBAC/Scopes/API Keys, `Gate`, `HttpClient`, OpenAPI 3.1) | Slim JSON API stack |
| `framework/Mvc` | Clean MVC web apps (`mvc_app`, `Controller`, `DB`/ORM, SpiderBD v3 views, Sessions, CSRF) | MVC web stack |
| `framework/Microservice` | Opt-in microservices (`service`, `ServiceRegistry`, `ServiceAuth`, `ModuleBus`, `MessageBus`, probes) | Opt-in only — monoliths pay zero cost |
| `framework/Web` | Full-stack convenience & v1 backward-compatible barrel | Full stack |

## Features

| Area | Highlights |
|---|---|
| **Routing & Core** | Isolated `Application`, O(1) flat static + pre-parsed segment matcher (`250k ops/sec`), boot-cached `Config`, pre-compiled middleware chains, zero-exception arity-cached dispatch, `41.6k req/sec` full lifecycle |
| **Database & ORM** | Idle-age `ConnectionPool`, cached identifier guardrail & `O(N)` interpolation (`65k ops/sec`), SQLite WAL/mmap PRAGMAs, `insertMany` (`200k rows/sec`), `upsert`, keyset `cursor_paginate`, `.cache(ttl)`, fluent `.with()` eager loading, zero-hydration `format_rows`, named DB connections |
| **SpiderBD v3 Views** | Compiled AST template engine (`50k renders/sec`), zero-copy loop scopes, `@if`/`@foreach`/`@csrf`/`@method`, single-pass XSS-safe escaping |
| **REST API & Client** | URI & Header API versioning, `role:`/`scope:`/`api_key:` middleware, `Gate` policies, `HttpClient` over native `http_fetch` (retries + circuit breaker), automatic OpenAPI 3.1 JSON + `/api/docs` UI |
| **Microservices** | `service()`, `/health/live`, `/health/ready`, `/metrics`, HMAC-SHA256 replay-protected `ServiceAuth` + Service JWTs, `ServiceRegistry` (static/env/DNS/heartbeat), unified in-process ↔ HTTP `ModuleBus` (`312k local calls/sec`), `MessageBus` pub/sub with idempotency |
| **Testing & Tooling** | In-memory `TestClient`, 30 automated test suites (`spid3r magic test`), 41 Magic CLI commands including `make:service`, `make:module`, `make:policy` |

## Magic CLI Commands

```bash
# Serve, Build & Docs
spid3r magic serve                      # HTTP/HTTPS server (--port/--watch/--tls)
spid3r magic build --release --bundle   # Native LLVM-23 AOT binary + assets
spid3r magic build --bytecode-only      # Compiled .matrixc (`spid3r exec`)
spid3r magic docs                       # API docs (docs/build/api.html, --json)
spid3r magic bench [--gate]             # Micro-benchmarks and perf gate

# Verification, Health & Hygiene
spid3r magic test                       # 30 suites (--filter/--differential)
spid3r magic doctor [--fix] [--strict]  # Runtime, perms, APP_KEY, ini & DB
spid3r magic config:check               # Validate all config/*.mt files
spid3r magic lint                       # `spid3r config validate` + `spid3r check`
spid3r magic fmt [--check]              # Format or verify with `spid3r fmt`
spid3r magic route:list                 # List registered routes and names

# Generators (.mt sources)
spid3r magic make:controller <Name>     # MVC controller
spid3r magic make:model <Name> [-m]     # Model repository (+ optional migration)
spid3r magic make:middleware <Name>     # Onion HTTP middleware
spid3r magic make:policy <Name>         # Authorization Policy gate
spid3r magic make:module <Name>         # Modular-monolith domain (splittable)
spid3r magic make:service <name>        # Standalone microservice in services/<name>/
spid3r magic make:provider <Name>       # ServiceProvider
spid3r magic make:request <Name>        # Validation request class
spid3r magic make:resource <Name>       # REST resource transformer
spid3r magic make:command <Name>        # Magic CLI console command
spid3r magic make:seeder <Name>         # Database seeder class
spid3r magic make:test <name>           # TestClient test suite
spid3r magic make:migration <name>      # Timestamped migration (--fn for up/down)
```

## Documentation

| Document | Description |
|---|---|
| [AGENTS.md](AGENTS.md) | AI Agent Constitution, coding standards, Spid3r traps & verification gates |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | v2.0 layered architecture, module map & request lifecycle |
| [docs/SECURITY.md](docs/SECURITY.md) | Threat model, CSRF, sessions, ServiceAuth HMAC & runtime sandbox |
| [docs/DRIVERS.md](docs/DRIVERS.md) | SQLite, PostgreSQL & MySQL/MariaDB support matrix |
| [docs/DEPLOY.md](docs/DEPLOY.md) | AOT binary, Docker, Nginx & Caddy deployment |
| [benchmarks/RESULTS.md](benchmarks/RESULTS.md) | v2.0 VM & LLVM-23 AOT benchmarks vs v1.1.1 baseline |
| [examples/task-api/main.mt](examples/task-api/main.mt) | Runnable zero-setup MVC API example |
| [examples/microservice-demo/main.mt](examples/microservice-demo/main.mt) | Runnable Monolith ↔ Microservice toggle example |

## License

GPL-3.0-or-later.
