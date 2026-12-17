package bencode

// .torrent metainfo (BEP 3, BEP 47 padding, BEP 19 web seeds, BEP 52
// v2/hybrid): the v1 SHA-1 and v2 SHA-256 info hashes are over the raw
// info dict bytes, never a re-encoding. V2-only torrents (meta version
// 2, file tree, no v1 pieces) parse with piece_hashes empty; hybrid
// torrents carry both views and are cross-checked (see v2.odin). File
// paths are sanitized below the torrent name on every OS; components
// that sanitize to nothing are dropped, and a file whose path becomes
// empty is rejected.

import "core:crypto/hash"
import "core:mem"
import "core:strings"

MAX_TORRENT_BYTES :: 64 * 1024 * 1024
MAX_PIECE_LENGTH :: 256 * 1024 * 1024
MAX_FILES :: 1_000_000
MAX_URLS :: 200
MAX_TEXT_RUNES :: 4096
MAX_COMPONENT_BYTES :: 240
MAX_EXTENSION_BYTES :: 16

// Metainfo_Error_Kind is what went wrong. None means success.
Metainfo_Error_Kind :: enum {
	None,
	Too_Large,
	Bencode,
	Missing,
	Invalid,
	V2_Only,
	Hash_Mismatch,
	Out_Of_Memory,
}

// Metainfo_Error: what names the missing/invalid field (a static string
// like "info" or "piece count"); bencode carries the decode error when
// kind is Bencode.
Metainfo_Error :: struct {
	kind:    Metainfo_Error_Kind,
	what:    string,
	bencode: Error,
}

meta_error :: proc "contextless" (kind: Metainfo_Error_Kind, what: string) -> Metainfo_Error {
	return Metainfo_Error{kind = kind, what = what}
}

meta_bencode_error :: proc "contextless" (e: Error) -> Metainfo_Error {
	return Metainfo_Error{kind = .Bencode, bencode = e}
}

// File_Entry is one file of the torrent content.
File_Entry :: struct {
	path:            []string,
	length:          u64,
	offset:          u64,
	padding:         bool,
	pieces_root:     [32]u8,
	has_pieces_root: bool,
}

// Metainfo is a parsed .torrent file. All slices and strings are owned
// with the allocator given to parse_torrent; free with metainfo_destroy.
Metainfo :: struct {
	info_hash:    [20]u8,
	info_hash_v2: [32]u8,
	has_v2:       bool,
	meta_version: u32,
	hybrid:       bool,
	info_bytes:   []u8,
	name:         string,
	piece_length: u32,
	piece_hashes: [][20]u8,
	files:        []File_Entry,
	total_length: u64,
	private:      bool,
	trackers:     [][]string,
	web_seeds:    []string,
	comment:      Maybe(string),
	created_by:   Maybe(string),
	creation_date: Maybe(i64),
	multi_file:   bool,
}

// metainfo_destroy frees everything parse_torrent allocated. Safe on a
// zero or partially built Metainfo.
metainfo_destroy :: proc(m: ^Metainfo, allocator := context.allocator) {
	if m == nil {
		return
	}
	if len(m.info_bytes) > 0 {
		delete(m.info_bytes, allocator)
	}
	if len(m.name) > 0 {
		delete(m.name, allocator)
	}
	if len(m.piece_hashes) > 0 {
		delete(m.piece_hashes, allocator)
	}
	for file in m.files {
		for part in file.path {
			if len(part) > 0 {
				delete(part, allocator)
			}
		}
		if len(file.path) > 0 {
			delete(file.path, allocator)
		}
	}
	if len(m.files) > 0 {
		delete(m.files, allocator)
	}
	destroy_tiers(m.trackers, allocator)
	for seed in m.web_seeds {
		if len(seed) > 0 {
			delete(seed, allocator)
		}
	}
	if len(m.web_seeds) > 0 {
		delete(m.web_seeds, allocator)
	}
	if s, ok := m.comment.(string); ok && len(s) > 0 {
		delete(s, allocator)
	}
	if s, ok := m.created_by.(string); ok && len(s) > 0 {
		delete(s, allocator)
	}
	m^ = Metainfo{}
}

destroy_tiers :: proc(tiers: [][]string, allocator: mem.Allocator) {
	for tier in tiers {
		for url in tier {
			if len(url) > 0 {
				delete(url, allocator)
			}
		}
		if len(tier) > 0 {
			delete(tier, allocator)
		}
	}
	if len(tiers) > 0 {
		delete(tiers, allocator)
	}
}

