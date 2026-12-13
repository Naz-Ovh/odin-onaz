package bencode

import "core:crypto/hash"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

sha1_of :: proc(data: []u8) -> [20]u8 {
	out: [20]u8
	hash.hash_bytes_to_buffer(.Insecure_SHA1, data, out[:])
	return out
}

sha256_of :: proc(data: []u8) -> [32]u8 {
	out: [32]u8
	hash.hash_bytes_to_buffer(.SHA256, data, out[:])
	return out
}

expect_meta_error :: proc(t: ^testing.T, torrent: []u8, kind: Metainfo_Error_Kind, what: string) {
	meta, err := parse_torrent(torrent)
	if !testing.expect(t, err.kind == kind, "wrong metainfo error kind") {
		if err.kind == .None {
			metainfo_destroy(&meta)
		}
		return
	}
	if what != "" {
		testing.expect_value(t, err.what, what)
	}
}

@(test)
test_single_file :: proc(t: ^testing.T) {
	info := single_info("a.bin", 100_000, 32768, 4)
	defer if len(info) > 0 {
		delete(info)
	}
	torrent := wrap_info(info)
	defer if len(torrent) > 0 {
		delete(torrent)
	}
	meta, err := parse_torrent(torrent)
	if !testing.expect(t, err.kind == .None, "parse failed") {
		return
	}
	defer metainfo_destroy(&meta)
	testing.expect_value(t, meta.name, "a.bin")
	testing.expect_value(t, meta.total_length, u64(100_000))
	testing.expect_value(t, metainfo_piece_count(&meta), u32(4))
	size0, ok0 := metainfo_piece_size(&meta, 0)
	testing.expect(t, ok0 && size0 == 32768, "piece 0 size")
	size3, ok3 := metainfo_piece_size(&meta, 3)
	testing.expect(t, ok3 && size3 == u32(100_000 - 3 * 32768), "piece 3 size")
	_, ok4 := metainfo_piece_size(&meta, 4)
	testing.expect(t, !ok4, "piece 4 exists")
	testing.expect(t, !meta.multi_file, "is multi")
	path0, pok := metainfo_file_path(&meta, 0)
	testing.expect(t, pok && path0 == "a.bin", "file path 0")
	if pok {
		delete(path0)
	}
	_, pok2 := metainfo_file_path(&meta, 1)
	testing.expect(t, !pok2, "file path 1")
	testing.expect_value(t, meta.info_hash, sha1_of(info))
	testing.expect_value(t, transmute(string)meta.info_bytes, transmute(string)info)
	testing.expect_value(t, len(meta.files[0].path), 1)
	testing.expect_value(t, meta.files[0].path[0], "a.bin")
	testing.expect(t, !meta.private, "private set")
	testing.expect(t, !meta.has_v2, "v2 set")
}

@(test)
test_exact_multiple_last_piece :: proc(t: ^testing.T) {
	info := single_info("x", 64, 16, 4)
	defer if len(info) > 0 {
		delete(info)
	}
	torrent := wrap_info(info)
	defer if len(torrent) > 0 {
		delete(torrent)
	}
	meta, err := parse_torrent(torrent)
	if !testing.expect(t, err.kind == .None, "parse failed") {
		return
	}
	defer metainfo_destroy(&meta)
	size3, ok := metainfo_piece_size(&meta, 3)
	testing.expect(t, ok && size3 == 16, "last piece size")
}

@(test)
test_multi_file_with_padding :: proc(t: ^testing.T) {
	files := []test_file {
		{path = []string{"a.txt"}, length = 10},
		{path = []string{".pad", "6"}, length = 6, attr = "p", has_attr = true},
		{path = []string{"dir", "b.txt"}, length = 16},
	}
	meta, torrent := parse_multi(t, "album", files)
	if torrent == nil {
		return
	}
	defer if len(torrent) > 0 {
		delete(torrent)
	}
	defer metainfo_destroy(&meta)
	testing.expect(t, meta.multi_file, "not multi")
	testing.expect_value(t, meta.total_length, u64(32))
	testing.expect_value(t, metainfo_piece_count(&meta), u32(2))
	testing.expect_value(t, meta.files[0].offset, u64(0))
	testing.expect_value(t, meta.files[1].offset, u64(10))
	testing.expect_value(t, meta.files[2].offset, u64(16))
	testing.expect(t, !meta.files[0].padding && meta.files[1].padding && !meta.files[2].padding, "padding flags")
	p2, ok2 := metainfo_file_path(&meta, 2)
	testing.expect(t, ok2 && p2 == "album/dir/b.txt", "path 2")
	if ok2 {
		delete(p2)
	}
	p0, ok0 := metainfo_file_path(&meta, 0)
	testing.expect(t, ok0 && p0 == "album/a.txt", "path 0")
	if ok0 {
		delete(p0)
	}
}

