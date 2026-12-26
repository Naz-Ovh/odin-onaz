// Retained drawing commands with change detection and partial paint,
// built on onaz:gfx/canvas. Each frame records commands, compares them
// with the last painted frame, and paints only the changed rectangles.
package display_list

import "base:builtin"
import "base:runtime"
import "onaz:gfx/canvas"

// Error is the failure vocabulary of display_list.
Error :: enum {
	None,
	Out_Of_Memory,
	Unbalanced,
	Bad_Damage,
	Bad_Input,
	Not_Recording,
}

// Text_Proc draws one recorded text command; font is the opaque value
// stored by the recorder.
Text_Proc :: proc(
	user: rawptr,
	c: ^canvas.Canvas,
	x, baseline: i32,
	str: string,
	color: canvas.Color,
	max_w: i32,
	font: u64,
)

// Custom_Proc paints one custom command inside rect; it must honour
// c.clip and c's transform.
Custom_Proc :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect)

// MAX_DEPTH bounds nested clips and layers recorded in one frame.
@(private="package")
MAX_DEPTH :: 64

// RECORD_MAX bounds one serialized command record.
@(private="package")
RECORD_MAX :: 128

// DEFAULT_DESIGN_SIZE and DEFAULT_STROKE_WIDTH match onaz:ui.App_Icon.
@(private="package")
DEFAULT_DESIGN_SIZE :: 24
@(private="package")
DEFAULT_STROKE_WIDTH :: 1.5

// Kind identifies one serialized command. Stored in the low 6 bits of
// the record's first byte; bit 6 marks a layer-local clip and bit 7
// marks a trailing layer offset.
@(private="package")
Kind :: enum u8 {
	Clear,
	Fill_Rect,
	Fill_RRect,
	Fill_RRect_Corners,
	Stroke_RRect,
	Stroke_RRect_Corners,
	Fill_Circle,
	Stroke_Circle,
	Stroke_Line,
	Stroke_Polyline,
	Fill_Triangle,
	Icon,
	Line_Icon,
	Image,
	Text,
	Custom,
	Shadow,
}

@(private)
KIND_MASK :: u8(0x3f)

@(private)
FLAG_LOCAL_CLIP :: u8(0x40)

@(private)
FLAG_OFFSET :: u8(0x80)

// Layer_Info is one recorded layer's visible rectangle, offset and command span.
@(private="package")
Layer_Info :: struct {
	key:       u64,
	visible:   canvas.Rect,
	offset:    [2]i32,
	cmd_start: u32,
	cmd_end:   u32,
	depth:     u8,
}

@(private)
Stack_Kind :: enum u8 {
	Clip,
	Layer,
	Opacity,
}

@(private)
Stack_Entry :: struct {
	clip:           canvas.Rect,
	local_clip:     canvas.Rect,
	offset:         [2]i32,
	// .Layer: index into layers; .Opacity: first command of the group.
	index:          i32,
	kind:           Stack_Kind,
	has_local_clip: bool,
	input_shifted:  bool,
	opacity:        u8,
}

// Frame is one recorded frame: a flat command byte blob, parallel
// command hashes and offsets, variable data (strings, points, paths),
// and layer metadata.
Frame :: struct {
	width, height: i32,
	commands:      [dynamic]u8,
	offsets:       [dynamic]u32,
	hashes:        [dynamic]u64,
	data:          [dynamic]u8,
	layers:        [dynamic]Layer_Info,
}

// List holds the frame being recorded and the last painted frame.
// init binds an allocator; destroy releases all storage.
List :: struct {
	allocator:    runtime.Allocator,
	initialized:  bool,
	active:       bool,
	has_previous: bool,

	current:  Frame,
	previous: Frame,

	clip:                canvas.Rect,
	stack:               [dynamic]Stack_Entry,
	stack_depth:         int,
	layer_depth:         int,
	offset:              [2]i32,
	local_clip:          canvas.Rect,
	has_local_clip:      bool,
	input_shifted:       bool,
	record_failed:       bool,
	frame_error:         bool,
	paint_failed:        bool,
	painted_uncommitted: bool,

	blits:           [MAX_SCROLL_BLITS]Scroll_Blit,
	blit_count:      int,
	paint_rects_buf: [dynamic]canvas.Rect,
	paint_damage:    canvas.Damage,
	has_blit_plan:   bool,

	scratch_heads:   [dynamic]u32,
	scratch_keys:    [dynamic]u64,
	scratch_rep:     [dynamic]u32,
	scratch_next:    [dynamic]u32,
	scratch_pairs:   [dynamic]u32,
	scratch_pred:    [dynamic]u32,
	scratch_tails:   [dynamic]u32,
	scratch_points:  [dynamic][2]f32,
	scratch_subpaths: [dynamic]canvas.Path_Subpath,
}