// parse_torrent parses a .torrent file's bytes.
parse_torrent :: proc(data: []u8, allocator := context.allocator) -> (Metainfo, Metainfo_Error) {
	if len(data) > MAX_TORRENT_BYTES {
		return Metainfo{}, meta_error(.Too_Large, "")
	}
	root_val, berr := decode(data, allocator)
	if berr.kind != .None {
		return Metainfo{}, meta_bencode_error(berr)
	}
	defer value_destroy(root_val, allocator)
	root, ok := value_as_dict(root_val)
	if !ok {
		return Metainfo{}, meta_error(.Invalid, "torrent structure")
	}
	info, iok := dict_get_dict(&root, "info")
	if !iok {
		return Metainfo{}, meta_error(.Missing, "info")
	}
	layers: ^Dict
	layers_present := false
	if lv := dict_get(&root, "piece layers"); lv != nil {
		layer_dict, lok := value_as_dict(lv^)
		if !lok {
			return Metainfo{}, meta_error(.Invalid, "piece layers")
		}
		layers_copy := layer_dict
		layers = &layers_copy
		layers_present = true
	}
	meta, merr := parse_info_dict(&info, info.raw, allocator, layers, layers_present, true)
	if merr.kind != .None {
		return Metainfo{}, merr
	}
	trackers, tok := root_trackers(&root, allocator)
	if !tok {
		metainfo_destroy(&meta, allocator)
		return Metainfo{}, meta_error(.Out_Of_Memory, "")
	}
	meta.trackers = trackers
	seeds, sok := root_web_seeds(&root, allocator)
	if !sok {
		metainfo_destroy(&meta, allocator)
		return Metainfo{}, meta_error(.Out_Of_Memory, "")
	}
	meta.web_seeds = seeds
	comment, cok := text_field(&root, "comment", allocator)
	if !cok {
		metainfo_destroy(&meta, allocator)
		return Metainfo{}, meta_error(.Out_Of_Memory, "")
	}
	meta.comment = comment
	created_by, cok2 := text_field(&root, "created by", allocator)
	if !cok2 {
		metainfo_destroy(&meta, allocator)
		return Metainfo{}, meta_error(.Out_Of_Memory, "")
	}
	meta.created_by = created_by
	if date, dok := dict_get_int(&root, "creation date"); dok {
		meta.creation_date = date
	}
	return meta, Metainfo_Error{}
}

// parse_info_bytes builds a Metainfo from an info dict fetched via a
// magnet link; the bytes must hash (v1 SHA-1) to expected. Trackers are
// borrowed tiers, cleaned and cloned into the result.
parse_info_bytes :: proc(data: []u8, expected: [20]u8, trackers: [][]string, allocator := context.allocator) -> (Metainfo, Metainfo_Error) {
	return parse_info_bytes_impl(data, expected, [32]u8{}, false, trackers, allocator)
}

// parse_info_bytes_v2 builds a Metainfo from an info dict fetched via a
// magnet link; the bytes must hash (v2 SHA-256) to expected. Piece
// layers are not part of the info dict, so they cannot be validated on
// this path.
parse_info_bytes_v2 :: proc(data: []u8, expected: [32]u8, trackers: [][]string, allocator := context.allocator) -> (Metainfo, Metainfo_Error) {
	return parse_info_bytes_impl(data, [20]u8{}, expected, true, trackers, allocator)
}

parse_info_bytes_impl :: proc(data: []u8, expected_v1: [20]u8, expected_v2: [32]u8, use_v2: bool, trackers: [][]string, allocator: mem.Allocator) -> (Metainfo, Metainfo_Error) {
	if len(data) > MAX_TORRENT_BYTES {
		return Metainfo{}, meta_error(.Too_Large, "")
	}
	if use_v2 {
		digest32: [32]u8
		hash.hash_bytes_to_buffer(.SHA256, data, digest32[:])
		if digest32 != expected_v2 {
			return Metainfo{}, meta_error(.Hash_Mismatch, "")
		}
	} else {
		digest: [20]u8
		hash.hash_bytes_to_buffer(.Insecure_SHA1, data, digest[:])
		if digest != expected_v1 {
			return Metainfo{}, meta_error(.Hash_Mismatch, "")
		}
	}
	val, berr := decode(data, allocator)
	if berr.kind != .None {
		return Metainfo{}, meta_bencode_error(berr)
	}
	defer value_destroy(val, allocator)
	dict, ok := value_as_dict(val)
	if !ok {
		return Metainfo{}, meta_error(.Invalid, "info structure")
	}
	meta, merr := parse_info_dict(&dict, data, allocator, nil, false, false)
	if merr.kind != .None {
		return Metainfo{}, merr
	}
	cleaned, cok := clean_string_tiers(trackers, allocator)
	if !cok {
		metainfo_destroy(&meta, allocator)
		return Metainfo{}, meta_error(.Out_Of_Memory, "")
	}
	meta.trackers = cleaned
	return meta, Metainfo_Error{}
}

