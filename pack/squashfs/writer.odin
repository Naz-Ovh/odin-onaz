// Pure-Odin SquashFS v4.0 writer using zlib compression (128 KiB data
// blocks, 8 KiB metadata blocks). Zero external `mksquashfs` dependency;
// compiles and runs identically across Linux, Windows, and macOS.
package pack_squashfs

import "base:runtime"
import "core:encoding/endian"
import "core:sort"
import "core:strings"
import pack "onaz:pack/core"

SQFS_MAGIC :: u32(0x73717368)
DATA_BLOCK_SIZE :: u32(131072)
DATA_BLOCK_LOG :: u16(17)
COMP_ZLIB :: u16(1)
META_CHUNK_SIZE :: 8192
INVALID_BLK :: u64(0xFFFF_FFFF_FFFF_FFFF)
INVALID_FRAG :: u32(0xFFFF_FFFF)
RAW_DATA_FLAG :: u32(1 << 24)
RAW_META_FLAG :: u16(0x8000)

// NO_FRAGMENTS (0x0010) | NO_XATTRS (0x0200); inodes/data/dirs/ids compressed.
SQFS_FLAGS :: u16(0x0010 | 0x0200)

INODE_BASIC_DIR :: u16(1)
INODE_BASIC_FILE :: u16(2)
INODE_BASIC_SYMLINK :: u16(3)
INODE_EXT_DIR :: u16(8)
INODE_EXT_FILE :: u16(9)

DIR_TYPE_DIR :: u16(1)
DIR_TYPE_FILE :: u16(2)
DIR_TYPE_SYMLINK :: u16(3)

@(private = "file")
Node_Kind :: enum u16 {
	Dir = 1,
	File = 2,
	Symlink = 3,
}

@(private = "file")
Sq_Node :: struct {
	name:         string,
	kind:         Node_Kind,
	mode:         u16,
	ino:          u32,
	parent_ino:   u32,
	data:         []u8,
	symlink:      string,
	children:     [dynamic]^Sq_Node,
	sub_dirs:     u32,
	blocks_start: u64,
	block_sizes:  []u32,
	inode_blk:    u32,
	inode_off:    u16,
}

@(private = "file")
Meta_Writer :: struct {
	out:   [dynamic]u8,
	chunk: [META_CHUNK_SIZE]u8,
	clen:  int,
	total: u64,
}

// build serializes entries into a valid SquashFS v4.0 filesystem image.
@(require_results)
build :: proc(entries: []pack.Tree_Entry, mtime: u64 = pack.DEFAULT_MTIME, allocator := context.allocator) -> (res: []u8, err: pack.Error) {
	arena_nodes: [dynamic]^Sq_Node
	defer destroy_sq_nodes(&arena_nodes, allocator)

	root := build_tree(entries, &arena_nodes, allocator) or_return
	next_ino := u32(1)
	assign_inodes(root, root, &next_ino)
	ino_total := next_ino - 1

	eff_mtime := u32(mtime if mtime > 0 else pack.DEFAULT_MTIME)

	img: [dynamic]u8
	img.allocator = allocator
	ok := false
	defer if !ok {
		delete(img)
	}
	resize(&img, 96)

	write_all_file_data(root, &img) or_return

	inode_meta: Meta_Writer
	dir_meta: Meta_Writer
	inode_meta.out.allocator = context.temp_allocator
	dir_meta.out.allocator = context.temp_allocator
	defer {
		delete(inode_meta.out)
		delete(dir_meta.out)
	}

	write_subtree_meta(root, eff_mtime, &inode_meta, &dir_meta) or_return
	meta_flush(&inode_meta) or_return
	meta_flush(&dir_meta) or_return

	root_ref := (u64(root.inode_blk) << 16) | u64(root.inode_off)

	inode_table_start := u64(len(img))
	append(&img, ..inode_meta.out[:])

	dir_table_start := u64(len(img))
	append(&img, ..dir_meta.out[:])

	id_meta_start := u64(len(img))
	id_blk := [6]u8{0x04, 0x80, 0x00, 0x00, 0x00, 0x00}
	append(&img, ..id_blk[:])

	id_table_start := u64(len(img))
	append_u64_le(&img, id_meta_start)

	bytes_used := u64(len(img))
	rem := len(img) % 4096
	if rem != 0 {
		resize(&img, len(img) + (4096 - rem))
	}

	write_superblock(
		img[:96],
		ino_total,
		eff_mtime,
		root_ref,
		bytes_used,
		id_table_start,
		inode_table_start,
		dir_table_start,
	)

	ok = true
	return img[:], .None
}