@(private)
dyn_make :: proc(arr: ^[dynamic]$E, allocator: runtime.Allocator) -> bool {
	v, err := make([dynamic]E, allocator)
	if err != nil {
		return false
	}
	arr^ = v
	return true
}

@(private)
dyn_free :: proc(arr: ^[dynamic]$E) {
	if cap(arr^) > 0 {
		_ = delete(arr^)
	}
	arr^ = {}
}

// ensure_capacity grows arr geometrically with modest slack; false on OOM.
@(private)
ensure_capacity :: #force_inline proc(arr: ^[dynamic]$E, need: int) -> bool {
	if need <= cap(arr^) {
		return true
	}
	cur := cap(arr^)
	step := max(cur / 16, 256)
	new_cap := max(need, cur + step)
	return reserve(arr, new_cap) == nil
}

@(private)
frame_init :: proc(f: ^Frame, allocator: runtime.Allocator) -> bool {
	f^ = {}
	ok := dyn_make(&f.commands, allocator) &&
		dyn_make(&f.offsets, allocator) &&
		dyn_make(&f.hashes, allocator) &&
		dyn_make(&f.data, allocator) &&
		dyn_make(&f.layers, allocator)
	if ok {
		ok = reserve(&f.commands, 1024) == nil && reserve(&f.data, 1024) == nil
	}
	if !ok {
		frame_destroy(f)
		return false
	}
	return true
}

@(private)
frame_destroy :: proc(f: ^Frame) {
	dyn_free(&f.commands)
	dyn_free(&f.offsets)
	dyn_free(&f.hashes)
	dyn_free(&f.data)
	dyn_free(&f.layers)
	f^ = {}
}

@(private)
frame_clear :: proc(f: ^Frame) {
	builtin.clear(&f.commands)
	builtin.clear(&f.offsets)
	builtin.clear(&f.hashes)
	builtin.clear(&f.data)
	builtin.clear(&f.layers)
}

// init binds allocator and creates the two reusable frame stores.
init :: proc(l: ^List, allocator := context.allocator) {
	if l == nil {
		return
	}
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	l^ = {}
	l.allocator = alloc
	ok := frame_init(&l.current, alloc) && frame_init(&l.previous, alloc)
	if ok {
		ok = dyn_make(&l.stack, alloc) && dyn_make(&l.paint_rects_buf, alloc)
	}
	if ok {
		ok = dyn_make(&l.scratch_heads, alloc) &&
			dyn_make(&l.scratch_keys, alloc) &&
			dyn_make(&l.scratch_rep, alloc) &&
			dyn_make(&l.scratch_next, alloc) &&
			dyn_make(&l.scratch_pairs, alloc) &&
			dyn_make(&l.scratch_pred, alloc) &&
			dyn_make(&l.scratch_tails, alloc) &&
			dyn_make(&l.scratch_points, alloc) &&
			dyn_make(&l.scratch_subpaths, alloc)
	}
	if !ok {
		release_storage(l)
		l^ = {}
		l.allocator = alloc
		return
	}
	l.initialized = true
}

@(private)
release_storage :: proc(l: ^List) {
	frame_destroy(&l.current)
	frame_destroy(&l.previous)
	dyn_free(&l.stack)
	dyn_free(&l.paint_rects_buf)
	dyn_free(&l.scratch_heads)
	dyn_free(&l.scratch_keys)
	dyn_free(&l.scratch_rep)
	dyn_free(&l.scratch_next)
	dyn_free(&l.scratch_pairs)
	dyn_free(&l.scratch_pred)
	dyn_free(&l.scratch_tails)
	dyn_free(&l.scratch_points)
	dyn_free(&l.scratch_subpaths)
}

// destroy releases all storage owned by l.
destroy :: proc(l: ^List) {
	if l == nil {
		return
	}
	release_storage(l)
	l^ = {}
}

// begin starts recording a new frame at width by height; previous
// committed frame stays untouched until commit.
begin :: proc(l: ^List, width, height: i32) {
	if l == nil {
		return
	}
	if !l.initialized {
		alloc := l.allocator
		if alloc.procedure == nil {
			alloc = context.allocator
		}
		init(l, alloc)
		if !l.initialized {
			return
		}
	}
	w := max(width, 0)
	h := max(height, 0)
	l.active = true
	l.record_failed = false
	l.frame_error = false
	l.paint_failed = false
	l.stack_depth = 0
	l.layer_depth = 0
	l.offset = {}
	l.local_clip = {}
	l.has_local_clip = false
	l.input_shifted = false
	l.blit_count = 0
	l.has_blit_plan = false
	l.clip = {0, 0, w, h}
	frame_clear(&l.current)
	l.current.width = w
	l.current.height = h
}

