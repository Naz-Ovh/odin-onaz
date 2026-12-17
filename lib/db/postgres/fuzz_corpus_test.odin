// Persistent backend-parser fuzz corpus replay and 100k deterministic campaign.
package postgres

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(private)
Fuzz_Seed :: struct {
	name: string,
	data: []u8,
}

@(private)
fuzz_find_corpus_dir :: proc() -> (string, bool) {
	for cand in ([3]string{"lib/db/postgres/testdata/fuzz", "db/postgres/testdata/fuzz", "testdata/fuzz"}) {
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
fuzz_feed_script :: proc(t: ^testing.T, c: ^Core, data: []u8, send: []u8) -> (processed: int, ok: bool) {
	pos := 0
	guard := 0
	limit := len(data) * 2 + 16
	for pos < len(data) && guard < limit {
		guard += 1
		consumed, _, _, _ := core_feed(c, data[pos:], send)
		if consumed < 0 || consumed > len(data) - pos {
			testing.expectf(t, false, "invalid consumed %d at %d/%d", consumed, pos, len(data))
			return processed, false
		}
		if consumed == 0 {
			break
		}
		processed += consumed
		pos += consumed
	}
	return processed, true
}

@(private)
fuzz_replay_state :: proc(t: ^testing.T, c: ^Core, data: []u8, send: []u8, state: Core_State) -> bool {
	core_reset(c)
	if core_init(c) != .None {
		testing.expect(t, false, "core_init failed")
		return false
	}
	c.state = state
	_, ok := fuzz_feed_script(t, c, data, send)
	return ok
}

@(test)
test_postgres_fuzz_corpus_regression :: proc(t: ^testing.T) {
	dir, found := fuzz_find_corpus_dir()
	if !found {
		testing.expect(t, false, "postgres fuzz corpus directory not found")
		return
	}
	seeds, ok := fuzz_load_seeds(dir)
	if !ok {
		testing.expect(t, false, "failed to load postgres fuzz corpus")
		return
	}
	defer fuzz_free_seeds(seeds)
	testing.expectf(t, len(seeds) >= 15 && len(seeds) <= 30, "unexpected corpus count %d", len(seeds))
	total := 0
	for s in seeds {
		total += len(s.data)
	}
	testing.expectf(t, total < 24 * 1024, "corpus too large: %d bytes", total)
	send := make([]u8, 1024)
	defer delete(send)
	c: Core
	defer core_reset(&c)
	saw_desc, saw_row, saw_err, saw_copy := false, false, false, false
	for s in seeds {
		if !fuzz_replay_state(t, &c, s.data, send, .Startup_Sent) {
			return
		}
		if !fuzz_replay_state(t, &c, s.data, send, .Ready) {
			return
		}
		if s.name == "06_row_desc_2cols.seed" {
			core_reset(&c)
			_ = core_init(&c)
			c.state = .Ready
			consumed, _, ev, err := core_feed(&c, s.data, send)
			testing.expect(t, err == .None && consumed == len(s.data) && ev.kind == .Row_Description && len(ev.columns) == 2, "row description seed")
			saw_desc = ev.kind == .Row_Description
		} else if s.name == "08_data_row_text.seed" {
			core_reset(&c)
			_ = core_init(&c)
			c.state = .Ready
			consumed, _, ev, err := core_feed(&c, s.data, send)
			testing.expect(t, err == .None && consumed == len(s.data) && ev.kind == .Data_Row && len(ev.fields) == 3, "text row seed")
			saw_row = ev.kind == .Data_Row
		} else if s.name == "13_error_notice.seed" {
			core_reset(&c)
			_ = core_init(&c)
			c.state = .Ready
			_, _, ev, err := core_feed(&c, s.data, send)
			testing.expect(t, ev.kind == .Server_Error && err == .Server_Error, "error seed")
			saw_err = ev.kind == .Server_Error
		} else if s.name == "15_copy_stream.seed" {
			core_reset(&c)
			_ = core_init(&c)
			c.state = .Ready
			_, _, ev, err := core_feed(&c, s.data, send)
			testing.expect(t, err == .None && ev.kind == .Copy_In_Response, "copy seed")
			saw_copy = ev.kind == .Copy_In_Response
		}
	}
	testing.expect(t, saw_desc && saw_row && saw_err && saw_copy, "corpus event coverage")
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
		n = int(fuzz_next(state) % 512) + 1
		fuzz_fill_random(work[:n], state)
		if n >= 5 && iter % 14 == 0 {
			types := "RKSvZTDCEtGHIAcd123tns"
			work[0] = types[int(fuzz_next(state) % u64(len(types)))]
			blen := int(fuzz_next(state) % u64(n - 1))
			if blen < 4 {
				blen = 4
			}
			work[1] = u8(blen >> 24)
			work[2] = u8(blen >> 16)
			work[3] = u8(blen >> 8)
			work[4] = u8(blen)
			n = min(n, 1 + blen)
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

@(test)
test_postgres_fuzz_100k_campaign :: proc(t: ^testing.T) {
	dir, found := fuzz_find_corpus_dir()
	if !found {
		testing.expect(t, false, "postgres fuzz corpus directory not found")
		return
	}
	seeds, ok := fuzz_load_seeds(dir)
	if !ok || len(seeds) == 0 {
		testing.expect(t, false, "failed to load postgres fuzz corpus")
		return
	}
	defer fuzz_free_seeds(seeds)
	send := make([]u8, 1024)
	defer delete(send)
	work: [1024]u8 = {}
	state: u64 = 0x123456789abcdef
	c: Core
	defer core_reset(&c)
	completed := 0
	for iter in 0 ..< 100_000 {
		r := fuzz_next(&state)
		seed := seeds[int(r % u64(len(seeds)))].data
		n := fuzz_mutate(work[:], seed, &state, iter)
		if core_init(&c) != .None {
			testing.expect(t, false, "core_init failed")
			break
		}
		c.state = .Startup_Sent if iter % 3 == 0 else .Ready
		consumed, _, _, _ := core_feed(&c, work[:n], send)
		if consumed < 0 || consumed > n {
			testing.expectf(t, false, "campaign invalid consumed %d for n=%d", consumed, n)
			break
		}
		completed += 1
	}
	testing.expect_value(t, completed, 100_000)
}
