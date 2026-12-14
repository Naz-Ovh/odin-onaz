// Compound File Binary writer (MS-CFB v3, 512-byte sectors): the
// container format of an `.msi`. Holds one flat root storage; streams
// under 4096 bytes go into the 64-byte mini stream per spec.
package pack_windows

import "core:encoding/endian"
import "core:sort"
import pack "onaz:pack/core"

CFB_SECTOR :: 512
CFB_MINI :: 64
CFB_MINI_CUTOFF :: 4096
CFB_FREE :: u32(0xFFFF_FFFF)
CFB_END :: u32(0xFFFF_FFFE)
CFB_FAT_SECT :: u32(0xFFFF_FFFD)
CFB_DIFAT_SECT :: u32(0xFFFF_FFFC)
CFB_NO_STREAM :: u32(0xFFFF_FFFF)
CFB_HEADER_DIFAT :: 109
CFB_PER_SECTOR :: CFB_SECTOR / 4

Cfb_Stream :: struct {
	name: []u16,
	data: []u8,
}

@(private = "file")
Cfb_Plan :: struct {
	fat:             [dynamic]u32,
	starts:          []u32,
	mini:            [dynamic]u8,
	minifat:         [dynamic]u32,
	mini_start:      u32,
	minifat_start:   u32,
	minifat_sectors: int,
	dir_start:       int,
	dir_sectors:     int,
	fat_start:       int,
	fat_sectors:     int,
	difat_start:     int,
	difat_sectors:   int,
	total_sectors:   int,
}