@(test)
test_multi_file_with_one_file_is_still_multi :: proc(t: ^testing.T) {
	files := []test_file{{path = []string{"same"}, length = 10}}
	meta, torrent := parse_multi(t, "same", files)
	if torrent == nil {
		return
	}
	defer if len(torrent) > 0 {
		delete(torrent)
	}
	defer metainfo_destroy(&meta)
	testing.expect(t, meta.multi_file, "not multi")
	p0, ok0 := metainfo_file_path(&meta, 0)
	testing.expect(t, ok0 && p0 == "same/same", "path 0")
	if ok0 {
		delete(p0)
	}
}

@(test)
test_announce_list_tiers_are_cleaned :: proc(t: ^testing.T) {
	info := single_info("a", 16, 16, 1)
	defer if len(info) > 0 {
		delete(info)
	}
	b := tdyn()
	defer delete(b)
	_ = dyn_push_byte(&b, 'd')
	tpush_kv_str(&b, "announce", "http://single/ann")
	tpush_len_str(&b, "announce-list")
	_ = dyn_push_string(&b, "ll")
	tpush_len_str(&b, "http://a/ann")
	tpush_len_str(&b, "ftp://nope/ann")
	_ = dyn_push_string(&b, "0:")
	tpush_len_str(&b, "HTTPS://B/ann")
	_ = dyn_push_string(&b, "el")
	tpush_len_str(&b, "http://a/ann")
	tpush_len_str(&b, "udp://c:6969/announce")
	_ = dyn_push_string(&b, "elee")
	tpush_kv_raw(&b, "info", info)
	_ = dyn_push_byte(&b, 'e')
	meta, err := parse_torrent(b[:])
	if !testing.expect(t, err.kind == .None, "parse failed") {
		return
	}
	defer metainfo_destroy(&meta)
	testing.expect_value(t, len(meta.trackers), 2)
	if len(meta.trackers) == 2 {
		testing.expect_value(t, len(meta.trackers[0]), 2)
		testing.expect_value(t, meta.trackers[0][0], "http://a/ann")
		testing.expect_value(t, meta.trackers[0][1], "HTTPS://B/ann")
		testing.expect_value(t, len(meta.trackers[1]), 1)
		testing.expect_value(t, meta.trackers[1][0], "udp://c:6969/announce")
	}
}

@(test)
test_announce_fallback_and_empty :: proc(t: ^testing.T) {
	info := single_info("a", 16, 16, 1)
	defer if len(info) > 0 {
		delete(info)
	}
	b := tdyn()
	defer delete(b)
	_ = dyn_push_byte(&b, 'd')
	tpush_kv_str(&b, "announce", "udp://t:80/a")
	tpush_kv_raw(&b, "info", info)
	_ = dyn_push_byte(&b, 'e')
	meta, err := parse_torrent(b[:])
	if testing.expect(t, err.kind == .None, "parse failed") {
		testing.expect_value(t, len(meta.trackers), 1)
		if len(meta.trackers) == 1 {
			testing.expect_value(t, meta.trackers[0][0], "udp://t:80/a")
		}
		metainfo_destroy(&meta)
	}
	b2 := tdyn()
	defer delete(b2)
	_ = dyn_push_byte(&b2, 'd')
	tpush_kv_str(&b2, "announce", "")
	tpush_len_str(&b2, "announce-list")
	_ = dyn_push_string(&b2, "ll")
	tpush_len_str(&b2, "gopher://x")
	_ = dyn_push_string(&b2, "ee")
	tpush_kv_raw(&b2, "info", info)
	_ = dyn_push_byte(&b2, 'e')
	meta2, err2 := parse_torrent(b2[:])
	if testing.expect(t, err2.kind == .None, "parse junk failed") {
		testing.expect_value(t, len(meta2.trackers), 0)
		metainfo_destroy(&meta2)
	}
}

