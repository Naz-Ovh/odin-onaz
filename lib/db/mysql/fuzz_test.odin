// Persistent packet/compressed/row fuzz corpus and 100k deterministic campaign.
package mysql

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import zstd "onaz:compress/zstd"

@(private)
Fuzz_Seed :: struct {
	name: string,
	data: []u8,
}

@(private)
fuzz_find_corpus_dir :: proc() -> (string, bool) {
	for cand in ([3]string{"lib/db/mysql/testdata/fuzz", "db/mysql/testdata/fuzz", "testdata/fuzz"}) {
		fi, err := os.stat(cand, context.allocator)
		if err == nil {
			ok := fi.type == .Directory
			os.file_info_delete(fi, context.allocator)
			if ok {
				return cand, true
			}
		}
	}
	return "", false
}

@(private)
fuzz_load_seeds :: proc(dir: string) -> (seeds: [dynamic]Fuzz_Seed, ok: bool) {
	infos, derr := os.read_all_directory_by_path(dir, context.allocator)
	if derr != nil {
		return seeds, false
	}
	defer os.file_info_slice_delete(infos, context.allocator)
	for fi in infos {
		if fi.type != .Regular {
			continue
		}
		path := fmt.aprintf("%s/%s", dir, fi.name)
		data, rerr := os.read_entire_file(path, context.allocator)
		delete(path)
		if rerr != nil {
			fuzz_free_seeds(seeds)
			return seeds, false
		}
		append(&seeds, Fuzz_Seed{name = strings.clone(fi.name, context.allocator), data = data})
	}
	return seeds, true
}

@(private)
fuzz_free_seeds :: proc(seeds: [dynamic]Fuzz_Seed) {
	for s in seeds {
		delete(s.name, context.allocator)
		delete(s.data, context.allocator)
	}
	delete(seeds)
}

@(private)
fuzz_feed_wire :: proc(t: ^testing.T, c: ^Core, data: []u8, send: []u8) -> bool {
	pos := 0
	guard := 0
	limit := len(data) * 2 + 16
	for pos < len(data) && guard < limit {
		guard += 1
		consumed, _, _, _ := core_feed(c, data[pos:], send)
		if consumed < 0 || consumed > len(data) - pos {
			testing.expectf(t, false, "invalid consumed %d at %d/%d", consumed, pos, len(data))
			return false
		}
		if consumed == 0 {
			break
		}
		pos += consumed
	}
	return true
}

@(private)
fuzz_after_greeting :: proc(c: ^Core, pkt: []u8, send: []u8) -> bool {
	cfg := Client_Config{user = "u", password = "p", multi_results = true, multi_statements = true}
	if core_init(c, cfg) != .None {
		return false
	}
	sp := test_scramble()
	pl: [256]u8 = {}
	g := build_greeting(pl[:], CAPS_SERVER_ALL, "mysql_native_password", sp[:])
	wire := pack_packet(pkt, g, 0)
	_, _, ev, err := core_feed(c, wire, send)
	return err == .None && ev.kind == Event_Kind.Need_Flush
}

