// framework/Database/ConnectionPool.mt
// High-Performance Mutex-Guarded Connection Pool with Idle-Age Health Checks

/// Mutex-guarded idle connection pool that skips redundant `SELECT 1` pings
/// when a pooled connection was recently active (`idle_ms < ping_interval_ms`).
public class ConnectionPool {
    private let factory;
    public let max_size;
    public let ping_interval_ms;
    private let idle;
    private let pool_lock;
    private let stats_map;

    fn new (factory, max_size: int = 4, ping_interval_ms: int = 30_000) {
        self.factory = factory;
        self.max_size = if max_size > 0 {
            max_size
        } else {
            1
        };
        self.ping_interval_ms = if ping_interval_ms >= 0 {
            ping_interval_ms
        } else {
            30_000
        };
        self.idle = [];
        self.pool_lock = mutex(true);
        self.stats_map = {
            "created": 0,
            "reconnected": 0,
            "acquired": 0,
            "released": 0,
            "pings_executed": 0,
            "pings_skipped": 0
        };
    }

    public fn acquire(self) -> any {
        let slot = null;
        let _g = self.pool_lock.lock();
        if self.idle.len() > 0 {
            slot = self.idle.pop();
        }
        self.stats_map["acquired"] = int(self.stats_map["acquired"]) + 1;
        self.pool_lock.unlock();

        if slot != null {
            let conn = slot["conn"];
            let idle_ms = now_ms() - int(slot["released_at"]);
            if self.ping_interval_ms > 0 and idle_ms < self.ping_interval_ms {
                let _gs = self.pool_lock.lock();
                self.stats_map["pings_skipped"] = int(self.stats_map["pings_skipped"]) + 1;
                self.pool_lock.unlock();
                return conn;
            }
            let _gp = self.pool_lock.lock();
            self.stats_map["pings_executed"] = int(self.stats_map["pings_executed"]) + 1;
            self.pool_lock.unlock();
            let healthy = false;
            try {
                healthy = conn.ping();
            } catch (_e) {
                healthy = false;
            }
            if healthy {
                return conn;
            }
            try {
                conn.close();
            } catch (_e2) {
            }
            let _g2 = self.pool_lock.lock();
            self.stats_map["reconnected"] = int(self.stats_map["reconnected"]) + 1;
            self.pool_lock.unlock();
        }

        let factory_fn = self.factory;
        let fresh = factory_fn();
        let _g3 = self.pool_lock.lock();
        self.stats_map["created"] = int(self.stats_map["created"]) + 1;
        self.pool_lock.unlock();
        return fresh;
    }

    public fn release(self, conn: any) {
        if conn == null {
            return;
        }
        let close_overflow = false;
        let released_at = now_ms();
        let _g = self.pool_lock.lock();
        self.stats_map["released"] = int(self.stats_map["released"]) + 1;
        if self.idle.len() < self.max_size {
            self.idle.push({
                "conn": conn, "released_at": released_at
            });
        } else {
            close_overflow = true;
        }
        self.pool_lock.unlock();
        if close_overflow {
            try {
                conn.close();
            } catch (_e) {
            }
        }
    }

    public fn stats(self) -> map {
        let _g = self.pool_lock.lock();
        let out = {
            "max_size": self.max_size,
            "idle": self.idle.len(),
            "created": self.stats_map["created"],
            "reconnected": self.stats_map["reconnected"],
            "acquired": self.stats_map["acquired"],
            "released": self.stats_map["released"],
            "pings_executed": self.stats_map["pings_executed"],
            "pings_skipped": self.stats_map["pings_skipped"]
        };
        self.pool_lock.unlock();
        return out;
    }

    public fn close_all(self) {
        let _g = self.pool_lock.lock();
        let slots = self.idle;
        self.idle = [];
        self.pool_lock.unlock();
        for s in slots {
            try {
                s["conn"].close();
            } catch (_e) {
            }
        }
    }
}