@(test)
test_web_seeds_string_and_list :: proc(t: ^testing.T) {
	info := single_info("a", 16, 16, 1)
	defer if len(info) > 0 {
		delete(info)
	}
	b := tdyn()
	defer delete(b)
	_ = dyn_push_byte(&b, 'd')
	tpush_kv_raw(&b, "info", info)
	tpush_kv_str(&b, "url-list", "http://seed/a")
	_ = dyn_push_byte(&b, 'e')
	meta, err := parse_torrent(b[:])
	if testing.expect(t, err.kind == .None, "parse failed") {
		testing.expect_value(t, len(meta.web_seeds), 1)
		if len(meta.web_seeds) == 1 {
			testing.expect_value(t, meta.web_seeds[0], "http://seed/a")
		}
		metainfo_destroy(&meta)
	}
	b2 := tdyn()
	defer delete(b2)
	_ = dyn_push_byte(&b2, 'd')
	tpush_kv_raw(&b2, "info", info)
	tpush_len_str(&b2, "url-list")
	_ = dyn_push_byte(&b2, 'l')
	tpush_len_str(&b2, "https://s1/")
	tpush_len_str(&b2, "ftp://s2/")
	tpush_len_str(&b2, "https://s1/")
	tpush_len_str(&b2, "http://s3/")
	_ = dyn_push_string(&b2, "ee")
	meta2, err2 := parse_torrent(b2[:])
	if testing.expect(t, err2.kind == .None, "parse list failed") {
		testing.expect_value(t, len(meta2.web_seeds), 2)
		if len(meta2.web_seeds) == 2 {
			testing.expect_value(t, meta2.web_seeds[0], "https://s1/")
			testing.expect_value(t, meta2.web_seeds[1], "http://s3/")
		}
		metainfo_destroy(&meta2)
	}
}

@(test)
test_extra_root_fields_and_private :: proc(t: ^testing.T) {
	info_b := tdyn()
	defer delete(info_b)
	_ = dyn_push_byte(&info_b, 'd')
	tpush_kv_int(&info_b, "length", 16)
	tpush_kv_str(&info_b, "name", "p")
	tpush_kv_int(&info_b, "piece length", 16)
	tpush_len_str(&info_b, "pieces")
	_ = dyn_push_string(&info_b, "20:")
	for _ in 0 ..< 20 {
		_ = dyn_push_byte(&info_b, 0)
	}
	tpush_kv_int(&info_b, "private", 1)
	_ = dyn_push_byte(&info_b, 'e')
	b := tdyn()
	defer delete(b)
	_ = dyn_push_byte(&b, 'd')
	tpush_kv_str(&b, "comment", "  hello ")
	tpush_kv_str(&b, "created by", "me")
	tpush_kv_int(&b, "creation date", 1_700_000_000)
	tpush_kv_raw(&b, "info", info_b[:])
	_ = dyn_push_byte(&b, 'e')
	meta, err := parse_torrent(b[:])
	if !testing.expect(t, err.kind == .None, "parse failed") {
		return
	}
	defer metainfo_destroy(&meta)
	testing.expect(t, meta.private, "not private")
	if c, ok := meta.comment.(string); ok {
		testing.expect_value(t, c, "hello")
	} else {
		testing.expect(t, false, "no comment")
	}
	if c, ok := meta.created_by.(string); ok {
		testing.expect_value(t, c, "me")
	} else {
		testing.expect(t, false, "no created by")
	}
	if d, ok := meta.creation_date.(i64); ok {
		testing.expect_value(t, d, i64(1_700_000_000))
	} else {
		testing.expect(t, false, "no creation date")
	}
}