@(private)
fuzz_ready_core :: proc(c: ^Core, pkt: []u8, send: []u8) -> bool {
	if !fuzz_after_greeting(c, pkt, send) {
		return false
	}
	ok_pl: [32]u8 = {}
	okp := make_ok_payload(ok_pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	ok_wire := pack_packet(pkt, okp, 2)
	_, _, ev, err := core_feed(c, ok_wire, send)
	return err == .None && ev.kind == Event_Kind.Ready
}

@(private)
fuzz_zstd_decoder :: proc() -> ^zstd.Decoder {
	dec := new(zstd.Decoder)
	if dec == nil {
		return nil
	}
	zstd.decoder_init(dec, zstd.Decoder_Config{max_window_size = ZSTD_MAX_WINDOW_SIZE}, context.allocator)
	return dec
}

@(private)
fuzz_free_zstd_decoder :: proc(dec: ^zstd.Decoder) {
	if dec == nil {
		return
	}
	zstd.decoder_destroy(dec)
	free(dec)
}

@(private)
fuzz_direct_parsers :: proc(
	data: []u8,
	cols: []Column_Def,
	vals: []Value,
	out: ^[dynamic]u8,
	scratch: ^[dynamic]u8,
	dec: ^zstd.Decoder,
) {
	clear(scratch)
	_, _, _, _ = packet_read(data, 0, scratch)
	_, _ = decode_text_row(data, cols, vals)
	_, _ = decode_binary_row(data, cols, vals)
	if len(data) >= PACKET_HEADER_SIZE {
		h, hok := decode_packet_header(data)
		if hok && h.length <= len(data) - PACKET_HEADER_SIZE {
			body := data[PACKET_HEADER_SIZE:PACKET_HEADER_SIZE + h.length]
			_, _ = decode_text_row(body, cols, vals)
			_, _ = decode_binary_row(body, cols, vals)
			_, _ = parse_column_def(body)
		}
	}
	clear(out)
	_, _, _ = compressed_frame_read(data, out, scratch, .Zlib)
	clear(out)
	_, _, _ = compressed_frame_read(data, out, scratch, .Zstd, dec)
}

@(test)
test_mysql_fuzz_corpus_regression :: proc(t: ^testing.T) {
	dir, found := fuzz_find_corpus_dir()
	if !found {
		testing.expect(t, false, "mysql fuzz corpus directory not found")
		return
	}
	seeds, ok := fuzz_load_seeds(dir)
	if !ok {
		testing.expect(t, false, "failed to load mysql fuzz corpus")
		return
	}
	defer fuzz_free_seeds(seeds)
	testing.expectf(t, len(seeds) >= 15 && len(seeds) <= 30, "unexpected corpus count %d", len(seeds))
	total := 0
	for s in seeds {
		total += len(s.data)
	}
	testing.expectf(t, total < 24 * 1024, "corpus too large: %d bytes", total)
	send: [4096]u8 = {}
	pkt: [1024]u8 = {}
	cols := [5]Column_Def{
		Column_Def{type = .Longlong},
		Column_Def{type = .Varchar},
		Column_Def{type = .Double},
		Column_Def{type = .Tiny},
		Column_Def{type = .Blob, flags = COLUMN_FLAG_UNSIGNED},
	}
	vals: [5]Value = {}
	out := make([dynamic]u8, 0, 0, context.allocator)
	scratch := make([dynamic]u8, 0, 0, context.allocator)
	defer delete(out)
	defer delete(scratch)
	dec := fuzz_zstd_decoder()
	defer fuzz_free_zstd_decoder(dec)
	c: Core
	defer core_destroy(&c)
	for s in seeds {
		_ = core_init(&c, Client_Config{user = "u", password = "p", multi_results = true, multi_statements = true})
		if !fuzz_feed_wire(t, &c, s.data, send[:]) {
			return
		}
		if fuzz_after_greeting(&c, pkt[:], send[:]) {
			if !fuzz_feed_wire(t, &c, s.data, send[:]) {
				return
			}
		}
		if fuzz_ready_core(&c, pkt[:], send[:]) {
			_, _ = write_query(&c, send[:], "SELECT 1")
			if !fuzz_feed_wire(t, &c, s.data, send[:]) {
				return
			}
		}
		if fuzz_ready_core(&c, pkt[:], send[:]) {
			_, _ = write_stmt_execute(&c, send[:], 7, nil, true)
			if !fuzz_feed_wire(t, &c, s.data, send[:]) {
				return
			}
		}
		fuzz_direct_parsers(s.data, cols[:], vals[:], &out, &scratch, dec)
	}
	// A known text result stream must decode rows in the text-waiting context.
	_ = core_init(&c, Client_Config{user = "u", password = "p", multi_results = true})
	if fuzz_ready_core(&c, pkt[:], send[:]) {
		_, _ = write_query(&c, send[:], "SELECT 1")
		row_count := 0
		for s in seeds {
			if s.name != "07_text_result_5cols.seed" {
				continue
			}
			pos := 0
			for pos < len(s.data) {
				consumed, _, ev, err := core_feed(&c, s.data[pos:], send[:])
				testing.expect(t, err == .None && consumed > 0, "text stream seed progress")
				if err != .None || consumed <= 0 {
					break
				}
				if ev.kind == .Text_Row {
					row_count += 1
				}
				pos += consumed
			}
		}
		testing.expect_value(t, row_count, 3)
	}
}

@(private)
fuzz_next :: proc(s: ^u64) -> u64 {
	x := s^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	s^ = x
	return x
}

@(private)
fuzz_fill_random :: proc(buf: []u8, state: ^u64) {
	for i in 0 ..< len(buf) {
		buf[i] = u8(fuzz_next(state) >> 32)
	}
}

@(private)
fuzz_mutate :: proc(work: []u8, base: []u8, state: ^u64, iter: int) -> int {
	n := min(len(base), len(work))
	copy(work[:n], base)
	if iter % 7 == 0 {
		n = int(fuzz_next(state) % 400) + 1
		fuzz_fill_random(work[:n], state)
		if n >= 5 && iter % 14 == 0 {
			h := int(fuzz_next(state) % u64(n - 3))
			work[0] = u8(h)
			work[1] = u8(h >> 8)
			work[2] = u8(h >> 16)
			work[3] = 0
		}
		return n
	}
	muts := int(fuzz_next(state) % 4) + 1
	for _ in 0 ..< muts {
		if n == 0 {
			break
		}
		idx := int(fuzz_next(state) % u64(n))
		switch fuzz_next(state) & 3 {
		case 0:
			work[idx] ~= u8(fuzz_next(state) >> 40)
		case 1:
			work[idx] = u8(fuzz_next(state) >> 32)
		case 2:
			work[idx] = 0xff
		case 3:
			if n > 2 {
				n = idx + 1
			}
		}
	}
	return n
}

@(private)
fuzz_ready_variant :: proc(c: ^Core, greet_wire: []u8, ok_wire: []u8, send: []u8) -> bool {
	cfg := Client_Config{user = "u", password = "p", multi_results = true, multi_statements = true}
	if core_init(c, cfg) != .None {
		return false
	}
	_, _, _, gerr := core_feed(c, greet_wire, send)
	if gerr != .None {
		return false
	}
	_, _, ev, oerr := core_feed(c, ok_wire, send)
	return oerr == .None && ev.kind == .Ready
}

@(test)
test_mysql_fuzz_100k_campaign :: proc(t: ^testing.T) {
	dir, found := fuzz_find_corpus_dir()
	if !found {
		testing.expect(t, false, "mysql fuzz corpus directory not found")
		return
	}
	seeds, ok := fuzz_load_seeds(dir)
	if !ok || len(seeds) == 0 {
		testing.expect(t, false, "failed to load mysql fuzz corpus")
		return
	}
	defer fuzz_free_seeds(seeds)
	send: [4096]u8 = {}
	sp := test_scramble()
	gpl: [256]u8 = {}
	g := build_greeting(gpl[:], CAPS_SERVER_ALL, "mysql_native_password", sp[:])
	greet_buf: [512]u8 = {}
	greet_wire := pack_packet(greet_buf[:], g, 0)
	ok_pl: [32]u8 = {}
	okp := make_ok_payload(ok_pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	ok_buf: [64]u8 = {}
	ok_wire := pack_packet(ok_buf[:], okp, 2)
	cols := [5]Column_Def{
		Column_Def{type = .Longlong},
		Column_Def{type = .Varchar},
		Column_Def{type = .Double},
		Column_Def{type = .Tiny},
		Column_Def{type = .Blob},
	}
	vals: [5]Value = {}
	out := make([dynamic]u8, 0, 0, context.allocator)
	scratch := make([dynamic]u8, 0, 0, context.allocator)
	defer delete(out)
	defer delete(scratch)
	dec := fuzz_zstd_decoder()
	defer fuzz_free_zstd_decoder(dec)
	work: [1024]u8 = {}
	frame: [1024]u8 = {}
	state: u64 = 0x123456789abcdef
	c: Core
	defer core_destroy(&c)
	completed := 0
	for iter in 0 ..< 100_000 {
		r := fuzz_next(&state)
		base := seeds[int(r % u64(len(seeds)))].data
		n := fuzz_mutate(work[:], base, &state, iter)
		mode := iter % 5
		consumed := 0
		if mode <= 2 {
			cfg := Client_Config{
				user = "u",
				password = "p",
				multi_results = true,
				multi_statements = true,
				compress_zlib = mode == 2 || (iter & 2) != 0,
			}
			_ = core_init(&c, cfg)
			if mode == 2 {
				_, _, _, _ = core_feed(&c, greet_wire, send[:])
			}
			consumed, _, _, _ = core_feed(&c, work[:n], send[:])
		} else if fuzz_ready_variant(&c, greet_wire, ok_wire, send[:]) {
			if mode == 3 {
				_, _ = write_query(&c, send[:], "SELECT 1")
			} else {
				_, _ = write_stmt_execute(&c, send[:], 7, nil, true)
			}
			consumed, _, _, _ = core_feed(&c, work[:n], send[:])
		}
		if consumed < 0 || consumed > n {
			testing.expectf(t, false, "campaign invalid consumed %d for n=%d", consumed, n)
			break
		}
		_, _ = decode_text_row(work[:n], cols[:], vals[:])
		_, _ = decode_binary_row(work[:n], cols[:], vals[:])
		if iter % 8 == 0 && n > 7 {
			copy(frame[:n], work[:n])
			cl := int(fuzz_next(&state) % u64(n - 7 + 1))
			ul := int(fuzz_next(&state) % 512)
			if iter % 16 == 0 {
				ul = 0
			}
			frame[0] = u8(cl)
			frame[1] = u8(cl >> 8)
			frame[2] = u8(cl >> 16)
			frame[3] = 0
			frame[4] = u8(ul)
			frame[5] = u8(ul >> 8)
			frame[6] = u8(ul >> 16)
			clear(&out)
			_, _, _ = compressed_frame_read(frame[:7 + cl], &out, &scratch, .Zlib)
			clear(&out)
			_, _, _ = compressed_frame_read(frame[:7 + cl], &out, &scratch, .Zstd, dec)
		}
		completed += 1
	}
	testing.expect_value(t, completed, 100_000)
}
