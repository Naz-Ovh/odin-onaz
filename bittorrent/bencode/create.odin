package bencode

// Torrent creation (BEP 3/12/19/47/52): a callback-free builder. The
// caller declares the file list, feeds the file bytes in order with
// create_torrent_feed, and finishes with create_torrent_finish, which
// returns canonical bencode. create_torrent is the one-shot form for
// in-memory contents. Hashing streams: v1 SHA-1 per piece across the
// concatenated (hybrid: padding-aligned) byte stream, v2 SHA-256
// merkle trees per file over 16 KiB blocks.

import "core:crypto/hash"
import "core:mem"
import "core:slice"
import "core:strings"

CREATE_DEFAULT_PIECE_LENGTH :: 262144

Torrent_Version :: enum {
	V1,
	V2,
	Hybrid,
}

Create_Error_Kind :: enum {
	None,
	Invalid,
	Incomplete,
	Out_Of_Memory,
}

Create_Error :: struct {
	kind: Create_Error_Kind,
	what: string,
}

make_create_error :: proc "contextless" (kind: Create_Error_Kind, what: string) -> Create_Error {
	return Create_Error{kind = kind, what = what}
}

// Create_File declares one file: its path components below the torrent
// root (for a single-file torrent the last component, or the torrent
// name, is the file name) and its exact byte length.
Create_File :: struct {
	path:   []string,
	length: u64,
}

// Create_Torrent_Options for create_torrent and the builder. Borrowed:
// strings and slices must stay alive until finish. An empty name means
// the single file's last component (single-file torrents only); a zero
// piece_length means CREATE_DEFAULT_PIECE_LENGTH. Trackers are BEP 12
// tiers; empty tiers and blank urls are skipped, and the first url of
// the first tier also becomes "announce". Empty comment/created_by and
// a nil creation_date are omitted.
Create_Torrent_Options :: struct {
	name:          string,
	piece_length:  u32,
	version:       Torrent_Version,
	private:       bool,
	comment:       string,
	created_by:    string,
	creation_date: Maybe(i64),
	trackers:      [][]string,
	web_seeds:     []string,
}

// Create_Torrent_Builder streams caller-fed file bytes into v1/v2
// hashes. Destroy with create_torrent_builder_destroy on every path.
Create_Torrent_Builder :: struct {
	allocator:       mem.Allocator,
	opts:            Create_Torrent_Options,
	files:           []Create_File,
	piece_length:    u32,
	name:            string,
	file_index:      int,
	file_remaining:  u64,
	piece_ctx:       hash.Context,
	piece_filled:    u32,
	v1_pieces:       [dynamic][20]u8,
	block_buf:       [V2_BLOCK_SIZE]u8,
	block_len:       int,
	piece_blocks:    [dynamic][32]u8,
	file_roots:      [dynamic][32]u8,
	file_has_root:   [dynamic]bool,
	file_layers:     [dynamic][][32]u8,
	file_piece_roots: [dynamic][32]u8,
	pads:            [dynamic]u64,
	finished:        bool,
	failed:          bool,
}

compare_paths :: proc(a, b: []string) -> int {
	n := len(a)
	if len(b) < n {
		n = len(b)
	}
	for i in 0 ..< n {
		if a[i] != b[i] {
			return a[i] < b[i] ? -1 : 1
		}
	}
	if len(a) == len(b) {
		return 0
	}
	return len(a) < len(b) ? -1 : 1
}

path_is_prefix :: proc(prefix, path: []string) -> bool {
	if len(prefix) >= len(path) {
		return false
	}
	for i in 0 ..< len(prefix) {
		if prefix[i] != path[i] {
			return false
		}
	}
	return true
}

valid_create_piece_length :: proc(opts: Create_Torrent_Options) -> (u32, bool) {
	pl := opts.piece_length
	if pl == 0 {
		pl = CREATE_DEFAULT_PIECE_LENGTH
	}
	if pl > MAX_PIECE_LENGTH {
		return 0, false
	}
	if opts.version != .V1 && (!is_pow2_u32(pl) || pl < V2_BLOCK_SIZE) {
		return 0, false
	}
	return pl, true
}