@(test)
test_utf8_keys_preferred_and_lossy_names :: proc(t: ^testing.T) {
	b := tdyn()
	defer delete(b)
	_ = dyn_push_byte(&b, 'd')
	tpush_len_str(&b, "files")
	_ = dyn_push_string(&b, "ld")
	tpush_kv_int(&b, "length", 16)
	tpush_len_str(&b, "path")
	_ = dyn_push_byte(&b, 'l')
	_ = dyn_push_string(&b, "3:")
	_ = dyn_push_byte(&b, 0xff)
	_ = dyn_push_string(&b, "ad")
	_ = dyn_push_string(&b, "e")
	tpush_len_str(&b, "path.utf-8")
	_ = dyn_push_byte(&b, 'l')
	tpush_len_str(&b, "g\u00f6\u00f6d.txt")
	_ = dyn_push_string(&b, "eee")
	tpush_len_str(&b, "name")
	_ = dyn_push_string(&b, "4:")
	_ = dyn_push_string(&b, "bad")
	_ = dyn_push_byte(&b, 0xff)
	tpush_kv_str(&b, "name.utf-8", "good")
	tpush_kv_int(&b, "piece length", 16)
	tpush_len_str(&b, "pieces")
	_ = dyn_push_string(&b, "20:")
	for _ in 0 ..< 20 {
		_ = dyn_push_byte(&b, 0)
	}
	_ = dyn_push_byte(&b, 'e')
	torrent := wrap_info(b[:])
	defer if len(torrent) > 0 {
		delete(torrent)
	}
	meta, err := parse_torrent(torrent)
	if testing.expect(t, err.kind == .None, "utf8 parse failed") {
		testing.expect_value(t, meta.name, "good")
		testing.expect_value(t, meta.files[0].path[0], "g\u00f6\u00f6d.txt")
		metainfo_destroy(&meta)
	}
	b2 := tdyn()
	defer delete(b2)
	_ = dyn_push_byte(&b2, 'd')
	tpush_kv_int(&b2, "length", 16)
	tpush_len_str(&b2, "name")
	_ = dyn_push_string(&b2, "8:bad")
	_ = dyn_push_byte(&b2, 0xff)
	_ = dyn_push_string(&b2, "name")
	tpush_kv_int(&b2, "piece length", 16)
	tpush_len_str(&b2, "pieces")
	_ = dyn_push_string(&b2, "20:")
	for _ in 0 ..< 20 {
		_ = dyn_push_byte(&b2, 0)
	}
	_ = dyn_push_byte(&b2, 'e')
	torrent2 := wrap_info(b2[:])
	defer if len(torrent2) > 0 {
		delete(torrent2)
	}
	meta2, err2 := parse_torrent(torrent2)
	if testing.expect(t, err2.kind == .None, "lossy parse failed") {
		testing.expect_value(t, meta2.name, "bad\ufffdname")
		metainfo_destroy(&meta2)
	}
}

@(test)
test_unsorted_keys_keep_the_raw_hash :: proc(t: ^testing.T) {
	info := tdyn()
	defer delete(info)
	_ = dyn_push_string(&info, "d4:name1:a6:lengthi16e12:piece lengthi16e6:pieces20:")
	for _ in 0 ..< 20 {
		_ = dyn_push_byte(&info, 9)
	}
	_ = dyn_push_byte(&info, 'e')
	torrent := wrap_info(info[:])
	defer if len(torrent) > 0 {
		delete(torrent)
	}
	meta, err := parse_torrent(torrent)
	if !testing.expect(t, err.kind == .None, "parse failed") {
		return
	}
	defer metainfo_destroy(&meta)
	testing.expect_value(t, meta.info_hash, sha1_of(info[:]))
	testing.expect_value(t, transmute(string)meta.info_bytes, transmute(string)info[:])
	v, derr := decode(torrent)
	testing.expect(t, derr.kind == .None, "decode failed")
	if derr.kind == .None {
		defer value_destroy(v)
		d, dok := value_as_dict(v)
		testing.expect(t, dok, "not a dict")
		iv := dict_get(&d, "info")
		testing.expect(t, iv != nil, "no info")
		if iv != nil {
			resorted, rerr := encode(iv^)
			testing.expect(t, rerr.kind == .None, "encode failed")
			if rerr.kind == .None {
				testing.expect(t, sha1_of(resorted) != meta.info_hash, "resorted hash equals raw hash")
				if len(resorted) > 0 {
					delete(resorted)
				}
			}
		}
	}
}