@(private = "file")
destroy_sq_nodes :: proc(nodes: ^[dynamic]^Sq_Node, allocator: runtime.Allocator) {
	for n in nodes^ {
		delete(n.children)
		if n.block_sizes != nil {
			delete(n.block_sizes, allocator)
		}
		free(n, allocator)
	}
	delete(nodes^)
}

@(private = "file")
build_tree :: proc(entries: []pack.Tree_Entry, arena: ^[dynamic]^Sq_Node, allocator: runtime.Allocator) -> (res: ^Sq_Node, err: pack.Error) {
	root, rerr := make_node("", .Dir, 0o755, arena, allocator)
	if rerr != .None {
		return nil, rerr
	}
	for e in entries {
		clean := strings.trim(e.path, "/")
		if len(clean) == 0 {
			continue
		}
		parts := strings.split(clean, "/", context.temp_allocator)
		cur := root
		for i in 0 ..< len(parts) - 1 {
			cur = ensure_child_dir(cur, parts[i], arena, allocator) or_return
		}
		leaf_name := parts[len(parts) - 1]
		if len(leaf_name) > 256 {
			return nil, .Bad_Input
		}
		if e.is_dir {
			dir_node := ensure_child_dir(cur, leaf_name, arena, allocator) or_return
			dir_node.mode = u16(e.mode & 0o7777)
		} else if len(e.symlink) > 0 {
			sym := make_node(leaf_name, .Symlink, u16(e.mode & 0o7777) if e.mode != 0 else 0o777, arena, allocator) or_return
			sym.symlink = e.symlink
			append(&cur.children, sym)
		} else {
			mode := u16(e.mode & 0o7777) if e.mode != 0 else 0o644
			f := make_node(leaf_name, .File, mode, arena, allocator) or_return
			f.data = e.data
			append(&cur.children, f)
		}
	}
	sort_tree(root)
	return root, .None
}

@(private = "file")
make_node :: proc(name: string, kind: Node_Kind, mode: u16, arena: ^[dynamic]^Sq_Node, allocator: runtime.Allocator) -> (^Sq_Node, pack.Error) {
	n, err := new(Sq_Node, allocator)
	if err != nil {
		return nil, .Alloc_Failed
	}
	n.name = name
	n.kind = kind
	n.mode = mode
	n.children.allocator = allocator
	append(arena, n)
	return n, .None
}

@(private = "file")
ensure_child_dir :: proc(parent: ^Sq_Node, name: string, arena: ^[dynamic]^Sq_Node, allocator: runtime.Allocator) -> (res: ^Sq_Node, err: pack.Error) {
	if len(name) == 0 || len(name) > 256 {
		return nil, .Bad_Input
	}
	for ch in parent.children {
		if ch.kind == .Dir && ch.name == name {
			return ch, .None
		}
	}
	d := make_node(name, .Dir, 0o755, arena, allocator) or_return
	append(&parent.children, d)
	parent.sub_dirs += 1
	return d, .None
}

@(private = "file")
sort_tree :: proc(dir: ^Sq_Node) {
	sort.quick_sort_proc(dir.children[:], proc(a, b: ^Sq_Node) -> int {
		return strings.compare(a.name, b.name)
	})
	for ch in dir.children {
		if ch.kind == .Dir {
			sort_tree(ch)
		}
	}
}

