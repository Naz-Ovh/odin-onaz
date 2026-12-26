// Caller-owned LRU cache of pre-scaled ARGB32 images for onaz:gfx/canvas.
//
// Stores raw resampled premultiplied images keyed by source identity,
// version, clamped source rect, source/target dimensions, and sampling
// mode. Corner radii are applied at 1:1 blit time so cached entries are
// shared across sharp and rounded draws and match uncached output
// bit-for-bit.
package canvas

import "base:intrinsics"
import "base:runtime"
import "core:simd"

SCALED_CACHE_DEFAULT_BYTES :: 16 * 1024 * 1024
SCALED_CACHE_MAX_ENTRIES :: 64

// Scaled_Cache_Key uniquely identifies one cached resampled image.
Scaled_Cache_Key :: struct {
	src_id, version:      u64,
	src_rect:             Rect,
	src_w, src_h:         i32,
	dst_w, dst_h:         i32,
	mode:                 Sample_Mode,
}

// Scaled_Cache_Entry stores one pre-scaled image buffer and LRU tick.
Scaled_Cache_Entry :: struct {
	key:       Scaled_Cache_Key,
	pixels:    []u32,
	bytes:     int,
	last_tick: u64,
	valid:     bool,
}

// Scaled_Image_Cache holds fixed entry slots and owns allocated buffers.
Scaled_Image_Cache :: struct {
	entries:               [SCALED_CACHE_MAX_ENTRIES]Scaled_Cache_Entry,
	count, used_bytes:     int,
	max_bytes:             int,
	tick:                  u64,
	allocator:             runtime.Allocator,
}

// scaled_cache_init initializes a caller-owned cache.
scaled_cache_init :: proc(cache: ^Scaled_Image_Cache, max_bytes := SCALED_CACHE_DEFAULT_BYTES, allocator := context.allocator) {
	if cache == nil {
		return
	}
	cache^ = Scaled_Image_Cache{max_bytes = max(0, max_bytes), allocator = allocator}
}

// scaled_cache_clear releases every cached pixel buffer, keeping config.
scaled_cache_clear :: proc(cache: ^Scaled_Image_Cache) {
	if cache == nil {
		return
	}
	for &entry in cache.entries {
		if entry.valid && entry.pixels != nil {
			delete(entry.pixels, cache.allocator)
		}
		entry = {}
	}
	cache.count, cache.used_bytes = 0, 0
}

// scaled_cache_destroy releases every buffer and resets the cache.
scaled_cache_destroy :: proc(cache: ^Scaled_Image_Cache) {
	if cache == nil {
		return
	}
	scaled_cache_clear(cache)
	cache^ = {}
}

// scaled_cache_find returns a matching cached entry and bumps its LRU tick.
@(private)
scaled_cache_find :: proc(cache: ^Scaled_Image_Cache, key: Scaled_Cache_Key) -> ^Scaled_Cache_Entry {
	for i in 0 ..< SCALED_CACHE_MAX_ENTRIES {
		entry := &cache.entries[i]
		if entry.valid && entry.key == key {
			cache.tick += 1
			entry.last_tick = cache.tick
			return entry
		}
	}
	return nil
}

// scaled_cache_evict_one drops the least recently used entry.
@(private)
scaled_cache_evict_one :: proc(cache: ^Scaled_Image_Cache) -> bool {
	victim, oldest := -1, max(u64)
	for i in 0 ..< SCALED_CACHE_MAX_ENTRIES {
		entry := &cache.entries[i]
		if entry.valid && entry.last_tick <= oldest {
			oldest, victim = entry.last_tick, i
		}
	}
	if victim < 0 {
		return false
	}
	entry := &cache.entries[victim]
	if entry.pixels != nil {
		delete(entry.pixels, cache.allocator)
	}
	cache.used_bytes -= entry.bytes
	cache.count -= 1
	entry^ = {}
	return true
}

// scaled_cache_resample writes exact raw samples matching blit_scaled
// into a packed dst_w x dst_h buffer with no compositing.
@(private)
scaled_cache_resample :: proc(dst_pixels: []u32, dst_w, dst_h: i32, src_pixels: []u32, src_stride: i32, source: Rect, mode: Sample_Mode) {
	if mode == .Nearest {
		for y in i32(0) ..< dst_h {
			sy := source.y + i32(i64(y) * i64(source.h) / i64(dst_h))
			srow, drow := int(sy) * int(src_stride), int(y) * int(dst_w)
			for x in i32(0) ..< dst_w {
				sx := source.x + i32(i64(x) * i64(source.w) / i64(dst_w))
				dst_pixels[drow + int(x)] = src_pixels[srow + int(sx)]
			}
		}
		return
	}
	x_cache: [SCALED_AXIS_CACHE]Scaled_Axis = ---
	for chunk := i32(0); chunk < dst_w; chunk += SCALED_AXIS_CACHE {
		chunk_w := min(i32(SCALED_AXIS_CACHE), dst_w - chunk)
		for i in 0 ..< int(chunk_w) {
			lo, hi, fx := blit_scaled_axis(chunk + i32(i), source.w, dst_w)
			x_cache[i] = Scaled_Axis{source.x + lo, source.x + hi, fx, 1 - fx}
		}
		for y in i32(0) ..< dst_h {
			lo_y, hi_y, fy := blit_scaled_axis(y, source.h, dst_h)
			row0_base, row1_base := int(source.y + lo_y) * int(src_stride), int(source.y + hi_y) * int(src_stride)
			inv_fy := 1 - fy
			dst_row := dst_pixels[int(y) * int(dst_w) + int(chunk):][:int(chunk_w)]
			i := 0
			for ; i + 4 <= int(chunk_w); i += 4 {
				res := scaled_bilinear4(src_pixels, row0_base, row1_base, x_cache[i], x_cache[i + 1], x_cache[i + 2], x_cache[i + 3], fy, inv_fy)
				intrinsics.unaligned_store((^simd.u32x4)(&dst_row[i]), res)
			}
			for ; i < int(chunk_w); i += 1 {
				ax := x_cache[i]
				dst_row[i] = scaled_bilinear(src_pixels, row0_base, row1_base, ax.lo, ax.hi, ax.frac, ax.inv, fy, inv_fy)
			}
		}
	}
}

