// Caller-owned context, storage binding and text interface for onaz:ui.
// See docs/onaz/ui-core.md sections 2-3. No OS code, no allocation
// beyond caller storage and caller-reset temp scratch.
package ui

import "base:runtime"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

// Error is the shared-nil result union of every fallible proc here.
Error :: union #shared_nil {
	Ui_Error,
	runtime.Allocator_Error,
}

// Ui_Error is the complete failure vocabulary of the core.
Ui_Error :: enum {
	None,
	Bad_Handle,
	Bad_Config,
	Bad_Theme,
	Bad_Id,
	Frame_Order,
	Out_Of_Nodes,
	Out_Of_Strings,
	Bad_Scale,
	Bad_Input,
	Text_Failed,
}

// Kind identifies what a retained node is.
Kind :: enum {
	Root,
	Column,
	Row,
	Scroll_Area,
	Label,
	Button,
	Checkbox,
	Progress,
	Text_Field,
	Toggle,
	Radio,
	Slider,
	Separator,
	Spacer,
	Button_Group,
	Container,
	Card,
	Group_Box,
	Grid,
	Tabs,
	Split_Pane,
	Icon_Button,
	Image,
	Center,
	Stack,
	List,
	Table,
	Spinner,
	File_Picker,
	Text_Area,
	Canvas_View,
	Menu_Bar,
	Chip,
	Segmented,
	Select_Button,
	Nav_Row,
	Toggle_Switch,
	Settings_Card,
	Settings_Row,
	Stepper,
	Search_Field,
	Number_Input,
	Combo_Box,
	Tree_View,
	Collapsing_Header,
}

// Align is cross-axis placement inside a row/column.
Align :: enum {
	Stretch,
	Start,
	Center,
	End,
}

// Button_Kind selects the built-in button paint.
Button_Kind :: enum {
	Default,
	Primary,
	Danger,
	Ghost,
}

// Button_Rounding selects a button's corner radii: Default uses
// theme.radius, Full is a pill (radius = height/2), Custom uses
// the per-corner radii on the opts. The zero value is Default, so
// existing callers keep the shipped look.
Button_Rounding :: enum {
	Default,
	Full,
	Custom,
}

// Text_Style is a device-pixel text request; the core scales the
// theme font size before calling the host text interface.
// weight is the CSS-style 100-900 request: 0 means derive from
// bold (400 regular / 700 bold), which keeps every pre-weight
// host call byte-identical. A host that only reads bold treats
// weight >= 600 as bold (the core sets bold alongside weight
// whenever a style override carries one).
Text_Style :: struct {
	size_px: i32,
	bold:    bool,
	italic:  bool,
	weight:  i16,
}

// Para_Opts controls paragraph layout requests (U5). Widths are
// device pixels; max_w <= 0 means unlimited (one line per hard
// break), max_lines <= 0 means unlimited. align .Stretch acts as
// .Start. ellipsis reserves room for a trailing "…" on a line cut
// short by max_lines (the line is trimmed to fit it).
Para_Opts :: struct {
	max_w:     i32,
	max_lines: i32,
	align:     Align,
	ellipsis:  bool,
}

// Para_Line is one laid-out visual line: byte offsets [start, end)
// of visible content (trailing soft-break spaces and the hard-break
// newline excluded), content width in device px excluding any ellipsis
// glyph, and x, the alignment offset inside max_w. ellipsized marks
// a last line cut by max_lines; draw "…" right after its content.
Para_Line :: struct {
	start, end: int,
	width:      i32,
	x:          i32,
	ellipsized: bool,
}

// MAX_PARA_LINES bounds the core's stack line buffers: layouts
// longer than this fall back to streaming measure-based wrapping
// for caret/hit mapping (still correct, but without backend bidi).
MAX_PARA_LINES :: 256