@(private = "file")
assign_inodes :: proc(node: ^Sq_Node, parent: ^Sq_Node, next_ino: ^u32) {
	node.ino = next_ino^
	next_ino^ += 1
	if node == parent {
		node.parent_ino = node.ino
	} else {
		node.parent_ino = parent.ino
	}
	for ch in node.children {
		assign_inodes(ch, node, next_ino)
	}
}

@(private = "file")
write_all_file_data :: proc(node: ^Sq_Node, img: ^[dynamic]u8) -> pack.Error {
	if node.kind == .File {
		if len(node.data) == 0 {
			node.blocks_start = u64(len(img))
			return .None
		}
		nblocks := (len(node.data) + int(DATA_BLOCK_SIZE) - 1) / int(DATA_BLOCK_SIZE)
		sizes, aerr := make([]u32, nblocks, img.allocator)
		if aerr != nil {
			return .Alloc_Failed
		}
		node.block_sizes = sizes
		node.blocks_start = u64(len(img))
		for bi in 0 ..< nblocks {
			start := bi * int(DATA_BLOCK_SIZE)
			end := min(start + int(DATA_BLOCK_SIZE), len(node.data))
			chunk := node.data[start:end]
			comp, cerr := pack.zlib_compress(chunk, context.temp_allocator)
			if cerr != .None {
				return cerr
			}
			defer delete(comp, context.temp_allocator)
			if len(comp) < len(chunk) {
				append(img, ..comp)
				sizes[bi] = u32(len(comp))
			} else {
				append(img, ..chunk)
				sizes[bi] = u32(len(chunk)) | RAW_DATA_FLAG
			}
		}
		return .None
	}
	for ch in node.children {
		write_all_file_data(ch, img) or_return
	}
	return .None
}

@(private = "file")
write_subtree_meta :: proc(node: ^Sq_Node, mtime: u32, inodes: ^Meta_Writer, dirs: ^Meta_Writer) -> pack.Error {
	for ch in node.children {
		write_subtree_meta(ch, mtime, inodes, dirs) or_return
	}
	switch node.kind {
	case .File:
		write_file_inode(node, mtime, inodes) or_return
	case .Symlink:
		write_symlink_inode(node, mtime, inodes) or_return
	case .Dir:
		dir_blk, dir_off, dir_bytes := write_dir_entries(node, dirs) or_return
		write_dir_inode(node, mtime, dir_blk, dir_off, dir_bytes + 3, inodes) or_return
	}
	return .None
}

@(private = "file")
write_file_inode :: proc(node: ^Sq_Node, mtime: u32, inodes: ^Meta_Writer) -> pack.Error {
	blk, off := meta_pos(inodes)
	node.inode_blk = blk
	node.inode_off = off

	fsize := u64(len(node.data))
	if node.blocks_start <= 0xFFFF_FFFF && fsize <= 0xFFFF_FFFF {
		buf: [32]u8
		write_inode_common(buf[:16], INODE_BASIC_FILE, node.mode, mtime, node.ino)
		endian.put_u32(buf[16:20], .Little, u32(node.blocks_start))
		endian.put_u32(buf[20:24], .Little, INVALID_FRAG)
		endian.put_u32(buf[24:28], .Little, 0)
		endian.put_u32(buf[28:32], .Little, u32(fsize))
		meta_write(inodes, buf[:]) or_return
	} else {
		buf: [56]u8
		write_inode_common(buf[:16], INODE_EXT_FILE, node.mode, mtime, node.ino)
		endian.put_u64(buf[16:24], .Little, node.blocks_start)
		endian.put_u64(buf[24:32], .Little, fsize)
		endian.put_u64(buf[32:40], .Little, 0)
		endian.put_u32(buf[40:44], .Little, 1)
		endian.put_u32(buf[44:48], .Little, INVALID_FRAG)
		endian.put_u32(buf[48:52], .Little, 0)
		endian.put_u32(buf[52:56], .Little, INVALID_FRAG)
		meta_write(inodes, buf[:]) or_return
	}
	for sz in node.block_sizes {
		sb: [4]u8
		endian.put_u32(sb[:], .Little, sz)
		meta_write(inodes, sb[:]) or_return
	}
	return .None
}

