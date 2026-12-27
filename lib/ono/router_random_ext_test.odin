package ono

import "core:fmt"
import "core:mem"
import vmem "core:mem/virtual"
import "core:strings"
import "core:testing"

// Random tables with rules, middle `*`, optional parameters, custom methods and `all`, compared with
// the reference in router_ref_ext_test.odin. A failing seed replays the same table and requests.

@(private)
EXT_WORDS := [?]string{"a", "b", "ab", "abc", "ac", "x", "xy", "x9", "users", "user", "me", "c", "d", "7", "42", "123", "list"}

@(private)
EXT_METHODS := [?]string{"GET", "GET", "GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "HEAD", "PURGE", "LINK", "*"}

@(private)
EXT_REQUEST_METHODS := [?]string{"GET", "GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "PURGE", "LINK", "TRACE", "get", ""}

@(private)
ext_word :: proc(r: ^Rng) -> string {
	if rng_chance(r, 4) {
		return ""
	}
	return EXT_WORDS[rng_below(r, len(EXT_WORDS))]
}

// ext_write_param writes `:name`, with a rule when ri >= 0, and returns its segment.
@(private)
ext_write_param :: proc(sb: ^strings.Builder, name: string, ri: int, optional: bool) -> Ext_Seg {
	strings.write_byte(sb, ':')
	strings.write_string(sb, name)
	if ri >= 0 {
		strings.write_byte(sb, '{')
		strings.write_string(sb, EXT_RULES[ri].src)
		strings.write_byte(sb, '}')
	}
	if optional {
		strings.write_byte(sb, '?')
	}
	return Ext_Seg{kind = .Rule if ri >= 0 else .Plain, text = name, rule = max(ri, 0)}
}

@(private)
ext_name :: proc(r: ^Rng) -> string {
	return RANDOM_NAMES[rng_below(r, len(RANDOM_NAMES))]
}

// ext_pattern makes a valid pattern and its segments. optional is the number of `:name?` at its end.
@(private)
ext_pattern :: proc(r: ^Rng, allocator: mem.Allocator) -> (pattern: string, segs: []Ext_Seg, optional: int) {
	sb := strings.builder_make(allocator)
	list := make([dynamic]Ext_Seg, allocator)
	values := 0
	wild := false
	nreq := rng_below(r, 5)
	for i in 0 ..< nreq {
		last := i == nreq - 1
		strings.write_byte(&sb, '/')
		switch {
		case values < MAX_PARAMS && rng_chance(r, 22):
			append(&list, ext_write_param(&sb, ext_name(r), -1, false))
			values += 1
		case values < MAX_PARAMS && rng_chance(r, 20):
			append(&list, ext_write_param(&sb, ext_name(r), rng_below(r, len(EXT_RULES)), false))
			values += 1
		case !last && values < MAX_PARAMS && rng_chance(r, 8):
			strings.write_byte(&sb, '*')
			append(&list, Ext_Seg{kind = .Star})
			values += 1
		case last && values < MAX_PARAMS && rng_chance(r, 12):
			name := "*"
			strings.write_byte(&sb, '*')
			if rng_chance(r, 50) {
				name = ext_name(r)
				strings.write_string(&sb, name)
			}
			append(&list, Ext_Seg{kind = .Wild, text = name})
			values += 1
			wild = true
		case:
			word := EXT_WORDS[rng_below(r, len(EXT_WORDS))]
			strings.write_string(&sb, word)
			append(&list, Ext_Seg{kind = .Static, text = word})
		}
	}
	if !wild && rng_chance(r, 25) {
		for _ in 0 ..< 1 + rng_below(r, 2) {
			if values < MAX_PARAMS {
				strings.write_byte(&sb, '/')
				ri := rng_below(r, len(EXT_RULES) + 2) - 2 // Two in three have no rule.
				append(&list, ext_write_param(&sb, ext_name(r), ri, true))
				values += 1
				optional += 1
			}
		}
	}
	if !wild && optional == 0 && nreq > 0 && rng_chance(r, 10) {
		strings.write_byte(&sb, '/')
		append(&list, Ext_Seg{kind = .Static})
	}
	if strings.builder_len(sb) == 0 {
		strings.write_byte(&sb, '/')
	}
	return strings.to_string(sb), list[:], optional
}

// ext_path makes a path that often fits one of the shapes.
@(private)
ext_path :: proc(r: ^Rng, shapes: []Ext_Shape, allocator: mem.Allocator) -> string {
	sb := strings.builder_make(allocator)
	if len(shapes) > 0 && rng_chance(r, 80) {
		segs := shapes[rng_below(r, len(shapes))].segs
		for seg in segs {
			words := 1
			if seg.kind == .Wild {
				words = rng_below(r, 3)
			}
			if words > 0 || rng_chance(r, 50) {
				strings.write_byte(&sb, '/')
			}
			if seg.kind == .Static {
				strings.write_string(&sb, seg.text)
				continue
			}
			for k in 0 ..< words {
				if k > 0 {
					strings.write_byte(&sb, '/')
				}
				strings.write_string(&sb, ext_word(r))
			}
		}
		if len(segs) == 0 {
			strings.write_byte(&sb, '/')
		}
		if rng_chance(r, 15) && strings.builder_len(sb) > 1 {
			strings.write_byte(&sb, '/')
			strings.write_string(&sb, ext_word(r)) // A near miss.
		}
		return strings.to_string(sb)
	}
	for _ in 0 ..< rng_below(r, 5) {
		strings.write_byte(&sb, '/')
		strings.write_string(&sb, ext_word(r))
	}
	if strings.builder_len(sb) == 0 || rng_chance(r, 15) {
		strings.write_byte(&sb, '/')
	}
	return strings.to_string(sb)
}

@(private)
ext_report :: proc(t: ^testing.T, seed: u64, defs: []Ext_Def, ignore_slash: bool, method, path: string, got: Router_Result, want: Ref_Result, allocator: mem.Allocator) {
	table := strings.builder_make(allocator)
	for def, i in defs {
		fmt.sbprintf(&table, "\n  %d %s %q", i, "*" if def.all else def.method, def.pattern)
	}
	testing.expectf(
		t,
		false,
		"seed %d (ignore slash %v): %q %q: got %v route %d params %d allow %q, want %v route %d params %d allow %q; routes:%s",
		seed,
		ignore_slash,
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

// ext_compare checks one request and reports a difference with the seed.
@(private)
ext_compare :: proc(t: ^testing.T, seed: u64, rt: ^Router, defs: []Ext_Def, shapes: []Ext_Shape, method, path: string, allocator: mem.Allocator) -> bool {
	want := ext_match(defs, shapes, rt.customs[:], method, path, allocator)
	params: [MAX_PARAMS]Param
	allow: [ALLOW_BUF_BYTES]u8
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
		ext_report(t, seed, defs, rt.ignore_slash, method, path, got, want, allocator)
	}
	return same
}

// run_ext_seed builds one random table, compiles it and compares many requests with the reference.
@(private)
run_ext_seed :: proc(t: ^testing.T, seed: u64, max_routes: int) -> bool {
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != .None {
		return false
	}
	defer vmem.arena_destroy(&arena)
	a := vmem.arena_allocator(&arena)
	rng := Rng{state = seed * 0x9E37_79B9_7F4A_7C15 + 7}

	rt: Router
	router_init(&rt)
	defer router_destroy(&rt)
	rt.ignore_slash = rng_chance(&rng, 30)
	defs := make([dynamic]Ext_Def, a)
	for _ in 0 ..< 1 + rng_below(&rng, max_routes) {
		method := EXT_METHODS[rng_below(&rng, len(EXT_METHODS))]
		pattern, segs, optional := ext_pattern(&rng, a)
		bit := u8(ALL_BIT)
		if method != "*" {
			b, merr := router_method_bit(&rt, method)
			if merr != .None {
				testing.expectf(t, false, "seed %d: method %q: %v", seed, method, merr)
				return false
			}
			bit = b
		}
		if _, aerr := router_add_bit(&rt, bit, pattern); aerr != .None {
			testing.expectf(t, false, "seed %d: pattern %q: %v", seed, pattern, aerr)
			return false
		}
		append(&defs, Ext_Def{method = method, all = method == "*", pattern = pattern, segs = segs, optional = optional})
	}
	router_compile(&rt)
	if !rt.compiled {
		testing.expectf(t, false, "seed %d: router_compile failed", seed)
		return false
	}
	shapes := ext_shapes(defs[:], rt.ignore_slash, a)
	for _ in 0 ..< 60 {
		path := ext_path(&rng, shapes, a)
		for _ in 0 ..< 3 {
			method := EXT_REQUEST_METHODS[rng_below(&rng, len(EXT_REQUEST_METHODS))]
			if !ext_compare(t, seed, &rt, defs[:], shapes, method, path, a) {
				return false
			}
		}
	}
	return true
}

@(test)
test_router_random_features_small :: proc(t: ^testing.T) {
	for seed in u64(1) ..= 3000 {
		if !run_ext_seed(t, seed, 6) {
			return
		}
	}
}

@(test)
test_router_random_features_wide :: proc(t: ^testing.T) {
	for seed in u64(20_000) ..< 21_500 {
		if !run_ext_seed(t, seed, 40) {
			return
		}
	}
}
