// A11YFIX regression: the accessibility snapshot path, several pages,
// under ODIN_TEST_FAIL_ON_BAD_MEMORY.
//
// The reported segfault was heap corruption, not a bad pixel write:
// run_snapshot bound the a11y pools to the ui context and then freed
// them at the closing brace of the "if opts.a11y" block (Odin's defer
// is scope-based, so the deletes ran there), so context_init and
// a11y_build wrote through freed slices and the next malloc crashed.
// These tests drive the same render the launcher uses
// (snapshot_frame.odin): pools made in the caller's scope, context
// bound, frame drawn, tree dumped, pools released only afterwards.
// Fake text keeps them fontless and deterministic; the last test goes
// through run_snapshot itself with the real engine when one loads.
package main

import "core:fmt"
import "core:os"
import "core:testing"
import "onaz:gfx/canvas"
import inspector "inspector"
import ui "onaz:ui"
import text_bridge "onaz:ui/text_bridge"

// SNAP_TEST_CHAR_W is the fake glyph advance (same scheme as the ui
// and inspector tests): width = bytes * advance.
SNAP_TEST_CHAR_W :: 6

// SNAP_TEST_PAGES covers a plain control, containers, data widgets, a
// modal page, an overlay page and the extra refresh page (the one
// component beyond the shipped forty).
SNAP_TEST_PAGES := [?]string{"button", "card", "table", "scroll", "dialog", "menu-bar", "refresh"}

snap_test_measure :: proc(ctx: rawptr, text: string, style: ui.Text_Style) -> (i32, i32, ui.Error) {
	return i32(len(text)) * SNAP_TEST_CHAR_W, style.size_px, nil
}

snap_test_draw :: proc(ctx: rawptr, c: ^canvas.Canvas, x: i32, baseline: i32, text: string, style: ui.Text_Style, color: canvas.Color, max_w: i32) -> (i32, ui.Error) {
	w := min(i32(len(text)) * SNAP_TEST_CHAR_W, max_w)
	h := max(1, style.size_px * 2 / 3)
	canvas.fill_rect(c, {x, baseline - h, w, h}, color)
	return w, nil
}

snap_test_metrics :: proc(ctx: rawptr, style: ui.Text_Style) -> (i32, i32, i32) {
	return style.size_px * 4 / 5, style.size_px / 5, style.size_px * 6 / 5
}

snap_test_iface :: proc() -> ui.Text_Iface {
	return {ctx = nil, measure = snap_test_measure, draw = snap_test_draw, metrics = snap_test_metrics}
}

snap_test_opts :: proc(component: string, a11y: bool) -> Options {
	return {
		window = {titlebar = .Custom, resizable = true},
		component = component,
		want_snapshot = true,
		snapshot_path = "/tmp/onaz-a11y-snapshot.ppm",
		a11y = a11y,
	}
}

snap_test_any_pixel :: proc(pixels: []u32) -> bool {
	for p in pixels {
		if p != 0 {
			return true
		}
	}
	return false
}

// Pages render with the a11y pools bound, dump a non-empty tree, paint
// a full frame and encode; the pools and the pixel/dump buffers are
// released on every path (leak-checked by the test allocator).
@(test)
test_a11y_snapshot_pages_render :: proc(t: ^testing.T) {
	iface := snap_test_iface()
	for name in SNAP_TEST_PAGES {
		opts := snap_test_opts(name, true)
		pixels, dump, snap_w, snap_h, ok := snapshot_render(opts, iface)
		testing.expectf(t, ok, "a11y snapshot render for %q", name)
		if !ok {
			continue
		}
		testing.expectf(t, len(pixels) == int(snap_w) * int(snap_h), "%q: full pixel buffer", name)
		testing.expectf(t, len(dump) > 0, "%q: a11y tree dump is not empty", name)
		testing.expectf(t, snap_test_any_pixel(pixels), "%q: frame painted", name)
		testing.expectf(t, snapshot_bounds(pixels, snap_w, snap_h, snap_w), "%q: buffer shape", name)
		data, eok := encode_snapshot(opts.snapshot_path, pixels, snap_w, snap_h, snap_w)
		testing.expectf(t, eok, "%q: snapshot encodes", name)
		delete(data)
		delete(pixels)
		delete(dump)
	}
}

