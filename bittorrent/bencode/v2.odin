package bencode

// Torrent v2 (BEP 52) support: the file tree, per-file merkle trees over
// 16 KiB blocks (SHA-256), the piece-layers dictionary validation, and
// hybrid consistency between the v2 file tree and the v1 files/pieces
// view of the same content. Info hashes are always over the raw info
// dict bytes in metainfo.odin, never a re-encoding.

import "core:crypto/hash"
import "core:mem"
import "core:slice"

V2_BLOCK_SIZE :: 16384

sha256_pair :: proc(a, b: [32]u8) -> [32]u8 {
	buf: [64]u8
	aa := a
	bb := b
	copy(buf[:32], aa[:])
	copy(buf[32:], bb[:])
	out: [32]u8
	hash.hash_bytes_to_buffer(.SHA256, buf[:], out[:])
	return out
}

// merkle_root reduces a power-of-two number of hashes to one root hash.
// An empty slice yields the zero hash.
merkle_root :: proc(hashes: [][32]u8, allocator: mem.Allocator) -> [32]u8 {
	if len(hashes) == 0 {
		out: [32]u8
		return out
	}
	work := make([][32]u8, len(hashes), allocator)
	copy(work, hashes)
	defer delete(work, allocator)
	n := len(work)
	for n > 1 {
		for i in 0 ..< n / 2 {
			work[i] = sha256_pair(work[i * 2], work[i * 2 + 1])
		}
		n /= 2
	}
	return work[0]
}

next_pow2_at_least :: proc "contextless" (n: int) -> int {
	p := 1
	for p < n {
		p *= 2
	}
	return p
}

// pad_piece_hash is the merkle root of blocks_per_piece zero hashes: the
// hash that balances a piece layer above the data that has no hashes.
pad_piece_hash :: proc (blocks_per_piece: int) -> [32]u8 {
	out: [32]u8
	h := out
	remaining := blocks_per_piece
	for remaining > 1 {
		h = sha256_pair(h, h)
		remaining /= 2
	}
	return h
}

// piece_layer_root computes the root from a stored piece layer (count
// hashes). The layer is padded with pad_piece_hash values up to a power
// of two first, matching the reference creator. False means out of
// memory (only possible when copying the layer).
piece_layer_root :: proc(layer: []u8, blocks_per_piece: int, allocator: mem.Allocator) -> ([32]u8, bool) {
	count := len(layer) / 32
	if count == 0 {
		out: [32]u8
		return out, true
	}
	hashes := make([][32]u8, count, allocator)
	for i in 0 ..< count {
		copy(hashes[i][:], layer[i * 32:(i + 1) * 32])
	}
	defer delete(hashes, allocator)
	target := next_pow2_at_least(count)
	if target > count {
		pad := pad_piece_hash(blocks_per_piece)
		grown := make([][32]u8, target, allocator)
		copy(grown, hashes)
		for i in count ..< target {
			grown[i] = pad
		}
		defer delete(grown, allocator)
		// The grown slice is reduced below through its holder variable,
		// so hand the copy to merkle_root before the defer fires.
		return merkle_root(grown, allocator), true
	}
	return merkle_root(hashes, allocator), true
}

dict_get_bytes_key :: proc(d: ^Dict, key: []u8) -> ([]u8, bool) {
	if d == nil {
		return nil, false
	}
	for entry in d.entries {
		if slice.equal(entry.key, key) {
			return value_as_bytes(entry.value)
		}
	}
	return nil, false
}

is_pow2_u32 :: proc "contextless" (n: u32) -> bool {
	return n > 0 && (n & (n - 1)) == 0
}

// info_hash_v2_truncated is the 20-byte truncated v2 info hash used on
// the wire and in tracker announces (BEP 52).
info_hash_v2_truncated :: proc(h: [32]u8) -> [20]u8 {
	out: [20]u8
	for i in 0 ..< 20 {
		out[i] = h[i]
	}
	return out
}

