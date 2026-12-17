package bencode

// create_torrent and BEP 52 tests: torrents are built with the public
// builder, then info hashes and merkle roots are cross-checked against
// values recomputed here from the raw bytes (find_raw_dict_value) and
// from the content, never through the parser's own helpers.

import "core:testing"

pattern_bytes :: proc(n: int, seed: u8) -> []u8 {
	out := make([]u8, n, context.allocator)
	for i in 0 ..< n {
		out[i] = u8(i * 31 + int(seed))
	}
	return out
}

t_pair :: proc(a, b: [32]u8) -> [32]u8 {
	buf: [64]u8
	aa := a
	bb := b
	copy(buf[:32], aa[:])
	copy(buf[32:], bb[:])
	return sha256_of(buf[:])
}

t_bytes_of :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

create_ok :: proc(t: ^testing.T, opts: Create_Torrent_Options, files: []Create_File, contents: [][]u8) -> []u8 {
	out, err := create_torrent(opts, files, contents)
	if !testing.expect(t, err.kind == .None, "create_torrent failed") {
		return nil
	}
	return out
}

parse_ok :: proc(t: ^testing.T, torrent: []u8) -> Metainfo {
	meta, err := parse_torrent(torrent)
	if !testing.expect(t, err.kind == .None, "parse_torrent failed") {
		return Metainfo{}
	}
	return meta
}

@(test)
test_create_v1_round_trip :: proc(t: ^testing.T) {
	content := pattern_bytes(100, 7)
	defer delete(content)
	files := []Create_File{{path = {"a.bin"}, length = 100}}
	opts := Create_Torrent_Options{
		name = "a.bin",
		piece_length = 64,
		version = .V1,
		private = true,
		comment = "hi",
		created_by = "me",
		creation_date = i64(12345),
		trackers = {{"http://t1/announce", "udp://t2:6969/announce"}, {"https://t3/announce"}},
		web_seeds = {"http://seed/x/file"},
	}
	out := create_ok(t, opts, files, {content})
	if out == nil {
		return
	}
	defer delete(out)
	raw_info, rok := find_raw_dict_value(out, "info")
	testing.expect(t, rok, "info span missing")
	meta := parse_ok(t, out)
	defer metainfo_destroy(&meta)
	testing.expect_value(t, meta.info_hash, sha1_of(raw_info))
	testing.expect(t, !meta.has_v2 && !meta.hybrid, "v1 flagged v2")
	testing.expect_value(t, meta.name, "a.bin")
	testing.expect_value(t, meta.total_length, u64(100))
	testing.expect_value(t, len(meta.piece_hashes), 2)
	testing.expect(t, meta.private, "private flag lost")
	testing.expect_value(t, meta.comment, "hi")
	testing.expect_value(t, meta.created_by, "me")
	if date, has := meta.creation_date.(i64); has {
		testing.expect_value(t, date, i64(12345))
	} else {
		testing.expect(t, false, "creation date lost")
	}
	testing.expect_value(t, len(meta.trackers), 2)
	if len(meta.trackers) == 2 {
		testing.expect_value(t, len(meta.trackers[0]), 2)
		testing.expect_value(t, meta.trackers[0][1], "udp://t2:6969/announce")
	}
	testing.expect_value(t, len(meta.web_seeds), 1)
}

@(test)
test_create_v1_multi_round_trip :: proc(t: ^testing.T) {
	a := pattern_bytes(10, 1)
	b := pattern_bytes(70, 2)
	defer delete(a)
	defer delete(b)
	files := []Create_File{
		{path = {"dir", "a.txt"}, length = 10},
		{path = {"b.bin"}, length = 70},
	}
	opts := Create_Torrent_Options{name = "root", piece_length = 64, version = .V1}
	out := create_ok(t, opts, files, {a, b})
	if out == nil {
		return
	}
	defer delete(out)
	meta := parse_ok(t, out)
	defer metainfo_destroy(&meta)
	testing.expect(t, meta.multi_file, "multi flag")
	testing.expect_value(t, len(meta.files), 2)
	testing.expect_value(t, len(meta.piece_hashes), 2)
	testing.expect_value(t, meta.total_length, u64(80))
	if len(meta.files) == 2 {
		testing.expect_value(t, meta.files[1].offset, u64(10))
		testing.expect_value(t, meta.files[1].path[0], "b.bin")
	}
	path1, pok := metainfo_file_path(&meta, 0)
	testing.expect(t, pok && path1 == "root/dir/a.txt", "multi file path")
	if pok {
		delete(path1)
	}
}