@(test)
test_path_traversal_is_neutralised :: proc(t: ^testing.T) {
	files := []test_file {
		{path = []string{"..", "..", "etc", "passwd"}, length = 16},
		{path = []string{"/abs/x"}, length = 0},
		{path = []string{"C:", "x"}, length = 0},
		{path = []string{".", "dir. ", "y"}, length = 0},
	}
	meta, torrent := parse_multi(t, "../evil", files)
	if torrent == nil {
		return
	}
	defer if len(torrent) > 0 {
		delete(torrent)
	}
	defer metainfo_destroy(&meta)
	testing.expect_value(t, meta.name, ".._evil")
	testing.expect_value(t, len(meta.files[0].path), 2)
	testing.expect_value(t, meta.files[0].path[0], "etc")
	testing.expect_value(t, meta.files[0].path[1], "passwd")
	testing.expect_value(t, meta.files[1].path[0], "_abs_x")
	testing.expect_value(t, meta.files[2].path[0], "C_")
	testing.expect_value(t, meta.files[3].path[0], "dir")
	for i in 0 ..< 4 {
		p, ok := metainfo_file_path(&meta, i)
		testing.expect(t, ok, "missing path")
		if ok {
			testing.expect(t, !strings.has_prefix(p, "/"), "absolute path")
			testing.expect(t, p != ".." && !strings.has_prefix(p, "../") && !strings.contains(p, "/../") && !strings.has_suffix(p, "/.."), "traversal remains")
			delete(p)
		}
	}
}

@(test)
test_empty_path_and_name :: proc(t: ^testing.T) {
	files := []test_file{{path = []string{"..", "."}, length = 16}}
	info := multi_info("n", files, 16, 1)
	defer if len(info) > 0 {
		delete(info)
	}
	torrent := wrap_info(info)
	defer if len(torrent) > 0 {
		delete(torrent)
	}
	expect_meta_error(t, torrent, .Invalid, "file path")
	info2 := single_info("..", 16, 16, 1)
	defer if len(info2) > 0 {
		delete(info2)
	}
	torrent2 := wrap_info(info2)
	defer if len(torrent2) > 0 {
		delete(torrent2)
	}
	meta, err := parse_torrent(torrent2)
	if testing.expect(t, err.kind == .None, "parse failed") {
		hex, hok := info_hash_to_hex(meta.info_hash)
		testing.expect(t, hok && meta.name == hex, "name not hex fallback")
		if hok {
			delete(hex)
		}
		metainfo_destroy(&meta)
	}
}

@(test)
test_reserved_names_and_components :: proc(t: ^testing.T) {
	cases := []struct{src, want: string, has: bool} {
		{"con.txt", "_con.txt", true},
		{"NUL", "_NUL", true},
		{"Com1", "_Com1", true},
		{"lpt9.tar.gz", "_lpt9.tar.gz", true},
		{"console", "console", true},
		{"a<b>c:d\"e|f?g*h\\i\x01", "a_b_c_d_e_f_g_h_i_", true},
		{"name. . ", "name", true},
		{"...", "", false},
		{"", "", false},
		{"..", "", false},
		{".", "", false},
	}
	for c in cases {
		got, status := sanitize_component(c.src)
		testing.expect_value(t, status == .Ok, c.has)
		if c.has {
			testing.expect_value(t, got, c.want)
			if len(got) > 0 {
				delete(got)
			}
		}
	}
}

@(test)
test_long_components_are_shortened :: proc(t: ^testing.T) {
	long_a := strings.repeat("a", 500, context.allocator)
	defer if len(long_a) > 0 {
		delete(long_a, context.allocator)
	}
	with_ext := strings.concatenate({long_a, ".mkv"}, context.allocator)
	defer if len(with_ext) > 0 {
		delete(with_ext, context.allocator)
	}
	got, status := sanitize_component(with_ext)
	testing.expect(t, status == .Ok, "long ext failed")
	if status == .Ok {
		testing.expect_value(t, len(got), 240)
		testing.expect_value(t, got[236:], ".mkv")
		delete(got)
	}
	wide := strings.repeat("\u00e9", 300, context.allocator)
	defer if len(wide) > 0 {
		delete(wide, context.allocator)
	}
	got2, status2 := sanitize_component(wide)
	testing.expect(t, status2 == .Ok, "wide failed")
	if status2 == .Ok {
		testing.expect(t, len(got2) <= 240, "wide too long")
		testing.expect_value(t, utf8.rune_count(got2), len(got2) / 2)
		delete(got2)
	}
	b400 := strings.repeat("b", 400, context.allocator)
	long_ext := strings.concatenate({"a.", b400}, context.allocator)
	if len(b400) > 0 {
		delete(b400, context.allocator)
	}
	got3, status3 := sanitize_component(long_ext)
	testing.expect(t, status3 == .Ok && len(got3) == 240, "long ext len")
	if status3 == .Ok {
		delete(got3)
	}
	if len(long_ext) > 0 {
		delete(long_ext, context.allocator)
	}
}