// commit makes the painted current frame the last painted frame.
commit :: proc(l: ^List) {
	if l == nil || !l.active {
		return
	}
	if l.record_failed || l.paint_failed {
		l.active = false
		return
	}
	tmp := l.previous
	l.previous = l.current
	l.current = tmp
	l.has_previous = true
	l.active = false
	l.painted_uncommitted = false
}

// current_clip returns the clip active for the next recorded command.
@(private)
current_clip :: proc(l: ^List) -> canvas.Rect {
	return l.clip
}

// append_layer records one layer's visible bounds and offset.
@(private)
frame_add_layer :: proc(f: ^Frame, info: Layer_Info) -> bool {
	if !ensure_capacity(&f.layers, len(f.layers) + 1) {
		return false
	}
	_, err := append(&f.layers, info)
	return err == nil
}

@(private)
sat_i32 :: proc(v: i64) -> i32 {
	if v > i64(max(i32)) {
		return max(i32)
	}
	if v < i64(min(i32)) {
		return min(i32)
	}
	return i32(v)
}

@(private)
sat_add :: #force_inline proc(a, b: i32) -> i32 {
	return sat_i32(i64(a) + i64(b))
}

@(private)
sat_sub :: #force_inline proc(a, b: i32) -> i32 {
	return sat_i32(i64(a) - i64(b))
}

@(private)
to_local_rect :: #force_inline proc(l: ^List, r: canvas.Rect) -> canvas.Rect {
	if !l.input_shifted {
		return r
	}
	return {sat_sub(r.x, l.offset[0]), sat_sub(r.y, l.offset[1]), r.w, r.h}
}

@(private)
to_local_pt :: #force_inline proc(l: ^List, p: [2]f32) -> [2]f32 {
	if !l.input_shifted {
		return p
	}
	return {p[0] - f32(l.offset[0]), p[1] - f32(l.offset[1])}
}

@(private)
ensure_stack :: proc(l: ^List) -> bool {
	if len(l.stack) >= MAX_DEPTH {
		return true
	}
	if err := resize(&l.stack, MAX_DEPTH); err != nil {
		l.record_failed = true
		return false
	}
	return true
}

// push_clip intersects the active clip with rect in current-layer coords
// (or screen coords inside push_layer_screen).
@(require_results)
push_clip :: proc(l: ^List, rect: canvas.Rect) -> bool {
	if l == nil || !l.active {
		return false
	}
	if l.stack_depth >= MAX_DEPTH {
		l.frame_error = true
		return false
	}
	if !ensure_stack(l) {
		return false
	}
	l.stack[l.stack_depth] = Stack_Entry{
		kind           = .Clip,
		clip           = l.clip,
		offset         = l.offset,
		local_clip     = l.local_clip,
		has_local_clip = l.has_local_clip,
		input_shifted  = l.input_shifted,
		index          = -1,
	}
	l.stack_depth += 1
	if l.layer_depth == 0 {
		l.clip = shift_rect_clip(rect, l.offset, l.clip)
	} else if l.input_shifted {
		if !rect_contains(rect, l.clip) {
			loc := canvas.Rect{sat_sub(rect.x, l.offset[0]), sat_sub(rect.y, l.offset[1]), rect.w, rect.h}
			if l.has_local_clip {
				l.local_clip = canvas.intersect(l.local_clip, loc)
			} else {
				l.local_clip = loc
				l.has_local_clip = true
			}
			l.clip = shift_rect_clip(l.local_clip, l.offset, l.clip)
		}
	} else {
		if l.has_local_clip {
			l.local_clip = canvas.intersect(l.local_clip, rect)
		} else {
			l.local_clip = rect
			l.has_local_clip = true
		}
		l.clip = shift_rect_clip(rect, l.offset, l.clip)
	}
	return true
}

// pop_clip restores the clip saved by the matching push_clip.
@(require_results)
pop_clip :: proc(l: ^List) -> bool {
	if l == nil || !l.active {
		return false
	}
	if l.stack_depth <= 0 || l.stack[l.stack_depth - 1].kind != .Clip {
		l.frame_error = true
		return false
	}
	l.stack_depth -= 1
	saved := l.stack[l.stack_depth]
	l.clip = saved.clip
	l.offset = saved.offset
	l.local_clip = saved.local_clip
	l.has_local_clip = saved.has_local_clip
	l.input_shifted = saved.input_shifted
	return true
}

