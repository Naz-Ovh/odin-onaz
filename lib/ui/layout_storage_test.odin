#+build !js

// Layout storage tests: arrangement allocates nothing (counting
// allocator over heap and temp) and extreme i32 dimensions, gaps
// and grows saturate instead of wrapping. Fake host = rig_fake in
// ui_test.odin; hand-built staged nodes for the extreme cases.
package ui

import "base:runtime"
import "core:mem"
import "core:testing"
import "onaz:gfx/canvas"

// Counting_Alloc forwards to a captured base allocator and counts
// every allocation request made through it.
Counting_Alloc :: struct {
	calls: ^int,
	base:  mem.Allocator,
}

ls_counting_alloc :: proc(ad: rawptr, mode: mem.Allocator_Mode, size: int, alignment: int, old_memory: rawptr, old_size: int, location: runtime.Source_Code_Location = #caller_location) -> ([]byte, mem.Allocator_Error) {
	ca := cast(^Counting_Alloc)ad
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		ca.calls^ += 1
	}
	return ca.base.procedure(ca.base.data, mode, size, alignment, old_memory, old_size, location)
}

Counting_Guard :: struct {
	calls:      int,
	heap_ca:    Counting_Alloc,
	temp_ca:    Counting_Alloc,
	saved_heap: mem.Allocator,
	saved_temp: mem.Allocator,
}

ls_guard_install :: proc(g: ^Counting_Guard) {
	g.saved_heap = context.allocator
	g.saved_temp = context.temp_allocator
	g.heap_ca = {&g.calls, g.saved_heap}
	g.temp_ca = {&g.calls, g.saved_temp}
	context.allocator = {ls_counting_alloc, &g.heap_ca}
	context.temp_allocator = {ls_counting_alloc, &g.temp_ca}
}

ls_guard_done :: proc(g: ^Counting_Guard) -> int {
	context.allocator = g.saved_heap
	context.temp_allocator = g.saved_temp
	return g.calls
}

ls_find_staged :: proc(ctx: ^Context, id: string) -> i32 {
	for i in 0..<len(ctx.nodes) {
		if ctx.nodes[i].used && ctx.nodes[i].s_id == id {
			return i32(i)
		}
	}
	return -1
}

@(test)
test_layout_storage_no_alloc :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	row(&r.ctx, {id = "bar", gap = 8, pad = 8})
	label(&r.ctx, "aaaa", {id = "name"})
	column(&r.ctx, {id = "col", gap = 4, pad = 0})
	label(&r.ctx, "aa", {id = "c1"})
	label(&r.ctx, "bb", {id = "c2"})
	end(&r.ctx)
	_ = button(&r.ctx, "B", {id = "go", grow = 1})
	label(&r.ctx, "hidden", {id = "hid", hidden = true})
	end(&r.ctx)
	g: Counting_Guard
	ls_guard_install(&g)
	lerr := layout(&r.ctx)
	calls := ls_guard_done(&g)
	testing.expect(t, lerr == nil, "layout succeeds")
	testing.expect(t, calls == 0, "layout/arrange made no heap or temp allocations")
	go_i := ls_find_staged(&r.ctx, "go")
	testing.expect(t, go_i >= 0 && r.ctx.nodes[go_i].s_rect == canvas.Rect{92, 8, 100, 50}, "staged grow rect exact")
	cm, ferr := frame_end(&r.ctx)
	testing.expect(t, cm && ferr == nil, "frame commits")
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	name := &r.ctx.nodes[find_id(&r.ctx, "name")]
	col := &r.ctx.nodes[find_id(&r.ctx, "col")]
	c1 := &r.ctx.nodes[find_id(&r.ctx, "c1")]
	c2 := &r.ctx.nodes[find_id(&r.ctx, "c2")]
	go_btn := &r.ctx.nodes[find_id(&r.ctx, "go")]
	hid := &r.ctx.nodes[find_id(&r.ctx, "hid")]
	testing.expect(t, name.c_rect == canvas.Rect{8, 8, 40, 50}, "label rect preserved")
	testing.expect(t, col.c_rect == canvas.Rect{56, 8, 28, 50}, "nested column rect preserved")
	testing.expect(t, c1.c_rect == canvas.Rect{56, 8, 28, 23}, "nested child 1 exact (scratch not clobbered)")
	testing.expect(t, c2.c_rect == canvas.Rect{56, 35, 28, 23}, "nested child 2 exact")
	testing.expect(t, go_btn.c_rect == canvas.Rect{92, 8, 100, 50}, "grow sibling after nested column exact")
	testing.expect(t, hid.c_rect == canvas.Rect{}, "hidden child reserves no space and has empty rect")
}

ls_hand :: proc(ctx: ^Context, idx: i32, kind: Kind, first: i32, next: i32) {
	n := &ctx.nodes[idx]
	n.used = true
	n.kind = kind
	n.s_first = first
	n.s_next = next
	n.s_visible = true
	n.s_parent = -1
}

ls_big_measure :: proc(ctx: rawptr, text: string, style: Text_Style) -> (i32, i32, Error) {
	_ = ctx
	_ = text
	_ = style
	return max(i32), max(i32), nil
}

ls_big_metrics :: proc(ctx: rawptr, style: Text_Style) -> (i32, i32, i32) {
	_ = ctx
	_ = style
	return max(i32), max(i32), max(i32)
}

