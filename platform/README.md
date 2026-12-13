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

## Window/event contract (A1, stub backend)

`window.odin` is the OS-agnostic window/event contract every
backend implements and apps consume; `window_stub.odin` is the
only backend in A1 (untagged, builds on every OS, every proc
returns `Unsupported` after input validation). A2 adds
`window_linux.odin` (Wayland) and tags the stub `!linux`; W1
adds `window_windows.odin` likewise. Selection is compile-time
by file suffix/tag only.

Ownership: `platform_init(allocator) -> (^Platform, Error)` /
`platform_destroy(p)` (nil-safe). No hidden global state: two
Platforms coexist, and every proc takes `p: ^Platform` first:
`window_open`, `window_close` (infallible teardown),
`window_info`, `window_present`, `wait_events(p, timeout_ms)`
(-1 forever, 0 poll; blocks in the OS wait; the returned slice
and its texts/paths stay valid until the next call), `wake(p)`
(any thread, coalescing), `window_request_frame`, setters
(`window_set_title/size/min_size/max_size`, `window_minimize`,
`window_toggle_maximize`, `window_set_cursor`,
`window_set_drag_region`, `window_set_ime_area`),
`window_start_move`/`window_start_resize` (press
`Button_Serial`), `clipboard_get`/`clipboard_set`.

Coordinates are physical pixels everywhere except the logical
fields of `Configure`/`Scale_Changed`/`Window_Options`, which
carry `scale_permille` (1000 = 1x) beside the physical size, so
the app allocates its `Pixel_Buffer` at physical size from the
latest `Configure`. `window_present` takes one caller-owned
premultiplied-ARGB `Pixel_Buffer` and `[]Rect` damage (nil =
full surface); the A1 contract is copy-in — a backend copies the
buffer synchronously into its OS buffer (Wayland shm pools via
`Frame_Buffers` above, Win32 DIB) and presents the clipped
damage. `Window_Handle` is a generational `distinct u32`
(0 invalid, rejected as `Bad_Handle`); enter/button/keyboard
serials are distinct types. Pointer/key events carry monotonic
`time_ms` for double-click/repeat in the consumer;
`Pointer_Wheel` also carries `mods` and `precise` (touchpad
pixels vs wheel detents); `Ime_Preedit` carries a byte-offset
caret range (-1/-1 hides it).

A2 maps Wayland onto this as: epoll(display + wake fd) ->
`wait_events`/`wake`, xdg configure + fractional scale ->
`Configure`/`Scale_Changed`, frame callback -> `Frame`, seat
serials -> `Pointer_Enter`/`Pointer_Button`, xkb ->
`Key`/`Text_Input`, cursor-shape -> `window_set_cursor`, xdg
move/resize -> `window_start_*`, text-input-v3 -> IME events,
data-device -> `File_Drop`/`Clipboard_Data`.