@(private = "file")
write_symlink_inode :: proc(node: ^Sq_Node, mtime: u32, inodes: ^Meta_Writer) -> pack.Error {
	blk, off := meta_pos(inodes)
	node.inode_blk = blk
	node.inode_off = off

	buf: [24]u8
	write_inode_common(buf[:16], INODE_BASIC_SYMLINK, node.mode, mtime, node.ino)
	endian.put_u32(buf[16:20], .Little, 1)
	endian.put_u32(buf[20:24], .Little, u32(len(node.symlink)))
	meta_write(inodes, buf[:]) or_return
	meta_write(inodes, transmute([]u8)node.symlink) or_return
	return .None
}

@(private = "file")
write_dir_entries :: proc(dir: ^Sq_Node, dirs: ^Meta_Writer) -> (blk: u32, off: u16, size: u32, err: pack.Error) {
	dir_blk, dir_off := meta_pos(dirs)
	start_total := dirs.total

	children := dir.children[:]
	idx := 0
	for idx < len(children) {
		base := children[idx]
		end := idx + 1
		for end < len(children) && (end - idx) < 256 {
			cand := children[end]
			delta := int(cand.ino) - int(base.ino)
			if cand.inode_blk != base.inode_blk || delta < -32768 || delta > 32767 {
				break
			}
			end += 1
		}
		hdr: [12]u8
		endian.put_u32(hdr[0:4], .Little, u32((end - idx) - 1))
		endian.put_u32(hdr[4:8], .Little, base.inode_blk)
		endian.put_u32(hdr[8:12], .Little, base.ino)
		meta_write(dirs, hdr[:]) or_return

		for j in idx ..< end {
			ch := children[j]
			ebuf: [8]u8
			endian.put_u16(ebuf[0:2], .Little, ch.inode_off)
			endian.put_i16(ebuf[2:4], .Little, i16(int(ch.ino) - int(base.ino)))
			endian.put_u16(ebuf[4:6], .Little, u16(ch.kind))
			endian.put_u16(ebuf[6:8], .Little, u16(len(ch.name) - 1))
			meta_write(dirs, ebuf[:]) or_return
			meta_write(dirs, transmute([]u8)ch.name) or_return
		}
		idx = end
	}
	return dir_blk, dir_off, u32(dirs.total - start_total), .None
}

@(private = "file")
write_dir_inode :: proc(node: ^Sq_Node, mtime: u32, dir_blk: u32, dir_off: u16, dir_size: u32, inodes: ^Meta_Writer) -> pack.Error {
	blk, off := meta_pos(inodes)
	node.inode_blk = blk
	node.inode_off = off

	links := 2 + node.sub_dirs
	if dir_size <= 0xFFFF {
		buf: [32]u8
		write_inode_common(buf[:16], INODE_BASIC_DIR, node.mode, mtime, node.ino)
		endian.put_u32(buf[16:20], .Little, dir_blk)
		endian.put_u32(buf[20:24], .Little, links)
		endian.put_u16(buf[24:26], .Little, u16(dir_size))
		endian.put_u16(buf[26:28], .Little, dir_off)
		endian.put_u32(buf[28:32], .Little, node.parent_ino)
		return meta_write(inodes, buf[:])
	}
	buf: [40]u8
	write_inode_common(buf[:16], INODE_EXT_DIR, node.mode, mtime, node.ino)
	endian.put_u32(buf[16:20], .Little, links)
	endian.put_u32(buf[20:24], .Little, dir_size)
	endian.put_u32(buf[24:28], .Little, dir_blk)
	endian.put_u32(buf[28:32], .Little, node.parent_ino)
	endian.put_u16(buf[32:34], .Little, 0)
	endian.put_u16(buf[34:36], .Little, dir_off)
	endian.put_u32(buf[36:40], .Little, INVALID_FRAG)
	return meta_write(inodes, buf[:])
}

