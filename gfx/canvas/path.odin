// Legacy stroke_path entry point and the icon mask cache.
// Stroking proper lives in stroke.odin/stroke_outline.odin:
// paths become outline polygons in user space (stroke width in
// user units under the canvas transform) filled by the exact
// scanline rasterizer in raster.odin. Filling also lives in
// raster.odin/paint.odin.
package canvas

import vmem "core:mem/virtual"

// Path_Subpath is one flattened contour: polyline points plus whether
// the contour closes back to its first point.
Path_Subpath :: struct {
	points: [][2]f32,
	closed: bool,
}

// stroke_path strokes subpaths with round joins and round caps
// (the legacy signed-distance union's look), now as an outline
// polygon from the C3 stroker filled by the scanline
// rasterizer. Points are user space (canvas transform applied)
// and width is in user units under that transform; at the
// identity transform output matches the old SDF within its
// antialiasing tolerance. Legacy semantics: width 0 (or
// less, or non-finite) draws nothing; the hairline-at-0 rule
// lives in stroke_path_paint only.
stroke_path :: proc(c: ^Canvas, subpaths: []Path_Subpath, width: f32, color: Color) {
	if !(width > 0) {
		return
	}
	style := Stroke_Style{width = width, join = .Round, cap = .Round, miter_limit = 4}
	stroke_path_paint(c, subpaths, style, paint_solid(color))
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