validate_create_files :: proc(files: []Create_File) -> Create_Error {
	if len(files) == 0 {
		return make_create_error(.Invalid, "files")
	}
	if len(files) > MAX_FILES {
		return make_create_error(.Invalid, "file count")
	}
	total: u64 = 0
	for f in files {
		if len(f.path) == 0 {
			return make_create_error(.Invalid, "file path")
		}
		for comp in f.path {
			if comp == "" || comp == "." || comp == ".." || strings.contains_any(comp, "/\\\x00") {
				return make_create_error(.Invalid, "file path")
			}
		}
		if f.length > u64(max(i64)) {
			return make_create_error(.Invalid, "file length")
		}
		if f.length > max(u64) - total {
			return make_create_error(.Invalid, "total length")
		}
		total += f.length
	}
	return Create_Error{}
}

create_path_item :: struct {
	path: []string,
}

create_path_item_less :: proc(a, b: create_path_item) -> bool {
	return compare_paths(a.path, b.path) < 0
}

check_create_path_conflicts :: proc(files: []Create_File, allocator: mem.Allocator) -> Create_Error {
	if len(files) < 2 {
		return Create_Error{}
	}
	items := make([]create_path_item, len(files), allocator)
	for i in 0 ..< len(files) {
		items[i] = create_path_item{path = files[i].path}
	}
	defer delete(items, allocator)
	slice.sort_by(items, create_path_item_less)
	for i in 1 ..< len(items) {
		prev := items[i - 1].path
		cur := items[i].path
		if compare_paths(prev, cur) == 0 || path_is_prefix(prev, cur) {
			return make_create_error(.Invalid, "file path")
		}
	}
	return Create_Error{}
}

// create_torrent_builder_init validates the options and file list and
// starts streaming state. Files are borrowed; feed their bytes in order.
@(require_results)
create_torrent_builder_init :: proc(opts: Create_Torrent_Options, files: []Create_File, allocator := context.allocator) -> (Create_Torrent_Builder, Create_Error) {
	b: Create_Torrent_Builder
	b.allocator = allocator
	b.opts = opts
	b.files = files
	pl, pl_ok := valid_create_piece_length(opts)
	if !pl_ok {
		return {}, make_create_error(.Invalid, "piece length")
	}
	b.piece_length = pl
	if ferr := validate_create_files(files); ferr.kind != .None {
		return {}, ferr
	}
	if cerr := check_create_path_conflicts(files, allocator); cerr.kind != .None {
		return {}, cerr
	}
	if opts.name != "" {
		b.name = opts.name
	} else if len(files) == 1 {
		b.name = files[0].path[len(files[0].path) - 1]
	} else {
		return {}, make_create_error(.Invalid, "name")
	}
	if b.name == "" || b.name == "." || b.name == ".." || strings.contains_any(b.name, "/\\\x00") {
		return {}, make_create_error(.Invalid, "name")
	}
	if opts.version != .V2 {
		total: u64 = 0
		for f in files {
			total += f.length
		}
		if total == 0 {
			return {}, make_create_error(.Invalid, "total length")
		}
	}
	b.v1_pieces = make([dynamic][20]u8, allocator)
	b.piece_blocks = make([dynamic][32]u8, allocator)
	b.file_roots = make([dynamic][32]u8, 0, len(files), allocator)
	b.file_has_root = make([dynamic]bool, 0, len(files), allocator)
	b.file_layers = make([dynamic][][32]u8, 0, len(files), allocator)
	b.file_piece_roots = make([dynamic][32]u8, allocator)
	b.pads = make([dynamic]u64, allocator)
	for _ in 0 ..< len(files) {
		if _, aerr := append(&b.pads, u64(0)); aerr != nil {
			create_torrent_builder_destroy(&b, allocator)
			return {}, make_create_error(.Out_Of_Memory, "")
		}
	}
	hash.init(&b.piece_ctx, .Insecure_SHA1)
	b.file_remaining = files[0].length
	return b, Create_Error{}
}

create_torrent_builder_destroy :: proc(b: ^Create_Torrent_Builder, allocator := context.allocator) {
	if b == nil {
		return
	}
	alloc := allocator
	if b.v1_pieces != nil {
		delete(b.v1_pieces)
	}
	if b.piece_blocks != nil {
		delete(b.piece_blocks)
	}
	if b.file_roots != nil {
		delete(b.file_roots)
	}
	if b.file_has_root != nil {
		delete(b.file_has_root)
	}
	for layer in b.file_layers {
		if len(layer) > 0 {
			delete(layer, alloc)
		}
	}
	if b.file_layers != nil {
		delete(b.file_layers)
	}
	if b.file_piece_roots != nil {
		delete(b.file_piece_roots)
	}
	if b.pads != nil {
		delete(b.pads)
	}
	b^ = Create_Torrent_Builder{}
}

