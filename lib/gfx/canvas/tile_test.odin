#+build !js
package canvas

// C6 tile splits: exact disjoint coverage, per-tile scratch and
// mask storage, clip/transform/blend snapshots, and refusal
// paths. Pixel-identical parallel rendering is tested in
// tile_parallel_test (it imports onaz:task, which canvas must not).

import "core:testing"

@(test)
test_tiles_cover_canvas_exactly_no_overlap :: proc(t: ^testing.T) {
	pixels: [16 * 7]u32
	c := canvas_make(pixels[:], 13, 7, 16)
	tiles: [9]Tile
	scratch: [90]Raster_Cell
	n := canvas_split_tiles(&c, 5, 3, Tile_Storage{tiles = tiles[:], scratch = scratch[:]})
	testing.expect_value(t, n, 9)
	counts: [16 * 7]u16
	area := 0
	for i in 0 ..< n {
		r := tiles[i].rect
		testing.expect(t, r.w > 0 && r.h > 0, "every tile must have positive area")
		area += int(r.w) * int(r.h)
		for y in r.y ..< r.y + r.h {
			for x in r.x ..< r.x + r.w {
				counts[int(y) * 16 + int(x)] += 1
			}
		}
	}
	testing.expect_value(t, area, 13 * 7)
	for y in 0 ..< 7 {
		for x in 0 ..< 13 {
			testing.expect_value(t, counts[y * 16 + x], u16(1))
		}
		for x in 13 ..< 16 {
			testing.expect_value(t, counts[y * 16 + x], u16(0))
		}
	}
	want_w := [3]i32{5, 5, 3}
	want_h := [3]i32{3, 3, 1}
	for row in 0 ..< 3 {
		for col in 0 ..< 3 {
			tile := tiles[row * 3 + col]
			testing.expect_value(t, tile.rect.w, want_w[col])
			testing.expect_value(t, tile.rect.h, want_h[row])
		}
	}
}

@(test)
test_row_bands_cover_canvas_exactly :: proc(t: ^testing.T) {
	pixels: [8 * 5]u32
	c := canvas_make(pixels[:], 8, 5, 8)
	tiles: [3]Tile
	scratch: [30]Raster_Cell
	n := canvas_split_row_bands(&c, 2, Tile_Storage{tiles = tiles[:], scratch = scratch[:]})
	testing.expect_value(t, n, 3)
	want_y := [3]i32{0, 2, 4}
	want_h := [3]i32{2, 2, 1}
	for i in 0 ..< 3 {
		testing.expect_value(t, tiles[i].rect, Rect{0, want_y[i], 8, want_h[i]})
		testing.expect_value(t, tiles[i].canvas.clip, tiles[i].rect)
	}
}

@(test)
test_tile_scratch_partitions_are_disjoint :: proc(t: ^testing.T) {
	pixels: [8 * 4]u32
	c := canvas_make(pixels[:], 8, 4, 8)
	tiles: [4]Tile
	scratch: [41]Raster_Cell
	n := canvas_split_tiles(&c, 4, 2, Tile_Storage{tiles = tiles[:], scratch = scratch[:]})
	testing.expect_value(t, n, 4)
	total := 0
	for i in 0 ..< n {
		total += len(tiles[i].canvas.scratch_cells)
		for j in i + 1 ..< n {
			a_lo := uintptr(raw_data(tiles[i].canvas.scratch_cells))
			a_hi := a_lo + uintptr(len(tiles[i].canvas.scratch_cells)) * size_of(Raster_Cell)
			b_lo := uintptr(raw_data(tiles[j].canvas.scratch_cells))
			b_hi := b_lo + uintptr(len(tiles[j].canvas.scratch_cells)) * size_of(Raster_Cell)
			testing.expect(t, a_hi <= b_lo || b_hi <= a_lo, "tile scratch ranges must never overlap")
		}
	}
	testing.expect_value(t, total, 41)
	tiles[0].canvas.scratch_cells[0] = Raster_Cell{x = 12345}
	testing.expect_value(t, tiles[1].canvas.scratch_cells[0].x, i32(0))
}

@(test)
test_tile_clip_is_parent_clip_intersected_with_tile :: proc(t: ^testing.T) {
	pixels: [8 * 6]u32
	c := canvas_make(pixels[:], 8, 6, 8)
	set_clip(&c, {2, 1, 4, 3})
	tiles: [3]Tile
	scratch: [30]Raster_Cell
	n := canvas_split_row_bands(&c, 2, Tile_Storage{tiles = tiles[:], scratch = scratch[:]})
	testing.expect_value(t, n, 3)
	testing.expect_value(t, tiles[0].canvas.clip, Rect{2, 1, 4, 1})
	testing.expect_value(t, tiles[1].canvas.clip, Rect{2, 2, 4, 2})
	testing.expect(t, tiles[2].canvas.clip.w <= 0 || tiles[2].canvas.clip.h <= 0,
		"band outside the parent clip must have an empty clip")
	for &p in pixels {
		p = 0xff000000
	}
	fill_rect(&tiles[2].canvas, {0, 0, 8, 6}, Color(0xffffffff))
	for p in pixels {
		testing.expect_value(t, p, u32(0xff000000))
	}
	fill_rect(&tiles[0].canvas, {0, 0, 8, 6}, Color(0xffffffff))
	testing.expect_value(t, pixels[1 * 8 + 2], u32(0xffffffff))
	testing.expect_value(t, pixels[0 * 8 + 2], u32(0xff000000))
	testing.expect_value(t, pixels[2 * 8 + 2], u32(0xff000000))
}