// metainfo_info_hash_v2_truncated returns the truncated v2 hash of m, or
// the zero hash when m has no v2 hash.
metainfo_info_hash_v2_truncated :: proc(m: ^Metainfo) -> [20]u8 {
	out: [20]u8
	if m == nil || !m.has_v2 {
		return out
	}
	return info_hash_v2_truncated(m.info_hash_v2)
}

// metainfo_is_hybrid reports whether m carries both v1 and v2 data.
metainfo_is_hybrid :: proc(m: ^Metainfo) -> bool {
	return m != nil && m.hybrid
}

// metainfo_v2_piece_count is the number of pieces in v2 piece space:
// each non-padding file occupies ceil(length / piece_length) pieces.
// Saturating. For v1-only metainfo this is the same ceil-sum over files,
// which differs from the v1 piece count when files share pieces.
metainfo_v2_piece_count :: proc(m: ^Metainfo) -> u32 {
	if m == nil || m.piece_length == 0 {
		return 0
	}
	total: u64 = 0
	for f in m.files {
		if f.padding || f.length == 0 {
			continue
		}
		total += (f.length + u64(m.piece_length) - 1) / u64(m.piece_length)
		if total > u64(max(u32)) {
			return max(u32)
		}
	}
	return u32(total)
}

destroy_owned_files :: proc(files: []File_Entry, allocator: mem.Allocator) {
	for f in files {
		destroy_file_path(f.path, allocator)
	}
	if len(files) > 0 {
		delete(files, allocator)
	}
}

// ---- file tree ----

// parse_file_tree flattens a BEP 52 file tree into File_Entry values in
// encoded order. Offsets are v2 piece-space offsets (each file starts
// piece-aligned). single_file reports a root that is one file entry.
parse_file_tree :: proc(tree: ^Dict, piece_length: u32, allocator: mem.Allocator) -> ([]File_Entry, u64, bool, Metainfo_Error) {
	single := false
	if len(tree.entries) == 1 && len(tree.entries[0].key) == 0 {
		if leaf, ok := value_as_dict(tree.entries[0].value); ok {
			if _, has_len := dict_get_int(&leaf, "length"); has_len {
				single = true
			}
		}
	}
	for entry in tree.entries {
		if len(entry.key) != 0 {
			continue
		}
		leaf, ok := value_as_dict(entry.value)
		if !ok {
			return nil, 0, false, meta_error(.Invalid, "file tree")
		}
		if _, has_len := dict_get_int(&leaf, "length"); has_len {
			return nil, 0, false, meta_error(.Invalid, "file tree")
		}
	}
	dyn := make([dynamic]File_Entry, allocator)
	prefix := make([dynamic]string, allocator)
	total: u64 = 0
	piece_offset: u64 = 0
	werr := walk_file_tree(tree, &prefix, &dyn, &total, &piece_offset, piece_length, allocator)
	delete(prefix)
	if werr.kind != .None {
		destroy_dyn_files(dyn, allocator)
		return nil, 0, false, werr
	}
	if len(dyn) == 0 {
		destroy_dyn_files(dyn, allocator)
		return nil, 0, false, meta_error(.Invalid, "file count")
	}
	return dyn[:], total, single, Metainfo_Error{}
}

walk_file_tree :: proc(node: ^Dict, prefix: ^[dynamic]string, out: ^[dynamic]File_Entry, total: ^u64, piece_offset: ^u64, piece_length: u32, allocator: mem.Allocator) -> Metainfo_Error {
	for &entry in node.entries {
		if len(entry.key) == 0 {
			err := walk_file_leaf(node, &entry, prefix, out, total, piece_offset, piece_length, allocator)
			if err.kind != .None {
				return err
			}
			continue
		}
		child, cok := value_as_dict(entry.value)
		if !cok {
			return meta_error(.Invalid, "file tree")
		}
		err := walk_file_dir(&child, entry.key, prefix, out, total, piece_offset, piece_length, allocator)
		if err.kind != .None {
			return err
		}
	}
	return Metainfo_Error{}
}

