// Screen-reader bridges (M3): the portable core shared by the
// three OS backends (UI Automation on Windows, AT-SPI2 on
// Linux, NSAccessibility on macOS). The bridge source is the
// onaz:ui accessibility snapshot (ui/a11y.odin): stable ids,
// preorder parent/children, role, name, description, value,
// state/action bits, device-pixel bounds, plus the per-frame
// change list and ui.a11y_invoke. This file owns everything
// that is pure logic over that snapshot: role/pattern/state
// mapping tables, snapshot-tree walking helpers, change-list
// classification into bridge events, and the lazy snapshot
// pools. No OS calls anywhere (backend files add them), so
// the mapping logic is unit-tested headlessly on every OS
// (a11y_core_test.odin).
//
// Zero cost when no screen reader is active: the host binds
// pools up front in A11y_Bridge_Config but the bridge only
// turns the ui snapshot on after the OS asks (first
// WM_GETOBJECT for UIA, the org.a11y.Status property for
// AT-SPI, NSAccessibility isAccessibilityEnabled for macOS).
// Enabling is a context re-init with the same caller storage
// under a11y_enabled=true; ui.context_init validates the
// pools, and while disabled a11y_build is a single flag test
// per committed frame. Lazy pools allocate once, on first
// enable, from the bridge allocator and free at destroy.
package a11y

import "base:runtime"
import plat "onaz:platform"
import ui "onaz:ui"

// Default snapshot pool sizes allocated lazily at first
// enable when the host binds no pools. A11y_Node is 160 bytes
// and A11y_Change 24, so 512 nodes + 512 changes + 128
// overrides cost ~96 KiB once a screen reader appears (and
// nothing before). The ui core truncates and flags overflow
// when a frame outgrows its pool, so undersizing degrades
// gracefully instead of failing.
A11Y_NODES_DEFAULT :: 512
A11Y_CHANGES_DEFAULT :: 512
A11Y_OVERRIDES_DEFAULT :: 128

// A11y_Error is the bridge failure vocabulary. Platform
// errors ride the shared Error union; these stay local so the
// bridge API reads cleanly.
A11y_Error :: enum {
	None,
	Bad_Input,
	Bad_Handle,
	Not_Attached,
	Limit_Reached,
}

// A11y_Bridge_Config binds one ui.Context to a bridge: the
// context to snapshot after every committed frame, and the
// caller-owned snapshot pools (nil/empty sizes allocate
// lazily at first enable with allocator). x_off/y_off are the
// window's screen-space offset in device pixels, added to
// the snapshot bounds (which are window-relative) so every
// backend reports absolute coordinates; hosts refresh them
// on window moves (UIA needs absolute bounds). allocator is
// the lazy-pool allocator (default context.allocator).
A11y_Bridge_Config :: struct {
	ctx:        ^ui.Context,
	nodes:      []ui.A11y_Node,
	prev:       []ui.A11y_Node,
	changes:    []ui.A11y_Change,
	overrides:  []ui.A11y_Override,
	x_off:      i32,
	y_off:      i32,
	scale_permille: i32,
	allocator:  runtime.Allocator,
}

// A11y_Bridge owns one window's bridge state: lazy pools,
// the next tree version (structure-change granularity) and
// the change list consumed by the last event flush. The zero
// value is valid and inert; a11y_bridge_attach arms it.
A11y_Bridge :: struct {
	cfg:            A11y_Bridge_Config,
	attached:       bool,
	enabled:        bool,
	owns_nodes:     bool,
	owns_prev:      bool,
	owns_changes:   bool,
	owns_overrides: bool,
	version:        u32,
	pending:        ui.A11y_Changes,
	pending_valid:  bool,
	origin_x:       i32,
	origin_y:       i32,
	// Absolute-bounds offset captured at the last flush, so a
	// window move alone (no ui change) still raises the
	// structure/bounds event browsers expect.
	flush_x_off:    i32,
	flush_y_off:    i32,
}

// a11y_bridge_attach validates cfg and binds it (no snapshot
// work yet: the snapshot stays off until a11y_bridge_enable,
// which only the OS-ask paths call). Re-attaching replaces
// the binding after freeing any lazy pools the old one owned.
@(require_results)
a11y_bridge_attach :: proc(b: ^A11y_Bridge, cfg: A11y_Bridge_Config) -> A11y_Error {
	if b == nil || cfg.ctx == nil {
		return .Bad_Input
	}
	a11y_bridge_detach(b)
	b.cfg = cfg
	if b.cfg.allocator.procedure == nil {
		b.cfg.allocator = context.allocator
	}
	b.attached = true
	b.version = 1
	return .None
}

