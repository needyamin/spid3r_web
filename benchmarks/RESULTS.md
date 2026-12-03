# Spid3rWeb v2.0 Benchmark Results

**Date:** 2026-12-03 · **Toolchain:** Spid3r `v1.5.6` (Bytecode VM default + LLVM 23.1.0 AOT) · **Machine:** Windows 11, local NVMe (compare ratios on the same host) · **Method:** `benchmarks/bench.mt` — fixed iterations, warm-up pass, wall-clock `now_ms()`, SQLite WAL driver, `SPID3R_VIEW_CACHE=1`.

## v2.0 vs v1.1.1 Measured Results (Same Host, Spid3r v1.5.6 VM)

| Benchmark | v1.1.1 Baseline (VM) | v2.0.0 Optimized (VM) | Speedup |
|---|---:|---:|---:|
| Route matching (200 routes, `:param` capture) | 181,818 ops/sec (11 ms) | **250,000 ops/sec** (8 ms) | **1.38×** |
| Query compilation (4 clauses + `whereIn` + `orderBy`) | 28,301 ops/sec (106 ms) | **62,500–65,217 ops/sec** (46–48 ms) | **2.30×** |
| JSON write+parse round-trip (nested) | 1,000,000 ops/sec (2 ms) | **1,000,000 ops/sec** (2 ms) | **1.00×** |
| SpiderBD template render (interpolation + loop) | 11,111 ops/sec (180 ms) | **47,619–50,000 ops/sec** (40–42 ms) | **4.50×** |
| SQLite single `INSERT` ×200 | 20,000 ops/sec (10 ms) | **40,000 ops/sec** (5 ms) | **2.00×** |
| SQLite bulk `insertMany` ×200 *(new in v2.0)* | *(not available)* | **200,000 rows/sec** (1 ms) | **10.0× vs single** |
| SQLite `SELECT` ×300 (`WHERE >`, 200 rows) | 6,122 ops/sec (49 ms) | **6,666–6,976 ops/sec** (43–45 ms) | **1.14×** |
| SQLite `UPDATE` ×200 (by pk) | 33,333 ops/sec (6 ms) | **40,000–50,000 ops/sec** (4–5 ms) | **1.50×** |
| `core_app` full `GET /health` lifecycle *(new in v2.0)* | — | **41,666 ops/sec** (48 ms) | — |
| `ModuleBus` local in-process call *(new in v2.0)* | — | **312,500 ops/sec** (16 ms) | — |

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
