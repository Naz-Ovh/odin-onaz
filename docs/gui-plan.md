# GUI framework plan (`onaz/gui`)

Status: plan, not started. Written 2026-12-14. This file records the
owner's direction and the model agreed in discussion. Nothing is built
until the owner says "go". The API names below (`gui.run`, `gui.text`,
`gui.stateful`, ...) are a sketch to show the model; the design doc in
step 3 fixes the real names.

## Direction (owner)

Add a declarative widget-tree GUI framework to Onaz:

- **The framework owns more** (the loop, memory and rebuilds), so the
  app writes less and controls less.
- **The API is stable.** Apps describe the interface as a tree of
  widgets, and the framework keeps that API unchanged across versions.
- **The Onaz philosophy stays:** small binary, low CPU, low memory and
  fast. Zero idle CPU and the RSS ceilings still apply.
- **Odin idiom first:** plain structs and procedures, options structs
  with named fields, named procedures, no objects and no hidden
  allocation in app code.

## Two layers, one implementation

| Layer | Package | Who owns the loop and memory | API style |
| --- | --- | --- | --- |
| Core | `onaz:ui` (stays at the root) | The app (caller-owned buffers, own loop) | Immediate-style calls over a retained tree |
| Framework | `onaz:gui` (new) | The framework | Declarative widget tree with state |

- `gui` is built **on top of** `ui`. It does not reimplement layout,
  hit-testing, painting, focus or accessibility. Each widget kind
  appears once, in `ui`; `gui` reuses it. This follows the PRODUCT.md
  principle: the same component implementation everywhere.
- `ui` keeps its current contract (design in FDM `docs/onaz/ui-core.md`,
  "immediate-style API over a small retained tree", an owner decision).
  Apps that want full control keep using `ui` directly.

## The model

### Big picture

The app writes two things:

1. **Data:** what the app knows, for example `count = 3`.
2. **A build procedure** that describes the screen from that data.

The framework does the rest: it opens the window, draws, waits for
input and redraws when the data changes.

```
   data ──(build procedure)──▶ description ──(framework)──▶ pixels
    ▲                                                          │
    └──────────── handler ◀──── click ◀───────────────────────┘
```

### Data-oriented: struct in, struct out

Everything is plain data that the next stage reads. Behaviour lives in
separate procedures. There are no objects, methods or inheritance.

```
state struct          Counter{count = 1}
      │  the app's build procedure reads it
      ▼
widget structs        column{ text "Count: 1", button "+" }
      │  gui flattens them
      ▼
ui nodes (flat array) [ node0: column, node1: text, node2: button ]
      │  the renderer reads them
      ▼
pixels
```

- The renderer never calls app code. It only reads structs.
- App code never draws. It only fills in structs.
- The widget description is nested because that is easy to write.
  `gui` flattens it into the `ui` node array (`[]Node`, linked by
  indexes, not pointers) on each rebuild. That flat array is what keeps
  memory small and reads fast.

### Block 1: a widget is a struct

```odin
w := gui.text(c, "Hello")
```

This draws nothing. It returns a small struct that says "a text with the
content Hello". `c` is the framework's handle for the current build;
every widget call takes it and passes it on.

### Block 2: widgets inside widgets make the screen

```odin
gui.column(c, {gap = 8}, {
	gui.text(c, "Hello"),
	gui.button(c, "OK", {}),
})
```

`column` is also a struct, holding a list of child structs. Together
they form a tree, which is the full description of the screen. It is
still a plan, not pixels. The `{...}` child lists are copied into the
framework's per-build arena, so returning them is safe.

### Block 3: the build procedure returns the description

```odin
counter_build :: proc(c: ^gui.Ctx(Counter), s: ^Counter) -> gui.Widget {
	return gui.column(c, {gap = 8, pad = 16}, {
		gui.text(c, fmt.tprintf("Count: %d", s.count)),
		gui.button(c, "+", {on_press = counter_increment}),
	})
}
```

The app never calls a build procedure itself. The framework calls it
whenever it needs to know what the screen looks like. A build procedure
only reads the state; it never changes it.

### Block 4: how the app starts

```odin
main :: proc() {
	gui.run(Counter{count = 0}, counter_build, {title = "Counter"})
}
```

Inside `gui.run`, the framework:

1. Opens a window (through `gui/app` and `onaz:platform`).
2. Stores the root state and calls the build procedure, getting the
   description tree.
3. Flattens the tree into `ui` nodes. `ui` lays them out and paints the
   pixels.
4. Sleeps in the OS wait, using no CPU, until an event arrives.

The root widget is always stateful, so `run` takes its initial state and
its build procedure directly.

### Block 5: state is the data the screen shows

```odin
Counter :: struct {
	count: int,
}
```

### Block 6: handlers change the state

```odin
counter_increment :: proc(s: ^Counter) {
	s.count += 1
}
```

`on_press = counter_increment` means "when this button is clicked, call
`counter_increment`". One click goes like this:

1. The user clicks "+". `ui` hit-tests the press. The activation is
   provisional until the frame commits.
2. The frame commits. Only then does the framework call
   `counter_increment(s)` with the current state: `count` goes 0 → 1.
3. The framework calls `counter_build` again and gets a new description
   that says "Count: 1".
4. It compares the new description with the `ui` tree. Only the text
   changed, so only the text's rectangle is repainted.
5. It sleeps again.

Calling handlers only after the commit keeps the `ui` rule that side
effects never apply to a frame that is rolled back. Passing the current
state pointer at call time means no handler ever holds a stale pointer.

### Stateless and stateful: the definition

**Does the widget have its own data that must survive to the next
rebuild?**

**Stateless (no own data).** It shows only what is passed in. It is a
plain procedure, and it remembers nothing. The same arguments always
give the same result.

```odin
price_label :: proc(c: ^gui.Ctx($P), amount: int) -> gui.Widget {
	return gui.text(c, fmt.tprintf("$%d", amount))
}
```

**Stateful (own data).** Its data must survive rebuilds, or it would
reset. The app registers it with the framework, which keeps the data
alive:

```odin
gui.stateful(c, "counter", Counter{count = 0}, counter_build)
```

This means: "here is a widget named 'counter'. Its data starts as
`Counter{count = 0}`. Keep that data alive, and draw it with
`counter_build`."

- The first time the key `"counter"` appears, the framework stores
  `Counter{count = 0}` in a state slot behind a generational handle.
- On later rebuilds it ignores the initial value and passes the stored
  state to `counter_build`, so the count survives.
- When the key leaves the tree, the slot is freed.

**Short-lived UI state is already handled.** `onaz:ui` keeps hover,
focus, scroll position, the text cursor and animations itself. So
stateful widgets are mainly screens and features, not small components.

### Three kinds of widget

| Kind | What the app writes | Use |
| --- | --- | --- |
| Plain | A procedure: options in, `gui.Widget` out | Labels, cards, layout pieces |
| Controlled | A plain widget plus `on_*` fields that call into the **parent's** state | Reusable inputs: the parent owns the value |
| Stateful | A state struct, its build procedure and `gui.stateful` | Screens and features |

### Reuse: import a package and call the procedure

A reusable controlled widget in its own package:

```odin
// fdm/widgets/speed_limit.odin
package widgets

import "onaz:gui"

Speed_Limit_Opts :: struct($P: typeid) {
	enabled:   bool,
	kbps:      int,
	on_toggle: proc(p: ^P, on: bool),
	on_change: proc(p: ^P, kbps: int),
}

speed_limit :: proc(c: ^gui.Ctx($P), opts: Speed_Limit_Opts(P)) -> gui.Widget {
	return gui.row(c, {gap = 8}, {
		gui.toggle(c, "Limit speed", {on = opts.enabled, on_change = opts.on_toggle}),
		gui.slider(c, {value = opts.kbps, min = 64, max = 10240,
			disabled = !opts.enabled, on_change = opts.on_change}),
	})
}
```

A stateful screen that uses it:

```odin
// fdm/screens/settings.odin
package screens

import "onaz:gui"
import "fdm:widgets"

Settings :: struct {
	limit_on:   bool,
	limit_kbps: int,
}

settings_toggle_limit :: proc(s: ^Settings, on: bool) {
	s.limit_on = on
}

settings_set_kbps :: proc(s: ^Settings, kbps: int) {
	s.limit_kbps = kbps
}

settings_build :: proc(c: ^gui.Ctx(Settings), s: ^Settings) -> gui.Widget {
	return gui.column(c, {gap = 12}, {
		widgets.speed_limit(c, {
			enabled   = s.limit_on,
			kbps      = s.limit_kbps,
			on_toggle = settings_toggle_limit,
			on_change = settings_set_kbps,
		}),
	})
}

// Other screens call this like any widget.
settings_screen :: proc(c: ^gui.Ctx($P)) -> gui.Widget {
	return gui.stateful(c, "settings", Settings{limit_kbps = 512}, settings_build)
}
```