@(test)
test_inconsistent_piece_count :: proc(t: ^testing.T) {
	for pieces in ([]int{3, 8}) {
		info := single_info("a", 100, 16, pieces)
		torrent := wrap_info(info)
		expect_meta_error(t, torrent, .Invalid, "piece count")
		if len(torrent) > 0 {
			delete(torrent)
		}
		if len(info) > 0 {
			delete(info)
		}
	}
}

@(test)
test_invalid_numbers :: proc(t: ^testing.T) {
	neg_files := []test_file {
		{path = []string{"a"}, length = 10},
		{path = []string{"b"}, length = -1},
	}
	info := multi_info("n", neg_files, 16, 1)
	torrent := wrap_info(info)
	expect_meta_error(t, torrent, .Invalid, "file length")
	if len(info) > 0 {
		delete(info)
	}
	if len(torrent) > 0 {
		delete(torrent)
	}
	zero_info := single_info("a", 0, 16, 1)
	zero_torrent := wrap_info(zero_info)
	expect_meta_error(t, zero_torrent, .Invalid, "total length")
	if len(zero_info) > 0 {
		delete(zero_info)
	}
	if len(zero_torrent) > 0 {
		delete(zero_torrent)
	}
	pl_info := single_info("a", 16, 0, 1)
	pl_torrent := wrap_info(pl_info)
	expect_meta_error(t, pl_torrent, .Invalid, "piece length")
	if len(pl_info) > 0 {
		delete(pl_info)
	}
	if len(pl_torrent) > 0 {
		delete(pl_torrent)
	}
	huge_info := single_info("a", 16, 512 * 1024 * 1024, 1)
	huge_torrent := wrap_info(huge_info)
	expect_meta_error(t, huge_torrent, .Invalid, "piece length")
	if len(huge_info) > 0 {
		delete(huge_info)
	}
	if len(huge_torrent) > 0 {
		delete(huge_torrent)
	}
	big_files := []test_file {
		{path = []string{"a"}, length = max(i64)},
		{path = []string{"b"}, length = max(i64)},
		{path = []string{"c"}, length = 2},
	}
	big_info := multi_info("n", big_files, 16, 1)
	big_torrent := wrap_info(big_info)
	expect_meta_error(t, big_torrent, .Invalid, "total length")
	if len(big_info) > 0 {
		delete(big_info)
	}
	if len(big_torrent) > 0 {
		delete(big_torrent)
	}
}

@(test)
test_invalid_pieces_and_structure :: proc(t: ^testing.T) {
	odd := single_info_fill("a", 16, 16, 21, 0)
	odd_torrent := wrap_info(odd)
	expect_meta_error(t, odd_torrent, .Invalid, "pieces")
	if len(odd) > 0 {
		delete(odd)
	}
	if len(odd_torrent) > 0 {
		delete(odd_torrent)
	}
	b := tdyn()
	defer delete(b)
	_ = dyn_push_byte(&b, 'd')
	tpush_kv_int(&b, "length", 16)
	tpush_kv_str(&b, "name", "a")
	tpush_kv_int(&b, "piece length", 16)
	_ = dyn_push_byte(&b, 'e')
	no_pieces := wrap_info(b[:])
	defer if len(no_pieces) > 0 {
		delete(no_pieces)
	}
	expect_meta_error(t, no_pieces, .Missing, "pieces")
	expect_meta_error(t, transmute([]u8)string("d1:xi1ee"), .Missing, "info")
	expect_meta_error(t, transmute([]u8)string("i1e"), .Invalid, "torrent structure")
	_, berr := parse_torrent(transmute([]u8)string("d4:info"))
	testing.expect_value(t, berr.kind, Metainfo_Error_Kind.Bencode)
	empty_files := tdyn()
	defer delete(empty_files)
	_ = dyn_push_byte(&empty_files, 'd')
	tpush_len_str(&empty_files, "files")
	_ = dyn_push_string(&empty_files, "le")
	tpush_kv_str(&empty_files, "name", "a")
	tpush_kv_int(&empty_files, "piece length", 16)
	tpush_len_str(&empty_files, "pieces")
	_ = dyn_push_string(&empty_files, "20:")
	for _ in 0 ..< 20 {
		_ = dyn_push_byte(&empty_files, 0)
	}
	_ = dyn_push_byte(&empty_files, 'e')
	empty_torrent := wrap_info(empty_files[:])
	defer if len(empty_torrent) > 0 {
		delete(empty_torrent)
	}
	expect_meta_error(t, empty_torrent, .Invalid, "file count")
}

