// Parallel tile rendering for onaz:gfx/canvas (C6): split one
// canvas into independent tile sub-canvases whose pixel rects are
// disjoint and cover the parent exactly, so a caller can rasterize
// the same scene per tile on separate threads (see the documented
// example in tile_parallel_test, which drives this through
// onaz:task.parallel_for). This package deliberately does not
// import onaz:task: canvas sits lower in the package graph, so the
// split is pure data and threading is the caller's business.
//
// A tile is a full Canvas value sharing the parent's pixel buffer,
// width, height and stride (every raster index is y*stride+x, so
// the existing paint paths work unchanged), with:
//   - clip = parent clip intersected with the tile rect,
//   - the parent's current transform, blend mode and global alpha
//     snapshotted at split time,
//   - its own slice of the caller's raster scratch (never shared
//     between tiles, so tiles can fill paths concurrently),
//   - its own copy of the parent's clip mask when the parent has
//     one (partitioned caller storage; sharing it would be a race
//     the first time a tile pushes a clip, which writes in place),
//   - no damage sink and empty transform/clip/layer stacks (a
//     tile reports no damage; its rect is the damage). Splitting
//     is refused while a layer is open, since a tile cannot
//     composite a parent layer back.
//
// Snapshot semantics: configure the parent (transform, blend,
// alpha, base clip/mask) first, split, then run the identical draw
// proc on every tile. Later parent changes do not reach the tiles
// and tile-local state changes (clip pushes on a tile, its own
// transform stack) stay inside that tile. The parent itself must
// not be drawn to while its tiles are in use. Painting writes only
// inside each tile's rect, so disjoint tiles touch disjoint
// pixels; shared read-only scene data (paths, paints, images) may
// be read by any number of tiles concurrently. All storage is
// caller-owned: this file allocates nothing.
package canvas

import "core:mem"

// Tile is one sub-canvas plus its device-pixel rect within the
// parent. Draw with &tile.canvas; tile.rect is the covered area.
Tile :: struct {
	canvas: Canvas,
	rect:   Rect,
}

// Tile_Storage is the caller-owned storage a split writes into.
// tiles must hold at least the tile count, scratch at least one
// Raster_Cell per tile (partitioned disjointly, as evenly as
// possible), and clip_masks — only when the parent canvas has a
// clip mask installed — at least width*height bytes per tile
// (one full-canvas packed mask copy per tile). A split that does
// not fit writes nothing and returns 0.
Tile_Storage :: struct {
	tiles:      []Tile,
	scratch:    []Raster_Cell,
	clip_masks: []u8,
}

// tile_partition returns the [start, end) slice of a total_len
// array belonging to part idx of parts, sized as evenly as
// possible (the first total_len % parts parts get one extra).
@(private)
tile_partition :: proc(total_len, idx, parts: int) -> (int, int) {
	base := total_len / parts
	extra := total_len % parts
	start := idx * base
	if idx < extra {
		start += idx
	} else {
		start += extra
	}
	size := base
	if idx < extra {
		size += 1
	}
	return start, start + size
}

// canvas_split_tiles splits c into a grid of tile_width by
// tile_height device-pixel tiles (right/bottom edge tiles shrink
// to fit), writes them into storage, and returns the tile count.
// Returns 0 — writing nothing — for an unusable canvas, nonpositive
// tile sizes, too little tile/scratch/mask storage, or a canvas
// with an open layer. @(require_results): check the count.
@(require_results)
canvas_split_tiles :: proc(c: ^Canvas, tile_width, tile_height: i32, storage: Tile_Storage) -> int {
	if c == nil || c.width <= 0 || c.height <= 0 || c.stride < c.width {
		return 0
	}
	if tile_width <= 0 || tile_height <= 0 || c.layer_depth > 0 {
		return 0
	}
	need := i64(c.stride) * i64(c.height)
	if i64(len(c.pixels)) < need {
		return 0
	}
	cols64 := (i64(c.width) + i64(tile_width) - 1) / i64(tile_width)
	rows64 := (i64(c.height) + i64(tile_height) - 1) / i64(tile_height)
	if cols64 > i64(max(int)) / rows64 {
		return 0
	}
	needed := int(cols64 * rows64)
	if needed < 1 || needed > len(storage.tiles) || needed > len(storage.scratch) {
		return 0
	}
	mask_each := i64(0)
	if c.clip_mask != nil {
		mask_each = i64(c.width) * i64(c.height)
		if i64(len(c.clip_mask)) < mask_each {
			return 0
		}
		if i64(needed) > i64(max(int)) / mask_each {
			return 0
		}
		if i64(len(storage.clip_masks)) < i64(needed) * mask_each {
			return 0
		}
	}
	cols := int(cols64)
	tile_index := 0
	for row in 0 ..< int(rows64) {
		for col in 0 ..< cols {
			x0 := min(i64(col) * i64(tile_width), i64(c.width))
			y0 := min(i64(row) * i64(tile_height), i64(c.height))
			x1 := min(x0 + i64(tile_width), i64(c.width))
			y1 := min(y0 + i64(tile_height), i64(c.height))
			rect := Rect{i32(x0), i32(y0), i32(x1 - x0), i32(y1 - y0)}
			s_lo, s_hi := tile_partition(len(storage.scratch), tile_index, needed)
			tile_canvas := Canvas{
				pixels = c.pixels,
				width = c.width, height = c.height, stride = c.stride,
				clip = intersect(rect, c.clip),
				transform = c.transform,
				transform_set = c.transform_set,
				scratch_cells = storage.scratch[s_lo:s_hi],
				blend_mode = c.blend_mode,
				global_alpha = c.global_alpha,
				global_alpha_set = c.global_alpha_set,
			}
			if c.clip_mask != nil {
				each := int(mask_each)
				dst := storage.clip_masks[tile_index * each:][:each]
				mem.copy(cast(rawptr)&dst[0], cast(rawptr)&c.clip_mask[0], each)
				tile_canvas.clip_mask = dst
			}
			storage.tiles[tile_index] = Tile{canvas = tile_canvas, rect = rect}
			tile_index += 1
		}
	}
	return needed
}

// canvas_split_row_bands is canvas_split_tiles with full-width
// bands of band_height rows: the natural split for scanline
// rasterizers (and for parallel_for job-per-band rendering).
@(require_results)
canvas_split_row_bands :: proc(c: ^Canvas, band_height: i32, storage: Tile_Storage) -> int {
	if c == nil {
		return 0
	}
	return canvas_split_tiles(c, c.width, band_height, storage)
}