// cfb_write serializes flat root streams into an MS-CFB v3 container.
@(require_results)
cfb_write :: proc(streams: []Cfb_Stream, root_clsid: [16]u8, allocator := context.allocator) -> (res: []u8, err: pack.Error) {
	total_bytes: u64 = 0
	for s in streams {
		if len(s.name) > 31 {
			return nil, .Bad_Input
		}
		total_bytes += u64(len(s.data))
	}
	if total_bytes >= (u64(1) << 30) {
		return nil, .Format_Overflow
	}

	p := cfb_plan(streams)
	defer cfb_plan_destroy(&p)

	dir := cfb_directory(streams, root_clsid, &p)
	defer delete(dir, context.temp_allocator)

	fat_ids := make([]u32, p.fat_sectors, context.temp_allocator)
	for i in 0 ..< p.fat_sectors {
		fat_ids[i] = u32(p.fat_start + i)
	}

	out, aerr := make([dynamic]u8, 0, (p.total_sectors + 1) * CFB_SECTOR, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	ok := false
	defer if !ok {
		delete(out)
	}

	cfb_append_header(&out, &p, fat_ids)
	for s in streams {
		if len(s.data) >= CFB_MINI_CUTOFF {
			append(&out, ..s.data)
			cfb_pad_sector(&out, 0)
		}
	}
	if len(p.mini) > 0 {
		append(&out, ..p.mini[:])
		cfb_pad_sector(&out, 0)
	}
	for v in p.minifat {
		cfb_append_u32(&out, v)
	}
	minifat_pad := p.minifat_sectors * CFB_SECTOR - len(p.minifat) * 4
	for _ in 0 ..< minifat_pad {
		append(&out, 0xFF)
	}
	append(&out, ..dir)
	for v in p.fat {
		cfb_append_u32(&out, v)
	}
	cfb_append_difat(&out, &p, fat_ids)

	ok = true
	return out[:], .None
}

@(private = "file")
cfb_plan_destroy :: proc(p: ^Cfb_Plan) {
	delete(p.fat)
	delete(p.starts, context.temp_allocator)
	delete(p.mini)
	delete(p.minifat)
}

@(private = "file")
cfb_chain :: proc(fat: ^[dynamic]u32, first, count: int) {
	if len(fat^) < first + count {
		old := len(fat^)
		resize(fat, first + count)
		for i in old ..< len(fat^) {
			fat[i] = CFB_FREE
		}
	}
	for i in 0 ..< count {
		fat[first + i] = CFB_END if i + 1 == count else u32(first + i + 1)
	}
}

@(private = "file")
cfb_plan :: proc(streams: []Cfb_Stream) -> Cfb_Plan {
	p := Cfb_Plan{}
	p.fat.allocator = context.temp_allocator
	p.mini.allocator = context.temp_allocator
	p.minifat.allocator = context.temp_allocator
	p.starts = make([]u32, len(streams), context.temp_allocator)
	for i in 0 ..< len(p.starts) {
		p.starts[i] = CFB_END
	}

	next := 0
	for s, i in streams {
		if len(s.data) >= CFB_MINI_CUTOFF {
			cnt := (len(s.data) + CFB_SECTOR - 1) / CFB_SECTOR
			cfb_chain(&p.fat, next, cnt)
			p.starts[i] = u32(next)
			next += cnt
		}
	}

	for s, i in streams {
		if len(s.data) > 0 && len(s.data) < CFB_MINI_CUTOFF {
			first := len(p.mini) / CFB_MINI
			cnt := (len(s.data) + CFB_MINI - 1) / CFB_MINI
			cfb_chain(&p.minifat, first, cnt)
			p.starts[i] = u32(first)
			append(&p.mini, ..s.data)
			resize(&p.mini, (first + cnt) * CFB_MINI)
		}
	}

	p.mini_start = CFB_END if len(p.mini) == 0 else u32(next)
	mini_sectors := (len(p.mini) + CFB_SECTOR - 1) / CFB_SECTOR
	cfb_chain(&p.fat, next, mini_sectors)
	next += mini_sectors

	p.minifat_sectors = (len(p.minifat) * 4 + CFB_SECTOR - 1) / CFB_SECTOR
	p.minifat_start = CFB_END if p.minifat_sectors == 0 else u32(next)
	cfb_chain(&p.fat, next, p.minifat_sectors)
	next += p.minifat_sectors

	entries := len(streams) + 1
	p.dir_sectors = (entries * 128 + CFB_SECTOR - 1) / CFB_SECTOR
	p.dir_start = next
	cfb_chain(&p.fat, next, p.dir_sectors)
	next += p.dir_sectors

	difat_for :: proc(f: int) -> int {
		if f <= CFB_HEADER_DIFAT {
			return 0
		}
		return (f - CFB_HEADER_DIFAT + (CFB_PER_SECTOR - 2)) / (CFB_PER_SECTOR - 1)
	}
	fat_sectors := 1
	for fat_sectors * CFB_PER_SECTOR < next + fat_sectors + difat_for(fat_sectors) {
		fat_sectors += 1
	}
	difat_sectors := difat_for(fat_sectors)
	p.fat_start = next
	p.fat_sectors = fat_sectors
	p.difat_start = p.fat_start + fat_sectors
	p.difat_sectors = difat_sectors
	p.total_sectors = p.difat_start + difat_sectors

	old_len := len(p.fat)
	resize(&p.fat, fat_sectors * CFB_PER_SECTOR)
	for i in old_len ..< len(p.fat) {
		p.fat[i] = CFB_FREE
	}
	for i in 0 ..< fat_sectors {
		p.fat[p.fat_start + i] = CFB_FAT_SECT
	}
	for i in 0 ..< difat_sectors {
		p.fat[p.difat_start + i] = CFB_DIFAT_SECT
	}
	return p
}

@(private = "file")
cfb_compare_utf16 :: proc(a, b: []u16) -> int {
	if len(a) != len(b) {
		return -1 if len(a) < len(b) else 1
	}
	upper :: proc(c: u16) -> u16 {
		if c >= 'a' && c <= 'z' {
			return c - 32
		}
		return c
	}
	for i in 0 ..< len(a) {
		ua := upper(a[i])
		ub := upper(b[i])
		if ua != ub {
			return -1 if ua < ub else 1
		}
	}
	return 0
}

@(private = "file")
cfb_build_bst :: proc(ids: []int, left, right: []u32) -> u32 {
	if len(ids) == 0 {
		return CFB_NO_STREAM
	}
	mid := len(ids) / 2
	node := ids[mid]
	left[node] = cfb_build_bst(ids[:mid], left, right)
	right[node] = cfb_build_bst(ids[mid + 1:], left, right)
	return u32(node)
}

@(private = "file")
cfb_directory :: proc(streams: []Cfb_Stream, root_clsid: [16]u8, p: ^Cfb_Plan) -> []u8 {
	entries := len(streams) + 1
	Order_Item :: struct {
		id:   int,
		name: []u16,
	}
	items := make([]Order_Item, len(streams), context.temp_allocator)
	for s, i in streams {
		items[i] = Order_Item{id = i + 1, name = s.name}
	}
	sort.quick_sort_proc(items, proc(a, b: Order_Item) -> int {
		return cfb_compare_utf16(a.name, b.name)
	})
	order := make([]int, len(items), context.temp_allocator)
	for it, i in items {
		order[i] = it.id
	}
	left := make([]u32, entries, context.temp_allocator)
	right := make([]u32, entries, context.temp_allocator)
	for i in 0 ..< entries {
		left[i] = CFB_NO_STREAM
		right[i] = CFB_NO_STREAM
	}
	child := cfb_build_bst(order, left, right)

	dir := make([dynamic]u8, 0, p.dir_sectors * CFB_SECTOR, context.temp_allocator)
	root_name := [10]u16{'R', 'o', 'o', 't', ' ', 'E', 'n', 't', 'r', 'y'}
	cfb_dir_entry(&dir, root_name[:], 5, CFB_NO_STREAM, CFB_NO_STREAM, child, root_clsid, p.mini_start, u64(len(p.mini)))
	for s, i in streams {
		start := CFB_END if len(s.data) == 0 else p.starts[i]
		cfb_dir_entry(&dir, s.name, 2, left[i + 1], right[i + 1], CFB_NO_STREAM, {}, start, u64(len(s.data)))
	}
	for len(dir) < p.dir_sectors * CFB_SECTOR {
		cfb_dir_entry(&dir, nil, 0, CFB_NO_STREAM, CFB_NO_STREAM, CFB_NO_STREAM, {}, 0, 0)
	}
	return dir[:]
}

@(private = "file")
cfb_dir_entry :: proc(out: ^[dynamic]u8, name: []u16, kind: u8, left, right, child: u32, clsid: [16]u8, start: u32, size: u64) {
	entry: [128]u8
	for c, i in name {
		endian.put_u16(entry[i * 2:i * 2 + 2], .Little, c)
	}
	name_len := u16(0) if len(name) == 0 else u16((len(name) + 1) * 2)
	endian.put_u16(entry[64:66], .Little, name_len)
	entry[66] = kind
	entry[67] = 1 if kind != 0 else 0
	endian.put_u32(entry[68:72], .Little, left)
	endian.put_u32(entry[72:76], .Little, right)
	endian.put_u32(entry[76:80], .Little, child)
	clsid_copy := clsid
	copy(entry[80:96], clsid_copy[:])
	endian.put_u32(entry[116:120], .Little, start)
	endian.put_u64(entry[120:128], .Little, size)
	append(out, ..entry[:])
}

@(private = "file")
cfb_append_header :: proc(out: ^[dynamic]u8, p: ^Cfb_Plan, fat_ids: []u32) {
	hdr: [CFB_SECTOR]u8
	sig := [8]u8{0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1}
	copy(hdr[0:8], sig[:])
	endian.put_u16(hdr[24:26], .Little, 0x003E)
	endian.put_u16(hdr[26:28], .Little, 3)
	endian.put_u16(hdr[28:30], .Little, 0xFFFE)
	endian.put_u16(hdr[30:32], .Little, 9)
	endian.put_u16(hdr[32:34], .Little, 6)
	endian.put_u32(hdr[44:48], .Little, u32(p.fat_sectors))
	endian.put_u32(hdr[48:52], .Little, u32(p.dir_start))
	endian.put_u32(hdr[56:60], .Little, CFB_MINI_CUTOFF)
	endian.put_u32(hdr[60:64], .Little, p.minifat_start)
	endian.put_u32(hdr[64:68], .Little, u32(p.minifat_sectors))
	difat_first := CFB_END if p.difat_sectors == 0 else u32(p.difat_start)
	endian.put_u32(hdr[68:72], .Little, difat_first)
	endian.put_u32(hdr[72:76], .Little, u32(p.difat_sectors))
	for i in 0 ..< CFB_HEADER_DIFAT {
		val := fat_ids[i] if i < len(fat_ids) else CFB_FREE
		endian.put_u32(hdr[76 + i * 4:80 + i * 4], .Little, val)
	}
	append(out, ..hdr[:])
}

@(private = "file")
cfb_append_difat :: proc(out: ^[dynamic]u8, p: ^Cfb_Plan, fat_ids: []u32) {
	if len(fat_ids) <= CFB_HEADER_DIFAT {
		return
	}
	rest := fat_ids[CFB_HEADER_DIFAT:]
	per := CFB_PER_SECTOR - 1
	sect_idx := 0
	for pos := 0; pos < len(rest); pos += per {
		end := min(pos + per, len(rest))
		sect: [CFB_PER_SECTOR]u32
		for j in 0 ..< CFB_PER_SECTOR {
			sect[j] = CFB_FREE
		}
		for j in 0 ..< (end - pos) {
			sect[j] = rest[pos + j]
		}
		sect[CFB_PER_SECTOR - 1] = CFB_END if sect_idx + 1 == p.difat_sectors else u32(p.difat_start + sect_idx + 1)
		for v in sect {
			cfb_append_u32(out, v)
		}
		sect_idx += 1
	}
}

@(private = "file")
cfb_append_u32 :: proc(out: ^[dynamic]u8, v: u32) {
	b: [4]u8
	endian.put_u32(b[:], .Little, v)
	append(out, ..b[:])
}

@(private = "file")
cfb_pad_sector :: proc(out: ^[dynamic]u8, fill: u8) {
	rem := len(out^) % CFB_SECTOR
	if rem == 0 {
		return
	}
	for _ in 0 ..< (CFB_SECTOR - rem) {
		append(out, fill)
	}
}
