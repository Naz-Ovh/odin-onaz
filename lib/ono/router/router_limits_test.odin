package router

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"

// Hostile input and size limits. The worst case of a search is bounded by the tables, not by the
// path: each node is entered at most once, and a node costs one scan of the segment it takes.

@(private)
HOSTILE_BYTES := [?]u8{0, '/', '/', '/', ':', '*', 0x7f, 0x80, 0xaf, 0xff, 'a', 'x'}

// mutate_path damages a path in one to three random ways, to look like what a network sends.
@(private)
mutate_path :: proc(r: ^Rng, path: string, allocator: mem.Allocator) -> string {
	b := make([dynamic]u8, 0, len(path) + 64, allocator)
	append(&b, path)
	for _ in 0 ..< 1 + rng_below(r, 3) {
		at := rng_below(r, len(b) + 1)
		switch rng_below(r, 7) {
		case 0:
			inject_at(&b, at, HOSTILE_BYTES[rng_below(r, len(HOSTILE_BYTES))])
		case 1:
			if len(b) > 0 {
				ordered_remove(&b, min(at, len(b) - 1))
			}
		case 2:
			resize(&b, at)
		case 3:
			append(&b, ..b[:])
		case 4:
			if len(b) > 0 {
				b[min(at, len(b) - 1)] = HOSTILE_BYTES[rng_below(r, len(HOSTILE_BYTES))]
			}
		case 5:
			for _ in 0 ..< 1 + rng_below(r, 20) {
				append(&b, '/')
			}
		case 6:
			for _ in 0 ..< 1 + rng_below(r, 40) {
				inject_at(&b, at, 'a')
			}
		}
	}
	return string(b[:])
}

@(test)
test_router_random_mutated_paths :: proc(t: ^testing.T) {
	for seed in u64(20_000) ..< 21_500 {
		if !run_random_seed(t, seed, 8, false, true) {
			return
		}
	}
	for seed in u64(30_000) ..< 30_800 {
		if !run_random_seed(t, seed, 60, true, true) {
			return
		}
	}
}

@(private)
repeat_string :: proc(s: string, n: int, allocator: mem.Allocator) -> string {
	b := strings.builder_make(0, len(s) * n, allocator)
	for _ in 0 ..< n {
		strings.write_string(&b, s)
	}
	return strings.to_string(b)
}

