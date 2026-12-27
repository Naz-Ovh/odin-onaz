// Test helpers shared by the exporter tests.
package schema_export

import "core:mem/virtual"
import "core:testing"
import "onaz:encoding/njson"
import "onaz:valo"

// expect_schema checks the exact schema text, and that both JSON parsers read it.
expect_schema :: proc(
	t: ^testing.T,
	fields: []valo.Field,
	want: string,
	opts := Options{},
	loc := #caller_location,
) {
	got, err := schema(fields, opts)
	defer delete(got)
	testing.expect_value(t, err, Error.None, loc)
	testing.expect_value(t, got, want, loc)
	expect_parses(t, got, loc)
}

// expect_parses checks that the text is valid JSON for njson and for the test parser.
expect_parses :: proc(t: ^testing.T, text: string, loc := #caller_location) {
	doc, jerr := njson.parse(text)
	defer njson.document_destroy(&doc)
	testing.expectf(t, jerr.code == .None, "njson refused the schema: %v", jerr, loc = loc)
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {
		testing.fail_now(t, "no memory for the test arena", loc = loc)
	}
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	_, ok := parse_json(text)
	testing.expect(t, ok, "test parser refused the schema", loc = loc)
}

// expect_gaps checks the gaps as "path|reason" lines in order.
expect_gaps :: proc(
	t: ^testing.T,
	fields: []valo.Field,
	want_paths: []string,
	want_reasons: []string,
	opts := Options{},
	loc := #caller_location,
) {
	gaps: [dynamic]Gap
	defer gaps_destroy(&gaps)
	buf: [dynamic]u8
	defer delete(buf)
	testing.expect_value(t, write_schema(&buf, fields, opts, &gaps), Error.None, loc)
	if !testing.expectf(t, len(gaps) == len(want_paths), "gap count %d, want %d: %v", len(gaps), len(want_paths), gaps[:], loc = loc) {
		return
	}
	for gap, i in gaps {
		testing.expect_value(t, gap.path, want_paths[i], loc)
		testing.expect_value(t, gap.reason, want_reasons[i], loc)
	}
}
