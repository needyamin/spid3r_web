// tests/test_ysbase.mt
// Unit + live integration tests for YSBASE as Spid3rWeb's default engine:
//   - Default driver resolution -> "ysbase"
//   - Schema Blueprint: MODE STRICT|TURBO|CACHE|COLUMN, TTL, jsonb, vector,
//     tsvector, point, box, uuid, bytea, arrays, GIN & HNSW/IVFFlat indexes
//   - QueryBuilder: JSONB (@>, ?), Full-Text Search (@@), Geo (<@), Vector kNN
//   - Live pgwire v3: SERIAL auto-increment, CRUD, MigrationRunner, Model
//   - Live RESP :6379: YsbaseCacheStore (PING, SET/GET, ADD NX, INCRBY, TTL, DEL)

import "framework/Database/DB";
import "framework/Database/DatabaseManager";
import "framework/Database/Schema";
import "framework/Database/Migration";
import "framework/Database/Model";
import "framework/Cache/Cache";
import "framework/Cache/YsbaseCacheStore";

fn test_default_driver_is_ysbase() {
    let prev = env("SPID3R_DB_DRIVER").unwrap_or("");
    env_set("SPID3R_DB_DRIVER", "");
    let mgr = new DatabaseManager();
    if file_exists(".env") {
        let env_txt = "\n" + read_file(".env").unwrap_or("");
        if env_txt.contains("\nSPID3R_DB_DRIVER=sqlite") or env_txt.contains("\nSPID3R_DB_DRIVER=postgres") or env_txt.contains("\nSPID3R_DB_DRIVER=mysql") {
            if prev != "" {
                env_set("SPID3R_DB_DRIVER", prev);
            }
            println("  [SKIP] test_default_driver_is_ysbase (project .env overrides driver)");
            return;
        }
    }
    assert(
        mgr.driver_name() == "ysbase",
        "default driver must be ysbase, got " + mgr.driver_name()
    );
    if prev != "" {
        env_set("SPID3R_DB_DRIVER", prev);
    }
    println("  [PASS] test_default_driver_is_ysbase");
}

fn test_ysbase_blueprint_ddl() {
    let bp = new Blueprint();
    bp.mode("CACHE");
    bp.ttl("10m");
    bp.id();
    bp.string("title", 120);
    bp.jsonb("meta").nullable();
    bp.vector("embedding").nullable();
    bp.tsvector("search_doc").nullable();
    bp.point("loc").nullable();
    bp.box("bounds").nullable();
    bp.uuid("ext_id").nullable();
    bp.bytea("blob").nullable();
    bp.intArray("tags").nullable();
    bp.textArray("labels").nullable();
    bp.ginIndex("idx_docs_fts", ["search_doc"]);
    bp.vectorIndex(
        "idx_docs_vec",
        "embedding",
        "hnsw",
        "vector_l2_ops",
        "m = 8, ef_construction = 32"
    );

    let sql = bp.to_sql("ys_docs", "ysbase");
    assert(sql.contains("id SERIAL PRIMARY KEY"), "ysbase id -> SERIAL PRIMARY KEY");
    assert(sql.contains("title VARCHAR(120) NOT NULL"), "ysbase string -> VARCHAR(120)");
    assert(sql.contains("meta JSONB"), "ysbase jsonb");
    assert(sql.contains("embedding VECTOR"), "ysbase vector");
    assert(sql.contains("search_doc TSVECTOR"), "ysbase tsvector");
    assert(sql.contains("loc POINT"), "ysbase point");
    assert(sql.contains("bounds BOX"), "ysbase box");
    assert(sql.contains("ext_id UUID"), "ysbase uuid");
    assert(sql.contains("blob BYTEA"), "ysbase bytea");
    assert(sql.contains("tags INT8[]"), "ysbase intArray");
    assert(sql.contains("labels TEXT[]"), "ysbase textArray");
    assert(sql.contains("MODE CACHE TTL 10m"), "ysbase MODE CACHE TTL 10m");
    assert(bp.indexes.len() == 2, "two indexes registered");
    println("  [PASS] test_ysbase_blueprint_ddl");
}

fn test_ysbase_query_builder_sql() {
    let q = DB.table("ys_docs")
    .whereJsonContains("meta", "{\"active\":true}")
    .whereJsonHasKey("meta", "owner")
    .whereFullText("search_doc", "spid3r yamos")
    .whereWithinBox("loc", "(10,10),(0,0)")
    .orderByVectorDistance("embedding", "[1,2,3]", "cosine")
    .limit(5);
    let built = q.build_select_sql();
    let sql = built["sql"];
    assert(sql.contains("meta @> ?::jsonb"), "jsonb @> operator");
    assert(sql.contains("meta ? ?"), "jsonb ? operator");
    assert(sql.contains("search_doc @@ plainto_tsquery(?)"), "fts @@ operator");
    assert(sql.contains("loc <@ ?::box"), "geo <@ box operator");
    assert(sql.contains("ORDER BY embedding <=> ?::vector ASC"), "vector cosine kNN");
    assert(built["params"].len() == 5, "all 5 params bound");
    println("  [PASS] test_ysbase_query_builder_sql");
}

