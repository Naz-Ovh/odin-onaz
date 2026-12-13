#+build linux, windows, darwin
package tile_parallel_test

// C6 documented example: parallel tile rendering through
// onaz:task.parallel_for. The pattern is:
//   1. Configure one parent canvas (here: plain identity state).
//   2. Split it into row-band tiles with canvas_split_row_bands,
//      each tile getting its own clip and raster scratch from
//      caller storage (canvas/tile.odin).
//   3. Run the identical draw proc on every tile; disjoint tiles
//      touch disjoint pixels and scratch, so tiles can run on
//      separate threads at once.
//   4. Submit one parallel_for chunk per tile on a 4-worker pool;
//      when it returns, drain the chunk terminals like any job's.
// The result must be pixel-identical to drawing the same scene
// once on the unsplit canvas (step 0, the serial reference below).
// This package exists separately because canvas itself must not
// import onaz:task (canvas is lower in the package graph); the
// tile API is pure data and the caller supplies the threads.

import "core:sync"
import "core:testing"

import canvas "onaz:gfx/canvas"
import task "onaz:task"

WIDTH :: 64
HEIGHT :: 48
BAND_HEIGHT :: 12
TILE_COUNT :: HEIGHT / BAND_HEIGHT

Wake_Latch :: struct {
	mu:         sync.Mutex,
	cond:       sync.Cond,
	wakes_seen: int,
}

wake_latch_proc :: proc "contextless" (ctx: rawptr) {
	latch := cast(^Wake_Latch)ctx
	sync.mutex_lock(&latch.mu)
	latch.wakes_seen += 1
	sync.cond_broadcast(&latch.cond)
	sync.mutex_unlock(&latch.mu)
}

wait_wake :: proc(latch: ^Wake_Latch, seen: int) {
	sync.mutex_lock(&latch.mu)
	defer sync.mutex_unlock(&latch.mu)
	for latch.wakes_seen == seen {
		sync.cond_wait(&latch.cond, &latch.mu)
	}
}

next_with_wait :: proc(pool: ^task.Pool, latch: ^Wake_Latch) -> task.Result {
	for {
		sync.mutex_lock(&latch.mu)
		seen := latch.wakes_seen
		sync.mutex_unlock(&latch.mu)
		rec, ok := task.next_result(pool)
		if ok {
			return rec
		}
		wait_wake(latch, seen)
	}
}

// draw_scene is the one scene drawn identically on the serial
// canvas and on every tile. Its shapes deliberately cross tile
// band boundaries (y = 12, 24, 36) and use the scratch-based
// scanline rasterizer (paths, stroke, gradient), so a band-clip
// bug or shared scratch would change pixels.
draw_scene :: proc(c: ^canvas.Canvas) {
	canvas.clear(c, canvas.rgba(10, 20, 30, 255))
	canvas.fill_rect(c, {-8, -6, 40, 26}, canvas.Color(0xff204060))
	canvas.fill_rect(c, {5, 5, 30, 20}, canvas.rgba(200, 40, 40, 128))

	stops := [2]canvas.Gradient_Stop{
		{offset = 0, color = canvas.rgba(0, 180, 0, 255)},
		{offset = 1, color = canvas.rgba(0, 0, 220, 255)},
	}
	grad := canvas.paint_linear(20, 10, 56, 38, stops[:])
	canvas.fill_rect_paint(c, {20, 10, 36, 28}, grad)

	tri_pts := [3][2]f32{{8, 40}, {52, 18}, {30, 44}}
	tri := []canvas.Path_Subpath{{points = tri_pts[:], closed = true}}
	canvas.fill_path_rule(c, tri, canvas.rgba(240, 200, 0, 160), .Nonzero)

	canvas.fill_circle(c, 48, 24, 10, canvas.rgba(255, 255, 255, 200))
	canvas.fill_rounded_rect(c, {38, 30, 22, 14}, 5, canvas.rgba(20, 220, 220, 180))

	stroke_pts := [4][2]f32{{2, 46}, {20, 26}, {36, 34}, {60, 8}}
	stroke_sub := []canvas.Path_Subpath{{points = stroke_pts[:]}}
	canvas.stroke_path(c, stroke_sub, 3, canvas.Color(0xffff80ff))
}

Scene :: struct {
	tiles: []canvas.Tile,
}

tile_scene_work :: proc(start: int, end: int, data: rawptr) {
	scene := cast(^Scene)data
	for i in start ..< end {
		draw_scene(&scene.tiles[i].canvas)
	}
}

@(test)
test_parallel_tiles_pixel_identical_to_serial :: proc(t: ^testing.T) {
	// Serial reference on the unsplit canvas.
	serial_pixels: [WIDTH * HEIGHT]u32
	serial_scratch: [1024]canvas.Raster_Cell
	serial := canvas.canvas_make(serial_pixels[:], WIDTH, HEIGHT, WIDTH)
	canvas.canvas_set_raster_scratch(&serial, serial_scratch[:])
	draw_scene(&serial)

	// Parallel: split into row bands, one tile per band, each
	// with private scratch, then render through parallel_for.
	parallel_pixels: [WIDTH * HEIGHT]u32
	parent := canvas.canvas_make(parallel_pixels[:], WIDTH, HEIGHT, WIDTH)
	tiles: [TILE_COUNT]canvas.Tile
	tile_scratch: [TILE_COUNT * 256]canvas.Raster_Cell
	n := canvas.canvas_split_row_bands(&parent, BAND_HEIGHT, canvas.Tile_Storage{
		tiles = tiles[:],
		scratch = tile_scratch[:],
	})
	testing.expect_value(t, n, TILE_COUNT)

	latch: Wake_Latch
	pool, perr := task.pool_make(task.Config{
		workers = 4,
		submit_capacity = 16,
		result_capacity = 16,
		max_result_bytes = 8,
		wake = wake_latch_proc,
		wake_ctx = &latch,
	})
	testing.expect_value(t, perr, task.Error.None)
	defer task.destroy(pool)

	scene := Scene{tiles = tiles[:]}
	ferr := task.parallel_for(pool, TILE_COUNT, tile_scene_work, &scene)
	testing.expect_value(t, ferr, task.Error.None)

	// Chunk terminals are ordinary job records; drain them all.
	terminals := 0
	for terminals < TILE_COUNT {
		rec := next_with_wait(pool, &latch)
		if rec.kind == .Finished {
			terminals += 1
		}
		task.release_result(pool, rec)
	}

	// Pixel-identical, including across band boundaries, and the
	// scene really painted (not two blank buffers comparing equal).
	painted := 0
	for i in 0 ..< WIDTH * HEIGHT {
		testing.expect_value(t, parallel_pixels[i], serial_pixels[i])
		if serial_pixels[i] != u32(canvas.rgba(10, 20, 30, 255)) {
			painted += 1
		}
	}
	testing.expect(t, painted > 500, "scene must paint a substantial area")

}