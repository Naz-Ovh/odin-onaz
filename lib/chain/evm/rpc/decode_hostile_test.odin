package evm_rpc

import "core:mem"
import "core:strings"
import "core:testing"

@(private)
Hostile_Shape :: struct {
	name:   string,
	prefix: string,
	suffix: string,
}

@(private)
HOSTILE_ZEROS :: "0000000000000000000000000000000000000000"

// hostile_shapes put the hostile array where the outer fields are already valid.
@(private, rodata)
hostile_shapes := [?]Hostile_Shape{
	{"block", `{"parentHash":"0x` + HOSTILE_ZEROS + `000000000000000000000000","timestamp":"0x1","gasLimit":"0x1","gasUsed":"0x1","miner":"0x` + HOSTILE_ZEROS + `","transactions":[`, `]}`},
	{"logs", `[`, `]`},
	{"topics", `[{"address":"0x` + HOSTILE_ZEROS + `","data":"0x","topics":[`, `]}]`},
	{"base fees", `{"oldestBlock":"0x1","gasUsedRatio":[0.5],"baseFeePerGas":[`, `]}`},
	{"rewards", `{"oldestBlock":"0x1","gasUsedRatio":[0.5],"baseFeePerGas":[1,1],"reward":[`, `]}`},
}

@(private, require_results)
hostile_decode :: proc(shape: int, raw: string, allocator: mem.Allocator) -> Error {
	switch shape {
	case 0:
		block, err := decode_result_block(raw, allocator)
		if b, ok := block.?; ok {
			block_header_destroy(&b, allocator)
		}
		return err
	case 1, 2:
		logs, err := decode_result_logs(raw, allocator)
		logs_destroy(&logs, allocator)
		return err
	}
	history, err := decode_result_fee_history(raw, 1024, 1, allocator)
	fee_history_destroy(&history, allocator)
	return err
}

// A reply full of tiny elements that cannot be valid must not reserve memory for
// them as if they were: the peak stays within a small multiple of the reply.
@(test)
test_decode_hostile_reply_memory :: proc(t: ^testing.T) {
	elements := [?]string{`{}`, `1`, `""`, `[]`, `null`, ``}
	sizes := [?]int{31 * 1024, 1024 * 1024}
	for shape, shape_index in hostile_shapes {
		for elem in elements {
			for size in sizes {
				b := strings.builder_make(0, size)
				defer strings.builder_destroy(&b)
				strings.write_string(&b, shape.prefix)
				strings.write_string(&b, elem)
				for len(b.buf) + len(elem) + len(shape.suffix) + 1 <= size {
					strings.write_byte(&b, ',')
					strings.write_string(&b, elem)
				}
				strings.write_string(&b, shape.suffix)

				track: mem.Tracking_Allocator
				mem.tracking_allocator_init(&track, context.allocator)
				defer mem.tracking_allocator_destroy(&track)
				err := hostile_decode(shape_index, strings.to_string(b), mem.tracking_allocator(&track))
				testing.expectf(t, err != nil, "%s of %q was accepted", shape.name, elem)
				testing.expectf(
					t,
					track.peak_memory_allocated <= i64(3 * size),
					"%s of %q: peak %d for a %d byte reply",
					shape.name, elem, track.peak_memory_allocated, size,
				)
				testing.expect_value(t, track.current_memory_allocated, 0)
				testing.expect_value(t, len(track.bad_free_array), 0)
			}
		}
	}
}

// The shortest valid elements still decode: the preallocation limit never cuts them.
@(test)
test_decode_shortest_valid_elements :: proc(t: ^testing.T) {
	HASH :: `"0x` + HOSTILE_ZEROS + `000000000000000000000000"`
	LOG :: `{"address":"0x` + HOSTILE_ZEROS + `","topics":[],"data":"0x"}`
	TX :: `{"hash":` + HASH + `,"from":"0x` + HOSTILE_ZEROS + `","nonce":0,"value":0,"gas":0,"input":"0x"}`
	testing.expect_value(t, len(HASH), 68)
	testing.expect_value(t, len(LOG), 80)
	testing.expect_value(t, len(TX), 170)
	allocator := context.allocator
	for count in ([?]int{1, 9, 40, 300}) {
		join :: proc(prefix, elem, suffix: string, count: int) -> string {
			b := strings.builder_make()
			strings.write_string(&b, prefix)
			for i in 0 ..< count {
				if i > 0 {
					strings.write_byte(&b, ',')
				}
				strings.write_string(&b, elem)
			}
			strings.write_string(&b, suffix)
			return strings.to_string(b)
		}
		logs_raw := join("[", LOG, "]", count)
		defer delete(logs_raw)
		logs, lerr := decode_result_logs(logs_raw, allocator)
		testing.expect(t, lerr == nil && len(logs) == count)
		logs_destroy(&logs, allocator)

		topics_raw := join(hostile_shapes[2].prefix, HASH, hostile_shapes[2].suffix, count)
		defer delete(topics_raw)
		topics, terr := decode_result_logs(topics_raw, allocator)
		testing.expect(t, terr == nil && len(topics) == 1 && len(topics[0].topics) == count)
		logs_destroy(&topics, allocator)

		for elem in ([?]string{HASH, TX}) {
			block_raw := join(hostile_shapes[0].prefix, elem, hostile_shapes[0].suffix, count)
			defer delete(block_raw)
			block, berr := decode_result_block(block_raw, allocator)
			b, ok := block.?
			testing.expect(t, berr == nil && ok)
			testing.expect_value(t, len(b.transactions) + len(b.transaction_hashes), count)
			block_header_destroy(&b, allocator)
		}
	}
}

// A list inside each log must not reserve memory for the rest of the reply: an
// arena keeps every reservation, so the total has to stay near the reply size.
@(test)
test_decode_nested_list_total_memory :: proc(t: ^testing.T) {
	LOGS :: 200
	TOPICS :: 17
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_byte(&b, '[')
	for i in 0 ..< LOGS {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, `{"address":"0x` + HOSTILE_ZEROS + `","data":"0x","topics":[`)
		for j in 0 ..< TOPICS {
			if j > 0 {
				strings.write_byte(&b, ',')
			}
			strings.write_string(&b, `"0x` + HOSTILE_ZEROS + `000000000000000000000000"`)
		}
		strings.write_string(&b, `]}`)
	}
	strings.write_byte(&b, ']')
	raw := strings.to_string(b)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)
	logs, err := decode_result_logs(raw, allocator)
	testing.expect(t, err == nil && len(logs) == LOGS && len(logs[LOGS - 1].topics) == TOPICS)
	testing.expectf(
		t,
		track.total_memory_allocated <= i64(3 * len(raw)),
		"reserved %d bytes in total for a %d byte reply", track.total_memory_allocated, len(raw),
	)
	logs_destroy(&logs, allocator)
	testing.expect_value(t, track.current_memory_allocated, 0)
}
