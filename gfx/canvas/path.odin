// Adapted drawing style from opaste's shape.odin (see README.md): paths
// are flattened polylines, coverage is analytic signed-distance AA.
package canvas

import "core:math"
import vmem "core:mem/virtual"

// Path_Subpath is one flattened contour: polyline points plus whether
// the contour closes back to its first point.
Path_Subpath :: struct {
	points: [][2]f32,
	closed: bool,
}

// is_left reports the signed area of edge a->b against point p (winding).
@(private)
is_left :: proc(a, b, p: [2]f32) -> f32 {
	return (b[0]-a[0])*(p[1]-a[1]) - (p[0]-a[0])*(b[1]-a[1])
}

// path_bounds returns the padded pixel bounds of all subpaths.
@(private)
path_bounds :: proc(c: ^Canvas, subpaths: []Path_Subpath, pad: f32) -> Rect {
	x0, y0, x1, y1: f32
	first := true
	for sp in subpaths {
		for p in sp.points {
			if first {
				x0, y0, x1, y1 = p[0], p[1], p[0], p[1]
				first = false
			} else {
				x0, y0 = min(x0, p[0]), min(y0, p[1])
				x1, y1 = max(x1, p[0]), max(y1, p[1])
			}
		}
	}
	if first {
		return {}
	}
	return shape_bounds(c, x0 - pad, y0 - pad, x1 + pad, y1 + pad)
}

// fill_path fills subpaths with the nonzero winding rule and
// signed-distance antialiasing. Every subpath is implicitly closed
// for filling, per SVG.
fill_path :: proc(c: ^Canvas, subpaths: []Path_Subpath, color: Color) {
	if len(subpaths) == 0 || u32(color) >> 24 == 0 {
		return
	}
	edges := make([dynamic][2][2]f32, context.temp_allocator)
	for sp in subpaths {
		n := len(sp.points)
		if n < 2 {
			continue
		}
		for i in 0 ..< n {
			append(&edges, [2][2]f32{sp.points[i], sp.points[(i + 1) % n]})
		}
	}
	if len(edges) == 0 {
		return
	}
	bounds := path_bounds(c, subpaths, 1)
	for y in bounds.y ..< bounds.y + bounds.h {
		py := f32(y) + 0.5
		for x in bounds.x ..< bounds.x + bounds.w {
			px := f32(x) + 0.5
			p := [2]f32{px, py}
			wn: i32
			dist := math.INF_F32
			for e in edges {
				a, b := e[0], e[1]
				d := segment_distance(px, py, a, b)
				if d < dist {
					dist = d
				}
				if a[1] <= py {
					if b[1] > py && is_left(a, b, p) > 0 {
						wn += 1
					}
				} else if b[1] <= py && is_left(a, b, p) < 0 {
					wn -= 1
				}
			}
			if wn == 0 && dist > 0.5 {
				continue
			}
			sd := dist
			if wn != 0 {
				sd = -dist
			}
			shape_blend(c, x, y, color, clamp(0.5 - sd, 0, 1))
		}
	}
}

// stroke_path strokes subpaths as one distance-field union: coverage
// comes from the minimum distance to any segment, which gives round
// caps and round joins without double-blending at crossings.
stroke_path :: proc(c: ^Canvas, subpaths: []Path_Subpath, width: f32, color: Color) {
	if len(subpaths) == 0 || width <= 0 || u32(color) >> 24 == 0 {
		return
	}
	edges := make([dynamic][2][2]f32, context.temp_allocator)
	for sp in subpaths {
		n := len(sp.points)
		limit := n if sp.closed else n - 1
		for i in 0 ..< limit {
			if n >= 2 {
				append(&edges, [2][2]f32{sp.points[i], sp.points[(i + 1) % n]})
			}
		}
	}
	if len(edges) == 0 {
		return
	}
	bounds := path_bounds(c, subpaths, width / 2 + 1)
	half := width / 2
	for y in bounds.y ..< bounds.y + bounds.h {
		py := f32(y) + 0.5
		for x in bounds.x ..< bounds.x + bounds.w {
			px := f32(x) + 0.5
			dist := math.INF_F32
			for e in edges {
				d := segment_distance(px, py, e[0], e[1])
				if d < dist {
					dist = d
				}
			}
			shape_blend(c, x, y, color, clamp(half + 0.5 - dist, 0, 1))
		}
	}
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