- Inside `settings_build`, `c` is `^gui.Ctx(Settings)`, so `speed_limit`
  gets `P = Settings`. Its `on_toggle` must then be
  `proc(^Settings, bool)`; a handler for another state type fails to
  compile. (This pattern, an options struct whose type comes from `c`,
  was compiled and checked with `-vet -vet-style` on 2026-12-14.)
- `widgets` does not know about `Settings`. It works for any parent.

### Odin idiom for events

- Events are `on_*` fields in an options struct:
  `{on_press = counter_increment, disabled = s.count == 0}`. This
  matches `onaz:ui`'s options style (`{gap = 8, pad = 8}`). A field left
  out is zero, which means default: no handler, enabled.
- Handlers are named procedures that receive the state as a parameter.
  Odin has procedure values but no closures (a procedure literal cannot
  capture locals), so the framework passes the state in at call time.
  Inline procedure literals are fine for one-liners.
- Generics (`Ctx($P)`) make handler types checked at compile time.
- Procedure values are for handlers and pure hooks (custom paint,
  sorting). The renderer itself never calls app code.

### How the framework knows the state changed

Odin has no hook on memory writes, so the framework works it out from
where a change can come from. There are only two places.

1. **From the UI (`on_*` handlers).** The framework calls every handler
   itself and knows whose state it passed. After the handler returns, it
   marks that stateful widget for rebuild. There is no `setState` to
   forget. If the handler changed nothing, the rebuild gives the same
   widgets, the comparison finds no difference, and nothing repaints.
2. **From outside the UI** (timers, network, the download service). The
   app marks the widget itself:

   ```odin
   on_service_progress :: proc(app: ^App, p: Progress) {
   	app.downloads.rows[p.index].received = p.received
   	gui.mark_changed(app.downloads_handle)
   }
   ```

   Other threads never touch the state directly. They call `gui.post`,
   which wakes the OS wait; the change and `mark_changed` then run on
   the UI thread. No polling and no locks around state.

Snapshot comparison (copying the state bytes before a handler and
comparing after) is rejected. It misses changes behind slices and
`[dynamic]` arrays, and a missed change is worse than a wasted rebuild.

### Memory

- Widget structs and `fmt.tprintf` strings go into a per-build arena,
  cleared after each rebuild. App code does no memory management.
- State slots live in framework storage that grows on demand, behind
  generational handles, and is released when a window closes.
- Every change that adds resident memory is measured, not estimated.

### Threads and memory safety

The `on_*` field itself is safe: it holds only the address of a
procedure, which lives in the program's code. It is never allocated,
freed or changed, so it cannot race or dangle. The risks are in the
data a handler touches. Dart's garbage collector handles them for its
framework; in Odin the rules below handle them.

**Data races.** A race needs two threads touching the same data at the
same time. The UI side has one thread:

- `build`, every `on_*` handler and `mark_changed` run on the UI thread,
  one at a time.
- Other threads (the download service, the network) never touch state.
  They call `gui.post(...)`, which queues the work and wakes the UI
  thread; the UI thread runs it.
- So there is no shared mutable data and no locks around state.
- The only way to break this is app code that starts its own thread and
  writes state directly. In debug builds, handlers, `mark_changed` and
  `build` assert that they run on the UI thread.

**Who frees what.**

| Thing | Lives in | Freed when | Rule |
| --- | --- | --- | --- |
| `on_*` procedure | Program code | Never | None needed |
| Widget structs, `fmt.tprintf` strings | Per-build arena | After each rebuild | Never store them in state. Clone a string into the state's memory to keep it. |
| State pointer `s` passed to a handler | The framework's state slot | When the widget leaves the tree | Do not keep `s` after the handler returns. To refer to state later, keep a generational handle: a stale handle is detected, a stale pointer crashes. |
| Memory the state owns (`[dynamic]`, strings) | Proposal: one arena per stateful slot | When the slot is freed, all at once | Cleanup is automatic; no hand-written destroy procedure to forget. Open decision below. |