walk_file_leaf :: proc(node: ^Dict, entry: ^Dict_Entry, prefix: ^[dynamic]string, out: ^[dynamic]File_Entry, total: ^u64, piece_offset: ^u64, piece_length: u32, allocator: mem.Allocator) -> Metainfo_Error {
	leaf, lok := value_as_dict(entry.value)
	if !lok {
		return meta_error(.Invalid, "file tree")
	}
	length_i, has_len := dict_get_int(&leaf, "length")
	if !has_len {
		// Zero-length key without length: directory properties.
		return Metainfo_Error{}
	}
	if len(node.entries) != 1 {
		return meta_error(.Invalid, "file tree")
	}
	if length_i < 0 {
		return meta_error(.Invalid, "file length")
	}
	if len(prefix^) == 0 {
		return meta_error(.Invalid, "file path")
	}
	if len(out^) >= MAX_FILES {
		return meta_error(.Invalid, "file count")
	}
	length := u64(length_i)
	root: [32]u8
	has_root := false
	if length == 0 {
		if rb := dict_get(&leaf, "pieces root"); rb != nil {
			raw, rok := value_as_bytes(rb^)
			if !rok || len(raw) != 32 {
				return meta_error(.Invalid, "pieces root")
			}
		}
	} else {
		raw, rok := dict_get_bytes(&leaf, "pieces root")
		if !rok || len(raw) != 32 {
			return meta_error(.Invalid, "pieces root")
		}
		copy(root[:], raw)
		has_root = true
	}
	if length > max(u64) - total^ {
		return meta_error(.Invalid, "total length")
	}
	offset := piece_offset^
	if length > 0 {
		pieces := (length + u64(piece_length) - 1) / u64(piece_length)
		span := pieces * u64(piece_length)
		if span < length || span > max(u64) - piece_offset^ {
			return meta_error(.Invalid, "total length")
		}
		piece_offset^ += span
	}
	path := make([]string, len(prefix^), allocator)
	for part, i in prefix^ {
		cloned, cok := clone_string(part, allocator)
		if !cok {
			destroy_file_path(path[:i], allocator)
			delete(path, allocator)
			return meta_error(.Out_Of_Memory, "")
		}
		path[i] = cloned
	}
	total^ += length
	_, aerr := append(out, File_Entry{
		path = path,
		length = length,
		offset = offset,
		padding = false,
		pieces_root = root,
		has_pieces_root = has_root,
	})
	if aerr != nil {
		destroy_file_path(path, allocator)
		return meta_error(.Out_Of_Memory, "")
	}
	return Metainfo_Error{}
}

walk_file_dir :: proc(child: ^Dict, key: []u8, prefix: ^[dynamic]string, out: ^[dynamic]File_Entry, total: ^u64, piece_offset: ^u64, piece_length: u32, allocator: mem.Allocator) -> Metainfo_Error {
	lossy, lok := bytes_to_lossy_string(key, allocator)
	if !lok {
		return meta_error(.Out_Of_Memory, "")
	}
	comp, status := sanitize_component(lossy, allocator)
	if len(lossy) > 0 {
		delete(lossy, allocator)
	}
	switch status {
	case .Ok:
		_, aerr := append(prefix, comp)
		if aerr != nil {
			if len(comp) > 0 {
				delete(comp, allocator)
			}
			return meta_error(.Out_Of_Memory, "")
		}
		err := walk_file_tree(child, prefix, out, total, piece_offset, piece_length, allocator)
		pop_file_prefix(prefix, allocator)
		return err
	case .None_:
		return walk_file_tree(child, prefix, out, total, piece_offset, piece_length, allocator)
	case .Out_Of_Memory:
		return meta_error(.Out_Of_Memory, "")
	}
	return Metainfo_Error{}
}