// Text_Iface is supplied by the host. All procs take the host ctx.
// layout/caret/offset_for_point/selection_rects are the optional
// paragraph-level procs (nil = core measure-based fallback, which
// keeps the one-line path intact): layout fills out with at most
// len(out) lines and returns the total line count (nil out just
// counts); caret maps a byte offset to (x, y, height, line) with
// downstream/upstream affinity at soft breaks; offset_for_point
// maps a point relative to the paragraph origin (0,0) back to the
// nearest byte offset; selection_rects writes one rect per covered
// line segment. Coordinates are relative to the paragraph origin.
// step_cluster is optional (nil = core UTF-8 rune stepping fallback):
// it moves one grapheme cluster from byte offset off in dir (+1/-1)
// and returns the new offset clamped to [0, len(text)].
Text_Iface :: struct {
	ctx:          rawptr,
	measure:      proc(ctx: rawptr, text: string, style: Text_Style) -> (w, h: i32, err: Error),
	draw:         proc(ctx: rawptr, c: ^canvas.Canvas, x, baseline: i32, text: string, style: Text_Style, color: canvas.Color, max_w: i32) -> (w: i32, err: Error),
	metrics:      proc(ctx: rawptr, style: Text_Style) -> (ascent, descent, line_h: i32),
	step_cluster: proc(ctx: rawptr, text: string, off: i32, dir: i32) -> i32,
	layout:           proc(ctx: rawptr, text: string, style: Text_Style, opts: Para_Opts, out: []Para_Line) -> (count: int, err: Error),
	caret:            proc(ctx: rawptr, text: string, style: Text_Style, opts: Para_Opts, off: i32, downstream: bool) -> (x, y, h, line: i32, err: Error),
	offset_for_point: proc(ctx: rawptr, text: string, style: Text_Style, opts: Para_Opts, x, y: i32) -> (off: i32, err: Error),
	selection_rects:  proc(ctx: rawptr, text: string, style: Text_Style, opts: Para_Opts, lo, hi: i32, out: []canvas.Rect) -> (count: int, err: Error),
}

// Clipboard_Iface is the optional host clipboard supplied via
// Config (zero value = no clipboard; copy/cut/paste then no-op).
// get copies at most len(buf) bytes into the caller buffer and
// returns the count; set stores the text. The core passes stack
// scratch buffers, so clipboard use allocates nothing.
Clipboard_Iface :: struct {
	ctx: rawptr,
	get: proc(ctx: rawptr, buf: []u8) -> (n: int, ok: bool),
	set: proc(ctx: rawptr, text: string) -> bool,
}

// Overlay_Record_Fn records host-side overlays into list after base UI nodes.
Overlay_Record_Fn :: proc(user: rawptr, list: ^dl.List, width, height: i32)

// Config binds caller storage. nodes/strings/damage are never grown
// or freed by the core; theme must outlive the context.
Config :: struct {
	nodes:        []Node,
	strings_a:    []u8,
	strings_b:    []u8,
	damage:       []canvas.Rect,
	display_list: ^dl.List,
	theme:        ^theme.Theme,
	text:         Text_Iface,
	clipboard: Clipboard_Iface,
	// Caller shortcut registry storage (see shortcuts.odin).
	// nil/empty disables shortcuts; borrowed, never grown.
	shortcuts: []Shortcut,
	// Caller undo snapshot storage (see text_undo.odin).
	// nil/empty disables undo; bounded ring, never grown.
	undo_snaps: []Undo_Snap,
	// Caller text measurement cache storage (perf_cache.odin):
	// nil/empty disables the PF2 measure/para caches (the
	// pre-PF2 behaviour); never grown or freed by the core.
	measure_cache: []Measure_Cache_Entry,
	para_cache:    []Para_Cache_Entry,
	// Double-click thresholds, in host milliseconds and device
	// pixels: a value <= 0 uses DEFAULT_DOUBLE_CLICK_MS /
	// DEFAULT_DOUBLE_CLICK_DIST (400 ms / 4 px).
	double_click_ms:   i32,
	double_click_dist: i32,
	// Animation side pool (animation.odin): caller storage for
	// per-node transition state, keyed by node-id hash plus slot
	// plus generation. nil/empty disables animation (settled
	// paint, instant scroll - the pre-U12 behaviour).
	// reduced_motion makes every transition instant even with
	// a pool. Hosts tick the clock with context_tick.
	anims:          []Anim_Entry,
	reduced_motion: bool,
	// Accessibility snapshot storage (a11y.odin): caller-owned
	// pools, like anims. a11y_enabled opts in (default off: zero
	// cost, no work per frame). When enabled, a11y_nodes and
	// a11y_prev must be non-empty (current + previous snapshot
	// for the per-frame change list); a11y_changes holds the
	// latest diff (may be empty: overflow is reported) and
	// a11y_overrides the per-widget name/description/required
	// side table (may be empty: overrides are then ignored).
	// Borrowed, never grown or freed by the core.
	a11y_enabled:   bool,
	a11y_nodes:     []A11y_Node,
	a11y_prev:      []A11y_Node,
	a11y_changes:   []A11y_Change,
	a11y_overrides: []A11y_Override,
	// Tree-view callback side pool (tree_view.odin): caller
	// storage keyed by node index plus generation, like the
	// a11y override table. nil/empty disables the row
	// callback (rows paint blank); never grown or freed.
	tree_cbs: []Tree_Entry,
}

