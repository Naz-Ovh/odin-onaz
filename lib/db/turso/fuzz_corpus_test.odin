// Deterministic corpus replay and mutation campaign for corrupted storage/SQL.
package turso

import "base:runtime"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

FUZZ_DEFAULT_ITERS :: 500

Fuzz_Seed_Kind :: enum {
	Db,
	Wal,
	Sql,
}

Fuzz_Seed :: struct {
	name: string,
	kind: Fuzz_Seed_Kind,
	data: []u8,
}

@(private)
_fuzz_seed_kind :: proc(name: string) -> (kind: Fuzz_Seed_Kind, ok: bool) {
	if strings.has_suffix(name, ".db") {
		return .Db, true
	}
	if strings.has_suffix(name, ".wal") {
		return .Wal, true
	}
	if strings.has_suffix(name, ".sql") {
		return .Sql, true
	}
	return .Db, false
}

@(private)
_fuzz_seeds_destroy :: proc(seeds: []Fuzz_Seed, allocator: runtime.Allocator) {
	for s in seeds {
		if len(s.name) > 0 {
			delete(s.name, allocator)
		}
		if s.data != nil {
			delete(s.data, allocator)
		}
	}
	if seeds != nil {
		delete(seeds, allocator)
	}
}

@(private)
_fuzz_sort_seeds :: proc(seeds: []Fuzz_Seed) {
	for i := 1; i < len(seeds); i += 1 {
		v := seeds[i]
		j := i
		for j > 0 && seeds[j - 1].name > v.name {
			seeds[j] = seeds[j - 1]
			j -= 1
		}
		seeds[j] = v
	}
}

@(private, require_results)
_fuzz_load_seeds :: proc(allocator: runtime.Allocator) -> (seeds: []Fuzz_Seed, ok: bool) {
	dir := "lib/db/turso/testdata/fuzz"
	if !os.exists(dir) {
		dir = "db/turso/testdata/fuzz"
	}
	if !os.exists(dir) {
		dir = "testdata/fuzz"
	}
	if !os.exists(dir) {
		return nil, false
	}
	infos, derr := os.read_all_directory_by_path(dir, allocator)
	if derr != nil {
		return nil, false
	}
	defer os.file_info_slice_delete(infos, allocator)
	out: [dynamic]Fuzz_Seed
	out.allocator = allocator
	good := false
	defer if !good {
		for s in out {
			if len(s.name) > 0 {
				delete(s.name, allocator)
			}
			if s.data != nil {
				delete(s.data, allocator)
			}
		}
		delete(out)
	}
	for info in infos {
		kind, kind_ok := _fuzz_seed_kind(info.name)
		if !kind_ok {
			continue
		}
		path, perr := strings.concatenate({dir, "/", info.name}, allocator)
		if perr != nil {
			return nil, false
		}
		data, rerr := os.read_entire_file_from_path(path, allocator)
		delete(path, allocator)
		if rerr != nil {
			return nil, false
		}
		name, cerr := strings.clone(info.name, allocator)
		if cerr != nil {
			delete(data, allocator)
			return nil, false
		}
		if _, aerr := append(&out, Fuzz_Seed{name = name, kind = kind, data = data}); aerr != nil {
			delete(name, allocator)
			delete(data, allocator)
			return nil, false
		}
	}
	_fuzz_sort_seeds(out[:])
	good = true
	return out[:], true
}

@(private)
_fuzz_minimal_db :: proc(allocator: runtime.Allocator) -> []u8 {
	buf, aerr := make([]u8, 512, allocator)
	if aerr != nil {
		return nil
	}
	h := header_default_new(512)
	h.write_version = 2
	h.read_version = 2
	h.database_size = 1
	if herr := header_encode(h, buf[:HEADER_SIZE]); herr != .None {
		delete(buf, allocator)
		return nil
	}
	buf[HEADER_SIZE] = PAGE_TYPE_TABLE_LEAF
	buf[HEADER_SIZE + 5] = 0x02
	buf[HEADER_SIZE + 6] = 0x00
	return buf
}

@(private)
_fuzz_scan_root :: proc(c: ^Conn, root: u32, allocator: runtime.Allocator) {
	cursor: BTree_Cursor
	if table_cursor(c, &cursor, root) != .None {
		return
	}
	scratch: []u8 = nil
	defer if scratch != nil {
		delete(scratch, allocator)
	}
	step := cursor_first(&cursor)
	count := 0
	for step == .None && count < 64 {
		psize, perr := cursor_payload_size(&cursor)
		if perr != .None {
			break
		}
		need := int(psize)
		if need > len(scratch) {
			if scratch != nil {
				delete(scratch, allocator)
				scratch = nil
			}
			fresh, aerr := make([]u8, need, allocator)
			if aerr != nil {
				break
			}
			scratch = fresh
		}
		_, plerr := cursor_payload(&cursor, scratch)
		if plerr != .None {
			break
		}
		count += 1
		step = cursor_next(&cursor)
	}
}

@(private)
_fuzz_try_db :: proc(data: []u8, allocator: runtime.Allocator) {
	h, herr := parse_header(data)
	if herr != .None {
		return
	}
	if h.page_size > 4096 {
		return
	}
	c, oerr := open_memory(data, nil, false, allocator)
	if oerr != .None {
		return
	}
	defer close(c)
	rows, serr := read_schema(c, allocator)
	if serr != .None {
		return
	}
	defer schema_rows_destroy(rows, allocator)
	for row in rows {
		if row.object_type == "table" && row.root_page > 0 {
			_fuzz_scan_root(c, row.root_page, allocator)
		}
	}
}