@(test)
test_v2_only_needs_pieces_root_and_hybrid_has_v2_hash :: proc(t: ^testing.T) {
	b := tdyn()
	defer delete(b)
	_ = dyn_push_byte(&b, 'd')
	tpush_len_str(&b, "file tree")
	_ = dyn_push_string(&b, "d1:ad0:d6:lengthi16eeee")
	tpush_kv_int(&b, "meta version", 2)
	tpush_kv_str(&b, "name", "a")
	tpush_kv_int(&b, "piece length", 16384)
	_ = dyn_push_byte(&b, 'e')
	torrent := wrap_info(b[:])
	defer if len(torrent) > 0 {
		delete(torrent)
	}
	expect_meta_error(t, torrent, .Invalid, "pieces root")
	hb := tdyn()
	defer delete(hb)
	_ = dyn_push_byte(&hb, 'd')
	tpush_len_str(&hb, "file tree")
	_ = dyn_push_string(&hb, "d1:ad0:d6:lengthi16e11:pieces root32:")
	for _ in 0 ..< 32 {
		_ = dyn_push_byte(&hb, 0xab)
	}
	_ = dyn_push_string(&hb, "eee")
	tpush_kv_int(&hb, "length", 16)
	tpush_kv_int(&hb, "meta version", 2)
	tpush_kv_str(&hb, "name", "a")
	tpush_kv_int(&hb, "piece length", 16384)
	tpush_len_str(&hb, "pieces")
	_ = dyn_push_string(&hb, "20:")
	for _ in 0 ..< 20 {
		_ = dyn_push_byte(&hb, 0)
	}
	_ = dyn_push_byte(&hb, 'e')
	tb := tdyn()
	defer delete(tb)
	_ = dyn_push_string(&tb, "d4:info")
	_ = dyn_push_bytes(&tb, hb[:])
	_ = dyn_push_string(&tb, "12:piece layersdee")
	htorrent := tb[:]
	meta, err := parse_torrent(htorrent)
	if testing.expect(t, err.kind == .None, "hybrid parse failed") {
		testing.expect(t, meta.has_v2, "no v2 hash")
		testing.expect(t, meta.hybrid, "not hybrid")
		testing.expect_value(t, meta.info_hash_v2, sha256_of(hb[:]))
		testing.expect_value(t, meta.info_hash, sha1_of(hb[:]))
		testing.expect_value(t, len(meta.files), 1)
		if len(meta.files) == 1 {
			testing.expect_value(t, meta.files[0].pieces_root[0], u8(0xab))
			testing.expect_value(t, meta.files[0].length, u64(16))
		}
		metainfo_destroy(&meta)
	}
}
@(test)
test_parse_info_bytes_checks_the_hash :: proc(t: ^testing.T) {
	info := single_info("m", 40, 16, 3)
	defer if len(info) > 0 {
		delete(info)
	}
	want := sha1_of(info)
	tiers := [][]string{{"http://t/a", "junk"}, {"http://t/a"}}
	meta, err := parse_info_bytes(info, want, tiers)
	if testing.expect(t, err.kind == .None, "info bytes parse failed") {
		testing.expect_value(t, meta.info_hash, want)
		testing.expect_value(t, len(meta.trackers), 1)
		if len(meta.trackers) == 1 {
			testing.expect_value(t, meta.trackers[0][0], "http://t/a")
		}
		testing.expect_value(t, meta.name, "m")
		metainfo_destroy(&meta)
	}
	zero: [20]u8
	_, err2 := parse_info_bytes(info, zero, nil)
	testing.expect_value(t, err2.kind, Metainfo_Error_Kind.Hash_Mismatch)
	bad := transmute([]u8)string("i5e")
	_, err3 := parse_info_bytes(bad, sha1_of(bad), nil)
	testing.expect_value(t, err3.kind, Metainfo_Error_Kind.Invalid)
	testing.expect_value(t, err3.what, "info structure")
}

@(test)
test_too_large :: proc(t: ^testing.T) {
	big := make([]u8, MAX_TORRENT_BYTES + 1, context.allocator)
	defer delete(big, context.allocator)
	_, err := parse_torrent(big)
	testing.expect_value(t, err.kind, Metainfo_Error_Kind.Too_Large)
}