MAX_DEPTH :: 128

// OPEN_SITES bounds the depths whose container location is kept; a
// deeper container left open reports none.
OPEN_SITES :: 32
FAILED_RECTS_MAX :: 16

// Context is one window surface's retained UI state. The zero value
// is invalid; every proc returns Bad_Config until context_init.
Context :: struct {
	initialized: bool,
	nodes:       []Node,
	strings_a:   []u8,
	strings_b:   []u8,
	half_a:      bool, // true when strings_a is the committed half
	commit_high: int,  // live bytes used in the committed half
	stage_high:  int,  // bytes packed in the staging half this build
	theme:       ^theme.Theme,
	theme_gen:   u32,
	text:        Text_Iface,
	clipboard:   Clipboard_Iface,
	damage:      canvas.Damage,
	dmg_store:   []canvas.Rect,
	dmg_w:       i32,
	dmg_h:       i32,
	dl:          ^dl.List,
	dl_force_full: bool,
	dl_paint_ok:   bool,
	ui_dirty:      bool,
	overlay_record: Overlay_Record_Fn,
	overlay_user:   rawptr,
	canvas_view_ver:   u64,
	canvas_view_dirty: bool,
	// Text measurement cache bindings (perf_cache.odin):
	// caller storage from Config (nil disables caching).
	mcache: []Measure_Cache_Entry,
	pcache: []Para_Cache_Entry,
	free_head:   i32, // slab free list via Node.free_next, -1 = empty
	in_frame:    bool,
	latched:     Error,
	latched_loc: runtime.Source_Code_Location, // zero when latched has no call site
	frame_stamp: u32,
	stack:       [MAX_DEPTH]i32,
	stack_len:   int,
	stack_loc:   [OPEN_SITES]runtime.Source_Code_Location, // where each open container was made
	surface:     canvas.Canvas,
	scale:       i32,
	focus_idx:     i32,
	focus_gen:     u32,
	focus_visible: bool, // true for keyboard/a11y focus; pointer focus hides non-text outlines
	capture_idx: i32,
	capture_gen: u32,
	hover_idx:   i32,
	hover_gen:   u32,
	ptr_x:       i32,
	ptr_y:       i32,
	ptr_valid:   bool,
	cap_thumb:    bool,
	drag_y:      i32,
	drag_scroll: i32,
	drag_thumb_off: i32, // thumb-top offset in lane at thumb grab
	drag_col:       i32, // table divider drag column, -1 = none
	drag_col_x:     i32, // table divider grab x (device px)
	drag_col_w:     i32, // table divider grab width (device px)
	// Pointer-button / click-count tracking (dispatch-owned).
	// Hosts pass time_ms on Pointer_Down/Up; the core never
	// reads an OS clock. capture_* describe the press that
	// holds capture; last_click_* is the previous press the
	// double-click comparison runs against.
	capture_button:    i32,
	capture_clicks:    i32,
	last_click_ms:     u64,
	last_click_x:      i32,
	last_click_y:      i32,
	last_click_button: i32,
	last_click_count:  i32,
	last_click_idx:    i32,
	last_click_gen:    u32,
	last_click_valid:  bool,
	double_click_ms:   i32, // resolved at init (Config, else default)
	double_click_dist: i32,
	// Modal focus-trap stack (focus.odin): push_modal/pop_modal.
	modal_frames:  [MODAL_MAX]Modal_Frame,
	modal_depth_n: int,
	// Shortcut registry (shortcuts.odin): caller-registered
	// chords matched before focused-widget key handling.
	shortcuts: []Shortcut,
	shortcut_n: int,
	pending_shortcut: string,
	pending_shortcut_set: bool,
	// Undo storage (text_undo.odin): caller snapshot ring.
	undo_snaps: []Undo_Snap,
	undo_n: int,
	undo_base: int,
	// Horizontal scrollbar thumb drag (scroll_h.odin).
	h_drag: bool,
	press_mods: Modifiers, // mods of the press holding capture
	drag_x: i32,
	drag_scroll_x: i32,
	drag_thumb_off_x: i32,
	needs_ack:   bool,
	// Paint-phase state (paint_frame-owned): the damage rect
	// currently painting, and whether paint is running. Canvas
	// draw callbacks request redraws through a queue flushed at
	// the next frame_begin, so damage never grows mid-paint.
	paint_rect: canvas.Rect,
	painting:   bool,
	canvas_dmg: [8]canvas.Rect,
	canvas_dmg_n: int,
	failed:      [FAILED_RECTS_MAX]canvas.Rect,
	failed_n:    int,
	failed_over: bool,
	// Animation state (animation.odin): caller side-pool
	// binding plus the injected host clock. The clock is
	// unset until the first context_tick, which keeps
	// single-frame snapshot renders settled.
	anims:                  []Anim_Entry,
	reduced_motion:         bool,
	anim_clock_set:         bool,
	anim_now_ns:            u64,
	anim_frame_interval_ns: u64,
	wheel_rem_x:            i64,
	wheel_rem_y:            i64,
	wheel_last_ns:          u64,
	wheel_last_node:        i32,
	// Accessibility snapshot state (a11y.odin): bindings plus
	// the live counts. All zero/inert while a11y_enabled is
	// false, which is the default for every existing host.
	a11y_enabled:    bool,
	a11y_nodes:      []A11y_Node,
	a11y_prev:       []A11y_Node,
	a11y_changes:    []A11y_Change,
	a11y_overrides:  []A11y_Override,
	a11y_n:          int,
	a11y_prev_n:     int,
	a11y_change_n:   int,
	a11y_overflow:   bool,
	a11y_focused:    A11y_Id,
	a11y_prev_focus: A11y_Id,
	// IME composition state (ime.odin, U4): one composition
	// at a time, owned by the focused text node. The
	// committed buffer is untouched until commit; lo/hi is
	// the committed range the preedit replaces on commit.
	ime_active: bool,
	ime_idx:    i32,
	ime_gen:    u32,
	ime_buf:    [IME_CAP]u8,
	ime_len:    int,
	ime_cb:     i32, // byte offsets into ime_buf text
	ime_ce:     i32,
	ime_lo:     i32,
	ime_hi:     i32,
	// Tree-view callback side pool binding (Config.tree_cbs).
	tree_cbs: []Tree_Entry,
	// Scroll-blit previous-frame pixels and buffer-age stale rects.
	prev_pixels:      []u32,
	prev_width:       i32,
	prev_height:      i32,
	prev_stride:      i32,
	has_prev_surface: bool,
	stale_rects:      [32]canvas.Rect,
	stale_count:      int,
	stale_overflow:   bool,
}