fn test_ysbase_live() {
    let mgr = new DatabaseManager();
    if mgr.driver_name() != "ysbase" {
        println("  [SKIP] test_ysbase_live (driver is " + mgr.driver_name() + ")");
        return;
    }
    let alive = false;
    try {
        alive = mgr.ping();
    } catch (_e) {
        alive = false;
    }
    if not alive {
        println("  [SKIP] test_ysbase_live (ysbased unreachable on :5432)");
        return;
    }

    // 1. Live Schema + MODE STRICT + SERIAL + JSONB + Vector + FTS + Geo
    Schema.dropIfExists("spid3r_ys_items");
    Schema.create("spid3r_ys_items", fn(t) {
        t.mode("STRICT");
        t.id();
        t.string("name", 120);
        t.jsonb("meta").nullable();
        t.vector("emb").nullable();
        t.tsvector("tsv").nullable();
        t.point("loc").nullable();
        t.ginIndex("idx_spid3r_ys_tsv", ["tsv"]);
        t.vectorIndex(
            "idx_spid3r_ys_emb",
            "emb",
            "hnsw",
            "vector_l2_ops",
            "m = 8, ef_construction = 16"
        );
    });

    let id1 = DB.table("spid3r_ys_items").insert({
        "name": "alpha",
        "meta": "{\"tier\":\"pro\",\"ok\":true}",
        "emb": "[1,0,0]",
        "tsv": "fast hybrid database",
        "loc": "(2,3)"
    });
    let id2 = DB.table("spid3r_ys_items").insert({
        "name": "beta",
        "meta": "{\"tier\":\"free\",\"ok\":false}",
        "emb": "[0,1,0]",
        "tsv": "web framework template",
        "loc": "(20,30)"
    });
    assert(id1 == 1 and id2 == 2, "SERIAL auto-increment returned 1 then 2");

    let jrows = DB.table("spid3r_ys_items").whereJsonContains("meta", "{\"tier\":\"pro\"}").get();
    assert(jrows.len() == 1 and jrows[0]["name"] == "alpha", "live jsonb @> query");

    let frows = DB.table("spid3r_ys_items").whereFullText("tsv", "hybrid").get();
    assert(frows.len() == 1 and frows[0]["name"] == "alpha", "live FTS GIN @@ query");

    let grows = DB.table("spid3r_ys_items").whereWithinBox("loc", "(10,10),(0,0)").get();
    assert(
        grows.len() == 1 and grows[0]["name"] == "alpha",
        "live geo point <@ box query"
    );

    let vrows = DB.table("spid3r_ys_items").orderByVectorDistance("emb", "[0,0.9,0]", "l2").limit(1).get();
    assert(vrows.len() == 1 and vrows[0]["name"] == "beta", "live vector kNN L2 query");

    // 2. MODE CACHE + TTL DDL
    Schema.dropIfExists("spid3r_ys_ephemeral");
    Schema.create("spid3r_ys_ephemeral", fn(t) {
        t.mode("CACHE");
        t.ttl("5m");
        t.id();
        t.string("val", 64);
    });
    Schema.dropIfExists("spid3r_ys_ephemeral");
    Schema.dropIfExists("spid3r_ys_items");

    // 3. MigrationRunner creates YSBASE MODE STRICT migrations table
    let mr = new MigrationRunner();
    mr.ensure_migrations_table();
    let mrows = DB.select("SELECT tablename FROM ys_tables WHERE tablename = 'migrations'");
    assert(mrows.len() == 1, "migrations table created on YSBASE");

    println("  [PASS] test_ysbase_live");
}

fn test_ysbase_resp_cache_live() {
    let cs = new YsbaseCacheStore();
    if not cs.ping() {
        println("  [SKIP] test_ysbase_resp_cache_live (RESP unreachable on :6379)");
        return;
    }
    assert(cs.driver_name() == "ysbase", "cache driver name is ysbase");
    assert(cs.put("k1", {
        "hello": "world", "n": 42
    }, 60), "RESP SET EX ok");
    assert(cs.has("k1"), "RESP EXISTS true");
    let v = cs.get("k1", null);
    assert(
        v != null and v["hello"] == "world" and int(v["n"]) == 42,
        "RESP GET JSON roundtrip"
    );
    assert(not cs.add("k1", "dup", 60), "RESP SET NX rejects existing key");
    assert(cs.add("k2", "fresh", 60), "RESP SET NX accepts new key");
    assert(cs.seconds_left("k2") > 0, "RESP TTL positive");
    assert(cs.increment("cnt", 3, 60) == 3, "RESP INCRBY first");
    assert(cs.increment("cnt", 2, 60) == 5, "RESP INCRBY second");
    cs.forget("k1");
    cs.forget("k2");
    cs.forget("cnt");
    assert(not cs.has("k1"), "RESP DEL removed key");
    println("  [PASS] test_ysbase_resp_cache_live");
}

fn main() {
    println("\n=== Running YSBASE Integration & Capability Suite ===");
    test_default_driver_is_ysbase();
    test_ysbase_blueprint_ddl();
    test_ysbase_query_builder_sql();
    test_ysbase_live();
    test_ysbase_resp_cache_live();
    DB.close();
    println("=== All YSBASE Tests Passed! ===\n");
    return 0;
}