@(private)
_fuzz_try_wal :: proc(
	data: []u8,
	minimal_db: []u8,
	open_conn: bool,
	allocator: runtime.Allocator,
) {
	idx, werr := wal_scan(data, allocator)
	if werr == .None {
		if idx.has_header {
			for p in u32(1) ..= 4 {
				_, _ = wal_index_lookup(&idx, p)
			}
		}
		wal_index_destroy(&idx)
	}
	if !open_conn || len(minimal_db) == 0 {
		return
	}
	c, oerr := open_memory(minimal_db, data, false, allocator)
	if oerr != .None {
		return
	}
	defer close(c)
	rows, serr := read_schema(c, allocator)
	if serr == .None {
		schema_rows_destroy(rows, allocator)
	}
}

@(private)
_fuzz_try_sql_parse :: proc(data: []u8) {
	ast: AST
	if ast_init(&ast, context.allocator) != .None {
		return
	}
	defer ast_destroy(&ast)
	_, _ = parse_sql(string(data), &ast)
}

@(private)
_fuzz_try_sql_exec :: proc(data: []u8, allocator: runtime.Allocator) {
	c: Conn
	if open_memory_rw(&c, allocator) != .None {
		return
	}
	defer close(&c)
	_ = exec(&c, string(data), allocator)
}

@(private)
_fuzz_env_iters :: proc() -> int {
	raw, found := os.lookup_env("ONAZ_FUZZ_TURSO_ITERS", context.allocator)
	if !found || len(raw) == 0 {
		if found {
			delete(raw, context.allocator)
		}
		return FUZZ_DEFAULT_ITERS
	}
	defer delete(raw, context.allocator)
	n, ok := strconv.parse_i64(raw, 10)
	if !ok || n < 0 {
		return FUZZ_DEFAULT_ITERS
	}
	if n > i64(10_000_000) {
		return 10_000_000
	}
	return int(n)
}

@(private)
_fuzz_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(test)
test_turso_fuzz_corpus :: proc(t: ^testing.T) {
	seeds, ok := _fuzz_load_seeds(context.allocator)
	defer _fuzz_seeds_destroy(seeds, context.allocator)
	testing.expect(t, ok, "fuzz corpus directory must load")
	if !ok {
		return
	}
	testing.expectf(t, len(seeds) >= 24, "expected >= 24 fuzz seeds, got %d", len(seeds))
	minimal := _fuzz_minimal_db(context.allocator)
	defer delete(minimal, context.allocator)
	testing.expect(t, minimal != nil, "minimal db allocation")
	for seed in seeds {
		switch seed.kind {
		case .Db:
			_fuzz_try_db(seed.data, context.allocator)
		case .Wal:
			_fuzz_try_wal(seed.data, minimal, true, context.allocator)
		case .Sql:
			_fuzz_try_sql_parse(seed.data)
			_fuzz_try_sql_exec(seed.data, context.allocator)
		}
	}
}

@(test)
test_turso_fuzz_campaign :: proc(t: ^testing.T) {
	iters := _fuzz_env_iters()
	seeds, ok := _fuzz_load_seeds(context.allocator)
	defer _fuzz_seeds_destroy(seeds, context.allocator)
	testing.expect(t, ok && len(seeds) > 0, "fuzz campaign seeds must load")
	if !ok || len(seeds) == 0 {
		return
	}
	minimal := _fuzz_minimal_db(context.allocator)
	defer delete(minimal, context.allocator)
	max_len := 1
	for s in seeds {
		if len(s.data) > max_len {
			max_len = len(s.data)
		}
	}
	scratch, aerr := make([]u8, max_len, context.allocator)
	if aerr != nil {
		testing.expect(t, false, "scratch allocation failed")
		return
	}
	defer delete(scratch, context.allocator)
	rng: u64 = 0x9e3779b97f4a7c15
	ran := 0
	for _ in 0 ..< iters {
		r := _fuzz_next(&rng)
		seed := seeds[int(r % u64(len(seeds)))]
		n := len(seed.data)
		if n > len(scratch) {
			n = len(scratch)
		}
		copy(scratch[:n], seed.data[:n])
		muts := 1 + int((r >> 32) % 5)
		for _ in 0 ..< muts {
			if n == 0 {
				break
			}
			rr := _fuzz_next(&rng)
			pos := int(rr % u64(n))
			if (rr & 7) == 0 {
				scratch[pos] ~= u8(1) << u8((rr >> 8) & 7)
			} else {
				scratch[pos] = u8(rr >> 24)
			}
		}
		if (r & 0xff) < 24 && n > 1 {
			tr := _fuzz_next(&rng)
			n = 1 + int(tr % u64(n))
		}
		switch seed.kind {
		case .Db:
			_fuzz_try_db(scratch[:n], context.allocator)
		case .Wal:
			_fuzz_try_wal(scratch[:n], minimal, (r & 3) == 0, context.allocator)
		case .Sql:
			if (r & 3) == 0 {
				_fuzz_try_sql_exec(scratch[:n], context.allocator)
			} else {
				_fuzz_try_sql_parse(scratch[:n])
			}
		}
		ran += 1
	}
	testing.expect_value(t, ran, iters)
}