// committed_half returns the half dispatch and committed slices read.
committed_half :: proc(ctx: ^Context) -> []u8 {
	return ctx.strings_a if ctx.half_a else ctx.strings_b
}

// staging_half returns the half the current build packs into.
staging_half :: proc(ctx: ^Context) -> []u8 {
	return ctx.strings_b if ctx.half_a else ctx.strings_a
}

// slice_string views bytes of a half as a string without copying.
slice_string :: proc(half: []u8, start: int, len_: int) -> string {
	if start < 0 || len_ <= 0 || start + len_ > len(half) {
		return ""
	}
	return string(half[start:start + len_])
}

// latch records the first error of a frame and returns it.
latch :: proc(ctx: ^Context, err: Error) -> Error {
	if ctx.latched == nil {
		ctx.latched = err
		ctx.latched_loc = {}
	}
	return ctx.latched
}

// scale_px converts logical pixels to device pixels at the frame
// scale (permille, 1000 = 1x), rounding halves up, minimum 1.
scale_px :: proc(ctx: ^Context, logical: i32) -> i32 {
	if logical <= 0 {
		return 0
	}
	v := (i64(logical) * i64(ctx.scale) + 500) / 1000
	if v < 1 {
		return 1
	}
	if v > i64(max(i32)) {
		return max(i32)
	}
	return i32(v)
}

