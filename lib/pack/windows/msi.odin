// Windows Installer (.msi) database writer: persistent table streams,
// string pool, `_Tables` and `_Columns` catalogs, 6-bit packed stream
// names, binary cell streams, and `\5SummaryInformation`.
package pack_windows

import "core:encoding/endian"
import "core:fmt"
import "core:sort"
import "core:strconv"
import "core:strings"
import pack "onaz:pack/core"

MSI_CODEPAGE :: u16(1252)

// {000C1084-0000-0000-C000-000000000046}: Windows Installer package CLSID.
MSI_CLSID := [16]u8{
	0x84, 0x10, 0x0C, 0x00, 0, 0, 0, 0, 0xC0, 0, 0, 0, 0, 0, 0, 0x46,
}

Msi_Val_Kind :: enum u8 {
	Null = 0,
	Int,
	Str,
	Binary,
}

Msi_Value :: struct {
	kind: Msi_Val_Kind,
	ival: i32,
	sval: string,
	bval: []u8,
}

@(require_results)
msi_null :: proc() -> Msi_Value {
	return Msi_Value{kind = .Null}
}

@(require_results)
msi_i :: proc(v: i32) -> Msi_Value {
	return Msi_Value{kind = .Int, ival = v}
}

@(require_results)
msi_s :: proc(text: string) -> Msi_Value {
	if len(text) == 0 {
		return Msi_Value{kind = .Null}
	}
	return Msi_Value{kind = .Str, sval = text}
}

@(require_results)
msi_bin :: proc(data: []u8) -> Msi_Value {
	return Msi_Value{kind = .Binary, bval = data}
}

Msi_Col_Kind :: enum u8 {
	Str = 0,
	I2,
	I4,
	Binary,
}

Msi_Column :: struct {
	name:        string,
	kind:        Msi_Col_Kind,
	max_len:     u8,
	localizable: bool,
	nullable:    bool,
	key:         bool,
}

Msi_Col_Def :: struct {
	name: string,
	spec: string,
}

Msi_Table :: struct {
	name:    string,
	columns: []Msi_Column,
	rows:    [dynamic][]Msi_Value,
	always:  bool,
}

Msi_Summary :: struct {
	title:      string,
	subject:    string,
	author:     string,
	keywords:   string,
	comments:   string,
	template:   string,
	revision:   string,
	page_count: i32,
	word_count: i32,
	app:        string,
	time:       u64,
}

Msi_Extra_Stream :: struct {
	name: string,
	data: []u8,
}

Msi_Database :: struct {
	tables:  []Msi_Table,
	summary: Msi_Summary,
	streams: []Msi_Extra_Stream,
}

// msi_table_make creates a table from MSI column notation (`s72`, `S255`, `l0`, `i2`, `I4`, `v0`).
@(require_results)
msi_table_make :: proc(name: string, keys: int, defs: []Msi_Col_Def, always := false, allocator := context.temp_allocator) -> Msi_Table {
	cols := make([]Msi_Column, len(defs), allocator)
	for d, i in defs {
		cols[i] = parse_column_def(d.name, d.spec, i < keys)
	}
	rows := make([dynamic][]Msi_Value, 0, 16, allocator)
	return Msi_Table{name = name, columns = cols, rows = rows, always = always}
}

@(private = "file")
parse_column_def :: proc(name, spec: string, key: bool) -> Msi_Column {
	letter := spec[0]
	nullable := letter >= 'A' && letter <= 'Z'
	low := letter + 32 if nullable else letter
	sz, _ := strconv.parse_int(spec[1:])
	kind := Msi_Col_Kind.Str
	localizable := low == 'l'
	max_len := u8(sz)
	switch low {
	case 'i':
		kind = .I2 if sz == 2 else .I4
		max_len = 0
	case 'v':
		kind = .Binary
		max_len = 0
	}
	return Msi_Column{name = name, kind = kind, max_len = max_len, localizable = localizable, nullable = nullable, key = key}
}

@(private = "file")
col_type_bits :: proc(c: Msi_Column) -> u16 {
	bits := u16(0)
	switch c.kind {
	case .Str:
		bits = 0x0D00 | u16(c.max_len) | (0x0200 if c.localizable else 0)
	case .I2:
		bits = 0x0502
	case .I4:
		bits = 0x0104
	case .Binary:
		bits = 0x0900
	}
	if c.nullable {
		bits |= 0x1000
	}
	if c.key {
		bits |= 0x2000
	}
	return bits
}