blocks_per_piece :: proc(b: ^Create_Torrent_Builder) -> int {
	return int(b.piece_length) / V2_BLOCK_SIZE
}

flush_v1_piece :: proc(b: ^Create_Torrent_Builder) -> bool {
	digest: [20]u8
	hash.final(&b.piece_ctx, digest[:])
	hash.init(&b.piece_ctx, .Insecure_SHA1)
	b.piece_filled = 0
	_, aerr := append(&b.v1_pieces, digest)
	return aerr == nil
}

feed_v1_data :: proc(b: ^Create_Torrent_Builder, data: []u8) -> bool {
	hash.update(&b.piece_ctx, data)
	b.piece_filled += u32(len(data))
	if b.piece_filled == b.piece_length {
		return flush_v1_piece(b)
	}
	return true
}

flush_block :: proc(b: ^Create_Torrent_Builder) -> bool {
	if b.block_len == 0 {
		return true
	}
	digest: [32]u8
	hash.hash_bytes_to_buffer(.SHA256, b.block_buf[:b.block_len], digest[:])
	b.block_len = 0
	_, aerr := append(&b.piece_blocks, digest)
	return aerr == nil
}

finish_v2_piece :: proc(b: ^Create_Torrent_Builder) -> bool {
	if len(b.piece_blocks) == 0 {
		return true
	}
	bpp := blocks_per_piece(b)
	target := len(b.piece_blocks)
	if len(b.file_piece_roots) == 0 {
		target = next_pow2_at_least(target)
	} else {
		target = bpp
	}
	pad: [32]u8
	for len(b.piece_blocks) < target {
		if _, aerr := append(&b.piece_blocks, pad); aerr != nil {
			return false
		}
	}
	root := merkle_root(b.piece_blocks[:], b.allocator)
	resize(&b.piece_blocks, 0)
	_, aerr := append(&b.file_piece_roots, root)
	return aerr == nil
}

layer_root_from_roots :: proc(roots: [][32]u8, bpp: int, allocator: mem.Allocator) -> [32]u8 {
	if len(roots) == 1 {
		return roots[0]
	}
	work := make([dynamic][32]u8, allocator)
	defer delete(work)
	for r in roots {
		if _, aerr := append(&work, r); aerr != nil {
			out: [32]u8
			return out
		}
	}
	pad := pad_piece_hash(bpp)
	target := next_pow2_at_least(len(work))
	for len(work) < target {
		if _, aerr := append(&work, pad); aerr != nil {
			break
		}
	}
	return merkle_root(work[:], allocator)
}

// end_current_file closes the current file (its bytes are fully fed):
// flushes the partial v2 block/piece, stores root and layer, inserts
// hybrid v1 padding, and advances. Empty files close with no hashes.
end_current_file :: proc(b: ^Create_Torrent_Builder) -> bool {
	idx := b.file_index
	if b.opts.version != .V1 {
		if ok := flush_block(b); !ok {
			return false
		}
		if ok := finish_v2_piece(b); !ok {
			return false
		}
	}
	root: [32]u8
	has_root := false
	if len(b.file_piece_roots) > 0 {
		root = layer_root_from_roots(b.file_piece_roots[:], blocks_per_piece(b), b.allocator)
		has_root = true
	}
	if _, aerr := append(&b.file_roots, root); aerr != nil {
		return false
	}
	if _, aerr := append(&b.file_has_root, has_root); aerr != nil {
		return false
	}
	layer: [][32]u8
	if len(b.file_piece_roots) > 0 {
		layer = make([][32]u8, len(b.file_piece_roots), b.allocator)
		copy(layer, b.file_piece_roots[:])
	}
	if _, aerr := append(&b.file_layers, layer); aerr != nil {
		if len(layer) > 0 {
			delete(layer, b.allocator)
		}
		return false
	}
	resize(&b.file_piece_roots, 0)
	if b.opts.version == .Hybrid && idx + 1 < len(b.files) {
		rem := b.files[idx].length % u64(b.piece_length)
		if rem != 0 {
			pad_len := u64(b.piece_length) - rem
			b.pads[idx] = pad_len
			zeros: [256]u8
			left := pad_len
			for left > 0 {
				n := left
				if n > 256 {
					n = 256
				}
				if ok := feed_v1_data(b, zeros[:n]); !ok {
					return false
				}
				left -= n
			}
		}
	}
	b.file_index += 1
	if b.file_index < len(b.files) {
		b.file_remaining = b.files[b.file_index].length
	} else {
		b.file_remaining = 0
	}
	return true
}