// scale_of returns the frame scale (permille, 1000 = 1x) for
// hosts that paint beside the core (onaz:ui/overlay panels):
// 0 for a nil context, else the last frame_begin scale.
scale_of :: proc(ctx: ^Context) -> i32 {
	if ctx == nil {
		return 0
	}
	return ctx.scale
}

// scale_at converts logical pixels to device pixels at an
// explicit permille scale (0 = 1x), like scale_px but for
// painters that hold no Context (overlay panels).
scale_at :: proc(scale: i32, logical: i32) -> i32 {
	if logical <= 0 {
		return 0
	}
	sc := scale
	if sc <= 0 {
		sc = 1000
	}
	v := (i64(logical) * i64(sc) + 500) / 1000
	if v < 1 {
		return 1
	}
	if v > i64(max(i32)) {
		return max(i32)
	}
	return i32(v)
}

// add_damage clips and accumulates one rect in committed damage.
add_damage :: proc(ctx: ^Context, r: canvas.Rect) {
	if !dmg_ready(ctx) {
		return
	}
	derr := canvas.damage_add(&ctx.damage, r)
	if derr != .None {
		latch(ctx, Ui_Error.Bad_Input)
	}
}

dmg_ready :: proc(ctx: ^Context) -> bool {
	return ctx.dmg_w > 0 && ctx.dmg_h > 0
}

// context_set_overlay_recorder registers a callback recorded after base UI nodes.
context_set_overlay_recorder :: proc(ctx: ^Context, fn: Overlay_Record_Fn, user: rawptr) {
	if ctx == nil || !ctx.initialized {
		return
	}
	ctx.overlay_record = fn
	ctx.overlay_user = user
}

// context_set_prev_surface binds the last-presented canvas for scroll blits.
context_set_prev_surface :: proc(ctx: ^Context, prev: canvas.Canvas, valid: bool) {
	if ctx == nil || !ctx.initialized {
		return
	}
	if valid {
		ctx.prev_pixels = prev.pixels
		ctx.prev_width = prev.width
		ctx.prev_height = prev.height
		ctx.prev_stride = prev.stride
		ctx.has_prev_surface = true
	} else {
		ctx.prev_pixels = nil
		ctx.prev_width = 0
		ctx.prev_height = 0
		ctx.prev_stride = 0
		ctx.has_prev_surface = false
	}
}

// context_add_stale_rect records one buffer-age stale rect and unions it into damage.
@(require_results)
context_add_stale_rect :: proc(ctx: ^Context, r: canvas.Rect) -> Error {
	if ctx == nil || !ctx.initialized {
		return Ui_Error.Bad_Config
	}
	if ctx.stale_count < len(ctx.stale_rects) {
		ctx.stale_rects[ctx.stale_count] = r
		ctx.stale_count += 1
	} else {
		ctx.stale_overflow = true
	}
	if err := canvas.damage_add(&ctx.damage, r); err != .None {
		ctx.stale_overflow = true
		return Ui_Error.Bad_Input
	}
	return nil
}

// context_damage_all marks the whole surface dirty. A host that
// switches to a fresh/cleared backing buffer must call this (or
// present into a buffer that still holds the previous frame):
// incremental paint only repaints damage rects.
@(require_results)
context_damage_all :: proc(ctx: ^Context) -> Error {
	if ctx == nil || !ctx.initialized {
		return Ui_Error.Bad_Config
	}
	if !dmg_ready(ctx) {
		return Ui_Error.Bad_Input
	}
	ctx.dl_force_full = true
	ctx.ui_dirty = true
	add_damage(ctx, {0, 0, ctx.dmg_w, ctx.dmg_h})
	if ctx.latched != nil {
		e := ctx.latched
		ctx.latched = nil
		return e
	}
	return nil
}