// parse_info_dict fills the info-derived fields of a Metainfo. On error
// everything allocated so far is freed. layers/layers_present describe
// the top-level piece layers dict (v2 validation); validate_layers is
// false for info bytes fetched without the torrent root (magnets).
parse_info_dict :: proc(info: ^Dict, raw_info: []u8, allocator: mem.Allocator, layers: ^Dict, layers_present: bool, validate_layers: bool) -> (Metainfo, Metainfo_Error) {
	meta: Metainfo
	hash.hash_bytes_to_buffer(.Insecure_SHA1, raw_info, meta.info_hash[:])
	if mv, mv_ok := dict_get_int(info, "meta version"); mv_ok {
		if mv != 2 {
			return Metainfo{}, meta_error(.Invalid, "meta version")
		}
		meta.has_v2 = true
		meta.meta_version = 2
		hash.hash_bytes_to_buffer(.SHA256, raw_info, meta.info_hash_v2[:])
	}
	meta.info_bytes = clone_bytes(raw_info, allocator)
	piece_length, pl_ok := dict_get_int(info, "piece length")
	if !pl_ok || piece_length <= 0 || piece_length > MAX_PIECE_LENGTH {
		metainfo_destroy(&meta, allocator)
		return Metainfo{}, meta_error(.Invalid, "piece length")
	}
	meta.piece_length = u32(piece_length)
	if meta.has_v2 && (!is_pow2_u32(meta.piece_length) || meta.piece_length < V2_BLOCK_SIZE) {
		metainfo_destroy(&meta, allocator)
		return Metainfo{}, meta_error(.Invalid, "piece length")
	}
	if meta.has_v2 {
		verr := fill_metainfo_v2(&meta, info, layers, layers_present, validate_layers, allocator)
		if verr.kind != .None {
			metainfo_destroy(&meta, allocator)
			return Metainfo{}, verr
		}
	} else {
		hashes, herr := parse_piece_hashes(info, allocator)
		if herr.kind != .None {
			metainfo_destroy(&meta, allocator)
			return Metainfo{}, herr
		}
		meta.piece_hashes = hashes
		name, nerr := parse_torrent_name(info, meta.info_hash, allocator)
		if nerr.kind != .None {
			metainfo_destroy(&meta, allocator)
			return Metainfo{}, nerr
		}
		meta.name = name
		files, total, multi, ferr := parse_files(info, name, allocator)
		if ferr.kind != .None {
			metainfo_destroy(&meta, allocator)
			return Metainfo{}, ferr
		}
		meta.files = files
		meta.total_length = total
		meta.multi_file = multi
		want_pieces := total / u64(meta.piece_length)
		if total % u64(meta.piece_length) != 0 {
			want_pieces += 1
		}
		if want_pieces != u64(len(meta.piece_hashes)) {
			metainfo_destroy(&meta, allocator)
			return Metainfo{}, meta_error(.Invalid, "piece count")
		}
	}
	if priv, pok := dict_get_int(info, "private"); pok && priv == 1 {
		meta.private = true
	}
	return meta, Metainfo_Error{}
}

int_field_is :: proc(d: ^Dict, key: string, want: i64) -> bool {
	v, ok := dict_get_int(d, key)
	return ok && v == want
}

clone_bytes :: proc(data: []u8, allocator: mem.Allocator) -> []u8 {
	if len(data) == 0 {
		return nil
	}
	out := make([]u8, len(data), allocator)
	copy(out, data)
	return out
}

parse_piece_hashes :: proc(info: ^Dict, allocator: mem.Allocator) -> ([][20]u8, Metainfo_Error) {
	pieces, ok := dict_get_bytes(info, "pieces")
	if !ok {
		if int_field_is(info, "meta version", 2) {
			return nil, meta_error(.V2_Only, "")
		}
		return nil, meta_error(.Missing, "pieces")
	}
	if len(pieces) == 0 || len(pieces) % 20 != 0 {
		return nil, meta_error(.Invalid, "pieces")
	}
	count := len(pieces) / 20
	out := make([][20]u8, count, allocator)
	for i in 0 ..< count {
		copy(out[i][:], pieces[i * 20:(i + 1) * 20])
	}
	return out, Metainfo_Error{}
}

