package bencode

// Test torrent builders: small bencode writers for metainfo tests.

import "core:testing"

tdyn :: proc() -> [dynamic]u8 {
	return make([dynamic]u8, context.allocator)
}

tpush_i64 :: proc(b: ^[dynamic]u8, v: i64) {
	if v < 0 {
		_ = dyn_push_byte(b, '-')
		_ = dyn_push_u64(b, u64(-(v + 1)) + 1)
	} else {
		_ = dyn_push_u64(b, u64(v))
	}
}

tpush_kv_int :: proc(b: ^[dynamic]u8, key: string, v: i64) {
	tpush_len_str(b, key)
	_ = dyn_push_byte(b, 'i')
	tpush_i64(b, v)
	_ = dyn_push_byte(b, 'e')
}

tpush_len_str :: proc(b: ^[dynamic]u8, s: string) {
	_ = dyn_push_u64(b, u64(len(s)))
	_ = dyn_push_byte(b, ':')
	_ = dyn_push_string(b, s)
}

tpush_kv_str :: proc(b: ^[dynamic]u8, key: string, v: string) {
	tpush_len_str(b, key)
	tpush_len_str(b, v)
}

tpush_kv_bytes :: proc(b: ^[dynamic]u8, key: string, v: []u8) {
	tpush_len_str(b, key)
	_ = dyn_push_u64(b, u64(len(v)))
	_ = dyn_push_byte(b, ':')
	_ = dyn_push_bytes(b, v)
}

tpush_kv_raw :: proc(b: ^[dynamic]u8, key: string, v: []u8) {
	tpush_len_str(b, key)
	_ = dyn_push_bytes(b, v)
}

single_info :: proc(name: string, length: i64, piece_length: i64, pieces: int) -> []u8 {
	return single_info_fill(name, length, piece_length, pieces * 20, 1)
}

single_info_fill :: proc(name: string, length: i64, piece_length: i64, pieces_len: int, fill: u8) -> []u8 {
	b := tdyn()
	_ = dyn_push_byte(&b, 'd')
	tpush_kv_int(&b, "length", length)
	tpush_kv_str(&b, "name", name)
	tpush_kv_int(&b, "piece length", piece_length)
	tpush_len_str(&b, "pieces")
	_ = dyn_push_u64(&b, u64(pieces_len))
	_ = dyn_push_byte(&b, ':')
	for _ in 0 ..< pieces_len {
		_ = dyn_push_byte(&b, fill)
	}
	_ = dyn_push_byte(&b, 'e')
	return b[:]
}

wrap_info :: proc(info: []u8) -> []u8 {
	b := tdyn()
	_ = dyn_push_string(&b, "d4:info")
	_ = dyn_push_bytes(&b, info)
	_ = dyn_push_byte(&b, 'e')
	return b[:]
}

test_file :: struct {
	path:     []string,
	length:   i64,
	attr:     string,
	has_attr: bool,
}

multi_info :: proc(name: string, files: []test_file, piece_length: i64, pieces: int) -> []u8 {
	b := tdyn()
	_ = dyn_push_byte(&b, 'd')
	tpush_len_str(&b, "files")
	_ = dyn_push_byte(&b, 'l')
	for f in files {
		_ = dyn_push_byte(&b, 'd')
		if f.has_attr {
			tpush_kv_str(&b, "attr", f.attr)
		}
		tpush_kv_int(&b, "length", f.length)
		tpush_len_str(&b, "path")
		_ = dyn_push_byte(&b, 'l')
		for part in f.path {
			tpush_len_str(&b, part)
		}
		_ = dyn_push_string(&b, "ee")
	}
	_ = dyn_push_byte(&b, 'e')
	tpush_kv_str(&b, "name", name)
	tpush_kv_int(&b, "piece length", piece_length)
	tpush_len_str(&b, "pieces")
	_ = dyn_push_u64(&b, u64(pieces * 20))
	_ = dyn_push_byte(&b, ':')
	for _ in 0 ..< pieces * 20 {
		_ = dyn_push_byte(&b, 1)
	}
	_ = dyn_push_byte(&b, 'e')
	return b[:]
}

parse_multi :: proc(t: ^testing.T, name: string, files: []test_file) -> (Metainfo, []u8) {
	total: i64 = 0
	for f in files {
		total += f.length
	}
	pieces := int((total + 15) / 16)
	info := multi_info(name, files, 16, pieces)
	defer if len(info) > 0 {
		delete(info)
	}
	torrent := wrap_info(info)
	meta, err := parse_torrent(torrent)
	if !testing.expect(t, err.kind == .None, "multi parse failed") {
		delete(torrent)
		return Metainfo{}, nil
	}
	return meta, torrent
}

