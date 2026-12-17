package mysql

import "core:testing"

@(test)
test_corrupt_packet_fuzz :: proc(t: ^testing.T) {
	seed: u64 = 0x123456789abcdef
	rnd :: proc(s: ^u64) -> u64 {
		x := s^
		x ~= x << 13
		x ~= x >> 7
		x ~= x << 17
		s^ = x
		return x
	}
	sp := test_scramble()
	base_greeting_pl: [256]u8 = {}
	base_greeting := build_greeting(base_greeting_pl[:], CAPS_SERVER_ALL, "mysql_native_password", sp[:])
	base_pkt: [512]u8 = {}
	base_wire := pack_packet(base_pkt[:], base_greeting, 0)
	base_bytes := make([]u8, len(base_wire), context.allocator)
	defer delete(base_bytes)
	copy(base_bytes, base_wire)
	cols := [2]Column_Def{
		Column_Def{type = .Longlong},
		Column_Def{type = .Blob, flags = COLUMN_FLAG_UNSIGNED},
	}
	vals: [2]Value = {}
	random_buf: [256]u8 = {}
	for iter in 0 ..< 600 {
		n := int(rnd(&seed) % 220) + 1
		for i in 0 ..< n {
			random_buf[i] = u8(rnd(&seed))
		}
		if iter & 1 == 0 {
			// Mutate valid greeting wire bytes.
			mut_len := min(len(base_bytes), n)
			copy(random_buf[:mut_len], base_bytes[:mut_len])
			mut_i := int(rnd(&seed) % u64(mut_len))
			random_buf[mut_i] ~= u8(rnd(&seed))
		}
		c: Core
		cfg := Client_Config{user = "u", password = "p", compress_zlib = (iter & 2) != 0,
			multi_results = true, multi_statements = true}
		_ = core_init(&c, cfg)
		send: [256]u8 = {}
		_, _, _, _ = core_feed(&c, random_buf[:n], send[:])
		_, _ = decode_binary_row(random_buf[:n], cols[:], vals[:])
		_, _ = decode_text_row(random_buf[:n], cols[:], vals[:])
		_, _, _, _ = packet_read(random_buf[:n], 0, &c.msg_buf)
		core_destroy(&c)
		// Also fuzz a valid handshake followed by corrupt reply bytes.
		_ = core_init(&c, cfg)
		_, _, _, _ = core_feed(&c, base_wire, send[:])
		_, _, _, _ = core_feed(&c, random_buf[:n], send[:])
		core_destroy(&c)
	}
	// Fuzz compressed frames without crashing.
	out := make([dynamic]u8, 0, 0, context.allocator)
	scratch := make([dynamic]u8, 0, 0, context.allocator)
	defer delete(out)
	defer delete(scratch)
	for _ in 0 ..< 200 {
		n := int(rnd(&seed) % 200) + 1
		for i in 0 ..< n {
			random_buf[i] = u8(rnd(&seed))
		}
		clear(&out)
		clear(&scratch)
		_, _, _ = compressed_frame_read(random_buf[:n], &out, &scratch, .Zlib)
	}
}