parse_torrent_name :: proc(info: ^Dict, info_hash: [20]u8, allocator: mem.Allocator) -> (string, Metainfo_Error) {
	raw, ok := dict_get_bytes(info, "name.utf-8")
	if !ok {
		raw, ok = dict_get_bytes(info, "name")
	}
	if !ok {
		return "", meta_error(.Missing, "name")
	}
	lossy, lok := bytes_to_lossy_string(raw, allocator)
	if !lok {
		return "", meta_error(.Out_Of_Memory, "")
	}
	defer if len(lossy) > 0 {
		delete(lossy, allocator)
	}
	comp, status := sanitize_component(lossy, allocator)
	switch status {
	case .Ok:
		return comp, Metainfo_Error{}
	case .None_:
		hex, hok := info_hash_to_hex(info_hash, allocator)
		if !hok {
			return "", meta_error(.Out_Of_Memory, "")
		}
		return hex, Metainfo_Error{}
	case .Out_Of_Memory:
		return "", meta_error(.Out_Of_Memory, "")
	}
	return "", meta_error(.Out_Of_Memory, "")
}

// info_hash_to_hex renders a v1 hash as 40 lowercase hex digits (owned).
info_hash_to_hex :: proc(h: [20]u8, allocator := context.allocator) -> (string, bool) {
	hh := h
	return hex_encode(hh[:], allocator)
}

// info_hash_v2_to_hex renders a v2 hash as 64 lowercase hex digits.
info_hash_v2_to_hex :: proc(h: [32]u8, allocator := context.allocator) -> (string, bool) {
	hh := h
	return hex_encode(hh[:], allocator)
}

parse_files :: proc(info: ^Dict, name: string, allocator: mem.Allocator) -> ([]File_Entry, u64, bool, Metainfo_Error) {
	files_val := dict_get(info, "files")
	if files_val == nil {
		length_i, ok := dict_get_int(info, "length")
		if !ok {
			return nil, 0, false, meta_error(.Missing, "length")
		}
		if length_i < 0 {
			return nil, 0, false, meta_error(.Invalid, "file length")
		}
		if length_i == 0 {
			return nil, 0, false, meta_error(.Invalid, "total length")
		}
		path := make([]string, 1, allocator)
		cloned, cerr := strings.clone(name, allocator)
		if cerr != nil {
			delete(path, allocator)
			return nil, 0, false, meta_error(.Out_Of_Memory, "")
		}
		path[0] = cloned
		files := make([]File_Entry, 1, allocator)
		files[0] = File_Entry{path = path, length = u64(length_i), offset = 0, padding = false}
		return files, u64(length_i), false, Metainfo_Error{}
	}
	list, lok := value_as_list(files_val^)
	if !lok {
		return nil, 0, false, meta_error(.Invalid, "files")
	}
	if len(list.items) == 0 || len(list.items) > MAX_FILES {
		return nil, 0, false, meta_error(.Invalid, "file count")
	}
	dyn := make([dynamic]File_Entry, allocator)
	offset: u64 = 0
	for item in list.items {
		entry_dict, dok := value_as_dict(item)
		if !dok {
			destroy_dyn_files(dyn, allocator)
			return nil, 0, false, meta_error(.Invalid, "file entry")
		}
		file, ferr := parse_file_entry(&entry_dict, offset, allocator)
		if ferr.kind != .None {
			destroy_dyn_files(dyn, allocator)
			return nil, 0, false, ferr
		}
		if file.length > max(u64) - offset {
			destroy_file_path(file.path, allocator)
			destroy_dyn_files(dyn, allocator)
			return nil, 0, false, meta_error(.Invalid, "total length")
		}
		offset += file.length
		_, aerr := append(&dyn, file)
		if aerr != nil {
			destroy_file_path(file.path, allocator)
			destroy_dyn_files(dyn, allocator)
			return nil, 0, false, meta_error(.Out_Of_Memory, "")
		}
	}
	if offset == 0 {
		destroy_dyn_files(dyn, allocator)
		return nil, 0, false, meta_error(.Invalid, "total length")
	}
	return dyn[:], offset, true, Metainfo_Error{}
}

destroy_dyn_files :: proc(dyn: [dynamic]File_Entry, allocator: mem.Allocator) {
	for f in dyn {
		destroy_file_path(f.path, allocator)
	}
	delete(dyn)
}