// context_damage_rects returns the live painted damage rects
// (clipped, pairwise disjoint) awaiting ack, or nil when the
// context is uninitialised. The slice is valid until the next
// context_present_ack, dispatch or frame_begin; hosts use it to
// present only the repainted regions.
context_damage_rects :: proc(ctx: ^Context) -> []canvas.Rect {
	if ctx == nil || !ctx.initialized {
		return nil
	}
	return canvas.damage_rects(&ctx.damage)
}

// context_theme_changed damages the whole surface after the host
// mutated its Theme (light/dark/accent) and repaints with new tokens.
@(require_results)
context_theme_changed :: proc(ctx: ^Context) -> Error {
	if ctx == nil || !ctx.initialized {
		return Ui_Error.Bad_Config
	}
	ctx.theme_gen += 1
	if ctx.theme_gen == 0 {
		ctx.theme_gen = 1
	}
	return context_damage_all(ctx)
}

// context_init binds caller storage after validating it. On error
// the context is left uninitialised and nothing was allocated.
@(require_results)
context_init :: proc(ctx: ^Context, cfg: Config) -> Error {
	if ctx == nil {
		return Ui_Error.Bad_Config
	}
	ctx^ = {}
	if len(cfg.nodes) < 1 || len(cfg.strings_a) == 0 ||
	   len(cfg.strings_a) != len(cfg.strings_b) || len(cfg.damage) == 0 ||
	   cfg.display_list == nil ||
	   cfg.theme == nil || !theme.valid(cfg.theme) ||
	   cfg.text.measure == nil || cfg.text.draw == nil || cfg.text.metrics == nil {
		return Ui_Error.Bad_Config
	}
	if cfg.a11y_enabled && (len(cfg.a11y_nodes) == 0 || len(cfg.a11y_prev) == 0) {
		return Ui_Error.Bad_Config
	}
	ctx.nodes = cfg.nodes
	ctx.strings_a = cfg.strings_a
	ctx.strings_b = cfg.strings_b
	ctx.half_a = true
	ctx.theme = cfg.theme
	ctx.text = cfg.text
	ctx.clipboard = cfg.clipboard
	ctx.shortcuts = cfg.shortcuts
	ctx.undo_snaps = cfg.undo_snaps
	ctx.mcache = cfg.measure_cache
	ctx.pcache = cfg.para_cache
	ctx.dmg_store = cfg.damage
	ctx.dl = cfg.display_list
	ctx.dl_force_full = true
	ctx.ui_dirty = true
	ctx.focus_idx = -1
	ctx.capture_idx = -1
	ctx.hover_idx = -1
	ctx.drag_col = -1
	ctx.last_click_idx = -1
	ctx.wheel_last_node = -1
	ctx.double_click_ms = cfg.double_click_ms if cfg.double_click_ms > 0 else DEFAULT_DOUBLE_CLICK_MS
	ctx.double_click_dist = cfg.double_click_dist if cfg.double_click_dist > 0 else DEFAULT_DOUBLE_CLICK_DIST
	ctx.anims = cfg.anims
	ctx.reduced_motion = cfg.reduced_motion
	for &e in ctx.anims {
		e = {}
	}
	ctx.a11y_enabled = cfg.a11y_enabled
	ctx.tree_cbs = cfg.tree_cbs
	for &e in ctx.tree_cbs {
		e = {}
	}
	ctx.a11y_nodes = cfg.a11y_nodes
	ctx.a11y_prev = cfg.a11y_prev
	ctx.a11y_changes = cfg.a11y_changes
	ctx.a11y_overrides = cfg.a11y_overrides
	for &e in ctx.a11y_nodes {
		e = {}
	}
	for &e in ctx.a11y_prev {
		e = {}
	}
	for &e in ctx.a11y_overrides {
		e = {}
	}
	init_slab(ctx)
	ctx.initialized = true
	return nil
}

