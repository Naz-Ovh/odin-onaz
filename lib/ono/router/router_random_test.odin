package router

import "core:fmt"
import "core:mem"
import vmem "core:mem/virtual"
import "core:strings"
import "core:testing"

// Rng is a small xorshift64* generator, so a failing seed replays the same tables and paths.
@(private)
Rng :: struct {
	state: u64,
}

@(private)
rng_next :: proc(r: ^Rng) -> u64 {
	r.state ~= r.state >> 12
	r.state ~= r.state << 25
	r.state ~= r.state >> 27
	return r.state * 0x2545_F491_4F6C_DD1D
}

@(private)
rng_below :: proc(r: ^Rng, n: int) -> int {
	return int(rng_next(r) % u64(n))
}

@(private)
rng_chance :: proc(r: ^Rng, percent: int) -> bool {
	return rng_below(r, 100) < percent
}

// Words that overlap in their first letters, so that nodes split and have several children.
@(private)
RANDOM_WORDS := [?]string{"a", "b", "ab", "abc", "abd", "ac", "x", "xy", "users", "user", "me", "list", "new", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l"}

@(private)
RANDOM_NAMES := [?]string{"id", "uid", "name", "rest"}

// random_word returns a word, and an empty segment now and then. wide=false keeps to the first few words.
@(private)
random_word :: proc(r: ^Rng, wide: bool) -> string {
	if rng_chance(r, 6) {
		return ""
	}
	return RANDOM_WORDS[rng_below(r, len(RANDOM_WORDS) if wide else 8)]
}

// random_pattern makes a valid pattern; the caller keeps what it allocates in allocator.
@(private)
random_pattern :: proc(r: ^Rng, wide: bool, allocator: mem.Allocator) -> string {
	sb := strings.builder_make(allocator)
	nsegs := rng_below(r, 6)
	params := 0
	for i in 0 ..< nsegs {
		strings.write_byte(&sb, '/')
		last := i == nsegs - 1
		switch {
		case params < MAX_PARAMS && rng_chance(r, 30):
			strings.write_byte(&sb, ':')
			strings.write_string(&sb, RANDOM_NAMES[rng_below(r, len(RANDOM_NAMES))])
			params += 1
		case last && params < MAX_PARAMS && rng_chance(r, 15):
			strings.write_byte(&sb, '*')
			if rng_chance(r, 50) {
				strings.write_string(&sb, RANDOM_NAMES[rng_below(r, len(RANDOM_NAMES))])
			}
		case:
			strings.write_string(&sb, random_word(r, wide))
		}
	}
	if nsegs == 0 {
		strings.write_byte(&sb, '/')
	}
	return strings.to_string(sb)
}

// random_path makes a path that often fits one of the patterns: it fills in a pattern with words.
@(private)
random_path :: proc(r: ^Rng, defs: []Ref_Def, wide: bool, allocator: mem.Allocator) -> string {
	sb := strings.builder_make(allocator)
	if len(defs) > 0 && rng_chance(r, 75) {
		def := defs[rng_below(r, len(defs))]
		for seg in def.segs {
			strings.write_byte(&sb, '/')
			switch seg.kind {
			case .Static:
				strings.write_string(&sb, seg.text)
			case .Param:
				strings.write_string(&sb, random_word(r, wide))
			case .Wild:
				for k in 0 ..< rng_below(r, 3) {
					if k > 0 {
						strings.write_byte(&sb, '/')
					}
					strings.write_string(&sb, random_word(r, wide))
				}
			}
		}
		if len(def.segs) == 0 || rng_chance(r, 10) {
			strings.write_byte(&sb, '/')
		}
		if rng_chance(r, 20) && strings.builder_len(sb) > 1 {
			strings.write_string(&sb, random_word(r, wide)) // Make it a near miss.
		}
		return strings.to_string(sb)
	}
	for _ in 0 ..< rng_below(r, 6) {
		strings.write_byte(&sb, '/')
		strings.write_string(&sb, random_word(r, wide))
	}
	if strings.builder_len(sb) == 0 || rng_chance(r, 15) {
		strings.write_byte(&sb, '/')
	}
	return strings.to_string(sb)
}

@(private)
RANDOM_METHOD_NAMES := [?]string{"GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "TRACE", "get", ""}

@(private)
random_method_enum :: proc(r: ^Rng) -> Router_Method {
	if rng_chance(r, 50) {
		return .Get
	}
	return Router_Method(rng_below(r, len(Router_Method)))
}

// compare_random checks one request against the reference and reports a difference with the seed.
@(private)
compare_random :: proc(t: ^testing.T, seed: u64, rt: ^Router, defs: []Ref_Def, method, path: string, allocator: mem.Allocator) -> bool {
	want := ref_match(defs, method, path, allocator)
	params: [MAX_PARAMS]Param
	allow: [128]u8
	got := router_match(rt, method, path, &params, allow[:])
	same := got.status == want.status
	if same && want.status == .Found {
		same = got.route_index == want.route && got.param_count == want.count
		for i in 0 ..< min(want.count, MAX_PARAMS) {
			same &&= params[i].key == want.params[i].key && params[i].value == want.params[i].value
		}
	}
	if same && want.status == .Method_Not_Allowed {
		same = got.allow == want.allow
	}
	if !same {
		table := strings.builder_make(allocator)
		for def, i in defs {
			fmt.sbprintf(&table, "\n  %d %v %q", i, def.method, def.pattern)
		}
		testing.expectf(
			t,
			false,
			"seed %d: %s %q: got %v route %d params %d allow %q, want %v route %d params %d allow %q; routes:%s",
			seed,
			method,
			path,
			got.status,
			got.route_index,
			got.param_count,
			got.allow,
			want.status,
			want.route,
			want.count,
			want.allow,
			strings.to_string(table),
		)
	}
	return same
}

// run_random_seed builds one random table, compiles it and compares many requests with the reference.
@(private)
run_random_seed :: proc(t: ^testing.T, seed: u64, max_routes: int, wide: bool, mutate := false) -> bool {
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != .None {
		return false
	}
	defer vmem.arena_destroy(&arena)
	a := vmem.arena_allocator(&arena)
	rng := Rng{state = seed * 0x9E37_79B9_7F4A_7C15 + 1}

	rt: Router
	router_init(&rt)
	defer router_destroy(&rt)
	defs := make([dynamic]Ref_Def, a)
	for _ in 0 ..< 1 + rng_below(&rng, max_routes) {
		method := random_method_enum(&rng)
		pattern := random_pattern(&rng, wide, a)
		if _, ok := router_add(&rt, method, pattern); ok {
			append(&defs, Ref_Def{method = method, pattern = pattern, segs = ref_pattern_segs(pattern, a)})
		}
	}
	router_compile(&rt)
	if !rt.compiled {
		testing.expectf(t, false, "seed %d: router_compile failed", seed)
		return false
	}
	for _ in 0 ..< 60 {
		path := random_path(&rng, defs[:], wide, a)
		if mutate {
			path = mutate_path(&rng, path, a)
		}
		for _ in 0 ..< 3 {
			method := RANDOM_METHOD_NAMES[rng_below(&rng, len(RANDOM_METHOD_NAMES))]
			if !compare_random(t, seed, &rt, defs[:], method, path, a) {
				return false
			}
		}
	}
	return true
}

@(test)
test_router_random_small_tables :: proc(t: ^testing.T) {
	for seed in u64(1) ..= 3000 {
		if !run_random_seed(t, seed, 8, false) {
			return
		}
	}
}

@(test)
test_router_random_wide_tables :: proc(t: ^testing.T) {
	for seed in u64(10_000) ..< 12_000 {
		if !run_random_seed(t, seed, 60, true) {
			return
		}
	}
}
