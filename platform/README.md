# onaz:platform — frame buffer lifecycle

Portable ownership state machine for one surface's frame buffers:
acquire → submit → compositor release, plus cancel, pool retirement
(resize/close) and reclaim. First building block of `onaz:platform`;
no OS types, no callbacks, no allocation anywhere. The caller supplies
slot storage (`[]Buffer_Slot`) and owns every OS buffer/pixel mapping;
this package tracks only who may use what, per the rule *never destroy
a buffer the OS side may still hold*.

Build with `-collection:onaz=packages`, then
`import "onaz:platform"`.

## Lifecycle

```text
slot:  Free --acquire--> Drawing --submit--> Held --release--> Free
                        Drawing --cancel--> Free

pool:  current --retire_pool--> retired
       retired + every slot Free  == pool_reclaimable
       pool_reclaimable --pool_reclaim--> chunk reusable by pool_begin
```

Retiring a pool with a Drawing slot (close mid-draw) blocks submit
(`Pool_Retired`); cancel it to make the slot reclaimable. Retiring
with Held slots blocks reclaim until each release event arrives.

## Identities (manager-local)

One `Frame_Buffers` per surface, never shared. `Pool_Id` and the
handle `token` are monotonic counters **of that manager only**; a
handle is meaningless to any other manager. A raw OS buffer id
(`wl_buffer`, `HANDLE`, …) does not carry the token, and
`buffer_handle` returns only the slot's *latest* token — so it
cannot identify an event queued earlier. Backends own raw event
identity: at ingest, map OS id → slot through their own buffer
array and **capture the handle into the queued event** (retained
from submit, or resolved with `buffer_handle` at that moment).
Dispatch presents the captured handle; never re-resolve later,
after reuse, or you fetch the new submission's token and release
the wrong frame. A delayed duplicate then fails `Stale_Handle`
while the real submission stays held (regression test:
`test_queued_duplicate_release_after_reuse`).
Every acquire stamps a fresh token, so a stale handle (previous use
of the same slot, reclaimed pool) fails with `Stale_Handle` and
changes nothing. Duplicate release events are `Not_Held` no-ops.

## API

| proc | meaning |
| --- | --- |
| `init(m, storage, buffers_per_pool)` | bind caller storage; validates widths (incl. 32-bit hosts) before any narrowing |
| `pool_begin(m)` | claim a chunk as the current pool |
| `acquire(m)` | Free → Drawing, fresh token; one Drawing at a time |
| `submit(m, h)` | Drawing → Held (compositor owns it now) |
| `cancel(m, h)` | Drawing → Free/Reclaimable, never presented |
| `release(m, h)` | compositor release event: Held → Free |
| `retire_pool(m, pool)` | resize/close: stop acquiring from this pool |
| `pool_reclaimable(m, pool)` | every slot Free: backend may destroy the OS pool |
| `pool_reclaim(m, pool)` | after destroying OS objects: recycle the chunk |
| `buffer_handle(m, pool, slot)` | current handle for OS-event translation |

There is deliberately no reset: re-initialising a live manager would
let outstanding handles be revalidated. Discarding the manager is
teardown, allowed only after every pool has drained and been
reclaimed, or at guaranteed shutdown (surface/connection gone, so
no event will be presented to it again). Exhaustion is split:
`Storage_Exhausted` is retryable (release + `pool_reclaim` frees
chunks for later pools); `Id_Exhausted` is terminal (counters
spent — retire the manager at teardown).

## Backend mapping (Linux seed)

`wl_surface.frame`/`wl_buffer.release` dispatch translates each
`wl_buffer` object id to its slot index (the backend's buffer
array) at ingest, captures the handle into the queued event, and
at dispatch calls `release` with that captured handle — never a
later `buffer_handle` re-resolution. On configure,
`retire_pool` the old pool, `pool_begin` the new one, and destroy
the old OS pool only once `pool_reclaimable` — never in the same
breath as the ack. Frame-callback pacing (`wl_callback.done`)
stays backend state; this package owns buffer ownership only.

Runnable usage: `example_fake_backend_lifecycle` in
`example_test.odin` (fake backend, resize retire, close mid-draw).