complete_empty_files :: proc(b: ^Create_Torrent_Builder) -> bool {
	for b.file_index < len(b.files) && b.file_remaining == 0 {
		if ok := end_current_file(b); !ok {
			return false
		}
	}
	return true
}

// create_torrent_feed feeds the next bytes of the declared files, in
// order. Feeding past the declared total length is Invalid.
@(require_results)
create_torrent_feed :: proc(b: ^Create_Torrent_Builder, data: []u8) -> Create_Error {
	if b == nil || b.finished || b.failed {
		return make_create_error(.Invalid, "builder state")
	}
	if ok := complete_empty_files(b); !ok {
		b.failed = true
		return make_create_error(.Out_Of_Memory, "")
	}
	pos := 0
	for pos < len(data) {
		if b.file_index >= len(b.files) {
			b.failed = true
			return make_create_error(.Invalid, "feed beyond files")
		}
		chunk := u64(len(data) - pos)
		if chunk > b.file_remaining {
			chunk = b.file_remaining
		}
		v1_space := u64(b.piece_length) - u64(b.piece_filled)
		if chunk > v1_space {
			chunk = v1_space
		}
		if b.opts.version != .V1 {
			block_space := u64(V2_BLOCK_SIZE - b.block_len)
			if chunk > block_space {
				chunk = block_space
			}
		}
		n := int(chunk)
		if ok := feed_v1_data(b, data[pos:pos + n]); !ok {
			b.failed = true
			return make_create_error(.Out_Of_Memory, "")
		}
		pos += n
		b.file_remaining -= chunk
		if b.opts.version != .V1 {
			copy(b.block_buf[b.block_len:], data[pos - n:pos])
			b.block_len += n
			if b.block_len == V2_BLOCK_SIZE {
				if ok := flush_block(b); !ok {
					b.failed = true
					return make_create_error(.Out_Of_Memory, "")
				}
				if len(b.piece_blocks) == blocks_per_piece(b) {
					if ok := finish_v2_piece(b); !ok {
						b.failed = true
						return make_create_error(.Out_Of_Memory, "")
					}
				}
			}
		}
		if b.file_remaining == 0 {
			if ok := end_current_file(b); !ok {
				b.failed = true
				return make_create_error(.Out_Of_Memory, "")
			}
			if ok := complete_empty_files(b); !ok {
				b.failed = true
				return make_create_error(.Out_Of_Memory, "")
			}
		}
	}
	return Create_Error{}
}

// create_torrent_finish completes the torrent once every declared byte
// was fed. The returned bytes are owned with the builder allocator.
// Incomplete means more bytes can still be fed.
@(require_results)
create_torrent_finish :: proc(b: ^Create_Torrent_Builder) -> ([]u8, Create_Error) {
	if b == nil || b.finished || b.failed {
		return nil, make_create_error(.Invalid, "builder state")
	}
	if ok := complete_empty_files(b); !ok {
		b.failed = true
		return nil, make_create_error(.Out_Of_Memory, "")
	}
	if b.file_index < len(b.files) {
		return nil, make_create_error(.Incomplete, "file length")
	}
	b.finished = true
	if b.opts.version != .V2 {
		if b.piece_filled > 0 {
			if ok := flush_v1_piece(b); !ok {
				return nil, make_create_error(.Out_Of_Memory, "")
			}
		}
		if len(b.v1_pieces) == 0 {
			return nil, make_create_error(.Invalid, "total length")
		}
	}
	return build_torrent_bytes(b)
}

// create_torrent is the one-shot builder for in-memory contents: one
// slice per declared file, each exactly the declared length.
@(require_results)
create_torrent :: proc(opts: Create_Torrent_Options, files: []Create_File, contents: [][]u8, allocator := context.allocator) -> ([]u8, Create_Error) {
	if len(contents) != len(files) {
		return nil, make_create_error(.Invalid, "contents")
	}
	for i in 0 ..< len(files) {
		if u64(len(contents[i])) != files[i].length {
			return nil, make_create_error(.Invalid, "file length")
		}
	}
	b, ierr := create_torrent_builder_init(opts, files, allocator)
	if ierr.kind != .None {
		return nil, ierr
	}
	defer create_torrent_builder_destroy(&b, allocator)
	for content in contents {
		if ferr := create_torrent_feed(&b, content); ferr.kind != .None {
			return nil, ferr
		}
	}
	return create_torrent_finish(&b)
}