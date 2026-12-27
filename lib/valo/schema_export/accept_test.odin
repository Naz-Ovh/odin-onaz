// Property check: every input that valo accepts also passes the exported schema.
package schema_export

import "core:mem/virtual"
import "core:strings"
import "core:testing"
import v "onaz:valo"

ITERATIONS :: 3000

// judge parses the text and checks it against the schema; all work uses the arena.
judge :: proc(arena: ^virtual.Arena, schema_node: Node, text: string, checker: ^Checker) -> bool {
	context.allocator = virtual.arena_allocator(arena)
	inst, ok := parse_json(text)
	return ok && check_schema(checker, schema_node, inst)
}

// parse_in parses a schema text into the arena.
parse_in :: proc(arena: ^virtual.Arena, text: string) -> (Node, bool) {
	context.allocator = virtual.arena_allocator(arena)
	return parse_json(text)
}

// accept_core feeds random inputs to valo and, when valo accepts one, to the schema text.
// It returns how many inputs valo accepted, and the first accepted input the schema refused.
accept_core :: proc(
	field: v.Field,
	schema_text: string,
	opts: Options,
	seed: u64,
) -> (accepted: int, counter: string, found: bool) {
	fields := [1]v.Field{field}
	schema_arena, inst_arena: virtual.Arena
	if virtual.arena_init_growing(&schema_arena) != nil || virtual.arena_init_growing(&inst_arena) != nil {
		return 0, "", true
	}
	defer virtual.arena_destroy(&schema_arena)
	defer virtual.arena_destroy(&inst_arena)
	schema_node, parsed := parse_in(&schema_arena, schema_text)
	if !parsed {
		return 0, "schema does not parse", true
	}
	vopts: v.Options
	if opts.strict {
		vopts.flags += {.Strict}
	}
	if opts.rune_len {
		vopts.flags += {.Rune_Len}
	}
	rng := Rng{state = seed * 0x9E3779B97F4A7C15 | 1}
	for _ in 0 ..< ITERATIONS {
		src: [dynamic]u8
		defer delete(src)
		add(&src, "{")
		if !chance(&rng, 8) {
			add_json_string(&src, field.name)
			add(&src, ":")
			gen_value(&rng, &src, &fields[0])
		}
		if chance(&rng, 10) {
			if len(src) > 1 {
				add(&src, ",")
			}
			add(&src, `"unknown":1`)
		}
		add(&src, "}")
		report := v.validate_json(src[:], fields[:], vopts)
		ok := report.ok
		v.report_destroy(&report)
		if !ok {
			continue
		}
		accepted += 1
		checker: Checker
		passes := judge(&inst_arena, schema_node, string(src[:]), &checker)
		virtual.arena_free_all(&inst_arena)
		if !passes {
			clone, err := strings.clone(string(src[:]))
			return accepted, clone if err == nil else "", true
		}
	}
	return accepted, "", false
}

// accept_one checks one field in one mode.
// `min_accepted` makes sure the check is not empty because valo refused nearly everything.
accept_one :: proc(
	t: ^testing.T,
	field: v.Field,
	opts: Options,
	seed: u64,
	min_accepted: int,
	loc := #caller_location,
) {
	fields := [1]v.Field{field}
	text, err := schema(fields[:], opts)
	defer delete(text)
	if !testing.expect_value(t, err, Error.None, loc) {
		return
	}
	accepted, counter, found := accept_core(field, text, opts, seed)
	defer if found && len(counter) > 0 && counter != "schema does not parse" {
		delete(counter)
	}
	testing.expectf(t, !found, "valo accepted %s but the schema refused it\nschema: %s", counter, text, loc = loc)
	testing.expectf(
		t,
		accepted >= min_accepted,
		"valo accepted only %d of %d inputs; schema: %s",
		accepted,
		ITERATIONS,
		text,
		loc = loc,
	)
}

// accept_modes runs the field in each parser mode that changes the schema.
accept_modes :: proc(t: ^testing.T, field: v.Field, seed: u64, min_accepted: int, loc := #caller_location) {
	accept_one(t, field, Options{}, seed, min_accepted, loc)
	accept_one(t, field, Options{rune_len = true}, seed + 1, min_accepted, loc)
	accept_one(t, field, Options{strict = true}, seed + 2, min_accepted, loc)
}

@(test)
test_the_property_check_finds_a_schema_that_is_too_tight :: proc(t: ^testing.T) {
	// A maximum written after Trim would refuse padded text that valo accepts.
	field := v.str("s", .Trim, v.max(3))
	tight := `{"type":"object","properties":{"s":{"type":"string","maxLength":3}}}`
	accepted, counter, found := accept_core(field, tight, Options{rune_len = true}, 7)
	defer if found {
		delete(counter)
	}
	testing.expect(t, found, "the check missed a refused input")
	testing.expect(t, accepted > 0)
	// A byte minimum written as a character minimum would refuse short multi-byte text.
	field = v.str("s", v.min(3))
	tight = `{"type":"object","properties":{"s":{"type":"string","minLength":3}}}`
	accepted2, counter2, found2 := accept_core(field, tight, Options{}, 8)
	defer if found2 {
		delete(counter2)
	}
	testing.expect(t, found2, "the check missed a refused input")
	testing.expect(t, accepted2 > 0)
}