@(private = "file")
write_inode_common :: proc(buf: []u8, kind, mode: u16, mtime, ino: u32) {
	endian.put_u16(buf[0:2], .Little, kind)
	endian.put_u16(buf[2:4], .Little, mode)
	endian.put_u16(buf[4:6], .Little, 0)
	endian.put_u16(buf[6:8], .Little, 0)
	endian.put_u32(buf[8:12], .Little, mtime)
	endian.put_u32(buf[12:16], .Little, ino)
}

@(private = "file")
meta_pos :: proc(w: ^Meta_Writer) -> (u32, u16) {
	return u32(len(w.out)), u16(w.clen)
}

@(private = "file")
meta_write :: proc(w: ^Meta_Writer, data: []u8) -> pack.Error {
	pos := 0
	for pos < len(data) {
		space := META_CHUNK_SIZE - w.clen
		take := min(space, len(data) - pos)
		copy(w.chunk[w.clen:], data[pos:pos + take])
		w.clen += take
		w.total += u64(take)
		pos += take
		if w.clen == META_CHUNK_SIZE {
			meta_flush(w) or_return
		}
	}
	return .None
}

@(private = "file")
meta_flush :: proc(w: ^Meta_Writer) -> pack.Error {
	if w.clen == 0 {
		return .None
	}
	raw := w.chunk[:w.clen]
	comp, cerr := pack.zlib_compress(raw, context.temp_allocator)
	if cerr != .None {
		return cerr
	}
	defer delete(comp, context.temp_allocator)

	hdr: [2]u8
	if len(comp) < len(raw) {
		endian.put_u16(hdr[:], .Little, u16(len(comp)))
		append(&w.out, ..hdr[:])
		append(&w.out, ..comp)
	} else {
		endian.put_u16(hdr[:], .Little, u16(len(raw)) | RAW_META_FLAG)
		append(&w.out, ..hdr[:])
		append(&w.out, ..raw)
	}
	w.clen = 0
	return .None
}

@(private = "file")
append_u64_le :: proc(out: ^[dynamic]u8, v: u64) {
	b: [8]u8
	endian.put_u64(b[:], .Little, v)
	append(out, ..b[:])
}

@(private = "file")
write_superblock :: proc(
	sb: []u8,
	inodes: u32,
	mtime: u32,
	root_inode: u64,
	bytes_used: u64,
	id_start: u64,
	inode_start: u64,
	dir_start: u64,
) {
	endian.put_u32(sb[0:4], .Little, SQFS_MAGIC)
	endian.put_u32(sb[4:8], .Little, inodes)
	endian.put_u32(sb[8:12], .Little, mtime)
	endian.put_u32(sb[12:16], .Little, DATA_BLOCK_SIZE)
	endian.put_u32(sb[16:20], .Little, 0)
	endian.put_u16(sb[20:22], .Little, COMP_ZLIB)
	endian.put_u16(sb[22:24], .Little, DATA_BLOCK_LOG)
	endian.put_u16(sb[24:26], .Little, SQFS_FLAGS)
	endian.put_u16(sb[26:28], .Little, 1)
	endian.put_u16(sb[28:30], .Little, 4)
	endian.put_u16(sb[30:32], .Little, 0)
	endian.put_u64(sb[32:40], .Little, root_inode)
	endian.put_u64(sb[40:48], .Little, bytes_used)
	endian.put_u64(sb[48:56], .Little, id_start)
	endian.put_u64(sb[56:64], .Little, INVALID_BLK)
	endian.put_u64(sb[64:72], .Little, inode_start)
	endian.put_u64(sb[72:80], .Little, dir_start)
	endian.put_u64(sb[80:88], .Little, INVALID_FRAG_64)
	endian.put_u64(sb[88:96], .Little, INVALID_BLK)
}

INVALID_FRAG_64 :: INVALID_BLK
