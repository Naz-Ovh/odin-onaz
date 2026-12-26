// Shared timing, pixel checksum, storage world and failure helpers for bench_ui.
package main

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import theme "onaz:ui/theme"

MAX_FRAMES :: 10_000
DEFAULT_FRAMES :: 30
BUILD_FLAT_10000_FRAMES :: 5
FILL_IMAGE_SCALED_FRAMES :: 10
WARMUP_FRAMES :: 3
ALLOC_FRAMES :: 3
FIXED_TIME_MS :: u64(1000)
FRAME_STEP_MS :: u64(16)

FNV_OFFSET :: u64(0xcbf29ce484222325)
FNV_PRIME :: u64(0x100000001b3)

// Result is one TSV output row. Names live inline so rows can move freely.
Result :: struct {
	name_buf:   [96]u8,
	name_len:   int,
	median_us:  f64,
	min_us:     f64,
	p99_us:     f64,
	painted_px: i64,
	checksum:   u64,
	allocs:     i64,
	bytes:      i64,
}

@(require_results)
result_make :: proc(format: string, args: ..any) -> Result {
	r: Result
	s := fmt.bprintf(r.name_buf[:], format, ..args)
	r.name_len = min(len(s), len(r.name_buf))
	return r
}

@(require_results)
result_name :: proc(r: ^Result) -> string {
	return string(r.name_buf[:r.name_len])
}

@(require_results)
result_from_name :: proc(name: string) -> Result {
	r: Result
	n := min(len(name), len(r.name_buf))
	src := transmute([]u8)name
	copy(r.name_buf[:n], src[:n])
	r.name_len = n
	return r
}

// frames_for_case returns the fixed default sample count for a case, or override.
@(require_results)
frames_for_case :: proc(name: string, override: int) -> int {
	if override > 0 {
		return override
	}
	if strings.has_suffix(name, "/flat/10000") || strings.has_suffix(name, "/flat/10000/frame_end") {
		return BUILD_FLAT_10000_FRAMES
	}
	if strings.has_prefix(name, "fill/image_scaled/") {
		return FILL_IMAGE_SCALED_FRAMES
	}
	return DEFAULT_FRAMES
}

@(require_results)
checksum_pixels :: proc(pixels: []u32) -> u64 {
	h := FNV_OFFSET
	for p in pixels {
		v := u64(p)
		h = (h ~ (v & 0xffffffff)) * FNV_PRIME
		h = (h ~ (v >> 32)) * FNV_PRIME
	}
	return h
}

@(require_results)
surface_nonzero :: proc(pixels: []u32) -> bool {
	for p in pixels {
		if p != 0 {
			return true
		}
	}
	return false
}

// damage_area sums the pairwise-disjoint painted damage rectangles.
@(require_results)
damage_area :: proc(ctx: ^ui.Context) -> i64 {
	area: i64
	for r in ui.context_damage_rects(ctx) {
		area += i64(r.w) * i64(r.h)
	}
	return area
}

// finalize_timing sorts samples and returns median, min and p99.
@(require_results)
finalize_timing :: proc(samples: []f64) -> (median, min_us, p99: f64) {
	n := len(samples)
	if n == 0 {
		return 0, 0, 0
	}
	slice.sort(samples)
	median = samples[n / 2]
	min_us = samples[0]
	p99 = samples[min(n - 1, (n * 99) / 100)]
	return
}

// median_i64 sorts values and returns the median painted area.
@(require_results)
median_i64 :: proc(values: []i64) -> i64 {
	n := len(values)
	if n == 0 {
		return 0
	}
	slice.sort(values)
	return values[n / 2]
}

@(require_results)
fixed_ms :: proc(frame: int) -> u64 {
	return FIXED_TIME_MS + u64(frame) * FRAME_STEP_MS
}

fail_case :: proc(name: string, what: string) {
	fmt.eprintfln("bench_ui: %s: %s", name, what)
}

fail_case_err :: proc(name: string, what: string, err: ui.Error) {
	fmt.eprintfln("bench_ui: %s: %s: %v", name, what, err)
}

// World is caller-owned UI storage plus the pixel surface for one scene.
World :: struct {
	ctx:      ui.Context,
	theme:    theme.Theme,
	surface:  canvas.Canvas,
	pixels:   []u32,
	nodes:    []ui.Node,
	strings_a: []u8,
	strings_b: []u8,
	damage:   []canvas.Rect,
	dl:       dl.List,
	anims:    []ui.Anim_Entry,
	alloc:    runtime.Allocator,
	w, h:     i32,
}

@(require_results)
world_init :: proc(
	w: ^World,
	width, height: i32,
	iface: ui.Text_Iface,
	alloc: runtime.Allocator,
	node_cap, string_cap, damage_cap, anim_cap: int,
) -> ui.Error {
	w^ = {}
	w.alloc = alloc
	w.w = width
	w.h = height
	theme.init_dark(&w.theme)
	w.pixels = make([]u32, int(width) * int(height), alloc)
	w.nodes = make([]ui.Node, node_cap, alloc)
	w.strings_a = make([]u8, string_cap, alloc)
	w.strings_b = make([]u8, string_cap, alloc)
	w.damage = make([]canvas.Rect, damage_cap, alloc)
	if anim_cap > 0 {
		w.anims = make([]ui.Anim_Entry, anim_cap, alloc)
	}
	if w.pixels == nil || w.nodes == nil || w.strings_a == nil || w.strings_b == nil ||
	   w.damage == nil || (anim_cap > 0 && w.anims == nil) {
		world_destroy(w)
		return ui.Ui_Error.Bad_Config
	}
	w.surface = canvas.canvas_make(w.pixels, width, height, width)
	dl.init(&w.dl, alloc)
	cfg := ui.Config{
		nodes     = w.nodes,
		strings_a = w.strings_a,
		strings_b = w.strings_b,
		damage    = w.damage,
		display_list = &w.dl,
		theme     = &w.theme,
		text      = iface,
		anims     = w.anims,
	}
	if err := ui.context_init(&w.ctx, cfg); err != nil {
		world_destroy(w)
		return err
	}
	return nil
}

world_destroy :: proc(w: ^World) {
	if w == nil {
		return
	}
	alloc := w.alloc
	dl.destroy(&w.dl)
	if w.anims != nil { delete(w.anims, alloc) }
	if w.damage != nil { delete(w.damage, alloc) }
	if w.strings_b != nil { delete(w.strings_b, alloc) }
	if w.strings_a != nil { delete(w.strings_a, alloc) }
	if w.nodes != nil { delete(w.nodes, alloc) }
	if w.pixels != nil { delete(w.pixels, alloc) }
	w^ = {}
}

@(require_results)
ack_frame :: proc(ctx: ^ui.Context) -> ui.Error {
	if ui.context_needs_ack(ctx) {
		if err := ui.context_present_ack(ctx, true); err != nil {
			return err
		}
	}
	return nil
}

// dispatch_event wraps dispatch with error-only reporting.
@(require_results)
dispatch_event :: proc(ctx: ^ui.Context, ev: ui.Event) -> ui.Error {
	_, err := ui.dispatch(ctx, ev)
	return err
}
