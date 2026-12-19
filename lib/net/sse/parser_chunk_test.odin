package sse

import "core:mem"
import "core:testing"

@(private)
append_text :: proc(dst: ^[dynamic]u8, text: string) {
	for i in 0 ..< len(text) {
		append(dst, text[i])
	}
}

@(test)
test_parser_chunk_sizes_and_long_line_boundaries :: proc(t: ^testing.T) {
	lengths := []int{0, 1, 2, 3, 14, 15, 16, 17, 18, 30, 31, 32, 33, 48, 63, 64, 65}
	chunk_sizes := []int{1, 2, 3, 7, 15, 16, 17, 31, 32, 33, 64, 4096}
	for line_len in lengths {
		b := make([dynamic]u8, 0, 128, context.allocator)
		defer delete(b)
		append_text(&b, "id: 7\r\n")
		append_text(&b, "data: ")
		for _ in 0 ..< line_len {
			append(&b, 'x')
		}
		append_text(&b, "\r\nevent: ping\ndata: tail\r\n\r\n")
		stream := b[:]
		expected := make([dynamic]u8, 0, line_len + 5, context.allocator)
		defer delete(expected)
		for _ in 0 ..< line_len {
			append(&expected, 'x')
		}
		append(&expected, '\n')
		append_text(&expected, "tail")
		for chunk_size in chunk_sizes {
			p: Parser
			parser_init(&p)
			defer parser_destroy(&p)
			for off := 0; off < len(stream); off += chunk_size {
				end := min(off + chunk_size, len(stream))
				if err := parser_feed(&p, stream[off:end]); err != .None {
					testing.expect_value(t, err, Error.None)
				}
			}
			ev: Event
			ok, err := parser_next(&p, &ev)
			if testing.expect(t, ok && err == .None, "expected event") {
				testing.expect_value(t, ev.event, "ping")
				testing.expect_value(t, len(ev.data), len(expected))
				testing.expect_value(t, ev.data, string(expected[:]))
				testing.expect_value(t, ev.id, "7")
				testing.expect_value(t, ev.has_id, true)
			}
			expect_no_event(t, &p)
		}
	}
}

@(test)
test_parser_bom_mismatch_and_split_bom :: proc(t: ^testing.T) {
	p: Parser
	parser_init(&p)
	defer parser_destroy(&p)
	// A partial BOM prefix that mismatches is replayed as ordinary bytes,
	// then parsing resumes through the fast path.
	testing.expect_value(t, feed_text(&p, "\xEF"), Error.None)
	testing.expect_value(t, feed_text(&p, "x\ndata: one\n\n"), Error.None)
	ev: Event
	ok, err := parser_next(&p, &ev)
	if testing.expect(t, ok && err == .None, "event after single-byte BOM mismatch") {
		expect_event(t, ev, Expected_Event{event = "message", data = "one"})
	}
	expect_no_event(t, &p)
	parser_reset(&p)
	testing.expect_value(t, feed_text(&p, "\xEF\xBB"), Error.None)
	testing.expect_value(t, feed_text(&p, "z\r\ndata: two\r\n\r\n"), Error.None)
	ok, err = parser_next(&p, &ev)
	if testing.expect(t, ok && err == .None, "event after two-byte BOM mismatch") {
		expect_event(t, ev, Expected_Event{event = "message", data = "two"})
	}
	expect_no_event(t, &p)
	parser_reset(&p)
	testing.expect_value(t, feed_text(&p, "\xEF\xBB"), Error.None)
	testing.expect_value(t, feed_text(&p, "\xBFdata: bom\n\n"), Error.None)
	ok, err = parser_next(&p, &ev)
	if testing.expect(t, ok && err == .None, "event after split BOM") {
		expect_event(t, ev, Expected_Event{event = "message", data = "bom"})
	}
	expect_no_event(t, &p)
}

