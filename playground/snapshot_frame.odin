// Headless snapshot frame and the accessibility pool owner (A11YFIX).
//
// The ui context borrows every a11y slice for as long as it lives, so
// the pools must outlive it. Odin's defer is *scope*-based, not
// procedure-based like Go: a defer delete written inside an
// "if opts.a11y { ... }" block runs at the closing brace and leaves
// the context pointing at freed heap, so the next a11y build corrupts
// the heap (the --a11y --snapshot segfault of A11YFIX). Pools are
// therefore owned by A11y_Pools, created by a11y_pools_make and
// released by an explicit a11y_pools_destroy in the caller's own
// scope, next to the other lifetime defers.
package main

import "onaz:gfx/canvas"
import inspector "inspector"
import ui "onaz:ui"

// SNAPSHOT_A11Y_DUMP is the tree dump buffer size for --a11y; the
// dump truncates cleanly at the buffer end (a11y_panel.odin).
SNAPSHOT_A11Y_DUMP :: 32768

// A11y_Pools owns the four caller-sized accessibility buffers the ui
// context binds for the accessibility snapshot (U10): current and
// previous snapshot entries, the change list and the override side
// table. The zero value is valid and disabled (all nil), so a plain
// init path never allocates and never needs a destroy.
A11y_Pools :: struct {
	nodes:     []ui.A11y_Node,
	prev:      []ui.A11y_Node,
	changes:   []ui.A11y_Change,
	overrides: []ui.A11y_Override,
}

// a11y_pools_make allocates the pools when enabled, and returns the
// zero value otherwise. The result must stay alive for as long as the
// inspector State that binds it, and must be passed to
// a11y_pools_destroy once that State is done.
@(require_results)
a11y_pools_make :: proc(enabled: bool, allocator := context.allocator) -> A11y_Pools {
	if !enabled {
		return {}
	}
	return {
		nodes = make([]ui.A11y_Node, inspector.A11Y_POOL, allocator),
		prev = make([]ui.A11y_Node, inspector.A11Y_POOL, allocator),
		changes = make([]ui.A11y_Change, inspector.A11Y_POOL, allocator),
		overrides = make([]ui.A11y_Override, inspector.A11Y_OVERRIDES, allocator),
	}
}

// a11y_pools_destroy releases the pools and resets p, so a repeated
// call (or a call on the zero value) is a no-op. It accepts nil.
a11y_pools_destroy :: proc(p: ^A11y_Pools) {
	if p == nil {
		return
	}
	delete(p.nodes)
	delete(p.prev)
	delete(p.changes)
	delete(p.overrides)
	p^ = {}
}

// snapshot_render renders exactly one headless inspector frame for
// opts into a fresh device pixel buffer (WINDOW_WIDTH x
// WINDOW_HEIGHT logical, scaled by opts.scale_permille), and
// when opts.a11y is set also builds the accessibility tree dump text.
// The a11y pools and the inspector State both live for the whole
// call; the pools are released before it returns, never while the
// context still points at them. text must be a loaded iface. On ok
// the caller owns pixels and dump (empty when a11y is off).
@(require_results)
snapshot_render :: proc(opts: Options, text: ui.Text_Iface) -> (pixels: []u32, dump: [dynamic]u8, width: i32, height: i32, ok: bool) {
	pools := a11y_pools_make(opts.a11y)
	defer a11y_pools_destroy(&pools)

	state: inspector.State
	defer inspector.destroy(&state)
	inited := false
	if opts.a11y {
		inited = inspector.init_with_a11y(&state, text, opts.component, nil, nil, nil, pools.nodes, pools.prev, pools.changes, pools.overrides)
	} else {
		inited = inspector.init(&state, text, opts.component)
	}
	if !inited {
		return nil, nil, 0, 0, false
	}

	permille := opts.scale_permille
	if permille <= 0 {
		permille = 1000
	}
	width = i32((i64(WINDOW_WIDTH) * i64(permille) + 500) / 1000)
	height = i32((i64(WINDOW_HEIGHT) * i64(permille) + 500) / 1000)
	pixels = make([]u32, width * height, context.allocator)
	inspector.set_dark(&state, opts.dark)
	inspector.set_scale(&state, opts.scale_permille)
	inspector.configure_window(&state, opts.window.titlebar == .Custom, opts.window.resizable, false)
	surface := canvas.canvas_make(pixels, width, height, width)
	if _, dok := inspector.draw(&state, surface); !dok {
		delete(pixels)
		return nil, nil, 0, 0, false
	}
	// The snapshot buffer itself was presented by writing it out.
	inspector.ack(&state, true)
	free_all(context.temp_allocator)
	if opts.a11y {
		dump = make([dynamic]u8, SNAPSHOT_A11Y_DUMP, context.allocator)
		n := inspector.a11y_dump(&state, dump[:])
		resize(&dump, n)
	}
	ok = true
	return
}