@(test)
test_create_v2_round_trip_independent_root :: proc(t: ^testing.T) {
	content := pattern_bytes(40000, 3)
	defer delete(content)
	files := []Create_File{{path = {"big.bin"}, length = 40000}}
	opts := Create_Torrent_Options{
		piece_length = 16384,
		version = .V2,
		trackers = {{"http://tracker.example/announce"}},
	}
	out := create_ok(t, opts, files, {content})
	if out == nil {
		return
	}
	defer delete(out)
	raw_info, rok := find_raw_dict_value(out, "info")
	testing.expect(t, rok, "info span missing")
	meta := parse_ok(t, out)
	defer metainfo_destroy(&meta)
	testing.expect(t, meta.has_v2 && meta.meta_version == 2, "v2 flags")
	testing.expect(t, !meta.hybrid, "v2-only marked hybrid")
	testing.expect_value(t, meta.info_hash_v2, sha256_of(raw_info))
	testing.expect_value(t, metainfo_info_hash_v2_truncated(&meta), info_hash_v2_truncated(sha256_of(raw_info)))
	testing.expect_value(t, len(meta.piece_hashes), 0)
	testing.expect_value(t, metainfo_v2_piece_count(&meta), u32(3))
	trunc := info_hash_v2_truncated(sha256_of(raw_info))
	full := sha256_of(raw_info)
	trunc_ok := true
	for i in 0 ..< 20 {
		if trunc[i] != full[i] {
			trunc_ok = false
		}
	}
	testing.expect(t, trunc_ok, "truncated hash is not a prefix")
	// Independent merkle root: piece length equals block size, so each
	// piece hash is its block hash; layer is padded with the zero hash
	// to 4 entries, then paired.
	b0 := sha256_of(content[0:16384])
	b1 := sha256_of(content[16384:32768])
	b2 := sha256_of(content[32768:])
	zero32: [32]u8
	want_root := t_pair(t_pair(b0, b1), t_pair(b2, zero32))
	testing.expect_value(t, len(meta.files), 1)
	if len(meta.files) == 1 {
		testing.expect(t, meta.files[0].has_pieces_root, "pieces root missing")
		testing.expect_value(t, meta.files[0].pieces_root, want_root)
		testing.expect_value(t, meta.files[0].path[0], "big.bin")
	}
	// The stored piece layer must reduce to the same root.
	root_val, rerr := decode(out)
	if !testing.expect(t, rerr.kind == .None, "torrent decode failed") {
		return
	}
	defer value_destroy(root_val)
	root_dict, dok := value_as_dict(root_val)
	if !testing.expect(t, dok, "root not dict") {
		return
	}
	layers, lok := dict_get_dict(&root_dict, "piece layers")
	testing.expect(t, lok, "piece layers missing")
	if lok {
		layer, bok := dict_get_bytes_key(&layers, want_root[:])
		testing.expect(t, bok && len(layer) == 96, "piece layer shape")
		if bok && len(layer) == 96 {
			l0: [32]u8
			l1: [32]u8
			l2: [32]u8
			copy(l0[:], layer[0:32])
			copy(l1[:], layer[32:64])
			copy(l2[:], layer[64:96])
			testing.expect_value(t, l0, b0)
			testing.expect_value(t, t_pair(t_pair(l0, l1), t_pair(l2, zero32)), want_root)
		}
	}
}