@(test)
test_parser_huge_chunk_small_line_limit :: proc(t: ^testing.T) {
	p: Parser
	parser_init(&p, Limits{max_line_bytes = 8, max_event_bytes = 1024})
	defer parser_destroy(&p)
	big := make([]u8, 1 << 20)
	defer delete(big)
	for i in 0 ..< len(big) {
		big[i] = 'a'
	}
	testing.expect_value(t, parser_feed(&p, big), Error.Line_Too_Long)
	ev: Event
	ok, err := parser_next(&p, &ev)
	testing.expect(t, !ok && err == .Line_Too_Long, "line-limit failure must be fatal")

	q: Parser
	parser_init(&q, Limits{max_line_bytes = 8, max_event_bytes = 1024})
	defer parser_destroy(&q)
	testing.expect_value(t, feed_text(&q, "data: ab"), Error.None)
	testing.expect_value(t, feed_text(&q, "\r\n\r\n"), Error.None)
	qev, qok := next_event(t, &q)
	if qok {
		expect_event(t, qev, Expected_Event{event = "message", data = "ab"})
	}
	expect_no_event(t, &q)
}

@(test)
test_parser_id_commit_across_reset_seed_and_finish :: proc(t: ^testing.T) {
	p: Parser
	parser_init(&p)
	defer parser_destroy(&p)
	testing.expect_value(t, parser_seed_last_event_id(&p, "42"), Error.None)
	testing.expect_value(t, feed_text(&p, "data: seeded\n\n"), Error.None)
	ev, ok := next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "seeded"})
	}
	testing.expect_value(t, parser_last_event_id(&p), "42")

	parser_reset(&p)
	testing.expect_value(t, parser_last_event_id(&p), "")
	testing.expect_value(t, feed_text(&p, "data: after reset\n\n"), Error.None)
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "after reset"})
	}
	testing.expect_value(t, parser_last_event_id(&p), "")

	testing.expect_value(t, feed_text(&p, "id: 5\n\n"), Error.None)
	expect_no_event(t, &p)
	testing.expect_value(t, parser_last_event_id(&p), "5")
	testing.expect_value(t, feed_text(&p, "data: keep\n\n"), Error.None)
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "keep"})
	}
	testing.expect_value(t, parser_last_event_id(&p), "5")

	testing.expect_value(t, feed_text(&p, "id: 6\ndata: next\n\n"), Error.None)
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "next", id = "6", has_id = true})
	}
	testing.expect_value(t, feed_text(&p, "data: tail\n\n"), Error.None)
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "tail"})
	}
	testing.expect_value(t, parser_last_event_id(&p), "6")

	testing.expect_value(t, feed_text(&p, "id: 9\n"), Error.None)
	testing.expect_value(t, parser_finish(&p), Error.None)
	testing.expect_value(t, parser_last_event_id(&p), "6")
	parser_reset(&p)
	testing.expect_value(t, parser_last_event_id(&p), "")
	testing.expect_value(t, parser_seed_last_event_id(&p, "99"), Error.None)
	testing.expect_value(t, feed_text(&p, "data: reconnected\n\n"), Error.None)
	ev, ok = next_event(t, &p)
	if ok {
		expect_event(t, ev, Expected_Event{event = "message", data = "reconnected"})
	}
	testing.expect_value(t, parser_last_event_id(&p), "99")
}

@(private)
replay_stream :: proc(p: ^Parser, stream: []u8) -> bool {
	parser_reset(p)
	if parser_feed(p, stream) != .None {
		return false
	}
	for {
		ev: Event
		ok, err := parser_next(p, &ev)
		if !ok {
			return err == .None
		}
	}
}

@(test)
test_parser_steady_state_reuses_buffers :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	alloc := mem.tracking_allocator(&track)
	p: Parser
	parser_init(&p, Limits{}, alloc)
	b := make([dynamic]u8, 0, 4096, context.allocator)
	defer delete(b)
	for _ in 0 ..< 32 {
		append_text(&b, "id: 123\nevent: delta\ndata: payload that crosses sixteen bytes\n\n")
	}
	stream := b[:]
	for _ in 0 ..< 2 {
		testing.expect(t, replay_stream(&p, stream), "warmup feed failed")
	}
	before := track.total_allocation_count
	for _ in 0 ..< 16 {
		testing.expect(t, replay_stream(&p, stream), "steady-state feed failed")
	}
	testing.expect_value(t, track.total_allocation_count, before)
	parser_destroy(&p)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)
}
