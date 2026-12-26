// Static cached A8 corner coverage masks for rounded rectangles.
//
// Stores exact fill and border coverage tables for radii 1..=24 and
// border widths 1..=4 in fixed BSS (~48 KiB, zero heap allocations).
// Lazily initialized once on first use in a thread-safe manner.
package canvas

import "base:intrinsics"
import "core:math"
import "core:sync"

// CORNER_CACHE_MAX_R is the largest corner radius stored in the static cache.
@(private)
CORNER_CACHE_MAX_R :: 24

// CORNER_CACHE_MAX_W is the largest border stroke width stored in the cache.
@(private)
CORNER_CACHE_MAX_W :: 4

// CORNER_CACHE_TABLE_SIZE is sum_{r=1..24} r^2 = 4,900 bytes per orientation.
@(private)
CORNER_CACHE_TABLE_SIZE :: CORNER_CACHE_MAX_R * (CORNER_CACHE_MAX_R + 1) * (2 * CORNER_CACHE_MAX_R + 1) / 6

// corner_cache_offsets maps radius r in 1..=24 to its starting byte offset.
@(private)
corner_cache_offsets := [CORNER_CACHE_MAX_R + 1]int{
	0,
	0,    1,    5,    14,   30,   55,   91,   140,
	204,  285,  385,  506,  650,  819,  1015, 1240,
	1496, 1785, 2109, 2470, 2870, 3311, 3795, 4324,
}

@(private)
corner_fill_left: [CORNER_CACHE_TABLE_SIZE]u8
@(private)
corner_fill_right: [CORNER_CACHE_TABLE_SIZE]u8
@(private)
corner_border_left: [CORNER_CACHE_MAX_W][CORNER_CACHE_TABLE_SIZE]u8
@(private)
corner_border_right: [CORNER_CACHE_MAX_W][CORNER_CACHE_TABLE_SIZE]u8

// corner_cache_ready guards lazy table init. Acquire loads pair with the
// Release store under corner_cache_mu so readers observing true see every
// initialized mask byte without locking.
@(private)
corner_cache_ready: bool
@(private)
corner_cache_mu: sync.Mutex

// corner_border_coverage matches stroke_fast_corner for an integer-aligned
// corner square (lx, ly in 0..<rad, rad <= 24, width in 1..=4).
@(private)
corner_border_coverage :: proc(lx, ly, rad, width: i32) -> u8 {
	radf := f32(rad)
	qx := radf - (f32(lx) + 0.5)
	qy := radf - (f32(ly) + 0.5)
	d2 := qx * qx + qy * qy
	hi := radf + 1
	lo := radf - f32(width) - 1
	if d2 >= hi * hi || (lo > 0 && d2 <= lo * lo) {
		return 0
	}
	sd := math.sqrt(d2) - radf
	coverage := clamp(0.5 - sd, 0, 1) - clamp(0.5 - (sd + f32(width)), 0, 1)
	return u8(clamp(coverage, 0, 1) * 255 + 0.5)
}

// corner_cache_init_slow fills all static tables under the init mutex.
@(private)
corner_cache_init_slow :: proc() {
	sync.mutex_lock(&corner_cache_mu)
	defer sync.mutex_unlock(&corner_cache_mu)
	if intrinsics.atomic_load_explicit(&corner_cache_ready, .Acquire) {
		return
	}
	for rad in i32(1) ..= CORNER_CACHE_MAX_R {
		base := corner_cache_offsets[rad]
		r := int(rad)
		rf := f32(rad)
		for ly in i32(0) ..< rad {
			row_off := base + int(ly) * r
			for lx in i32(0) ..< rad {
				fcov := u8(corner_coverage(lx, ly, rf, rf, rad))
				corner_fill_left[row_off + int(lx)] = fcov
				corner_fill_right[row_off + (r - 1 - int(lx))] = fcov
				for w in i32(1) ..= CORNER_CACHE_MAX_W {
					bcov := corner_border_coverage(lx, ly, rad, w)
					corner_border_left[w - 1][row_off + int(lx)] = bcov
					corner_border_right[w - 1][row_off + (r - 1 - int(lx))] = bcov
				}
			}
		}
	}
	intrinsics.atomic_store_explicit(&corner_cache_ready, true, .Release)
}

// corner_cache_ensure initializes the corner mask tables once on first use.
@(private)
corner_cache_ensure :: #force_inline proc() {
	if intrinsics.atomic_load_explicit(&corner_cache_ready, .Acquire) {
		return
	}
	corner_cache_init_slow()
}

// corner_fill_row returns the cached row slice for a filled corner.
// Callers must have called corner_cache_ensure() and pass rad in 1..=24,
// ry in 0..<rad.
@(private)
corner_fill_row :: #force_inline proc(rad, ry: i32, right: bool) -> []u8 {
	off := corner_cache_offsets[rad] + int(ry) * int(rad)
	if right {
		return corner_fill_right[off:][:int(rad)]
	}
	return corner_fill_left[off:][:int(rad)]
}

// corner_border_row returns the cached row slice for a stroked corner.
// Callers must have called corner_cache_ensure() and pass rad in 1..=24,
// width in 1..=4, ry in 0..<rad.
@(private)
corner_border_row :: #force_inline proc(rad, width, ry: i32, right: bool) -> []u8 {
	off := corner_cache_offsets[rad] + int(ry) * int(rad)
	if right {
		return corner_border_right[width - 1][off:][:int(rad)]
	}
	return corner_border_left[width - 1][off:][:int(rad)]
}