@(test)
test_create_hybrid_round_trip :: proc(t: ^testing.T) {
	a := pattern_bytes(100, 5)
	b := pattern_bytes(20000, 9)
	defer delete(a)
	defer delete(b)
	files := []Create_File{
		{path = {"a.txt"}, length = 100},
		{path = {"dir", "b.bin"}, length = 20000},
		{path = {"empty.txt"}, length = 0},
	}
	opts := Create_Torrent_Options{name = "root", piece_length = 16384, version = .Hybrid}
	out := create_ok(t, opts, files, {a, b, {}})
	if out == nil {
		return
	}
	defer delete(out)
	raw_info, rok := find_raw_dict_value(out, "info")
	testing.expect(t, rok, "info span missing")
	meta := parse_ok(t, out)
	defer metainfo_destroy(&meta)
	testing.expect(t, meta.has_v2 && meta.hybrid && metainfo_is_hybrid(&meta), "hybrid flags")
	testing.expect_value(t, meta.info_hash, sha1_of(raw_info))
	testing.expect_value(t, meta.info_hash_v2, sha256_of(raw_info))
	testing.expect_value(t, len(meta.piece_hashes), 3)
	testing.expect_value(t, metainfo_v2_piece_count(&meta), u32(3))
	testing.expect_value(t, len(meta.files), 5)
	if len(meta.files) == 5 {
		testing.expect(t, !meta.files[0].padding, "file 0 padding")
		testing.expect(t, meta.files[1].padding, "pad entry not flagged")
		testing.expect_value(t, meta.files[1].length, u64(16284))
		testing.expect_value(t, meta.files[2].offset, u64(16384))
		testing.expect_value(t, meta.files[2].length, u64(20000))
		testing.expect(t, meta.files[3].padding, "pad before empty file")
		testing.expect_value(t, meta.files[4].length, u64(0))
		testing.expect(t, meta.files[2].has_pieces_root, "b pieces root missing")
		// b.bin: two block hashes (full block, then a short block hashed
		// as-is); with piece length equal to block size, each is one
		// piece hash, and the root is their pair hash.
		p0 := sha256_of(b[0:16384])
		p1 := sha256_of(b[16384:])
		testing.expect_value(t, meta.files[2].pieces_root, t_pair(p0, p1))
		testing.expect_value(t, meta.files[0].pieces_root, sha256_of(a))
		testing.expect(t, !meta.files[4].has_pieces_root, "empty file has root")
	}
	// v1 piece 1 is the first 16384 bytes of the padded stream:
	// file b from its start (piece aligned by the pad file).
}

@(test)
test_create_v2_empty_file :: proc(t: ^testing.T) {
	files := []Create_File{{path = {"empty"}, length = 0}}
	opts := Create_Torrent_Options{piece_length = 16384, version = .V2}
	out := create_ok(t, opts, files, {{}})
	if out == nil {
		return
	}
	defer delete(out)
	meta := parse_ok(t, out)
	defer metainfo_destroy(&meta)
	testing.expect_value(t, len(meta.files), 1)
	testing.expect_value(t, meta.total_length, u64(0))
	testing.expect_value(t, metainfo_v2_piece_count(&meta), u32(0))
}

@(test)
test_create_builder_chunked_feed :: proc(t: ^testing.T) {
	content := pattern_bytes(5000, 11)
	defer delete(content)
	files := []Create_File{{path = {"c.bin"}, length = 5000}}
	opts := Create_Torrent_Options{piece_length = 16384, version = .V2}
	one_shot := create_ok(t, opts, files, {content})
	if one_shot == nil {
		return
	}
	defer delete(one_shot)
	b, ierr := create_torrent_builder_init(opts, files)
	if !testing.expect(t, ierr.kind == .None, "builder init failed") {
		return
	}
	defer create_torrent_builder_destroy(&b)
	testing.expect(t, create_torrent_feed(&b, content[:1]).kind == .None, "feed 1")
	testing.expect(t, create_torrent_feed(&b, content[1:1000]).kind == .None, "feed 2")
	early, early_err := create_torrent_finish(&b)
	testing.expect_value(t, early_err.kind, Create_Error_Kind.Incomplete)
	if len(early) > 0 {
		delete(early)
	}
	testing.expect(t, create_torrent_feed(&b, content[1000:]).kind == .None, "feed 3")
	out, ferr := create_torrent_finish(&b)
	if !testing.expect(t, ferr.kind == .None, "finish failed") {
		return
	}
	defer delete(out)
	same := len(out) == len(one_shot)
	if same {
		for i in 0 ..< len(out) {
			if out[i] != one_shot[i] {
				same = false
				break
			}
		}
	}
	testing.expect(t, same, "chunked feed differs from one-shot")
}

