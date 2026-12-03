// framework/Microservice/MessageBus.mt
// Spid3rWeb v2.0 Lightweight Opt-In Async Messaging / Event Pub-Sub Bus
// Adapters:
//   - "memory"  (zero-overhead in-process pub/sub for monoliths & tests)
//   - "webhook" (HTTP/JSON signed event push to remote subscriber URLs)
//   - "queue"   (delegates to an optional injected queue adapter supporting `.push(topic, envelope)`)
// Includes built-in idempotency-key deduplication so retried deliveries run at most once.

import "framework/Http/Client";
import "framework/Microservice/ServiceAuth";

public class MessageBus {
    public let driver;
    public let service_name;
    public let secret;
    private let subscribers;
    private let webhooks;
    private let seen_ids;
    private let queue_adapter;
    private let lock;

    fn new (opts: any = null) {
        self.driver = "memory";
        self.service_name = "app";
        self.secret = "";
        self.subscribers = {
        };
        self.webhooks = {
        };
        self.seen_ids = {
        };
        self.queue_adapter = null;
        self.lock = mutex(true);

        if opts != null and type_of(opts) == "map" {
            if opts.has("driver") {
                self.driver = string(opts["driver"]).lower();
            }
            if opts.has("service_name") {
                self.service_name = string(opts["service_name"]);
            }
            if opts.has("secret") {
                self.secret = string(opts["secret"]);
            }
            if opts.has("queue") {
                self.queue_adapter = opts["queue"];
            }
        }
    }

    /// Subscribe an in-process handler `fn(payload, envelope)` to `topic`.
    public fn on(self, topic: string, handler: any) -> MessageBus {
        let t = string(topic).trim();
        let _g = self.lock.lock();
        if not self.subscribers.has(t) {
            self.subscribers[t] = [];
        }
        self.subscribers[t].push(handler);
        self.lock.unlock();
        return self;
    }

    /// Register a remote HTTP webhook subscriber URL for `topic`.
    public fn subscribe_url(self, topic: string, target_url: string) -> MessageBus {
        let t = string(topic).trim();
        let _g = self.lock.lock();
        if not self.webhooks.has(t) {
            self.webhooks[t] = [];
        }
        self.webhooks[t].push(string(target_url).trim());
        self.lock.unlock();
        return self;
    }

    private fn mark_and_check_duplicate(self, idempotency_key: string) -> bool {
        if idempotency_key == "" {
            return false;
        }
        let _g = self.lock.lock();
        if self.seen_ids.has(idempotency_key) {
            self.lock.unlock();
            return true;
        }
        self.seen_ids[idempotency_key] = int(unix_time());
        self.lock.unlock();
        return false;
    }

    /// Deliver an incoming envelope to local subscribers (respecting idempotency key).
    public fn deliver_local(self, topic: string, payload: any, envelope: map) -> int {
        let idem = if envelope.has("id") {
            string(envelope["id"])
        } else {
            ""
        };
        if self.mark_and_check_duplicate(idem) {
            return 0;
        }
        let handlers = [];
        let _g = self.lock.lock();
        if self.subscribers.has(topic) {
            for h in self.subscribers[topic] {
                handlers.push(h);
            }
        }
        self.lock.unlock();
        let count = 0;
        for h in handlers {
            h(payload, envelope);
            count += 1;
        }
        return count;
    }

    /// Publish an event on `topic` with optional `idempotency_key`.
    public fn publish(
        self,
        topic: string,
        payload: any,
        idempotency_key: string = ""
    ) -> map {
        let t = string(topic).trim();
        let msg_id = idempotency_key;
        if msg_id == "" {
            msg_id = "msg_" + hex_encode(random_bytes(8).unwrap());
        }
        let envelope = {
            "id": msg_id,
            "topic": t,
            "source": self.service_name,
            "timestamp": int(unix_time()),
            "payload": payload
        };

        let delivered = 0;

        // 1. Optional durable queue adapter
        if self.driver == "queue" and self.queue_adapter != null {
            self.queue_adapter.push("bus:" + t, envelope);
            delivered += 1;
        }

        // 2. Local in-process subscribers
        delivered += self.deliver_local(t, payload, envelope);

        // 3. Remote HTTP webhook subscribers (signed with HMAC)
        let urls = [];
        let _g = self.lock.lock();
        if self.webhooks.has(t) {
            for u in self.webhooks[t] {
                urls.push(u);
            }
        }
        self.lock.unlock();

        if urls.len() > 0 {
            let cli = new HttpClient({
                "retries": 1, "retry_backoff_ms": 50
            });
            let body_str = json_write(envelope);
            for url in urls {
                let sign_path = "/_events/" + t;
                let signed = sign_service_headers(
                    self.service_name,
                    "POST",
                    sign_path,
                    body_str,
                    self.secret
                );
                signed["content-type"] = "application/json; charset=utf-8";
                let r = cli.post(url, body_str, signed);
                if r.ok() {
                    delivered += 1;
                }
            }
        }

        return {
            "id": msg_id, "topic": t, "delivered": delivered
        };
    }
}
