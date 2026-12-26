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

## Window/event contract (A1) and Linux backend (A2)

`window.odin` is the OS-agnostic window/event contract every
backend implements and apps consume; it is unchanged by A2.
Linux implements it in `window_linux.odin` plus
`window_ops_linux.odin`, `wire_linux.odin`,
`convert_linux.odin`, `pools_linux.odin`, `input_linux.odin`,
`gestures_linux.odin`, `toplevel_linux.odin`, `cursor_linux.odin`,
`cursor_draw_linux.odin` and `events_linux.odin` (all
`_linux.odin`, split by responsibility). The stub
(`window_stub.odin`) is tagged `#+build !linux` plus
`#+build !windows` plus `#+build !darwin` (separate lines
are AND in Odin; a comma within one line is OR) and builds
only where no real backend exists; selection is compile-time
by file suffix/tag
only. The Linux backend imports
`onaz:platform/linux/wayland` and `onaz:platform/linux/xkb`;
those packages import nothing back.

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
`window_set_drag_region`, `window_set_ime_area`,
`window_set_fullscreen`, `window_set_text_input` (A5/A6)),
`window_start_move`/`window_start_resize` (press
`Button_Serial`), `clipboard_get`/`clipboard_set` (bounded
text, see the Linux mapping), `window_open_popup(p,
parent, logical_w, logical_h, Popup_Options)` (A4: a popup
surface returned as a normal `Window_Handle`, so present/
info/close and input events work on it like a toplevel),
`external_wait_register`/`external_wait_unregister` (PFD: app
fd/HANDLE joining the one idle wait, see "External waits"
below), and the draw-in-place present `window_acquire_draw`/
`window_present_draw`/`window_cancel_draw` (PFD: draw into the
window's own buffer, see "Draw-in-place present" below).

Coordinates are physical pixels everywhere except the logical
fields of `Configure`/`Scale_Changed`/`Window_Options`, which
carry `scale_permille` (1000 = 1x) beside the physical size, so
the app allocates its `Pixel_Buffer` at physical size from the
latest `Configure`. `window_present` takes one caller-owned
premultiplied-ARGB `Pixel_Buffer` and `[]Rect` damage (nil =
full surface); the contract is copy-in — the Linux backend
copies the buffer synchronously into its shm pool buffer (via
`Frame_Buffers` above) and presents the clipped damage. With
damage, the Linux copy is partial (PF2): only the damage union
the target slot's tracked stale rects is copied and damaged,
so alternating pool slots converge; a never-filled slot, a new
caller buffer identity, empty damage, or stale overflow past
16 rects falls back to a full copy.
`Window_Handle` is a generational `distinct u32`
(0 invalid, rejected as `Bad_Handle`); enter/button/keyboard
serials are distinct types. Pointer/key events carry monotonic
`time_ms` from the Wayland event times for double-click/repeat
in the consumer; `Pointer_Wheel` also carries `mods` and
`precise` (A2 emits detents only: `precise=false`, 120 physical
pixels per detent).

### External waits (PFD)

An app that must block on more than the window system (FDM's UI
waits on its service IPC socket and the theme portal next to the
compositor) registers the object once; `wait_events` then covers
it with the same single blocking call, in the same batch, in
arrival order.

| proc | meaning |
| --- | --- |
| `external_wait_register(p, src: External_Handle, token: u64) -> (External_Wait_Id, Error)` | add one OS pollable; the token is echoed back |
| `external_wait_unregister(p, id) -> Error` | forget it (never closes/resets the object); unknown id is `Bad_Input` |

`External_Handle` is the object widened to `uintptr` (Linux fd,
Windows `HANDLE`; 0 is `Bad_Input`), so the contract carries no
OS type. Readiness arrives as the new `Event` variant
`External_Ready{id, token}`; it carries no window. Semantics:

- **Level-triggered**: the object stays ready until the app
  drains it, so a partly-read socket wakes the next wait too.
  Readiness coalesces per object within a batch (one event, like
  `Wake`), and a full event queue drops it safely because the
  OS re-reports it.
- **No polling, no thread**: the object joins the backend's one
  wait. On Linux that is the epoll instance whose fds open on
  demand, so an app can register before its first
  `window_open` and `wait_events` already blocks on it
  (before any registration or window it still reports
  `Unsupported`).
- **Bounded and owned**: `EXT_MAX_WAITS` (16) per Platform; a
  full table is `Limit_Reached`. One registration per object
  (`Bad_Input` for a second one). The app closes the object,
  not the platform.
- **Errors are not swallowed**: a registered handle the app
  closed makes the Windows wait fail with `Os_Failed`; on Linux
  the kernel drops the dead fd from the epoll set.

### Draw-in-place present (PFD)

`window_present` copies the caller's frame into a pool buffer, so
a window costs two full-size pixel buffers. The draw-in-place
path removes the caller's copy: the app draws into the buffer the
compositor will take, so a window costs one.

| proc | meaning |
| --- | --- |
| `window_acquire_draw(p, h, opts := {}) -> (Draw_Buffer, Error)` | next presentable buffer (caller storage for stale rects in `opts.stale`); one in flight per window |
| `window_present_draw(p, h, damage) -> Error` | attach/commit that buffer with `damage` (empty = whole surface), unioned with its stale rects |
| `window_cancel_draw(p, h) -> Error` | give the buffer back unpresented (its slot becomes fully stale) |

`Draw_Buffer` is `pixels` (premultiplied ARGB `[]u32`), `width`,
`height`, `stride` (tight, `== width`) at the physical size of the
latest `Configure`, plus the buffer-age report: `stale` lists the
rects this buffer may differ from the compositor's last frame in
(the damage of the presents since it was last drawn) and
`full_redraw` means draw every pixel (never-drawn slot, a
cancelled draw, or stale rects that did not fit `opts.stale` — a
required redraw is never truncated). `window_present_draw`
damages the app's `damage` union the stale rects, so a partial
redraw never shows an older frame, and it copies nothing. A
`full_redraw` acquire (or a window that never presented) damages
the whole surface on present, so a full redraw is never shown
partially.

Buffer age is the existing per-slot stale tracking (PF2):
`pool_stale_copy` reports a slot's stale rects, and a
draw-in-place present records its damage as stale on every other
slot and clears its own. A draw-in-place present also clears the
copy path's caller-buffer identity, so mixing both APIs on one
window stays correct (the next `window_present` fills in full).
Acquiring blocks only while every pool slot is held, like
`window_present`; the copy-in path is unchanged.

### Linux (Wayland) mapping

- Connection/epoll/timerfd/eventfd are opened lazily by the
  first `window_open` or `external_wait_register` (up to 8
  windows and 16 external waits per Platform); before that
  `wait_events`/`wake` return `Unsupported`.
  `platform_init` never needs a compositor. The xdg app_id is
  `"onaz"`.
- `wait_events` blocks in epoll(display + repeat timerfd +
  wake eventfd + every `external_wait_register` fd, tag
  `TAG_EXTERNAL_BASE + slot`): 0% idle CPU, `timeout_ms`
  expiry returns an empty batch with nil error. Event slices and
  their strings live in per-platform scratch storage reset at
  the next call. The epoll/timerfd/eventfd set opens on demand
  (`ensure_epoll`), so registering an external fd works before
  the first window; the display fd joins it when `window_open`
  connects. External fds are level-triggered `EPOLLIN` and are
  never read, made non-blocking or closed by the backend.
- xdg configure + fractional scale -> `Configure` (logical size
  changed) / `Scale_Changed` (scale only), emitted only after
  the ack and the fresh shm pool exist; the ack is deferred
  until the pool is ready and retried on buffer release, as in
  the playground host this code came from. Pools retire on
  resize and are destroyed only once `pool_reclaimable`.
- `Frame` is delivered when requested with
  `window_request_frame`, the frame callback has fired and a
  buffer is free (an idle/cancelled `Frame` that does not
  present leaves callback readiness intact so later requests
  never deadlock; only a surface commit clears it until the
  new `wl_surface.frame` callback fires). Completing a configure (resize/scale) also
  asks for one frame so the app redraws at the new size;
  `window_present` itself does not auto-request (that would
  spin the playground loop at vsync rate). `window_present`
  before the first `Configure` (or while a resize is pending)
  returns `Not_Configured`; a size mismatch is `Bad_Buffer`.
  Present blocks only while no pool buffer is free, pumping
  release events into the next batch.
- Seat serials -> `Pointer_Enter`/`Pointer_Button` (typed
  serials, `time_ms` from the events), xkb -> `Key` (with
  `text`) plus a following `Text_Input` for plain typing
  (Ctrl chords suppress text; space repeats as text only;
  Tab/Shift-Tab do not repeat; repeat runs on a timerfd armed
  only while a key is held). `Key.text` duplicates the
  following `Text_Input`; consumers use one or the other.
- Custom titlebar gestures are backend-owned, started from the
  press handler (never a redraw): an edge press resizes at
  once, a press in the `window_set_drag_region` rect is
  swallowed until motion past ~3 physical pixels starts the xdg
  move with the original press serial, a stationary release
  commits a click candidate and a double-press toggles
  maximize. `window_start_move`/`window_start_resize` expose
  the same requests to apps. Cursor shapes use
  wp_cursor_shape_v1 when offered, else drawn shm fallback
  surfaces; edge/grabbing overrides win in custom mode.
- `window_set_size` returns `Unsupported` on Linux:
  xdg-shell has no set-size request (the compositor decides;
  the initial size is the `window_open` size). Fixed-size
  windows are `min == max` on both axes (toggle-maximize
  declines `Unsupported`). `window_set_ime_area` stores the
  rect (and stages it as the IME cursor rectangle once IME is
  active; A6 below). Clipboard and drag-and-drop arrive with A3 (below).

IME (A6, `ime_linux.odin`): `window_set_text_input(p, h,
  enabled)` records per-window IME want; the seat text-input
  object (`zwp_text_input_manager_v3`, bound v1) is enabled for
  the keyboard-focused window that wants it (enable + cursor
  rectangle from `window_set_ime_area`, converted
  physical->logical, + commit; disable + commit on leave/off).
  `preedit_string`/`commit_string`/`delete_surrounding_text`
  stage pending state and apply on `done` in protocol order as
  `Ime_Preedit`/`Ime_Commit`; a `done` serial that differs from
  the commit-request count still applies (per protocol) and is
  counted. Surrounding text is never sent (the contract has no
  surrounding-text API; the protocol makes it optional). While
  IME is active on a window, plain typing emits `Key` without
  text and no `Text_Input`. Contract gap:
  `delete_surrounding_text` has no contract event, so deletions
  are dropped on `done` and counted, never invented around.

Outputs, fullscreen, several windows (A5, `outputs_linux.odin`):
  up to 16 `wl_output`s are tracked (integer scale, name,
  geometry x/y, current mode) with a per-window current output
  from `wl_surface` enter/leave (and removal via registry
  `global_remove`). Effective scale precedence: fractional
  scale (`wp_fractional_scale`) when it has reported, else
  `wl_surface.preferred_buffer_scale` (v6), else the current
  output's scale; changes run the pending-scale path, emitting
  `Scale_Changed` (or `Configure` on resize). `window_set_fullscreen(p, h, on)`
  sends `xdg_toplevel.set_fullscreen` (carrying the current
  output) / `unset_fullscreen`, and configure state 2 now
  reports the new `Fullscreen` bit (A1-A4 folded it into
  Maximized). Pointer/keyboard focus was already routed per
  surface with per-window pools and frame callbacks; keyboard
  enter additionally clears a stale focused flag and disables
  the previous window's IME on a direct focus switch.

Touch and gestures (A7, `touch_linux.odin`): the primary
  `wl_touch` point maps to pointer events (down = `Pointer_Move`
  then pressed `Pointer_Button{Left}` with the down serial,
  motion = `Pointer_Move` with Left held, up/cancel = released
  `Pointer_Button{Left}`; secondary points ignored; frame,
  shape and orientation emit nothing). Touch follows the same
  custom-titlebar drag/resize gestures as mouse.
  `zwp_pointer_gestures_v1` swipe updates map to precise
  `Pointer_Wheel`; pinch updates are parsed and ignored (no
  zoom contract event); hold gestures are never created.

Clipboard/drag-and-drop (A3, `clipboard_linux.odin`):
`wl_data_device_manager` v3 bound when offered;
`clipboard_set` copies the text (bounded to 1 MiB, larger
is `Bad_Input`) and offers `text/plain;charset=utf-8`,
`UTF8_STRING` and `text/plain` from one `wl_data_source`,
selected with the last seat serial (key, button or enter).
`wl_data_source.send` answers are written from a private
copy per request: one immediate non-blocking attempt, then
EPOLLOUT through the epoll loop, so a slow reader never
blocks it; finishing frees the copy. `clipboard_get` reads
the current selection offer's preferred text mime into the
caller buffer with a 500 ms deadline (polling display +
pipe, draining display events meanwhile); no selection or
no text mime is `(0, nil)`. Selection changes emit
`Clipboard_Data` (keyboard-focused window, else pointer,
else first open). Drops: data-device enter/motion map to
`Pointer_Move` for the target window and leave to
`Pointer_Leave` (the contract has no drag-hover event, so
a UI cannot tell drag hover from pointer hover);
`drop` reads `text/uri-list` (bounded 64 KiB), percent-
decodes `file://` URIs to paths (localhost host allowed,
any other scheme/host rejects the whole drop) and emits
`File_Drop`, then finishes/destroys the offer. Primary
selection is not implemented (no contract proc for it).
Popups (A4, `popup_linux.odin`): `window_open_popup`
builds an `xdg_positioner` from `Popup_Options` (logical
size, anchor rect in parent surface-local logical pixels,
anchor, gravity, flip/slide constraints, parent size) and
an `xdg_popup` off the parent's `xdg_surface`; `grab=true`
grabs the seat with `opts.serial` (required then), for
menus that dismiss on outside press. The popup is a full
window slot: `Configure` (from `xdg_popup.configure`,
whose size wins), `Frame`, pointer/keyboard input and
`window_present` behave as for toplevels, and a compositor
dismissal (`popup_done`) arrives once as `Close_Request`;
closing a parent closes its popups first. Popups share the
8 window slots with toplevels. `popup_origin` in the same
file mirrors the compositor placement math client-side
(anchor point, gravity, flip mirroring gravity, slide
clamping) for tests/embedders; the compositor does the
real placement from the positioner.

Headless tests cover the pure conversions (keys, edges, scale,
cursor shapes, drag threshold, wire builders, validation
precedence); `test_linux_window_compositor_smoke` in
`window_linux_test.odin` opens a real window and skips
cleanly when `WAYLAND_DISPLAY` is unset. The playground host
(`onaz:playground/host`) is a thin user of this backend.

### Windows (Win32) mapping (W1)

Windows implements the same contract in window_windows.odin,
wndproc_windows.odin, events_windows.odin, ops_windows.odin,
present_windows.odin, convert_windows.odin (pure DPI/VK/hit-test/
UTF-16 logic with headless tests in convert_windows_test.odin),
dragdrop_windows.odin + drop_convert.odin (W5: DWM shadow, cursor
shapes, checked drop conversion and the maximized hit-test
inset; the pure logic is tested headlessly in
drop_convert_test.odin on every OS),
ime_windows.odin + ime_convert.odin (IMM32 composition and the
portable planning/clipboard helpers, tested headlessly in
ime_convert_test.odin on every OS) and ffi_windows.odin (the
procs core:sys/windows lacks: MsgWaitForMultipleObjectsEx,
GetMessageTime, GetTickCount64, DwmExtendFrameIntoClientArea,
and the IMM32 composition procs).

- Class per Platform (name derived from the backend pointer, so
  two Platforms coexist), CreateWindowExW with UTF-16 titles,
  style WS_OVERLAPPEDWINDOW minus thick frame and maximize box
  when fixed or not resizable.
- wait_events blocks in MsgWaitForMultipleObjectsEx over the wake
  event handle, every `external_wait_register` HANDLE, plus
  QS_ALLINPUT (0% idle CPU), then drains the thread queue
  (PeekMessageW + TranslateMessage + DispatchMessageW); wake sets
  the event from any thread (manual-reset, coalesced). A wait
  result index maps back through `external_slot_for_index`
  (external_wait.odin) to its registration, so wake and external
  readiness are told apart without a second thread. Windows must
  be created and pumped on one thread, as Win32 requires. Before
  the first window_open or external registration,
  wait_events/wake return Unsupported, mirroring Linux.
- platform_init sets per-monitor DPI awareness v2
  (SetProcessDpiAwarenessContext, best effort). WM_DPICHANGED
  applies the suggested rect and emits Scale_Changed when only
  the scale moved, else Configure; scale_permille is
  dpi * 1000 / 96. window_set_size is supported (unlike Linux)
  via AdjustWindowRectExForDpi + SetWindowPos; min/max limits are
  logical pixels scaled at the window DPI in WM_GETMINMAXINFO.
- Present copies damage rows of the caller premultiplied ARGB
  buffer into a per-window top-down 32-bpp DIB section and BitBlts
  each clipped rect (nil/empty or fully clipped damage presents
  the whole surface, as on Linux); WM_PAINT repaints the DIB.
  Draw-in-place (PFD) hands out that DIB's bits instead, so a
  present is only the BitBlts: no copy at all, and buffer age is
  trivial (the DIB keeps its content, so `stale` is always empty
  and `full_redraw` is set only right after the DIB is created).
  Buffers must match the latest Configure physical size
  (Bad_Buffer), before it Not_Configured.
- Custom titlebars are frameless: WM_NCCALCSIZE returns 0 so the
  client covers the window (maximized: rgrc[0] is inset by the
  sizing frame + padded border at the window DPI and WVR_REDRAW
  is returned, so the client covers the work area exactly with no
  1px sliver), and a 1px DWM frame is extended into the client
  area at open (DwmExtendFrameIntoClientArea) so the drop shadow
  and resize border survive frame removal. WM_NCHITTEST tests
  the point in window-relative coordinates minus the maximized
  frame inset, maps the drag rect to HTCAPTION and an
  8-logical-pixel DPI-scaled edge band (corners first, none
  while maximized) to resize codes, so DefWindowProcW runs the
  modal move/size loops (Aero snap - Win+arrows, drag to screen
  edges - keeps working because the system owns the frame loop)
  and WM_NCLBUTTONDBLCLK over the drag region toggles maximize
  (a fixed-size window declines). Titlebar.Native keeps the
  default frame and hit testing.
  window_start_move/window_start_resize send the same
  WM_NCLBUTTONDOWN.
- Pointer: button/wheel messages with GetMessageTime as time_ms,
  XBUTTON1/2 as Back/Forward, TrackMouseEvent leave tracking with
  synthesized Pointer_Enter, capture while held, wheel precise
  for non-120 deltas (detents reported as 120 px). Keyboard:
  WM_KEYDOWN/WM_SYSKEYDOWN with the repeat bit, VK to Key_Code
  mapping (raw VK in Key.raw, numpad digits as digits, OEM keys
  by US layout), WM_CHAR surrogate pairs joined into Text_Input
  (control codes never become text). Focus, close request (once;
  the app destroys), minimize/maximize, cursor shapes via
  LoadCursorW + SetCursor on WM_SETCURSOR (every Cursor_Kind
  maps to its stock IDC_* cursor - arrow/hand/ibeam/sizeall and
  the four resize directions; edge kinds win in custom mode;
  .Default is the arrow, as on Linux; the pointer is never
  hidden), DragAcceptFiles/WM_DROPFILES
  to File_Drop (the same event Linux emits: count and per-path
  lengths are queried before copying, capped at 16 paths and a
  1024-wide-unit buffer with an explicit need+1 overflow guard,
  UTF-16 -> UTF-8 truncated at whole runes, zero-byte conversions
  skipped, DragFinish always; no OLE IDropTarget - the contract
  has no drag-hover event, and Linux maps hover to
  Pointer_Move/Pointer_Leave, which WM_DROPFILES cannot supply),
  and CF_UNICODETEXT clipboard get/set plus Clipboard_Data on
  WM_CLIPBOARDUPDATE.
  Fullscreen (A5) is a simple borderless monitor-sized window
  (saved rect/style restored on unset, `Fullscreen` state bit
  while on).

IME (W4, `ime_windows.odin`): IMM32 composition drives the
same contract as Linux text-input-v3 (A6).
`WM_IME_STARTCOMPOSITION` marks the window IME-active (so
`WM_CHAR` text is suppressed for that window, mirroring
Linux) and anchors the composition/candidate windows at the
`window_set_ime_area` caret rect via
`ImmSetCompositionWindow`/`ImmSetCandidateWindow` (reapplied
on every `WM_IME_COMPOSITION` and when the area changes
mid-composition). `WM_IME_COMPOSITION` reads
`GCS_RESULTSTR` (finished text -> `Ime_Commit`),
`GCS_COMPSTR` (in-progress -> `Ime_Preedit`) and
`GCS_CURSORPOS` (caret, mapped UTF-16 units -> UTF-8 byte
offsets by `composition_cursor_byte_offsets` in
`ime_convert.odin`) through `ImmGetCompositionStringW`;
delivery order mirrors `ime_apply_done` (clear old preedit,
commit, new preedit) via `ime_plan_for`.
`WM_IME_ENDCOMPOSITION` delivers any trailing result, clears
a shown preedit, and re-enables `WM_CHAR`.
`window_set_text_input` records the per-window want and, on
enable, positions the IMM windows at the caret rect;
disabling clears preedit tracking while an in-flight
composition still finishes normally. `WM_UNICHAR` (TSF path)
delivers its full code point as `Text_Input` outside a
composition (the `UNICODE_NOCHAR` probe delivers nothing);
the Win+. emoji panel never starts a composition, so its
`WM_CHAR` surrogate pairs keep arriving as `Text_Input`.
Composition buffers are fixed per window and reused (no
allocation per keystroke, capped at 512 UTF-16 units).
Clipboard `CF_UNICODETEXT` converts CRLF<->LF at the
boundary (`ime_convert.odin`: inbound CRLF/lone CR -> LF,
outbound LF -> CRLF without doubling an existing CRLF) and
caps `clipboard_set` at 1 MiB like Linux.

Owner test list (run on a real Windows machine with
`just playground button` / the demo app, text field focused
and `window_set_text_input` enabled):

- Bangla keyboard (Avro / Microsoft Bangla): type a conjunct
  with preedit (e.g. typing the keys for ক্ষ), confirm the
  preedit shows inline at the caret, the candidate list
  anchors under the caret rect, and commit inserts the final
  grapheme — no doubled or lost characters.
- Microsoft Pinyin (or Japanese IME): type `nihao`, pick a
  candidate with Space/number keys, confirm preedit follows
  keystrokes, commit inserts 你好 once, and the candidate
  window tracks the caret when the field is narrow/scrolled.
- Win+. emoji panel: insert 😀 and a ZWJ sequence (e.g.
  👨‍💻); confirm each arrives as one `Text_Input` (no
  replacement chars, no split surrogates).
- Ctrl+C / Ctrl+V with CRLF: copy multi-line text from
  Notepad into the app (lines arrive LF-separated, no stray
  CR), then copy from the app back to Notepad (lines stay
  CRLF, no blank lines from doubled CR).
- Plain typing regression: with IME enabled but no
  composition, ASCII letters and dead-key accents still
  arrive as `Text_Input`; with IME disabled, key repeat
  and `WM_CHAR` behave as before.
- Hosts build it with just playground button on Windows (the
  playground check-cross recipe type-checks it). Cross-building
  from Linux needs a Windows SDK root (-windows-sdk-root); without
  one, odin build -target:windows_amd64 stops at the SDK check.

Owner test list (W5 - run on a real Windows machine with
`just playground button` / the demo app, custom titlebar):

- Aero snap: Win+Left/Right/Up to snap and restore; drag the
  titlebar to the top edge (maximize), left/right edges (half
  snap) and pull back down to restore - the window follows the
  system snap because DefWindowProcW owns the drag loop.
- Maximize inset: maximize and confirm no 1px border/gap at the
  top or left edge and no 1-frame offset content (the
  WM_NCCALCSIZE inset); restore and confirm the normal frame.
- Drop shadow: a custom-titlebar window shows the DWM drop
  shadow and resize border (the 1px extended frame), and a
  Native-titlebar window is unchanged.
- Caption double-click: double-click the drag region to
  maximize, again to restore; double-click elsewhere in the
  client does nothing.
- Drag files from Explorer: drop one file, several files, a
  file with a long Unicode/emoji name, and >16 files (only 16
  arrive); confirm paths are correct UTF-8 with no truncation
  artifacts and the drop point is where released.
- Every cursor: Default (arrow), Pointer, Text, Grabbing, Col_Resize,
  Row_Resize and all eight resize directions on the matching
  window edges/corners in custom mode; no edge cursors while
  maximized.

### macOS (AppKit) mapping (M1)

macOS implements the same contract in `window_darwin.odin`,
`view_darwin.odin` (NSView subclass + NSTextInputClient),
`input_darwin.odin`, `dragdrop_darwin.odin`,
`present_darwin.odin`, `draw_darwin.odin`, `ops_darwin.odin`,
`ime_darwin.odin`, `delegate_darwin.odin`,
`events_darwin.odin`, `external_darwin.odin`,
`ffi_darwin.odin` (missing AppKit/CF calls, Apple headers
cited inline) and `darwin_convert.odin` (pure scale/key/
flip/damage/UTF-16 logic with headless tests in
`darwin_convert_test.odin` on every OS). The stub is now
tagged `#+build !linux` + `#+build !windows` +
`#+build !darwin` and builds only where no real backend
exists. Selection is compile-time by file suffix/tag only.

- One `NSWindow` per slot (`initWithContentRect:styleMask:
  backing:defer:` Buffered) with `releasedWhenClosed=false`;
  style is Titled/Closable/Miniaturizable (+Resizable unless
  fixed/not resizable, +FullSizeContentView for Custom).
  Custom titlebars add `titlebarAppearsTransparent` and keep
  real traffic lights; the drag region is owned by the view
  (press swallowed until ~3 physical px, then
  `performDragWithEvent:` runs the system move loop;
  double-click in the region toggles zoom via AppKit).
- The content view is an `OnazDarwinView` NSView subclass
  (objc_allocateClassPair, indexed-ivar state) that is
  layer-backed, flipped (`isFlipped` true), accepts first
  responder, and implements NSTextInputClient. AppKit
  bottom-left logical coordinates convert to contract
  physical top-left via `phys_point` (darwin_convert.odin).
- `wait_events` runs `CFRunLoopRunInMode(kCFRunLoopDefaultMode)`
  - AppKit events arrive as run-loop sources in that mode,
  alongside the wake pipe CFSocket and every
  `external_wait_register` fd CFSocket
  (`CFSocketCreateWithNative` + `CFSocketCreateRunLoopSource`),
  so one blocking call serves windows, wake and app fds at
  0% idle CPU. `wake` writes one byte to the pipe from any
  thread (coalesced; a full pipe still guarantees delivery).
  Before the first window or registration, wait/wake report
  Unsupported, mirroring Linux/Windows.
- Present copies the caller premultiplied ARGB buffer
  (damage rows only) into a per-window backing store, makes
  a `CGImage` over it
  (`kCGBitmapByteOrder32Little|kCGImageAlphaPremultipliedFirst`,
  matching the contract memory layout), sets it as the
  layer contents at the backing scale, and invalidates the
  clipped damage rects (nil/empty or fully-clipped damage
  presents the whole surface). Draw-in-place hands out the
  backing store itself (`stale` always empty;
  `full_redraw` only right after (re)creation, as on
  Windows). Buffers must match the latest Configure
  physical size (`Bad_Buffer`), before it `Not_Configured`.
- Keyboard: kVK codes map in `darwin_convert.odin`
  (`Key.raw` keeps the code); plain text goes through
  `interpretKeyEvents:` into the NSTextInputClient methods
  and also rides `Key.text` (consumers use one or the
  other, as on Linux). IME follows the A6 contract exactly
  (`ime_plan_for` in ime_convert.odin): `setMarkedText:`
  -> `Ime_Preedit`, `insertText:` -> `Ime_Commit`,
  `unmarkText` clears; `firstRectForCharacterRange:`
  anchors candidates at `window_set_ime_area`. While a
  composition is active, plain typing emits `Key` without
  text and no `Text_Input`.
- Clipboard is NSPasteboard general
  (`public.utf8-plain-text`, 1 MiB cap, LF as-is - no CRLF
  conversion on macOS). `Clipboard_Data` is not emitted on
  macOS (NSPasteboard has no change notification; poll
  `changeCount` only if a future worker needs it).
- Cursors use `addCursorRect:forCursor:` (whole view at the
  wanted kind; 8px logical edge/corner bands in custom
  mode). Diagonal resize kinds have no NSCursor counterpart
  and use the nearest axis cursor. File drop registers
  `public.file-url` only; enter/update map to
  Pointer_Move, exit to Pointer_Leave, perform reads file
  URLs (16-path cap) into one File_Drop.
- `window_start_move` runs `performDragWithEvent:` with the
  retained press event (serial must match). `window_start_resize`
  validates and returns Unsupported: AppKit has no public
  modal-resize API (users drag edges/corners, which AppKit
  hit-tests itself while Resizable is set). `window_open_popup`
  validates and returns Unsupported, like Windows.
  Fullscreen is `toggleFullScreen:` (animated; geometry
  arrives as Configure with the Fullscreen bit).

Owner test list (M1 - run on a real Mac with
`just playground button` / the demo app):

- Open/resize: window opens centered at logical size,
  Retina (2x) reports scale_permille 2000 and physical size
  2x logical; drag an edge/corner and confirm Configure
  streams with correct physical sizes; move between 1x/2x
  displays and confirm Scale_Changed/Configure.
- Custom titlebar: traffic lights visible and clickable,
  drag region moves the window after ~3px (stationary
  click does not), double-click drag region zooms,
  edge hover shows resize cursors (diagonals use axis
  cursors - confirm acceptable).
- Present/draw-in-place: copy-in present with partial
  damage shows only damaged rects updated; draw-in-place
  acquire with full_redraw paints first frame, then
  partial presents show correctly; resize mid-draw.
- Keyboard+IME: plain typing (Text_Input/Key.text once,
  no doubles), Cmd+C/V clipboard round-trip with LF text,
  Japanese/Bangla IME preedit at caret, candidate window
  anchored at the text field, commit inserts once;
  emoji insertion (no replacement chars).
- Scroll: mouse-wheel detents and trackpad precise deltas
  (sign: wheel up scrolls content up in the contract),
  Shift+wheel horizontal.
- File drop: Finder file(s) onto the window (paths correct,
  drop point matches release point), non-file drags ignored.
- External waits + wake: IPC socket registered before
  first window wakes wait_events with External_Ready;
  wake() from a worker thread wakes promptly; idle CPU ~0%
  in Activity Monitor while blocked in wait_events.
- Close/minimize/zoom/fullscreen: red button queues
  Close_Request (app closes via window_close), yellow
  miniaturizes, green/zoom and fullscreen toggle with
  Configure state bits updating.

## Screen-reader bridges (M3)

The bridges live in the **`onaz:platform/a11y`** subpackage
(see `a11y/README.md`): it imports both `onaz:platform` and
`onaz:ui` and exposes the `onaz:ui` snapshot
(`ui/a11y.odin`) to each OS screen reader (events from the
per-frame change list, actions via `ui.a11y_invoke`).
`onaz:platform` itself never imports `onaz:ui` — it only
carries the minimal hook (`a11y_hook.odin`: a per-window
opaque provider + one WM_GETOBJECT callback on Windows,
an opaque provider slot in the darwin view ivar; Linux
needs no hook). The portable core (lazy pools, tree
walking, change classification) and pure mapping layers
are in `a11y/`; OS code is by suffix as before.

Bridge lifecycle (all backends): the host builds one
`a11y.A11y_Bridge` per window with `a11y.a11y_bridge_attach`
(`A11y_Bridge_Config{ctx, nodes/prev/changes/overrides
optional, x_off/y_off screen offset, scale_permille}`),
then `a11y.attach_windows` (registers the WM_GETOBJECT
hook), `a11y.a11y_bridge_attach_linux` (session-bus Status watch), or
`a11y.attach_darwin` (sets the view's opaque provider +
installs the accessibility IMPs). Per committed frame the
host calls the backend flush (`a11y_bridge_flush_windows` /
`a11y_bridge_flush_linux` / `a11y_bridge_flush_darwin`), and per wait batch the
Linux poll (`a11y_bridge_poll_linux`) / macOS poll (`a11y_bridge_poll_darwin`).
Detach with `a11y_bridge_detach` (+ `a11y_bridge_detach_linux` on Linux).

Zero cost when no screen reader is active: the ui snapshot
stays off until the OS asks — first `WM_GETOBJECT` (UIA),
the `org.a11y.Status` `IsEnabled` property read + watch
(AT-SPI), `isAccessibilityEnabled` poll (macOS). Enabling
lazily needs one `ui.context_init` re-init (ui has no
runtime toggle; the tree resets and the first frame reports
every node Added — exactly the structure-changed event an
enabling reader expects). Pools allocate once at first
enable (512 nodes / 512 changes / 128 overrides ≈ 96 KiB)
from the bridge allocator; host-bound pools are never
freed by the bridge.

- **Windows (UI Automation, R2 header-verified)**: one COM
  object per node implementing sixteen interfaces as
  sub-objects of one allocation (Simple, Fragment,
  FragmentRoot on the window root, plus Invoke, Toggle,
  Value, RangeValue, Selection, SelectionItem,
  ExpandCollapse, ScrollItem, Scroll, Table, TableItem,
  Grid, GridItem), each with its OWN vtable and IID exactly
  as UIAutomationCore.h declares them (verified against
  mingw-w64's uiautomationcore.h / uiautomationclient.h:
  Simple = ProviderOptions/GetPatternProvider/
  GetPropertyValue/HostRawElementProvider; Fragment =
  Navigate/GetRuntimeId/BoundingRectangle(UiaRect doubles)/
  GetEmbeddedFragmentRoots/SetFocus/FragmentRoot; patterns
  per header slot order). Hand-built vtables in Odin, no
  C++. Answered from `WM_GETOBJECT` via
  `UiaReturnRawElementProvider` (glue in `wndproc_windows`);
  `GetPatternProvider` and QI return pattern sub-objects
  only when the node supports the pattern
  (`a11y_uia_has_pattern`). Properties go through real
  VARIANTs (VT_BSTR via SysAllocString — client frees —,
  VT_I4, VT_BOOL with VARIANT_TRUE=-1, VT_R8,
  VT_ARRAY|VT_I4/VT_UNKNOWN SAFEARRAYs). Events via
  `UiaRaiseAutomationPropertyChangedEvent` (real old/new
  VARIANTs) / `UiaRaiseStructureChangedEvent` /
  `UiaRaiseAutomationEvent(UIA_Invoke_InvokedEventId)`.
  Layouts are pinned by `a11y_windows_layout_test.odin`
  (offset_of == index*ptrsize for every slot, runs on
  Linux) + `a11y_windows_provider_test.odin` (windows).
  Honest status: NOT yet exercised against a real UIA
  client on Windows (compile + layout pins only) — the
  owner runbook below is the first real-client check.
- **Linux (AT-SPI2)**: session bus `org.a11y.Bus GetAddress`
  → a11y bus → `org.a11y.atspi.Registry RegisterEvent`
  handshake (the daemon calls `Socket.Embed` back on our
  socket object; we answer the app path), per-node objects
  under `/org/a11y/atspi/app/<pid>/node/<id>` serving
  `Accessible`, `Component`, `Action`, `Value`, `Text`,
  `Selection` (by role/action bits), events as
  `org.a11y.atspi.Event.Object` signals with body
  `siiva{sv}` (type, detail1, detail2, any_data,
  attributes) on the source object's path — verified live
  against GTK with `busctl monitor` on this desktop.
  Live test: `odin test platform -define:A11Y_LIVE_TESTS=true`
  (`a11y_linux_test.odin`, skips cleanly without the bus).
- **macOS (NSAccessibility)**: the `OnazDarwinView` subclass
  gains `accessibilityChildren/Role/Label/Value/Frame/
  Actions`, `performAccessibilityAction:` and
  `accessibilityElementAtPoint:` IMPs (installed in
  `darwin_register_view_class`); per-node elements are
  `NSAccessibilityElement` values cached by id. Thinner by
  design (cross-checked only; notifications are the
  standard `AX…` names via `a11y_darwin_post`).

Wiring note for hosts (playground/FDM): after
`window_open`, attach (`a11y.attach_windows` /
`a11y.a11y_bridge_attach_linux` / set `Darwin_View_State.a11y`),
after each committed frame call the matching flush, and
register the Linux session/a11y fds with
`external_wait_register` (or handle `TAG_A11Y_BUS` 300 in
the backend epoll) then call `a11y_bridge_poll_linux` per
batch. A `--a11y-bridge` playground flag belongs in this
host wiring (left out here while another worker fixes the
playground snapshot crash).

Owner test list (M3 — run on a real machine with the demo
app and the bridge attached):

- Windows/Narrator + Inspect (R2 runbook — run on a real
  Windows machine with the demo app and the bridge
  attached; R2 is compile+layout-pinned only, this is the
  first real-client exercise):
  1. Build/run the demo (`just playground button` or the
     FDM app) with a bridge attached; confirm no crash on
     open (WM_GETOBJECT must not fire before attach).
  2. Start Narrator (Win+Ctrl+Enter), focus the window,
     VO+arrow through it: names/control types must match
     the snapshot (Name via GetPropertyValue, not host
     fallback). Press a button by keyboard (Invoke fires
     once, no double), toggle a checkbox (ToggleState
     announces On/Off), set a slider (RangeValue announces),
     type in a text field (Value announces edits).
  3. Accessibility Insights for Windows (or Inspect.exe
     from the Windows SDK): hover the window — the UIA
     tree must show our elements with runtime ids,
     bounding rectangles in screen coords, and patterns
     Invoke/Toggle/Value/RangeValue where supported;
     run "Fast Failures"/checks: no UIA_E_ELEMENTNOTAVAILABLE
     storms, no missing Name/ControlType, focus rectangle
     tracks keyboard focus. In Inspect's showcase, invoke
     each pattern button and confirm the app reacts once.
  4. Stop Narrator; confirm zero idle CPU growth beyond
     the snapshot cost (snapshot-off is not automatic:
     UIA has no disable signal — see gaps).
- Linux/Orca: enable Orca, confirm the app appears in the
  AT-SPI tree (`accerciser` or `busctl --address=$(busctl
  --user call org.a11y.Bus /org/a11y/bus org.a11y.Bus
  GetAddress | cut -d'"' -f2)`), navigate, activate a
  button, change a slider; disable Orca and confirm the
  snapshot turns off via the Status watch.
- macOS/VoiceOver: enable VoiceOver (⌘F5), VO+arrow through
  the window, press buttons, confirm labels/values match
  the snapshot; disable VoiceOver and confirm no per-frame
  cost returns (snapshot stays on until the app disables
  it — the poll only enables, never disables).

Known gaps (reported, not fixed here — `ui/**` is owned by
another worker): (1) no runtime a11y toggle in ui, so
enable/disable re-inits the context (tree reset + one
all-Added frame); (2) UIA has no screen-reader-off signal,
so Windows never auto-disables; (3) AT-SPI `GetChildren`
element `(so)` struct alignment and the `Embed` handshake
reply are verified live only to the extent above —
`accerciser`/Orca traversal is the owner check; (4)
NSManagedObject-free element identity on macOS reuses the
role/frame from creation time (labels refresh on flush via
notifications, frames on next ask).