@(test)
test_create_errors :: proc(t: ^testing.T) {
	content := pattern_bytes(10, 3)
	defer delete(content)
	files := []Create_File{{path = {"a"}, length = 10}}
	_, e1 := create_torrent(Create_Torrent_Options{piece_length = 1000, version = .V2}, files, {content})
	testing.expect_value(t, e1.kind, Create_Error_Kind.Invalid)
	testing.expect_value(t, e1.what, "piece length")
	nine := pattern_bytes(9, 3)
	_, e2 := create_torrent(Create_Torrent_Options{piece_length = 64}, files, {nine})
	delete(nine)
	testing.expect_value(t, e2.kind, Create_Error_Kind.Invalid)
	dup := []Create_File{{path = {"x"}, length = 1}, {path = {"x"}, length = 1}}
	_, e3 := create_torrent(Create_Torrent_Options{name = "r", piece_length = 64}, dup, {content[:1], content[:1]})
	testing.expect_value(t, e3.kind, Create_Error_Kind.Invalid)
	b, ierr := create_torrent_builder_init(Create_Torrent_Options{piece_length = 64}, files)
	if testing.expect(t, ierr.kind == .None, "builder init") {
		defer create_torrent_builder_destroy(&b)
		testing.expect(t, create_torrent_feed(&b, content).kind == .None, "feed exact")
		oerr := create_torrent_feed(&b, content[:1])
		testing.expect_value(t, oerr.kind, Create_Error_Kind.Invalid)
	}
}

@(test)
test_piece_layers_mismatch_rejected :: proc(t: ^testing.T) {
	content := pattern_bytes(40000, 4)
	defer delete(content)
	files := []Create_File{{path = {"big.bin"}, length = 40000}}
	opts := Create_Torrent_Options{piece_length = 16384, version = .Hybrid}
	out := create_ok(t, opts, files, {content})
	if out == nil {
		return
	}
	defer delete(out)
	root_val, derr := decode(out)
	if !testing.expect(t, derr.kind == .None, "decode for mutation") {
		return
	}
	root_dict, dok := value_as_dict(root_val)
	layers, lok := dict_get_dict(&root_dict, "piece layers")
	mutated := false
	if dok && lok && len(layers.entries) == 1 {
		if val, vok := value_as_bytes(layers.entries[0].value); vok && len(val) > 0 {
			val[0] = val[0] ~ 0xff
			mutated = true
		}
	}
	rebuilt, eerr := encode(root_val)
	value_destroy(root_val)
	testing.expect(t, mutated && eerr.kind == .None, "mutate/rebuild failed")
	if eerr.kind != .None {
		return
	}
	defer delete(rebuilt)
	_, perr := parse_torrent(rebuilt)
	testing.expect_value(t, perr.kind, Metainfo_Error_Kind.Invalid)
	testing.expect_value(t, perr.what, "piece layers")
}

