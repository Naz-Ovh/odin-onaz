// Path stroking and the icon mask cache. Filling lives in
// raster.odin (exact scanline coverage); stroking here is still the
// signed-distance union of segments (round caps/joins), to be
// replaced by the C3 stroker. Stroke points honor the canvas
// transform; the width is in device pixels.
package canvas

import "core:math"
import vmem "core:mem/virtual"

// Path_Subpath is one flattened contour: polyline points plus whether
// the contour closes back to its first point.
Path_Subpath :: struct {
	points: [][2]f32,
	closed: bool,
}

// stroke_path strokes subpaths as one distance-field union:
// coverage comes from the minimum distance to any segment, which
// gives round caps and round joins without double-blending at
// crossings. Points are user-space (canvas transform applied);
// width is in device pixels.
stroke_path :: proc(c: ^Canvas, subpaths: []Path_Subpath, width: f32, color: Color) {
	if c == nil || len(subpaths) == 0 || !path_value_finite(width) || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	transform := canvas_current_transform(c)
	if !transform_is_finite(transform) {
		return
	}
	lo, hi: [2]f32
	has := false
	for sp in subpaths {
		for pt in sp.points {
			p := transform_apply(transform, pt)
			if !path_point_finite(p) {
				continue
			}
			if !has {
				lo = p
				hi = p
				has = true
			} else {
				lo[0] = min(lo[0], p[0])
				lo[1] = min(lo[1], p[1])
				hi[0] = max(hi[0], p[0])
				hi[1] = max(hi[1], p[1])
			}
		}
	}
	if !has {
		return
	}
	pad := width / 2 + 1
	bounds := shape_bounds(c, lo[0] - pad, lo[1] - pad, hi[0] + pad, hi[1] + pad)
	half := width / 2
	painted: Raster_Painted
	for y in bounds.y ..< bounds.y + bounds.h {
		for x in bounds.x ..< bounds.x + bounds.w {
			px := f32(x) + 0.5
			py := f32(y) + 0.5
			dist := math.INF_F32
			for sp in subpaths {
				n := len(sp.points)
				if n < 2 {
					continue
				}
				limit := n if sp.closed else n - 1
				for i in 0 ..< limit {
					a := transform_apply(transform, sp.points[i])
					b := transform_apply(transform, sp.points[(i + 1) % n])
					d := segment_distance(px, py, a, b)
					if d < dist {
						dist = d
					}
				}
			}
			coverage := clamp(half + 0.5 - dist, 0, 1)
			raster_paint_pixel(c, x, y, color, coverage, &painted)
		}
	}
	raster_report_damage(c, painted)
}

// Icon_Cache_Entry is one rasterized icon mask (alpha per pixel).
Icon_Cache_Entry :: struct {
	key:  u64,
	w, h: i32,
	mask: []u8,
	used: bool,
}
// Maximum cached icon masks before a whole-cache flush.
ICON_CACHE_MAX :: 64

// Icon_Cache rasterizes each (icon, size) once; the caller supplies the
// build procedure that paints coverage into the mask.
Icon_Cache :: struct {
	arena:   vmem.Arena,
	entries: [ICON_CACHE_MAX]Icon_Cache_Entry,
	count:   int,
	inited:  bool,
}

// icon_cache_init creates the cache arena. False leaves it disabled.
icon_cache_init :: proc(cache: ^Icon_Cache) -> bool {
	if err := vmem.arena_init_growing(&cache.arena); err != nil {
		return false
	}
	cache.inited = true
	return true
}

// icon_cache_destroy releases the cache arena.
icon_cache_destroy :: proc(cache: ^Icon_Cache) {
	if cache.inited {
		arena := cache.arena
		vmem.arena_destroy(&arena)
	}
	cache^ = {}
}

// icon_cache_mask returns the mask for key/size, building it on a miss.
// The build procedure receives the zeroed mask buffer to fill.
// The mask is owned by the cache arena: do not free it. It stays
// valid until the cache is destroyed or a miss at ICON_CACHE_MAX
// flushes the whole arena, so callers must consume (blend) it
// before the next miss — draw_icon_at does exactly that.
icon_cache_mask :: proc(
	cache: ^Icon_Cache, key: u64, w, h: i32,
	build: proc(user: rawptr, mask: []u8, w, h: i32),
	user: rawptr,
) -> []u8 {
	if !cache.inited || w <= 0 || h <= 0 || build == nil {
		return nil
	}
	if i64(w) * i64(h) > 268435455 {
		return nil
	}
	for &e in cache.entries {
		if e.used && e.key == key && e.w == w && e.h == h {
			return e.mask
		}
	}
	if cache.count >= ICON_CACHE_MAX {
		vmem.arena_free_all(&cache.arena)
		for &e in cache.entries {
			e = {}
		}
		cache.count = 0
	}
	alloc := vmem.arena_allocator(&cache.arena)
	mask := make([]u8, int(w) * int(h), alloc)
	build(user, mask, w, h)
	slot := &cache.entries[cache.count]
	cache.count += 1
	slot^ = Icon_Cache_Entry{key = key, w = w, h = h, mask = mask, used = true}
	return mask
}