// msi_table_add_row validates and appends one row to tbl.
@(require_results)
msi_table_add_row :: proc(tbl: ^Msi_Table, vals: []Msi_Value, allocator := context.temp_allocator) -> pack.Error {
	if len(vals) != len(tbl.columns) {
		return .Bad_Input
	}
	for v, idx in vals {
		col := tbl.columns[idx]
		if !validate_cell(v, col) {
			return .Bad_Input
		}
	}
	copied, aerr := make([]Msi_Value, len(vals), allocator)
	if aerr != nil {
		return .Alloc_Failed
	}
	copy(copied, vals)
	append(&tbl.rows, copied)
	return .None
}

@(private = "file")
validate_cell :: proc(v: Msi_Value, c: Msi_Column) -> bool {
	switch v.kind {
	case .Null:
		return c.nullable
	case .Int:
		if c.kind == .I2 {
			return v.ival >= -32767 && v.ival <= 32767
		}
		return c.kind == .I4
	case .Str:
		if c.kind != .Str {
			return false
		}
		for i in 0 ..< len(v.sval) {
			if v.sval[i] >= 0x80 {
				return false
			}
		}
		return c.max_len == 0 || len(v.sval) <= int(c.max_len)
	case .Binary:
		return c.kind == .Binary
	}
	return false
}

// msi_encode_name packs ASCII `[0-9A-Za-z._]` characters into 6-bit MSI stream name UTF-16 code units.
@(require_results)
msi_encode_name :: proc(name: string, table: bool, allocator := context.temp_allocator) -> []u16 {
	mime :: proc(c: u16) -> (u16, bool) {
		if c >= '0' && c <= '9' {
			return c - '0', true
		}
		if c >= 'A' && c <= 'Z' {
			return c - 'A' + 10, true
		}
		if c >= 'a' && c <= 'z' {
			return c - 'a' + 36, true
		}
		if c == '.' {
			return 62, true
		}
		if c == '_' {
			return 63, true
		}
		return 0, false
	}

	out := make([dynamic]u16, 0, len(name) + 2, allocator)
	if table {
		append(&out, 0x4840)
	}
	i := 0
	for i < len(name) {
		a, ok_a := mime(u16(name[i]))
		if ok_a {
			if i + 1 < len(name) {
				b, ok_b := mime(u16(name[i + 1]))
				if ok_b {
					append(&out, 0x3800 + a + (b << 6))
					i += 2
					continue
				}
			}
			append(&out, 0x4800 + a)
			i += 1
		} else {
			append(&out, u16(name[i]))
			i += 1
		}
	}
	return out[:]
}

// msi_database_write serializes the full MSI database into MS-CFB v3 bytes.
@(require_results)
msi_database_write :: proc(db: Msi_Database, allocator := context.allocator) -> (res: []u8, err: pack.Error) {
	active := make([dynamic]^Msi_Table, 0, len(db.tables), context.temp_allocator)
	for idx in 0 ..< len(db.tables) {
		t := &db.tables[idx]
		if t.always || len(t.rows) > 0 {
			append(&active, t)
		}
	}

	ids, pool, sdata := build_string_pool(active[:]) or_return
	streams := make([dynamic]Cfb_Stream, 0, len(active) * 2 + 12, context.temp_allocator)
	append(&streams, Cfb_Stream{name = msi_encode_name("_StringPool", true), data = pool})
	append(&streams, Cfb_Stream{name = msi_encode_name("_StringData", true), data = sdata})

	cat, cols := build_catalogs(active[:], ids)
	append(&streams, Cfb_Stream{name = msi_encode_name("_Tables", true), data = cat})
	append(&streams, Cfb_Stream{name = msi_encode_name("_Columns", true), data = cols})

	for t in active {
		write_table_streams(t, ids, &streams)
	}
	for s in db.streams {
		append(&streams, Cfb_Stream{name = msi_encode_name(s.name, false), data = s.data})
	}
	sum_name := []u16{0x05, 'S', 'u', 'm', 'm', 'a', 'r', 'y', 'I', 'n', 'f', 'o', 'r', 'm', 'a', 't', 'i', 'o', 'n'}
	append(&streams, Cfb_Stream{name = sum_name, data = write_summary_stream(db.summary)})

	return cfb_write(streams[:], MSI_CLSID, allocator)
}