pop_file_prefix :: proc(prefix: ^[dynamic]string, allocator: mem.Allocator) {
	if len(prefix^) == 0 {
		return
	}
	last := pop(prefix)
	if len(last) > 0 {
		delete(last, allocator)
	}
}

clone_string :: proc(s: string, allocator: mem.Allocator) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	out := make([]u8, len(s), allocator)
	copy(out, transmute([]u8)s)
	return transmute(string)out, true
}

// ---- piece layers validation ----

// validate_piece_layers checks the top-level piece layers dict against
// the file tree roots: files larger than one piece must have an entry
// whose hashes reduce to the pieces root; entries for smaller files,
// when present, must be the single piece hash; unknown entries are
// rejected.
validate_piece_layers :: proc(files: []File_Entry, layers: ^Dict, piece_length: u32, allocator: mem.Allocator) -> Metainfo_Error {
	if layers == nil {
		return meta_error(.Invalid, "piece layers")
	}
	for entry in layers.entries {
		if len(entry.key) != 32 {
			return meta_error(.Invalid, "piece layers")
		}
	}
	blocks_per_piece := int(piece_length) / V2_BLOCK_SIZE
	for i in 0 ..< len(files) {
		f := files[i]
		if f.length == 0 || !f.has_pieces_root {
			continue
		}
		seen := false
		for j in 0 ..< i {
			if files[j].has_pieces_root && files[j].pieces_root == f.pieces_root {
				seen = true
				break
			}
		}
		if seen {
			continue
		}
		err := validate_one_layer(files, i, layers, piece_length, blocks_per_piece, allocator)
		if err.kind != .None {
			return err
		}
	}
	for entry in layers.entries {
		matched := false
		for fi in 0 ..< len(files) {
			f := files[fi]
			if f.has_pieces_root && slice.equal(entry.key, f.pieces_root[:]) {
				matched = true
				break
			}
		}
		if !matched {
			return meta_error(.Invalid, "piece layers")
		}
	}
	return Metainfo_Error{}
}

validate_one_layer :: proc(files: []File_Entry, index: int, layers: ^Dict, piece_length: u32, blocks_per_piece: int, allocator: mem.Allocator) -> Metainfo_Error {
	f := files[index]
	val, present := dict_get_bytes_key(layers, f.pieces_root[:])
	if f.length > u64(piece_length) {
		if !present {
			return meta_error(.Invalid, "piece layers")
		}
		count := (f.length + u64(piece_length) - 1) / u64(piece_length)
		if u64(len(val)) != count * 32 {
			return meta_error(.Invalid, "piece layers")
		}
		root, ok := piece_layer_root(val, blocks_per_piece, allocator)
		if !ok {
			return meta_error(.Out_Of_Memory, "")
		}
		if root != f.pieces_root {
			return meta_error(.Invalid, "piece layers")
		}
		return Metainfo_Error{}
	}
	if present {
		if len(val) != 32 {
			return meta_error(.Invalid, "piece layers")
		}
		layer_root: [32]u8
		copy(layer_root[:], val)
		if layer_root != f.pieces_root {
			return meta_error(.Invalid, "piece layers")
		}
	}
	return Metainfo_Error{}
}

// ---- hybrid consistency ----