// scaled_cache_get_or_build finds or creates a cached resampled buffer.
@(private)
scaled_cache_get_or_build :: proc(cache: ^Scaled_Image_Cache, key: Scaled_Cache_Key, src_pixels: []u32, src_stride: i32, source: Rect) -> ^Scaled_Cache_Entry {
	if entry := scaled_cache_find(cache, key); entry != nil {
		return entry
	}
	need_bytes := i64(key.dst_w) * i64(key.dst_h) * i64(size_of(u32))
	if need_bytes <= 0 || need_bytes > i64(cache.max_bytes) || need_bytes > i64(max(int)) {
		return nil
	}
	for cache.count >= SCALED_CACHE_MAX_ENTRIES || cache.used_bytes + int(need_bytes) > cache.max_bytes {
		if !scaled_cache_evict_one(cache) {
			return nil
		}
	}
	slot := -1
	for i in 0 ..< SCALED_CACHE_MAX_ENTRIES {
		if !cache.entries[i].valid {
			slot = i
			break
		}
	}
	if slot < 0 {
		return nil
	}
	pixels, err := make([]u32, int(key.dst_w) * int(key.dst_h), cache.allocator)
	if err != nil {
		return nil
	}
	scaled_cache_resample(pixels, key.dst_w, key.dst_h, src_pixels, src_stride, source, key.mode)
	cache.tick += 1
	entry := &cache.entries[slot]
	entry^ = Scaled_Cache_Entry{key = key, pixels = pixels, bytes = int(need_bytes), last_tick = cache.tick, valid = true}
	cache.count += 1
	cache.used_bytes += int(need_bytes)
	return entry
}

// blit_scaled_cached_impl shares validation, lookup, and 1:1 blitting.
@(private)
blit_scaled_cached_impl :: proc(
	cache: ^Scaled_Image_Cache, c: ^Canvas, dst: Rect, radii: Corner_Radii, rounded: bool,
	src_id, version: u64, src_pixels: []u32, src_w, src_h, src_stride: i32, src_rect: Rect, mode: Sample_Mode,
) {
	if c == nil || c.width <= 0 || c.height <= 0 || c.stride < c.width || i64(len(c.pixels)) < i64(c.stride) * i64(c.height) {
		return
	}
	source, ok := blit_scaled_source(dst, src_pixels, src_w, src_h, src_stride, src_rect)
	if !ok {
		return
	}
	if cache == nil || cache.max_bytes <= 0 || cache.allocator.procedure == nil ||
	   (dst.w == source.w && dst.h == source.h) || blit_bitmap_overlaps(c.pixels, src_pixels) {
		blit_scaled_impl(c, dst, radii, rounded, src_pixels, src_w, src_h, src_stride, src_rect, mode)
		return
	}
	bounds := intersect(intersect(dst, c.clip), {0, 0, c.width, c.height})
	if bounds.w == 0 || bounds.h == 0 {
		return
	}
	key := Scaled_Cache_Key{
		src_id = src_id, version = version, src_rect = source,
		src_w = src_w, src_h = src_h, dst_w = dst.w, dst_h = dst.h, mode = mode,
	}
	entry := scaled_cache_get_or_build(cache, key, src_pixels, src_stride, source)
	if entry == nil {
		blit_scaled_impl(c, dst, radii, rounded, src_pixels, src_w, src_h, src_stride, src_rect, mode)
		return
	}
	blit_scaled_impl(c, dst, radii, rounded, entry.pixels, dst.w, dst.h, dst.w, {0, 0, dst.w, dst.h}, .Nearest)
}

// blit_scaled_cached blits a source image using cache to reuse the
// resampled bitmap across frames.
blit_scaled_cached :: proc(
	cache: ^Scaled_Image_Cache, c: ^Canvas, dst: Rect, src_id, version: u64,
	src_pixels: []u32, src_w, src_h, src_stride: i32, src_rect: Rect, mode: Sample_Mode = .Bilinear,
) {
	blit_scaled_cached_impl(cache, c, dst, {}, false, src_id, version, src_pixels, src_w, src_h, src_stride, src_rect, mode)
}

// blit_scaled_rounded_cached is blit_scaled_cached masked by radii.
blit_scaled_rounded_cached :: proc(
	cache: ^Scaled_Image_Cache, c: ^Canvas, dst: Rect, radii: Corner_Radii, src_id, version: u64,
	src_pixels: []u32, src_w, src_h, src_stride: i32, src_rect: Rect, mode: Sample_Mode = .Bilinear,
) {
	blit_scaled_cached_impl(cache, c, dst, radii, true, src_id, version, src_pixels, src_w, src_h, src_stride, src_rect, mode)
}
