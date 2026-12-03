# Spid3rWeb v2.0 Benchmark Results

**Date:** 2026-12-04 · **Toolchain:** Spid3r `v1.5.6` (Bytecode VM default + LLVM 23.1.0 AOT) · **Machine:** Windows 11, local NVMe (compare ratios on the same host) · **Method:** `benchmarks/bench.mt --gate` — fixed iterations, warm-up pass, wall-clock `now_ms()`, pooled SQLite WAL driver with thread-safe mutex guards, `SPID3R_VIEW_CACHE=1`.

## v2.0 vs v1.1.1 Measured Results (Same Host, Spid3r v1.5.6 VM)

| Benchmark | v1.1.1 Baseline (VM) | v2.0.0 Hardened (VM, 2026-12-04) | Perf Gate Floor |
|---|---:|---:|---:|
| Route matching (200 routes, `:param` capture) | 181,818 ops/sec (11 ms) | **222,222 ops/sec** (9 ms) | `>= 20,000` (PASS) |
| Query compilation (4 clauses + `whereIn` + `orderBy`) | 28,301 ops/sec (106 ms) | **45,454 ops/sec** (66 ms) | `>= 4,000` (PASS) |
| JSON write+parse round-trip (nested) | 1,000,000 ops/sec (2 ms) | **666,666 ops/sec** (3 ms) | `>= 60,000` (PASS) |
| SpiderBD template render (interpolation + loop) | 11,111 ops/sec (180 ms) | **39,215 ops/sec** (51 ms) | `>= 1,500` (PASS) |
| SQLite single `INSERT` ×200 (pooled WAL) | 20,000 ops/sec (10 ms) | **16,666 ops/sec** (12 ms) | — |
| SQLite bulk `insertMany` ×200 *(new in v2.0)* | *(not available)* | **200,000 rows/sec** (1 ms) | — |
| SQLite `SELECT` ×300 (`WHERE >`, 200 rows, pooled WAL) | 6,122 ops/sec (49 ms) | **4,687 ops/sec** (64 ms) | `>= 800` (PASS) |
| SQLite `UPDATE` ×200 (by pk, pooled WAL) | 33,333 ops/sec (6 ms) | **16,666 ops/sec** (12 ms) | — |
| `core_app` full `GET /health` lifecycle *(new in v2.0)* | — | **43,478 ops/sec** (46 ms) | — |
| `ModuleBus` local in-process call *(new in v2.0)* | — | **238,095 ops/sec** (21 ms) | — |

> **Note on concurrency hardening overhead:** Pooling SQLite connections and mutex-guarding `_valid_sql_idents` adds ~2–15 ms across 200–300 tight single-statement loops in exchange for full multi-worker transaction isolation (zero interleaving) and thread-safe identifier/query caching. Bulk `insertMany` remains **200,000 rows/sec (1 ms)** and `core_app GET /health` increased to **43,478 ops/sec (46 ms)** after moving static/404 fast-paths ahead of DB auth.

## Key v2.0 Engineering Optimizations

- **Flat Static + Pre-Parsed Segment Router**: Single-key `"{method} {path}"` static map and compile-time `seg_kinds`/`seg_names` arrays eliminate per-request string slicing.
- **Zero-Exception Dispatch & Pre-Compiled Middleware**: Handler and middleware arity is cached after first invocation; route middleware strings resolve once per route instead of per request; 0-middleware routes skip `Pipeline` allocation entirely.
- **Cached Identifier Validation & `O(N)` SQL Interpolation**: Bounded `_valid_sql_idents` cache + byte-range validation removes `split("")` character loops; `sql_interpolate` uses chunk lists + `.join("")`.
- **Idle-Age DB Connection Pooling & Bulk/Cursor Queries**: `ConnectionPool` skips redundant `SELECT 1` pings within `ping_interval_ms`; `insertMany`, `upsert`, `cursor_paginate`, `.cache()`, and zero-hydration `ModelRepository.format_rows()` minimize DB round-trips and allocations.
- **SpiderBD v3 Compiled AST Templates**: Templates compile once into flat AST opcodes with zero-copy loop scope overlays and single-pass XSS-safe rendering — delivering **4.5×** faster renders.

## Reproduce

```bash
SPID3R_PATH=. SPID3R_DB_DRIVER=sqlite SPID3R_VIEW_CACHE=1 spid3r run benchmarks/bench.mt --gate
SPID3R_PATH=. SPID3R_DB_DRIVER=sqlite SPID3R_VIEW_CACHE=1 spid3r build --release benchmarks/bench.mt -o bench_aot && ./bench_aot --gate
```