// context_reset clears the tree and all interaction state, rewinds
// both string halves, and invalidates every outstanding handle.
// Storage bindings (slices, theme, text) are kept.
context_reset :: proc(ctx: ^Context) {
	if ctx == nil || !ctx.initialized {
		return
	}
	nodes := ctx.nodes
	a, b := ctx.strings_a, ctx.strings_b
	th, tx := ctx.theme, ctx.text
	cb := ctx.clipboard
	scuts := ctx.shortcuts
	usnaps := ctx.undo_snaps
	mc := ctx.mcache
	pc := ctx.pcache
	dmg_store := ctx.dmg_store
	dl_ptr := ctx.dl
	ov_rec, ov_user := ctx.overlay_record, ctx.overlay_user
	dc_ms, dc_dist := ctx.double_click_ms, ctx.double_click_dist
	anims := ctx.anims
	anim_reduced := ctx.reduced_motion
	a11y_on := ctx.a11y_enabled
	a11y_nodes_pool := ctx.a11y_nodes
	a11y_prev_pool := ctx.a11y_prev
	a11y_changes_pool := ctx.a11y_changes
	a11y_overrides_pool := ctx.a11y_overrides
	ctx^ = {}
	ctx.nodes, ctx.strings_a, ctx.strings_b = nodes, a, b
	ctx.theme, ctx.text = th, tx
	ctx.clipboard = cb
	ctx.shortcuts = scuts
	ctx.undo_snaps = usnaps
	ctx.mcache = mc
	ctx.pcache = pc
	ctx.dmg_store = dmg_store
	ctx.dl = dl_ptr
	ctx.overlay_record, ctx.overlay_user = ov_rec, ov_user
	ctx.dl_force_full = true
	ctx.ui_dirty = true
	ctx.double_click_ms, ctx.double_click_dist = dc_ms, dc_dist
	ctx.anims = anims
	ctx.reduced_motion = anim_reduced
	for &e in ctx.anims {
		e = {}
	}
	ctx.a11y_enabled = a11y_on
	ctx.a11y_nodes = a11y_nodes_pool
	ctx.a11y_prev = a11y_prev_pool
	ctx.a11y_changes = a11y_changes_pool
	ctx.a11y_overrides = a11y_overrides_pool
	for &e in ctx.a11y_nodes {
		e = {}
	}
	for &e in ctx.a11y_prev {
		e = {}
	}
	for &e in ctx.a11y_overrides {
		e = {}
	}
	ctx.half_a = true
	ctx.focus_idx, ctx.capture_idx, ctx.hover_idx = -1, -1, -1
	ctx.drag_col = -1
	ctx.last_click_idx = -1
	ctx.wheel_last_node = -1
	init_slab(ctx)
}

// context_needs_ack reports whether a painted frame awaits ack.
context_needs_ack :: proc(ctx: ^Context) -> bool {
	return ctx != nil && ctx.initialized && ctx.needs_ack
}

// context_present_ack settles a painted frame. presented=true clears
// the painted snapshot except paint-failed rects; false retains ALL
// unpresented damage. Must be called before the next dispatch or
// frame_begin after a painted frame_end (see ui-core.md section 9).
@(require_results)
context_present_ack :: proc(ctx: ^Context, presented: bool) -> Error {
	if ctx == nil || !ctx.initialized {
		return Ui_Error.Bad_Config
	}
	if !ctx.needs_ack {
		return Ui_Error.Frame_Order
	}
	ctx.needs_ack = false
	if !presented {
		ctx.dl_force_full = true
		ctx.dl_paint_ok = false
		ctx.failed_n = 0
		ctx.failed_over = false
		return nil
	}
	// No dispatch/build ran since paint (ack gate), so the current
	// damage set is exactly the painted snapshot.
	if ctx.dl != nil {
		if ctx.dl_paint_ok {
			dl.commit(ctx.dl)
		} else {
			ctx.dl_force_full = true
		}
	}
	dl_ok := ctx.dl_paint_ok
	ctx.dl_paint_ok = false
	failed_n, failed_over := ctx.failed_n, ctx.failed_over
	reset_err := canvas.damage_reset(&ctx.damage)
	if reset_err != .None {
		return Ui_Error.Bad_Input
	}
	if !dl_ok || failed_over {
		ctx.dl_force_full = true
		add_damage(ctx, {0, 0, ctx.dmg_w, ctx.dmg_h})
	} else {
		for i in 0..<failed_n {
			add_damage(ctx, ctx.failed[i])
		}
	}
	ctx.failed_n = 0
	ctx.failed_over = false
	if ctx.latched != nil {
		e := ctx.latched
		ctx.latched = nil
		return e
	}
	return nil
}
