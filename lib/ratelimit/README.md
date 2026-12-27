# onaz:ratelimit

Pure-Odin, WASM-safe, zero-allocation rate limiting built around GCRA
(Generic Cell Rate Algorithm) with integer nanosecond arithmetic and no `f64`.

## Design

- **Caller-supplied monotonic time (`now_ns: i64`):** every limiter is
  deterministic, sans-I/O and syscall-free. `now_ns` should be non-negative
  monotonic nanoseconds; backwards time never underflows or double-credits.
- **`Rate`:** `emission_interval_ns` is the spacing between cells;
  `burst_offset_ns` is `burst * emission_interval_ns`. Burst `b` allows
  `b + 1` immediate cells total. Build with `rate_per_second`,
  `rate_per_minute` or `rate_per_period`. An invalid `Rate{}` denies requests.
- **`Gcra`:** 24-byte single-threaded limiter storing `(rate, tat_ns)`.
- **`Atomic_Gcra`:** lock-free limiter sharing one `tat_ns: i64` word via a
  relaxed CAS loop; `-vet-atomic-access` passes with ordering proofs inline.
- **`Token_Bucket`:** lazy refill in scaled token-nanoseconds; exact integer
  refill, no drift, no allocations.
- **`Keyed_Limiter`:** fixed-capacity power-of-two open-addressed table of
  `Slot{hash, tat_ns, used}`. One allocation in `keyed_init`; all hot calls
  allocate nothing. Keys are stored as 64-bit FNV-1a fingerprints (no key
  strings retained), so memory is bounded regardless of key count or length.
  When full it evicts an expired slot first, otherwise the oldest `tat_ns`,
  using backward-shift deletion to preserve probe chains.
- **`Recent_Limiter`:** bounded least-recently-used table of caller-supplied
  keyed fingerprints and their GCRA state. One allocation in `recent_init`;
  `recent_allow` removes the oldest key when the table is full. It has no
  internal lock: guard it with a mutex or shard it across threads.

## Decisions

`Decision{allowed, remaining, retry_after_ns, reset_after_ns}` is returned by
`*_allow`/`*_allow_n`:

- `remaining`: whole cells still admissible after an allowed call, or currently
  admissible after a rejected call.
- `retry_after_ns`: wait until the rejected request would succeed; `0` when
  allowed or when the request exceeds total burst capacity.
- `reset_after_ns`: time until the limiter/bucket is fully restored.

## API

```odin
rate, ok := rate_per_second(10, 20) // 10/s, burst 20 => 21 immediate
lim := gcra_init(rate)
dec := gcra_allow(&lim, now_ns)
dec = gcra_allow_n(&lim, 3, now_ns)
dec = gcra_peek(&lim, now_ns)
gcra_reset(&lim)

alim := atomic_gcra_init(rate)
dec = atomic_gcra_allow(&alim, now_ns)
dec = atomic_gcra_allow_n(&alim, 3, now_ns)
dec = atomic_gcra_peek(&alim, now_ns)
atomic_gcra_reset(&alim)

bucket := bucket_init(rate)
dec = bucket_allow(&bucket, now_ns)
dec = bucket_allow_n(&bucket, 3, now_ns)
avail := bucket_available(&bucket, now_ns)
bucket_reset(&bucket)

kl: Keyed_Limiter
if keyed_init(&kl, rate, 4096) {
    defer keyed_destroy(&kl)
    dec = keyed_allow(&kl, client_ip, now_ns)
    dec = keyed_allow_n(&kl, client_ip, 2, now_ns)
    removed := keyed_sweep_expired(&kl, now_ns)
    active := keyed_active_count(&kl)
}

recent: Recent_Limiter
if recent_init(&recent, rate, 4096, context.allocator) {
    dec = recent_allow(&recent, keyed_hash, now_ns)
}
```

`Keyed_Limiter` and `Recent_Limiter` are not thread-safe internally; guard
them with a lock or shard per worker. All other limiters are value types with
valid zero state (`T{}` denies requests).

## Tests

Tests live in `ratelimit_test.odin` (`#+build !freestanding`, `#+build !js`) and
cover exact retry/reset headers, bursts, `allow_n`, backwards clocks, a 4-thread
`Atomic_Gcra` contention cap, 10,000-key bounded eviction, and a
`mem.Tracking_Allocator` zero-allocation proof for all hot paths.