destroy_file_path :: proc(path: []string, allocator: mem.Allocator) {
	for part in path {
		if len(part) > 0 {
			delete(part, allocator)
		}
	}
	if len(path) > 0 {
		delete(path, allocator)
	}
}

parse_file_entry :: proc(d: ^Dict, offset: u64, allocator: mem.Allocator) -> (File_Entry, Metainfo_Error) {
	length_i, ok := dict_get_int(d, "length")
	if !ok {
		return File_Entry{}, meta_error(.Missing, "file length")
	}
	if length_i < 0 {
		return File_Entry{}, meta_error(.Invalid, "file length")
	}
	parts, pok := dict_get_list(d, "path.utf-8")
	if !pok {
		parts, pok = dict_get_list(d, "path")
	}
	if !pok {
		return File_Entry{}, meta_error(.Missing, "file path")
	}
	dyn := make([dynamic]string, allocator)
	for part in parts.items {
		bs, bok := value_as_bytes(part)
		if !bok {
			destroy_dyn_strings(dyn, allocator)
			return File_Entry{}, meta_error(.Invalid, "file path")
		}
		lossy, lok := bytes_to_lossy_string(bs, allocator)
		if !lok {
			destroy_dyn_strings(dyn, allocator)
			return File_Entry{}, meta_error(.Out_Of_Memory, "")
		}
		comp, status := sanitize_component(lossy, allocator)
		if len(lossy) > 0 {
			delete(lossy, allocator)
		}
		switch status {
		case .Ok:
			_, aerr := append(&dyn, comp)
			if aerr != nil {
				if len(comp) > 0 {
					delete(comp, allocator)
				}
				destroy_dyn_strings(dyn, allocator)
				return File_Entry{}, meta_error(.Out_Of_Memory, "")
			}
		case .None_:
		case .Out_Of_Memory:
			destroy_dyn_strings(dyn, allocator)
			return File_Entry{}, meta_error(.Out_Of_Memory, "")
		}
	}
	if len(dyn) == 0 {
		delete(dyn)
		return File_Entry{}, meta_error(.Invalid, "file path")
	}
	padding := false
	if attr, aok := dict_get_bytes(d, "attr"); aok {
		for b in attr {
			if b == 'p' {
				padding = true
			}
		}
	}
	return File_Entry{path = dyn[:], length = u64(length_i), offset = offset, padding = padding}, Metainfo_Error{}
}

destroy_dyn_strings :: proc(dyn: [dynamic]string, allocator: mem.Allocator) {
	for s in dyn {
		if len(s) > 0 {
			delete(s, allocator)
		}
	}
	delete(dyn)
}

// ---- derived values ----

// metainfo_piece_count is the number of pieces (saturating).
metainfo_piece_count :: proc(m: ^Metainfo) -> u32 {
	if m == nil {
		return 0
	}
	if len(m.piece_hashes) > int(max(u32)) {
		return max(u32)
	}
	return u32(len(m.piece_hashes))
}

// metainfo_piece_size is the size of piece index; the last piece may be
// shorter. The bool is false when index is out of range.
metainfo_piece_size :: proc(m: ^Metainfo, index: u32) -> (u32, bool) {
	if m == nil || index >= metainfo_piece_count(m) {
		return 0, false
	}
	start := u64(index) * u64(m.piece_length)
	if start > m.total_length {
		return 0, false
	}
	left := m.total_length - start
	if left > u64(m.piece_length) {
		left = u64(m.piece_length)
	}
	return u32(left), true
}

// metainfo_file_path renders file index relative to the download folder:
// name/a/b for multi-file torrents, name for single-file. Components are
// joined with '/'. The bool is false when index is out of range.
metainfo_file_path :: proc(m: ^Metainfo, index: int, allocator := context.allocator) -> (string, bool) {
	if m == nil || index < 0 || index >= len(m.files) {
		return "", false
	}
	file := m.files[index]
	buf := make([dynamic]u8, allocator)
	ok := true
	if m.multi_file {
		ok = dyn_push_string(&buf, m.name) && dyn_push_byte(&buf, '/')
	}
	for part, i in file.path {
		if i > 0 {
			ok = ok && dyn_push_byte(&buf, '/')
		}
		ok = ok && dyn_push_string(&buf, part)
	}
	if !ok {
		delete(buf)
		return "", false
	}
	res, cerr := strings.clone_from_bytes(buf[:], allocator)
	delete(buf)
	if cerr != nil {
		return "", false
	}
	return res, true
}