// a11y_bridge_detach frees lazy pools and clears the binding
// (the ui context keeps its own storage; a host that enabled
// the snapshot through this bridge should re-init it off).
a11y_bridge_detach :: proc(b: ^A11y_Bridge) {
	if b == nil {
		return
	}
	a11y_bridge_disable(b)
	a11y_free_pools(b)
	b.cfg = {}
	b.attached = false
	b.enabled = false
	b.pending_valid = false
}

// a11y_bridge_enable turns the ui snapshot on (lazily
// allocating any unbound pools) and re-inits the context with
// the same caller storage. Idempotent. Called only from the
// OS-ask paths; the re-init is this bridge's one unavoidable
// ui touch (ui has no runtime a11y toggle - see README gaps).
@(require_results)
a11y_bridge_enable :: proc(b: ^A11y_Bridge) -> A11y_Error {
	if b == nil || !b.attached {
		return .Not_Attached
	}
	if b.enabled {
		return .None
	}
	if err := a11y_ensure_pools(b); err != .None {
		return err
	}
	if cerr := a11y_reinit_context(b, true); cerr != nil {
		return .Bad_Input
	}
	b.enabled = true
	return .None
}

// a11y_bridge_disable turns the snapshot back off (pools are
// kept for a later enable). Safe when already off.
a11y_bridge_disable :: proc(b: ^A11y_Bridge) {
	if b == nil || !b.enabled {
		return
	}
	_ = a11y_reinit_context(b, false)
	b.enabled = false
	b.pending_valid = false
}

// a11y_bridge_enabled reports whether the snapshot is on.
@(require_results)
a11y_bridge_enabled :: proc(b: ^A11y_Bridge) -> bool {
	return b != nil && b.enabled
}

// a11y_ensure_pools allocates every pool the host did not
// bind, recording per-pool ownership so detach frees exactly
// the bridge-made ones (host-bound pools are never freed).
@(private, require_results)
a11y_ensure_pools :: proc(b: ^A11y_Bridge) -> A11y_Error {
	alloc := b.cfg.allocator
	if len(b.cfg.nodes) == 0 {
		buf, err := make([]ui.A11y_Node, A11Y_NODES_DEFAULT, alloc)
		if err != nil {
			a11y_free_pools(b)
			return .Limit_Reached
		}
		b.cfg.nodes = buf
		b.owns_nodes = true
	}
	if len(b.cfg.prev) == 0 {
		buf, err := make([]ui.A11y_Node, A11Y_NODES_DEFAULT, alloc)
		if err != nil {
			a11y_free_pools(b)
			return .Limit_Reached
		}
		b.cfg.prev = buf
		b.owns_prev = true
	}
	if len(b.cfg.changes) == 0 {
		buf, err := make([]ui.A11y_Change, A11Y_CHANGES_DEFAULT, alloc)
		if err != nil {
			a11y_free_pools(b)
			return .Limit_Reached
		}
		b.cfg.changes = buf
		b.owns_changes = true
	}
	if len(b.cfg.overrides) == 0 {
		buf, err := make([]ui.A11y_Override, A11Y_OVERRIDES_DEFAULT, alloc)
		if err != nil {
			a11y_free_pools(b)
			return .Limit_Reached
		}
		b.cfg.overrides = buf
		b.owns_overrides = true
	}
	return .None
}

// a11y_free_pools releases the pools this bridge allocated
// (per-pool ownership flags), leaving host-bound pools in
// place. After it, owned cfg slices are nil.
@(private)
a11y_free_pools :: proc(b: ^A11y_Bridge) {
	if b == nil {
		return
	}
	alloc := b.cfg.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	if b.owns_nodes {
		delete(b.cfg.nodes, alloc)
		b.cfg.nodes = nil
		b.owns_nodes = false
	}
	if b.owns_prev {
		delete(b.cfg.prev, alloc)
		b.cfg.prev = nil
		b.owns_prev = false
	}
	if b.owns_changes {
		delete(b.cfg.changes, alloc)
		b.cfg.changes = nil
		b.owns_changes = false
	}
	if b.owns_overrides {
		delete(b.cfg.overrides, alloc)
		b.cfg.overrides = nil
		b.owns_overrides = false
	}
}

