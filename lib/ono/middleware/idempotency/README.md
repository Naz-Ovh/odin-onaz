# onaz:ono/middleware/idempotency — run a keyed request once

`middleware.Idempotency` watches requests with an `Idempotency-Key` header.
The first request with a key runs its handler. A repeat with the same method,
path, query and body gets the stored answer with `Idempotency-Replayed: true`.
The same key while the first request still runs gets `409`. The same key with
another fingerprint gets `422`. Answers with status `401`, `403`, `408`, `409`,
`425`, `429` or `5xx`, streams, and answers over `max_bytes` are not kept, so
the next request with the key runs again. A request without a key passes on
at once and never asks the store. With `required`, a missing key gets `400`.

By default the answers live in the memory of one server, shared by its loops
(`max_bytes` is the shared limit there). Set `redis` to share them between
servers through Redis or Valkey, with the connection layer of
`onaz:ono/middleware/redis_store`:

```odin
import redis "onaz:db/redis"
import rstore "onaz:ono/middleware/redis_store"

store := rstore.Store{
	options    = redis.Connect_Options{host = "127.0.0.1", port = 6379},
	on_failure = .Refuse, // or .Go_On, see below
}
ono.use(&app, middleware.Idempotency{redis = &store, required = true})
```

Every other setting keeps its meaning in both stores.

## Redis keys and claims

The Redis key is the prefix of the store plus `idem:` plus the hex SHA-256 of
the scope and the idempotency key. The key itself never reaches Redis. Each
value starts with a version byte. A claim holds a random owner token and the
request fingerprint. A finished value holds the fingerprint, the status, the
field lengths, the content type, the location, the body and every kept header
line, each length checked again when it is read back: a broken value is never
replayed half.

The first request claims the key with `SET ... NX EX`. Several servers can
never run the same key at the same time. If the claim is taken, the middleware
reads the value: a finished answer with the same fingerprint is replayed, a
value with another fingerprint gets `422`, and a running claim gets `409`.
The finished answer is stored by one script that only runs while the claim
still belongs to this request, and it is stored before the answer goes out.
An answer that must not be kept removes the claim by a script that only
removes the owner's own claim. A claim that is not ours is never overwritten
or deleted.

The claim time is the time limit of the request plus 60 seconds, capped at
one day. The limit is the `Timeout` middleware limit when that middleware ran
before this one, and 30 seconds otherwise (the default late limit). There is
no claim renewal: a handler that runs without a time limit and longer than
its claim can lose the key to a second server. The store script then refuses
the first answer instead of overwriting the second one.

## When Redis does not answer

`on_failure` of the shared store decides what a missing Redis reply means:

- `Refuse` (the default): no reply in time on the claim or on the store
  answers `503`, and the handler does not run for a failed claim. When the
  store fails after the handler ran, the client still gets `503`. The claim
  then stays until its time ends, so a repeat gets `409` and cannot run the
  handler a second time.
- `Go_On`: the request runs as if the key were new and its answer goes out.
  Nothing is stored for it.

A broken stored value answers `503` with `Refuse` and runs as new with
`Go_On`. When the client leaves or the server stops while Redis is asked or
while the handler runs, the pending command is cancelled, `on_finish` runs
once, and a claim whose handler never answered is removed. A claim whose
store was already sent may still land in Redis; a repeat then replays it.