The app follows two rules: **do not keep `s`**, and **do not store build
output in state**.

**A rule inside the framework.** A build may pass a slice of state, such
as `s.rows[:]`, to a list widget without copying it. A handler that
appends to `s.rows` may move that memory, so the old description then
points at freed memory. Therefore the framework never reads an old
description after a handler runs. It compares the new description with
the `ui` tree, which keeps its own copies. App code never sees this; the
framework guarantees it.

**Catching mistakes in debug builds.**

- A tracking allocator reports leaks and double frees (`mem.Tracking_Allocator`
  under `ODIN_DEBUG`, as the project rules require).
- The per-build arena is overwritten with junk after each rebuild, so a
  stored widget or string fails loudly at once instead of corrupting
  data quietly.
- The UI-thread assertion above.

## Trade-offs (accepted by the owner)

| Gain | Cost |
| --- | --- |
| Less app code; a stable, declarative API | Less control over memory and the loop |
| State and rebuilds are handled for the app | Some memory per state slot and per-build tree |
| Easier for humans and AI to write correctly | One more layer to keep fast |

Limits that do not move: zero idle CPU, the measured RSS ceiling, no
allocation per event on hot paths, and no OS code outside the backends.

## Folder layout (proposal)

```
onaz/
  ui/            core, unchanged (theme, overlay, dialog, toast, tooltip...)
  gui/           framework: widget structs, state slots, rebuild, keys
  gui/app/       runner and host glue (moved from onaz/app)
  gui/widgets/   ready-made widget set built from ui components (later)
```

- `onaz/app/` moves to `gui/app/`. It is the loop and host glue that the
  framework needs: clock, event conversion, frame target, multi-window
  runner. It stays usable alone by `ui`-only apps.
- The packages stay flat and single-purpose, under one `gui/` root.

## Steps

1. **Move `app/` to `gui/app/`.** Review and gate the package first (it
   was added by another agent and is uncommitted). Fix the imports and
   READMEs.
2. **Switch hosts to `gui/app`.** Port the playground host to it, and
   later FDM `src/ui_onaz`. Delete their duplicate loop and conversion
   code. Keep `gui/app` only if this works.
3. **Write the `gui` core design doc** (`docs/gui-core.md`) from this
   model: the widget struct, state slots and keys, rebuild marking,
   handler timing, `mark_changed` and `post`, and the memory budget. It
   needs the owner's review before any code.
4. **Prototype the `gui` core** with three widgets (text, button,
   column) and the counter example. Measure RSS, idle wakeups and
   rebuild cost against the same screen written in plain `ui`.
5. **Grow the widget set** in `gui/widgets` from the `ui` components,
   one family at a time, each with a playground page.
6. **Decide FDM's path.** Either FDM moves to `gui`, or it stays on `ui`.
   This is the owner's decision once step 4's numbers are in.

## Open decisions (owner)

- **A stateful child that reports to its parent**, for example a search
  box with its own editing state firing `on_submit`. Without closures,
  its handler needs both its own state and the parent's. Recommended:
  avoid it by keeping reusable widgets controlled (the parent owns the
  value), which covers nearly every case because `ui` already keeps the
  short-lived state. Design a mechanism only if a real case needs it.
- **Memory owned by state:** one arena per stateful slot, freed with the
  slot (recommended: cleanup is automatic), or a destroy procedure per
  state type. Measure the per-slot cost in the step 4 prototype.
- Whether `ui/overlay`, `ui/dialog`, `ui/toast` and `ui/tooltip` stay
  under `ui` (recommended: they are core components) or move under `gui`.
- Whether FDM adopts `gui` (after the step 4 measurements).
- The API stability promise: from which version, and how deprecations
  are announced.

## Rejected

- **Typed messages with one update procedure.** Considered and dropped:
  it is not the model the owner wants, and `on_*` handlers that receive
  the state solve the same problems (commit timing and stale pointers)
  in the declarative widget style.

## Related

- [let-ai-learn.md](let-ai-learn.md): the paradigm doc must cover both
  layers and say when to use `ui` and when to use `gui`.