@(private)
push_layer_impl :: proc(l: ^List, key: u64, rect: canvas.Rect, offset: [2]i32, input_shifted: bool) -> bool {
	if l == nil || !l.active {
		return false
	}
	if l.stack_depth >= MAX_DEPTH {
		l.frame_error = true
		return false
	}
	if !ensure_stack(l) {
		return false
	}
	base_off := [2]i32{} if input_shifted else l.offset
	new_clip := shift_rect_clip(rect, base_off, l.clip)
	new_off := [2]i32{sat_add(l.offset[0], offset[0]), sat_add(l.offset[1], offset[1])}
	new_depth := l.layer_depth + 1
	layer_idx := len(l.current.layers)
	cmd_start := u32(frame_count(&l.current))
	info := Layer_Info{
		key       = key,
		visible   = new_clip,
		offset    = new_off,
		cmd_start = cmd_start,
		cmd_end   = cmd_start,
		depth     = u8(min(new_depth, 255)),
	}
	if !frame_add_layer(&l.current, info) {
		l.record_failed = true
		return false
	}
	l.stack[l.stack_depth] = Stack_Entry{
		kind           = .Layer,
		clip           = l.clip,
		offset         = l.offset,
		local_clip     = l.local_clip,
		has_local_clip = l.has_local_clip,
		input_shifted  = l.input_shifted,
		index          = i32(layer_idx),
	}
	l.stack_depth += 1
	l.layer_depth = new_depth
	l.clip = new_clip
	l.offset = new_off
	l.local_clip = {}
	l.has_local_clip = false
	l.input_shifted = input_shifted
	return true
}

// push_layer opens a scroll layer: rect is in current-layer coordinates.
@(require_results)
push_layer :: proc(l: ^List, key: u64, rect: canvas.Rect, offset: [2]i32) -> bool {
	return push_layer_impl(l, key, rect, offset, false)
}

// push_layer_screen opens a scroll layer whose incoming command and clip
// coordinates are already shifted by offset and are converted to layer-local.
@(require_results)
push_layer_screen :: proc(l: ^List, key: u64, rect: canvas.Rect, offset: [2]i32) -> bool {
	return push_layer_impl(l, key, rect, offset, true)
}

// pop_layer restores the clip and offset saved by push_layer.
@(require_results)
pop_layer :: proc(l: ^List) -> bool {
	if l == nil || !l.active {
		return false
	}
	if l.stack_depth <= 0 || l.stack[l.stack_depth - 1].kind != .Layer {
		l.frame_error = true
		return false
	}
	l.stack_depth -= 1
	l.layer_depth -= 1
	saved := l.stack[l.stack_depth]
	if saved.index >= 0 && int(saved.index) < len(l.current.layers) {
		l.current.layers[saved.index].cmd_end = u32(frame_count(&l.current))
	}
	l.clip = saved.clip
	l.offset = saved.offset
	l.local_clip = saved.local_clip
	l.has_local_clip = saved.has_local_clip
	l.input_shifted = saved.input_shifted
	return true
}

// Scratch helpers reused by changed/paint.
@(private)
scratch_reset_u32 :: proc(arr: ^[dynamic]u32, count: int, zero: bool) -> bool {
	if !ensure_capacity(arr, count) {
		return false
	}
	builtin.clear(arr)
	if count == 0 {
		return true
	}
	err := resize(arr, count) if zero else non_zero_resize(arr, count)
	return err == nil
}

@(private)
scratch_reset_u64_nonzero :: proc(arr: ^[dynamic]u64, count: int) -> bool {
	if !ensure_capacity(arr, count) {
		return false
	}
	builtin.clear(arr)
	if count == 0 {
		return true
	}
	return non_zero_resize(arr, count) == nil
}

@(private)
scratch_reset_points :: proc(l: ^List, count: int) -> bool {
	if !ensure_capacity(&l.scratch_points, count) {
		return false
	}
	builtin.clear(&l.scratch_points)
	if count == 0 {
		return true
	}
	return non_zero_resize(&l.scratch_points, count) == nil
}

@(private)
scratch_reset_subpaths :: proc(l: ^List, count: int) -> bool {
	if !ensure_capacity(&l.scratch_subpaths, count) {
		return false
	}
	builtin.clear(&l.scratch_subpaths)
	if count == 0 {
		return true
	}
	return non_zero_resize(&l.scratch_subpaths, count) == nil
}