@(private = "file")
build_string_pool :: proc(tables: []^Msi_Table) -> (ids: map[string]u16, pool: []u8, data: []u8, err: pack.Error) {
	refs := make(map[string]u16, 128, context.temp_allocator)
	bump :: proc(refs: ^map[string]u16, text: string) {
		refs^[text] = refs^[text] + 1
	}
	for t in tables {
		bump(&refs, t.name)
		for col in t.columns {
			bump(&refs, t.name)
			bump(&refs, col.name)
		}
	}
	cell_refs := make(map[string]u16, 256, context.temp_allocator)
	for t in tables {
		for row in t.rows {
			for val in row {
				if val.kind == .Str {
					cell_refs[val.sval] = cell_refs[val.sval] + 1
				}
			}
		}
	}
	for k, n in cell_refs {
		refs[k] = refs[k] + n
	}
	if len(refs) >= 0xFFFF {
		return nil, nil, nil, .Format_Overflow
	}

	keys := make([dynamic]string, 0, len(refs), context.temp_allocator)
	for k in refs {
		append(&keys, k)
	}
	sort.quick_sort_proc(keys[:], proc(a, b: string) -> int {
		return strings.compare(a, b)
	})

	ids = make(map[string]u16, len(keys), context.temp_allocator)
	pool_buf := make([dynamic]u8, 4, 4 + len(keys) * 4, context.temp_allocator)
	endian.put_u16(pool_buf[0:2], .Little, MSI_CODEPAGE)
	data_buf := make([dynamic]u8, 0, 1024, context.temp_allocator)

	for k, n in keys {
		ids[k] = u16(n) + 1
		rec: [4]u8
		endian.put_u16(rec[0:2], .Little, u16(len(k)))
		endian.put_u16(rec[2:4], .Little, refs[k])
		append(&pool_buf, ..rec[:])
		append(&data_buf, ..transmute([]u8)k)
	}
	return ids, pool_buf[:], data_buf[:], .None
}

@(private = "file")
build_catalogs :: proc(tables: []^Msi_Table, ids: map[string]u16) -> ([]u8, []u8) {
	tids := make([]u16, len(tables), context.temp_allocator)
	for t, i in tables {
		tids[i] = ids[t.name]
	}
	sort.quick_sort(tids)
	cat := make([]u8, len(tids) * 2, context.temp_allocator)
	for id, i in tids {
		endian.put_u16(cat[i * 2:i * 2 + 2], .Little, id)
	}

	Col_Rec :: [4]u16
	cols := make([dynamic]Col_Rec, 0, 64, context.temp_allocator)
	for t in tables {
		tid := ids[t.name]
		for c, n in t.columns {
			append(&cols, Col_Rec{tid, (u16(n) + 1) ~ 0x8000, ids[c.name], col_type_bits(c) ~ 0x8000})
		}
	}
	sort.quick_sort_proc(cols[:], proc(a, b: Col_Rec) -> int {
		if a[0] != b[0] {
			return -1 if a[0] < b[0] else 1
		}
		if a[1] != b[1] {
			return -1 if a[1] < b[1] else 1
		}
		return 0
	})

	stream := make([dynamic]u8, 0, len(cols) * 8, context.temp_allocator)
	for field in 0 ..< 4 {
		for c in cols {
			b: [2]u8
			endian.put_u16(b[:], .Little, c[field])
			append(&stream, ..b[:])
		}
	}
	return cat, stream[:]
}

@(private = "file")
write_table_streams :: proc(t: ^Msi_Table, ids: map[string]u16, streams: ^[dynamic]Cfb_Stream) {
	key_cnt := 0
	for c in t.columns {
		if c.key {
			key_cnt += 1
		}
	}
	Row_Enc :: struct {
		cells: []u32,
	}
	encoded := make([]Row_Enc, len(t.rows), context.temp_allocator)
	for row, r_idx in t.rows {
		cells := make([]u32, len(t.columns), context.temp_allocator)
		for val, c_idx in row {
			col := t.columns[c_idx]
			switch val.kind {
			case .Null:
				cells[c_idx] = 0
			case .Int:
				if col.kind == .I2 {
					cells[c_idx] = u32(u16(i16(val.ival)) ~ 0x8000)
				} else {
					cells[c_idx] = u32(val.ival) ~ 0x8000_0000
				}
			case .Str:
				cells[c_idx] = u32(ids[val.sval])
			case .Binary:
				cells[c_idx] = 1
			}
		}
		encoded[r_idx] = Row_Enc{cells = cells}
	}

	sort.quick_sort_proc(encoded, proc(a, b: Row_Enc) -> int {
		limit := min(len(a.cells), len(b.cells))
		for i in 0 ..< limit {
			if a.cells[i] != b.cells[i] {
				return -1 if a.cells[i] < b.cells[i] else 1
			}
		}
		return 0
	})

	tstream := make([dynamic]u8, 0, len(encoded) * len(t.columns) * 2, context.temp_allocator)
	for col, c_idx in t.columns {
		w := 4 if col.kind == .I4 else 2
		for r in encoded {
			b: [4]u8
			endian.put_u32(b[:], .Little, r.cells[c_idx])
			append(&tstream, ..b[:w])
		}
	}
	append(streams, Cfb_Stream{name = msi_encode_name(t.name, true), data = tstream[:]})

	for row in t.rows {
		for val in row {
			if val.kind == .Binary {
				kb := strings.builder_make(context.temp_allocator)
				strings.write_string(&kb, t.name)
				for k in 0 ..< key_cnt {
					strings.write_byte(&kb, '.')
					kv := row[k]
					if kv.kind == .Str {
						strings.write_string(&kb, kv.sval)
					} else if kv.kind == .Int {
						fmt.sbprintf(&kb, "%d", kv.ival)
					}
				}
				append(streams, Cfb_Stream{name = msi_encode_name(strings.to_string(kb), false), data = val.bval})
			}
		}
	}
}