@(test)
test_layout_extreme_no_wrap :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	ctx := &r.ctx
	ctx.scale = 1000
	// inset_rect: huge pads saturate, normal cases unchanged.
	testing.expect(t, inset_rect({0, 0, max(i32), max(i32)}, max(i32)) == canvas.Rect{max(i32), max(i32), 0, 0}, "inset max pad")
	testing.expect(t, inset_rect({max(i32) - 5, 0, 10, 10}, 100) == canvas.Rect{max(i32), 100, 0, 0}, "inset near-max x saturates")
	testing.expect(t, inset_rect({10, 10, 100, 50}, 8) == canvas.Rect{18, 18, 84, 34}, "inset normal unchanged")
	testing.expect(t, inset_rect({0, 0, 10, 10}, -5) == canvas.Rect{-5, -5, 20, 20}, "inset negative pad unwrapped")
	// Grow shares at max(i32) weights/avail: exact floor, no alloc.
	init_slab(ctx)
	ls_hand(ctx, 0, .Row, 1, -1)
	ls_hand(ctx, 1, .Button, -1, 2)
	ls_hand(ctx, 2, .Button, -1, -1)
	ctx.nodes[1].s_grow = max(i32)
	ctx.nodes[2].s_grow = max(i32)
	g1: Counting_Guard
	ls_guard_install(&g1)
	arrange_linear(ctx, 0, {0, 0, max(i32), 10}, {0, 0, max(i32), 10}, true)
	calls1 := ls_guard_done(&g1)
	share := i32(1073741823)
	testing.expect(t, calls1 == 0, "extreme arrange allocates nothing")
	testing.expect(t, ctx.nodes[1].main_sz == share && ctx.nodes[2].main_sz == share, "max grow shares exact")
	testing.expect(t, ctx.nodes[1].s_rect == canvas.Rect{0, 0, share, 10}, "grow child 1 rect")
	testing.expect(t, ctx.nodes[2].s_rect == canvas.Rect{share, 0, share, 10}, "grow child 2 rect")
	// Gap at max(i32) with 3 children: avail clamps to 0, cursor saturates.
	init_slab(ctx)
	ls_hand(ctx, 0, .Row, 1, -1)
	ctx.nodes[0].s_gap = max(i32)
	for i in 1..=3 {
		ls_hand(ctx, i32(i), .Button, -1, i32(i + 1) if i < 3 else -1)
		ctx.nodes[i].min_w = 10
		ctx.nodes[i].pref_w = 10
		ctx.nodes[i].min_h = 10
		ctx.nodes[i].pref_h = 10
	}
	arrange_linear(ctx, 0, {0, 0, 100, 10}, {0, 0, 100, 10}, true)
	testing.expect(t, ctx.nodes[1].s_rect.x == 0 && ctx.nodes[1].s_rect.w == 10, "gap child 1")
	testing.expect(t, ctx.nodes[2].s_rect.x == max(i32) && ctx.nodes[3].s_rect.x == max(i32), "gap cursor saturates, never wraps")
	testing.expect(t, ctx.nodes[2].s_rect.w == 10 && ctx.nodes[3].s_rect.h == 10, "gap children keep min size")
	// Container measure: max pad + max gap saturate to max(i32).
	init_slab(ctx)
	ls_hand(ctx, 1, .Column, 2, -1)
	ctx.nodes[1].s_pad = max(i32)
	ctx.nodes[1].s_gap = max(i32)
	ls_hand(ctx, 2, .Label, -1, 3)
	ls_hand(ctx, 3, .Label, -1, -1)
	ctx.nodes[2].s_text = "aa"
	ctx.nodes[3].s_text = "bb"
	testing.expect(t, measure_node(ctx, 1) == nil, "extreme container measures")
	testing.expect(t, ctx.nodes[1].pref_h == max(i32) && ctx.nodes[1].pref_w == max(i32), "container pref saturates")
	testing.expect(t, ctx.nodes[1].min_h == max(i32) && ctx.nodes[1].min_w == max(i32), "container min saturates")
	// Leaf measure: max text metrics/width and max pad saturate.
	saved_text := ctx.text
	ctx.text.measure = ls_big_measure
	ctx.text.metrics = ls_big_metrics
	ls_hand(ctx, 2, .Label, -1, -1)
	ctx.nodes[2].s_text = "x"
	ctx.nodes[2].s_pad = max(i32)
	testing.expect(t, measure_node(ctx, 2) == nil, "extreme leaf measures")
	ctx.text = saved_text
	testing.expect(t, ctx.nodes[2].pref_w == max(i32) && ctx.nodes[2].min_w == max(i32), "leaf widths saturate")
	testing.expect(t, ctx.nodes[2].pref_h == max(i32), "leaf height saturates")
	// Scroll arrange: scroll offsets clamp, child origin saturates.
	init_slab(ctx)
	ls_hand(ctx, 1, .Scroll_Area, 2, -1)
	ls_hand(ctx, 2, .Column, -1, -1)
	ctx.nodes[1].scroll_x = min(i32)
	ctx.nodes[1].scroll_y = max(i32)
	ctx.nodes[2].pref_w = max(i32)
	ctx.nodes[2].pref_h = max(i32)
	arrange_scroll(ctx, 1, {min(i32), min(i32), 10, 10}, {min(i32), min(i32), 10, 10})
	testing.expect(t, ctx.nodes[1].scroll_x == 0, "scroll x clamps to 0")
	testing.expect(t, ctx.nodes[1].scroll_y == max(i32) - 10, "scroll y clamps to content range")
	testing.expect(t, ctx.nodes[2].s_rect.x == min(i32) && ctx.nodes[2].s_rect.y == min(i32), "scroll child origin saturates")
	testing.expect(t, ctx.nodes[2].s_rect.w == max(i32) && ctx.nodes[2].s_rect.h == max(i32), "scroll child size max")
}