// a11y_reinit_context re-inits the bound ui.Context with its
// current storage and the a11y flag flipped. The context
// struct holds every binding field; takeover copies them
// into a fresh Config. Theme and text bindings are read back
// from the live context so the host's original Config is not
// needed (and cannot go stale). The tree resets: the next
// committed frame reports every node as Added, which is
// exactly the structure-changed event an enabling screen
// reader expects first.
@(private, require_results)
a11y_reinit_context :: proc(b: ^A11y_Bridge, enabled: bool) -> ui.Error {
	ctx := b.cfg.ctx
	if ctx == nil || !ctx.initialized {
		return ui.Ui_Error.Bad_Config
	}
	cfg := ui.Config{
		nodes = ctx.nodes, strings_a = ctx.strings_a, strings_b = ctx.strings_b,
		damage = ctx.dmg_store, display_list = ctx.dl, theme = ctx.theme, text = ctx.text,
		clipboard = ctx.clipboard, shortcuts = ctx.shortcuts, undo_snaps = ctx.undo_snaps,
		measure_cache = ctx.mcache, para_cache = ctx.pcache,
		double_click_ms = ctx.double_click_ms, double_click_dist = ctx.double_click_dist,
		anims = ctx.anims, reduced_motion = ctx.reduced_motion,
		a11y_enabled = enabled, a11y_nodes = b.cfg.nodes, a11y_prev = b.cfg.prev,
		a11y_changes = b.cfg.changes, a11y_overrides = b.cfg.overrides,
	}
	return ui.context_init(ctx, cfg)
}

// a11y_bridge_snapshot returns the latest committed snapshot,
// or nil while the snapshot is off or nothing committed yet.
@(require_results)
a11y_bridge_snapshot :: proc "contextless" (b: ^A11y_Bridge) -> []ui.A11y_Node {
	if b == nil || !b.enabled || b.cfg.ctx == nil {
		return nil
	}
	// Mirrors ui.a11y_snapshot without a context-using call.
	ctx := b.cfg.ctx
	if !ctx.initialized || !ctx.a11y_enabled {
		return nil
	}
	return ctx.a11y_nodes[:ctx.a11y_n]
}

// a11y_bridge_find returns the snapshot entry for id.
@(require_results)
a11y_bridge_find :: proc "contextless" (b: ^A11y_Bridge, id: ui.A11y_Id) -> (ui.A11y_Node, bool) {
	if b == nil || !b.enabled || id == 0 || b.cfg.ctx == nil {
		return {}, false
	}
	ctx := b.cfg.ctx
	if !ctx.initialized || !ctx.a11y_enabled {
		return {}, false
	}
	for i in 0..<ctx.a11y_n {
		if ctx.a11y_nodes[i].id == id {
			return ctx.a11y_nodes[i], true
		}
	}
	return {}, false
}

// a11y_bridge_invoke routes one OS action request to
// ui.a11y_invoke between frames. (false, nil) means the
// action is unavailable on that node, mirroring ui. The
// platform Error union (not ui.Error) is returned so the
// bridge API matches the rest of this package.
@(require_results)
a11y_bridge_invoke :: proc(b: ^A11y_Bridge, id: ui.A11y_Id, action: ui.A11y_Action, text_value: string = "", num_value: f32 = 0) -> (bool, plat.Error) {
	if b == nil || !b.enabled {
		return false, plat.Platform_Error.Bad_Input
	}
	ok, uerr := ui.a11y_invoke(b.cfg.ctx, id, action, text_value, num_value)
	if uerr != nil {
		return ok, plat.Platform_Error.Bad_Handle
	}
	return ok, nil
}

// a11y_bridge_flush captures the latest change list for the
// backend's event raiser and bumps the tree version on any
// structural change. Call once per committed frame (host
// loop, after frame_end/present-ack). Returns the captured
// changes; entries borrow ui storage until the next commit.
@(require_results)
a11y_bridge_flush :: proc(b: ^A11y_Bridge) -> ui.A11y_Changes {
	if b == nil || !b.enabled {
		return {}
	}
	ch := ui.a11y_change_list(b.cfg.ctx)
	b.pending = ch
	b.pending_valid = true
	if len(ch.entries) > 0 || ch.focus_changed {
		b.version += 1
		if b.version == 0 {
			b.version = 1
		}
	}
	b.flush_x_off = b.cfg.x_off
	b.flush_y_off = b.cfg.y_off
	return ch
}

// a11y_bridge_moved reports whether the window offset changed
// since the last flush (bounds-only change: backends raise a
// structure/bounds event so AT-SPI/UIA clients re-read).
@(require_results)
a11y_bridge_moved :: proc(b: ^A11y_Bridge) -> bool {
	return b != nil && (b.cfg.x_off != b.flush_x_off || b.cfg.y_off != b.flush_y_off)
}