@(private = "file")
write_summary_stream :: proc(s: Msi_Summary) -> []u8 {
	Prop_Kind :: enum u8 { I2, I4, Str, Time }
	Prop_Item :: struct {
		id:   u32,
		kind: Prop_Kind,
		i:    i32,
		str:  string,
		t:    u64,
	}
	props := [14]Prop_Item{
		{id = 1, kind = .I2, i = i32(MSI_CODEPAGE)},
		{id = 2, kind = .Str, str = s.title},
		{id = 3, kind = .Str, str = s.subject},
		{id = 4, kind = .Str, str = s.author},
		{id = 5, kind = .Str, str = s.keywords},
		{id = 6, kind = .Str, str = s.comments},
		{id = 7, kind = .Str, str = s.template},
		{id = 9, kind = .Str, str = s.revision},
		{id = 12, kind = .Time, t = s.time},
		{id = 13, kind = .Time, t = s.time},
		{id = 14, kind = .I4, i = s.page_count},
		{id = 15, kind = .I4, i = s.word_count},
		{id = 18, kind = .Str, str = s.app},
		{id = 19, kind = .I4, i = 2},
	}

	vals := make([dynamic]u8, 0, 512, context.temp_allocator)
	offs: [14]u32
	head := 8 + 8 * len(props)
	for p, idx in props {
		offs[idx] = u32(head + len(vals))
		switch p.kind {
		case .I2:
			b: [8]u8
			endian.put_u32(b[0:4], .Little, 2)
			endian.put_i16(b[4:6], .Little, i16(p.i))
			append(&vals, ..b[:])
		case .I4:
			b: [8]u8
			endian.put_u32(b[0:4], .Little, 3)
			endian.put_i32(b[4:8], .Little, p.i)
			append(&vals, ..b[:])
		case .Str:
			b: [8]u8
			endian.put_u32(b[0:4], .Little, 30)
			endian.put_u32(b[4:8], .Little, u32(len(p.str) + 1))
			append(&vals, ..b[:])
			append(&vals, ..transmute([]u8)p.str)
			append(&vals, 0)
			for len(vals) % 4 != 0 {
				append(&vals, 0)
			}
		case .Time:
			b: [12]u8
			endian.put_u32(b[0:4], .Little, 64)
			endian.put_u64(b[4:12], .Little, p.t)
			append(&vals, ..b[:])
		}
	}

	out := make([dynamic]u8, 0, 48 + head + len(vals), context.temp_allocator)
	hdr: [48]u8
	endian.put_u16(hdr[0:2], .Little, 0xFFFE)
	endian.put_u32(hdr[4:8], .Little, 0x0002_0A00)
	endian.put_u32(hdr[24:28], .Little, 1)
	fmtid := [16]u8{0xE0, 0x85, 0x9F, 0xF2, 0xF9, 0x4F, 0x68, 0x10, 0xAB, 0x91, 0x08, 0x00, 0x2B, 0x27, 0xB3, 0xD9}
	copy(hdr[28:44], fmtid[:])
	endian.put_u32(hdr[44:48], .Little, 48)
	append(&out, ..hdr[:])

	sec_hdr: [8]u8
	endian.put_u32(sec_hdr[0:4], .Little, u32(head + len(vals)))
	endian.put_u32(sec_hdr[4:8], .Little, u32(len(props)))
	append(&out, ..sec_hdr[:])

	for p, idx in props {
		pair: [8]u8
		endian.put_u32(pair[0:4], .Little, p.id)
		endian.put_u32(pair[4:8], .Little, offs[idx])
		append(&out, ..pair[:])
	}
	append(&out, ..vals[:])
	return out[:]
}