@(test)
test_tile_mask_copies_are_private_and_required :: proc(t: ^testing.T) {
	pixels: [4 * 3]u32
	c := canvas_make(pixels[:], 4, 3, 4)
	mask: [12]u8
	for i in 0 ..< 12 {
		mask[i] = u8(40 + i)
	}
	testing.expect(t, canvas_set_clip_mask(&c, mask[:]), "installing the parent mask must succeed")
	tiles: [2]Tile
	scratch: [8]Raster_Cell
	short_masks: [12]u8
	sentinel := Rect{9, 9, 9, 9}
	tiles[0].rect = sentinel
	short := canvas_split_row_bands(&c, 2, Tile_Storage{
		tiles = tiles[:], scratch = scratch[:], clip_masks = short_masks[:],
	})
	testing.expect_value(t, short, 0)
	testing.expect_value(t, tiles[0].rect, sentinel)

	masks: [24]u8
	n := canvas_split_row_bands(&c, 2, Tile_Storage{
		tiles = tiles[:], scratch = scratch[:], clip_masks = masks[:],
	})
	testing.expect_value(t, n, 2)
	for i in 0 ..< 12 {
		testing.expect_value(t, tiles[0].canvas.clip_mask[i], mask[i])
		testing.expect_value(t, tiles[1].canvas.clip_mask[i], mask[i])
	}
	mask[0] = 255
	tiles[0].canvas.clip_mask[1] = 7
	testing.expect_value(t, tiles[0].canvas.clip_mask[0], u8(40))
	testing.expect_value(t, tiles[1].canvas.clip_mask[1], u8(41))
}

@(test)
test_tile_snapshots_transform_blend_and_alpha :: proc(t: ^testing.T) {
	pixels: [8 * 4]u32
	c := canvas_make(pixels[:], 8, 4, 8)
	canvas_set_blend_mode(&c, .Multiply)
	canvas_set_global_alpha(&c, 128)
	canvas_translate(&c, 3, 5)
	tiles: [2]Tile
	scratch: [8]Raster_Cell
	n := canvas_split_row_bands(&c, 2, Tile_Storage{tiles = tiles[:], scratch = scratch[:]})
	testing.expect_value(t, n, 2)
	testing.expect_value(t, canvas_blend_mode(&tiles[0].canvas), Blend_Mode.Multiply)
	testing.expect_value(t, canvas_global_alpha(&tiles[0].canvas), u8(128))
	testing.expect_value(t, canvas_current_transform(&tiles[0].canvas), canvas_current_transform(&c))
	testing.expect(t, tiles[0].canvas.damage == nil, "tiles must not report into a shared damage sink")
}

@(test)
test_tile_split_refusals_write_nothing :: proc(t: ^testing.T) {
	pixels: [8 * 4]u32
	c := canvas_make(pixels[:], 8, 4, 8)
	tiles: [4]Tile
	scratch: [40]Raster_Cell
	sentinel := Rect{7, 7, 7, 7}
	tiles[0].rect = sentinel
	testing.expect_value(t, canvas_split_row_bands(nil, 2, Tile_Storage{tiles = tiles[:], scratch = scratch[:]}), 0)
	testing.expect_value(t, canvas_split_tiles(&c, 0, 2, Tile_Storage{tiles = tiles[:], scratch = scratch[:]}), 0)
	testing.expect_value(t, canvas_split_tiles(&c, 4, 0, Tile_Storage{tiles = tiles[:], scratch = scratch[:]}), 0)
	testing.expect_value(t, canvas_split_tiles(&c, 4, 2, Tile_Storage{tiles = tiles[:1], scratch = scratch[:]}), 0)
	testing.expect_value(t, canvas_split_tiles(&c, 4, 2, Tile_Storage{tiles = tiles[:], scratch = scratch[:3]}), 0)
	testing.expect_value(t, tiles[0].rect, sentinel)

	layer_pixels: [8 * 4]u32
	testing.expect(t, canvas_save_layer(&c, layer_pixels[:], 255), "opening a layer must succeed")
	testing.expect_value(t, canvas_split_tiles(&c, 4, 2, Tile_Storage{tiles = tiles[:], scratch = scratch[:]}), 0)
	testing.expect_value(t, tiles[0].rect, sentinel)
	testing.expect(t, canvas_restore_layer(&c), "restoring the layer must succeed")
}