// a11y_node_abs_bounds converts window-relative device-px
// snapshot bounds to absolute screen bounds with the offset.
@(require_results)
a11y_node_abs_bounds :: proc "contextless" (b: ^A11y_Bridge, e: ui.A11y_Node) -> (x, y, w, h: i64) {
	ox: i64 = 0
	oy: i64 = 0
	if b != nil {
		ox = i64(b.cfg.x_off)
		oy = i64(b.cfg.y_off)
	}
	return ox + i64(e.bounds.x), oy + i64(e.bounds.y), i64(e.bounds.w), i64(e.bounds.h)
}

// a11y_snap_index returns the preorder index of id, or -1.
@(private, require_results)
a11y_snap_index :: proc "contextless" (snap: []ui.A11y_Node, id: ui.A11y_Id) -> int {
	for e, i in snap {
		if e.id == id {
			return i
		}
	}
	return -1
}

// a11y_children collects the direct children of id in order
// into out (the snapshot is preorder, so children follow in
// order; a linear scan is the bridge's one O(n) walk and n
// is the visible tree). Returns the count written.
@(require_results)
a11y_children :: proc "contextless" (snap: []ui.A11y_Node, id: ui.A11y_Id, out: []ui.A11y_Id) -> int {
	n := 0
	for e in snap {
		if e.parent == id && n < len(out) {
			out[n] = e.id
			n += 1
		}
	}
	return n
}

// a11y_child_at returns the k-th direct child of id.
@(require_results)
a11y_child_at :: proc "contextless" (snap: []ui.A11y_Node, id: ui.A11y_Id, k: int) -> (ui.A11y_Id, bool) {
	if k < 0 {
		return 0, false
	}
	seen := 0
	for e in snap {
		if e.parent == id {
			if seen == k {
				return e.id, true
			}
			seen += 1
		}
	}
	return 0, false
}

// a11y_child_index returns the index of id among its
// siblings, or -1 when the parent or id is absent.
@(require_results)
a11y_child_index :: proc "contextless" (snap: []ui.A11y_Node, id: ui.A11y_Id) -> int {
	idx := a11y_snap_index(snap, id)
	if idx < 0 {
		return -1
	}
	parent := snap[idx].parent
	n := 0
	for e in snap {
		if e.parent == parent {
			if e.id == id {
				return n
			}
			n += 1
		}
	}
	return -1
}

// a11y_sibling walks siblings of id by delta (+1 next,
// -1 previous) skipping Hidden entries when skip_hidden.
@(require_results)
a11y_sibling :: proc "contextless" (snap: []ui.A11y_Node, id: ui.A11y_Id, delta: int, skip_hidden: bool) -> (ui.A11y_Id, bool) {
	idx := a11y_child_index(snap, id)
	if idx < 0 {
		return 0, false
	}
	parent := snap[a11y_snap_index(snap, id)].parent
	target := idx + delta
	n := 0
	for e in snap {
		if e.parent != parent {
			continue
		}
		if skip_hidden && .Hidden in e.states {
			continue
		}
		if n == target {
			return e.id, true
		}
		n += 1
	}
	return 0, false
}

// a11y_bridge_event classifies what a backend must raise for
// one change entry (see a11y_classify_change).
A11y_Bridge_EventKind :: enum {
	None,
	Structure_Changed,
	Properties_Changed,
	Focus_Changed,
}

// a11y_classify_change maps one change-list entry to the
// event kind every backend raises: Added/Removed is a
// structure change on the parent, Changed is a property
// change on the entry (focus movement is reported separately
// via A11y_Changes.focus_changed).
@(require_results)
a11y_classify_change :: proc(ch: ui.A11y_Change) -> A11y_Bridge_EventKind {
	switch ch.kind {
	case .Added, .Removed:
		return .Structure_Changed
	case .Changed:
		return .Properties_Changed
	}
	return .None
}

// a11y_focus_events reports the (old, new) focus pair when
// the change list carries a focus movement worth raising.
@(require_results)
a11y_focus_pair :: proc(ch: ui.A11y_Changes) -> (prev, cur: ui.A11y_Id, changed: bool) {
	return ch.prev_focus, ch.focus, ch.focus_changed
}

// a11y_is_enabled_state reports the enabled+sensitive pair a
// backend exposes (AT-SPI Enabled/Sensitive, UIA IsEnabled):
// a node is enabled when not disabled and not hidden.
@(require_results)
a11y_is_enabled_state :: proc "contextless" (e: ui.A11y_Node) -> bool {
	return .Disabled not_in e.states && .Hidden not_in e.states
}