@(test)
test_parse_info_bytes_v2_and_btmh_round_trip :: proc(t: ^testing.T) {
	content := pattern_bytes(20000, 6)
	defer delete(content)
	files := []Create_File{{path = {"f.bin"}, length = 20000}}
	opts := Create_Torrent_Options{piece_length = 16384, version = .Hybrid}
	out := create_ok(t, opts, files, {content})
	if out == nil {
		return
	}
	defer delete(out)
	meta := parse_ok(t, out)
	defer metainfo_destroy(&meta)
	raw_info, rok := find_raw_dict_value(out, "info")
	testing.expect(t, rok, "info span missing")
	via_bytes, berr := parse_info_bytes_v2(raw_info, meta.info_hash_v2, {{"http://t/announce"}})
	if testing.expect(t, berr.kind == .None, "parse_info_bytes_v2 failed") {
		testing.expect(t, via_bytes.has_v2 && via_bytes.hybrid, "v2 bytes flags")
		testing.expect_value(t, len(via_bytes.trackers), 1)
		metainfo_destroy(&via_bytes)
	}
	_, werr := parse_info_bytes_v2(raw_info, sha256_of(t_bytes_of("nope")), nil)
	testing.expect_value(t, werr.kind, Metainfo_Error_Kind.Hash_Mismatch)
	// Hybrid magnet round trip carries both xt values.
	mag := Magnet{
		info_hash = meta.info_hash,
		has_v1 = true,
		info_hash_v2 = meta.info_hash_v2,
		has_v2 = true,
		trackers = {"http://t/announce"},
	}
	uri, uerr := magnet_to_uri(&mag)
	if !testing.expect(t, uerr == .None, "magnet_to_uri failed") {
		return
	}
	testing.expect(t, uerr == .None, "uri err")
	hex2, hok := info_hash_v2_to_hex(meta.info_hash_v2)
	testing.expect(t, hok, "v2 hex")
	if hok {
		delete(hex2)
	}
	back, perr := parse_magnet(uri)
	if testing.expect(t, perr == .None, "magnet reparse failed") {
		testing.expect(t, back.has_v1 && back.has_v2, "hybrid magnet lost a hash")
		testing.expect_value(t, back.info_hash, meta.info_hash)
		testing.expect_value(t, back.info_hash_v2, meta.info_hash_v2)
		magnet_destroy(&back)
	}
	delete(uri)
}
@(test)
test_create_v2_large_piece_merkle :: proc(t: ^testing.T) {
	zero32: [32]u8
	// Two pieces at 64 KiB: piece 0 is four full blocks; piece 1 has
	// three blocks (last one short) and is padded with a zero leaf to
	// blocks-per-piece. Hybrid single file (no padding files).
	content := pattern_bytes(100000, 13)
	defer delete(content)
	files := []Create_File{{path = {"big.bin"}, length = 100000}}
	opts := Create_Torrent_Options{piece_length = 65536, version = .Hybrid}
	out := create_ok(t, opts, files, {content})
	if out == nil {
		return
	}
	defer delete(out)
	meta := parse_ok(t, out)
	defer metainfo_destroy(&meta)
	testing.expect(t, meta.hybrid, "not hybrid")
	b0 := sha256_of(content[0:16384])
	b1 := sha256_of(content[16384:32768])
	b2 := sha256_of(content[32768:49152])
	b3 := sha256_of(content[49152:65536])
	p0 := t_pair(t_pair(b0, b1), t_pair(b2, b3))
	c0 := sha256_of(content[65536:81920])
	c1 := sha256_of(content[81920:98304])
	c2 := sha256_of(content[98304:])
	p1 := t_pair(t_pair(c0, c1), t_pair(c2, zero32))
	testing.expect_value(t, len(meta.files), 1)
	if len(meta.files) == 1 {
		testing.expect_value(t, meta.files[0].pieces_root, t_pair(p0, p1))
	}
	testing.expect_value(t, len(meta.piece_hashes), 2)
	// A file smaller than one 64 KiB piece: the first (only) piece pads
	// its blocks to the next power of two (2), not to blocks-per-piece.
	small := pattern_bytes(20000, 14)
	defer delete(small)
	sfiles := []Create_File{{path = {"s.bin"}, length = 20000}}
	sout := create_ok(t, Create_Torrent_Options{piece_length = 65536, version = .V2}, sfiles, {small})
	if sout == nil {
		return
	}
	defer delete(sout)
	smeta := parse_ok(t, sout)
	defer metainfo_destroy(&smeta)
	sb0 := sha256_of(small[0:16384])
	sb1 := sha256_of(small[16384:])
	testing.expect_value(t, len(smeta.files), 1)
	if len(smeta.files) == 1 {
		testing.expect_value(t, smeta.files[0].pieces_root, t_pair(sb0, sb1))
	}
}