paths_equal :: proc(a, b: []string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// hybrid_consistent requires the v1 file list to hold exactly the
// file tree files in order (same paths and lengths), with BEP 47
// padding entries allowed only after the first file, and every
// non-empty file starting at a piece boundary in the v1 stream. This
// is the BEP 52 alignment invariant; pad placement around empty
// files varies between creators and is not pinned down.
hybrid_consistent :: proc(tree_files, v1_files: []File_Entry, piece_length: u32) -> bool {
	ti := 0
	offset: u64 = 0
	for vf in v1_files {
		if vf.padding {
			if ti == 0 || vf.length == 0 {
				return false
			}
			if vf.length > max(u64) - offset {
				return false
			}
			offset += vf.length
			continue
		}
		if ti >= len(tree_files) {
			return false
		}
		tf := tree_files[ti]
		if vf.length != tf.length || !paths_equal(vf.path, tf.path) {
			return false
		}
		if tf.length > 0 && offset % u64(piece_length) != 0 {
			return false
		}
		if vf.length > max(u64) - offset {
			return false
		}
		offset += vf.length
		ti += 1
	}
	return ti == len(tree_files)
}

attach_pieces_roots :: proc(v1_files: []File_Entry, tree_files: []File_Entry) {
	ti := 0
	for i in 0 ..< len(v1_files) {
		if v1_files[i].padding {
			continue
		}
		if ti >= len(tree_files) {
			return
		}
		v1_files[i].pieces_root = tree_files[ti].pieces_root
		v1_files[i].has_pieces_root = tree_files[ti].has_pieces_root
		ti += 1
	}
}

// ---- v2 info-branch ----

// fill_metainfo_v2 fills the file-derived fields of meta from a
// meta-version-2 info dict. On error the caller destroys meta; this
// proc frees its own partial allocations before returning an error.
fill_metainfo_v2 :: proc(meta: ^Metainfo, info: ^Dict, layers: ^Dict, layers_present: bool, validate_layers: bool, allocator: mem.Allocator) -> Metainfo_Error {
	name, nerr := parse_torrent_name(info, meta.info_hash, allocator)
	if nerr.kind != .None {
		return nerr
	}
	meta.name = name
	tree, tok := dict_get_dict(info, "file tree")
	if !tok {
		return meta_error(.Missing, "file tree")
	}
	tree_files, total_v2, single, terr := parse_file_tree(&tree, meta.piece_length, allocator)
	if terr.kind != .None {
		return terr
	}
	if validate_layers {
		if !layers_present {
			destroy_owned_files(tree_files, allocator)
			return meta_error(.Invalid, "piece layers")
		}
		if lerr := validate_piece_layers(tree_files, layers, meta.piece_length, allocator); lerr.kind != .None {
			destroy_owned_files(tree_files, allocator)
			return lerr
		}
	}
	has_pieces := dict_get(info, "pieces") != nil
	has_v1_files := dict_get(info, "files") != nil || dict_get(info, "length") != nil
	if has_pieces != has_v1_files {
		destroy_owned_files(tree_files, allocator)
		return meta_error(.Invalid, "hybrid files")
	}
	if !has_pieces {
		meta.files = tree_files
		meta.total_length = total_v2
		meta.multi_file = !single
		return Metainfo_Error{}
	}
	hashes, herr := parse_piece_hashes(info, allocator)
	if herr.kind != .None {
		destroy_owned_files(tree_files, allocator)
		return herr
	}
	meta.piece_hashes = hashes
	v1_files, total_v1, multi_v1, ferr := parse_files(info, meta.name, allocator)
	if ferr.kind != .None {
		destroy_owned_files(tree_files, allocator)
		return ferr
	}
	if !hybrid_consistent(tree_files, v1_files, meta.piece_length) {
		destroy_owned_files(v1_files, allocator)
		destroy_owned_files(tree_files, allocator)
		return meta_error(.Invalid, "hybrid files")
	}
	attach_pieces_roots(v1_files, tree_files)
	destroy_owned_files(tree_files, allocator)
	meta.files = v1_files
	meta.total_length = total_v1
	meta.multi_file = multi_v1
	meta.hybrid = true
	want_pieces := total_v1 / u64(meta.piece_length)
	if total_v1 % u64(meta.piece_length) != 0 {
		want_pieces += 1
	}
	if want_pieces != u64(len(meta.piece_hashes)) {
		return meta_error(.Invalid, "piece count")
	}
	return Metainfo_Error{}
}