// Many params with a static tail and a `*`: a path that fits the front of every route but none
// of them to the end is the worst case for a search that backtracks.
@(test)
test_router_hostile_paths_end_fast :: proc(t: ^testing.T) {
	r: Router
	defer router_destroy(&r)
	build_test_router(
		t,
		&r,
		{
			{.Get, "/:a/:b/:c/:d/:e/:f/:g/end"},
			{.Get, "/:a/:b/:c/:d/:e/:f/:g/:h"},
			{.Get, "/:a/:b/:c/:d/:e/:f/stop"},
			{.Get, "/:a/:b/:c/*rest"},
			{.Get, "/s/*rest"},
			{.Post, "/s/:x"},
		},
	)
	arena_buf := make([]u8, 8 * mem.Megabyte)
	defer delete(arena_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	a := mem.arena_allocator(&arena)

	many_segments := repeat_string("1/", 200_000, a)
	slashes := repeat_string("/", 1_000_000, a)
	long_segment := repeat_string("x", 1_000_000, a)
	long_tail := fmt.aprintf("/%s/1/2/3/4/5/6/7", long_segment[:100_000], allocator = a)
	cases := [?]struct {
		method, path: string,
		status:       Router_Status,
		route, count: int,
	} {
		{"GET", fmt.aprintf("/%s", many_segments, allocator = a), .Found, 3, 4},
		{"GET", slashes, .Not_Found, -1, 0},
		{"GET", fmt.aprintf("/s/%s", slashes[:500_000], allocator = a), .Found, 4, 1},
		{"POST", fmt.aprintf("/s/%s", slashes[:500_000], allocator = a), .Method_Not_Allowed, -1, 0},
		{"GET", fmt.aprintf("/%s", long_segment, allocator = a), .Not_Found, -1, 0},
		{"GET", long_tail, .Found, 1, 8},
		{"GET", fmt.aprintf("/%s/end", repeat_string("1/", 6, a), allocator = a), .Found, 3, 4}, // An empty seventh segment: only the `*` takes it.
		{"GET", "/1/1", .Not_Found, -1, 0},
		{"GET", "/1/1/1", .Found, 3, 4}, // The `*` matches nothing.
	}
	start := time.tick_now()
	for rep in 0 ..< 20 {
		for c in cases {
			params: [MAX_PARAMS]Param
			buf: [64]u8
			res := router_match(&r, c.method, c.path, &params, buf[:])
			if rep == 0 {
				testing.expectf(t, res.status == c.status, "%s path of %d bytes: status %v want %v", c.method, len(c.path), res.status, c.status)
				if res.status == .Found && c.status == .Found {
					testing.expect_value(t, res.route_index, c.route)
					testing.expect_value(t, res.param_count, c.count)
				}
			}
		}
	}
	// 140 searches over paths of up to 1 MB. A search that backtracked over every pair of
	// segments would need minutes; this one needs a few milliseconds.
	testing.expectf(t, time.duration_seconds(time.tick_since(start)) < 5.0, "hostile paths took too long")
}

// Bytes of the table keys that no path in the test below may match.
@(private)
level_key :: proc(buf: []u8, i: int, family: int) -> string {
	switch family {
	case 0:
		return fmt.bprintf(buf, "/r%06d", i)
	case 1:
		return fmt.bprintf(buf, "/api/v1/item-%06d/detail", i)
	}
	return fmt.bprintf(buf, "/%x/files/%d", i * 7919, i)
}

// Tables of 1 to 10,000 whole-path routes on one level: every key is found, near misses are not,
// and the longest run of used slots, which bounds every probe, stays short.
@(test)
test_router_level_tables_hash :: proc(t: ^testing.T) {
	sizes := [?]int{1, 2, 5, 20, 100, 1000, 10_000}
	worst := 0
	for size in sizes {
		r: Router
		router_init(&r)
		buf: [64]u8
		for i in 0 ..< size {
			_, ok := router_add(&r, .Get, level_key(buf[:], i, i % 3))
			testing.expect(t, ok)
		}
		router_compile(&r)
		testing.expect(t, r.compiled)
		bad := 0
		for i in 0 ..< size {
			key := level_key(buf[:], i, i % 3)
			res := router_match(&r, "GET", key, nil, nil)
			if res.status != .Found || res.route_index != i {
				bad += 1
			}
			// Near misses: a byte changed, a byte added, a byte removed, wrong method.
			miss: [80]u8
			n := copy(miss[:], key)
			miss[n - 1] = '#'
			if router_match(&r, "GET", string(miss[:n]), nil, nil).status != .Not_Found {
				bad += 1
			}
			miss[n - 1] = key[n - 1]
			miss[n] = '#'
			if router_match(&r, "GET", string(miss[:n + 1]), nil, nil).status != .Not_Found {
				bad += 1
			}
			if router_match(&r, "GET", string(miss[:n - 1]), nil, nil).status != .Not_Found {
				bad += 1
			}
			miss[n / 2] = '#'
			if router_match(&r, "GET", string(miss[:n]), nil, nil).status != .Not_Found {
				bad += 1
			}
			if router_match(&r, "POST", key, nil, nil).status != .Method_Not_Allowed {
				bad += 1
			}
		}
		testing.expectf(t, bad == 0, "%d routes: %d wrong answers", size, bad)
		worst = max(worst, r.tables.max_probe)
		fmt.eprintfln("level table %5d routes: %d slots, longest run %d, %d bytes", size, len(r.tables.slots), r.tables.max_probe, router_compiled_bytes(&r))
		testing.expectf(t, r.tables.max_probe <= 40, "%d routes: longest run of slots is %d", size, r.tables.max_probe)
		router_destroy(&r)
	}
}