// Binding the pools must not change painting: the same page renders
// byte-identically with and without --a11y, and only the a11y frame
// produces tree text.
@(test)
test_a11y_snapshot_paints_identically :: proc(t: ^testing.T) {
	iface := snap_test_iface()
	a_pixels, a_dump, _, _, a_ok := snapshot_render(snap_test_opts("table", true), iface)
	p_pixels, p_dump, _, _, p_ok := snapshot_render(snap_test_opts("table", false), iface)
	testing.expect(t, a_ok && p_ok, "both paths render")
	if a_ok && p_ok {
		testing.expect(t, len(a_dump) > 0 && len(p_dump) == 0, "only the a11y path dumps a tree")
		testing.expect(t, len(a_pixels) == len(p_pixels), "same pixel count")
		same := true
		for i in 0 ..< min(len(a_pixels), len(p_pixels)) {
			if a_pixels[i] != p_pixels[i] {
				same = false
				break
			}
		}
		testing.expect(t, same, "a11y does not change painting")
	}
	delete(a_pixels)
	delete(a_dump)
	delete(p_pixels)
	delete(p_dump)
}

// The pool owner: disabled is the zero value, enabled sizes match the
// inspector pools, and a repeated destroy is a no-op.
@(test)
test_a11y_pools_lifetime :: proc(t: ^testing.T) {
	disabled := a11y_pools_make(false)
	testing.expect(t, disabled.nodes == nil && disabled.prev == nil &&
		disabled.changes == nil && disabled.overrides == nil, "disabled pools are the zero value")
	a11y_pools_destroy(&disabled)
	a11y_pools_destroy(nil)

	pools := a11y_pools_make(true)
	testing.expect(t, len(pools.nodes) == inspector.A11Y_POOL && len(pools.prev) == inspector.A11Y_POOL, "node pools sized")
	testing.expect(t, len(pools.changes) == inspector.A11Y_POOL && len(pools.overrides) == inspector.A11Y_OVERRIDES, "side pools sized")
	a11y_pools_destroy(&pools)
	a11y_pools_destroy(&pools)
	testing.expect(t, pools.nodes == nil && pools.prev == nil && pools.changes == nil && pools.overrides == nil, "destroy resets the owner")

	// A released owner is a clean Bad_Config, never a context bound to
	// freed storage: that is the failure mode the old code turned into
	// heap corruption.
	a11y_pools_destroy(&pools)
	state: inspector.State
	testing.expect(t, !inspector.init_with_a11y(&state, snap_test_iface(), "button", nil, nil, nil, pools.nodes, pools.prev, pools.changes, pools.overrides), "released pools are rejected")
}

// End to end through run_snapshot (pools, draw, tree dump, BMP write)
// for three pages. Fontless hosts skip: the engine cannot render.
@(test)
test_run_snapshot_a11y_end_to_end :: proc(t: ^testing.T) {
	bridge: text_bridge.Bridge
	if err := text_bridge.load(&bridge); err != nil {
		return
	}
	defer text_bridge.unload(&bridge)
	for name in ([?]string{"button", "dialog", "table"}) {
		opts := snap_test_opts(name, true)
		// A stack buffer, not a temp-allocated string: the snapshot
		// frame resets the temp allocator before writing the file.
		path_buf: [64]u8
		opts.snapshot_path = fmt.bprintf(path_buf[:], "/tmp/onaz-a11y-e2e-%s.bmp", name)
		defer os.remove(opts.snapshot_path)
		testing.expectf(t, run_snapshot(opts) == 0, "run_snapshot --a11y for %q", name)
		data, rerr := os.read_entire_file(opts.snapshot_path, context.temp_allocator)
		testing.expectf(t, rerr == nil && len(data) > 54 && data[0] == 'B' && data[1] == 'M', "%q: BMP written", name)
	}
}
