// Minimal POSIX ustar archive writer (512-byte header blocks,
// prefix+name splitting up to 256 bytes total, data padded to 512,
// two 512-byte zero trailer blocks).
package pack_core

import "core:fmt"

Tar_Kind :: enum u8 {
	File,
	Dir,
	Symlink,
}

Tar_Entry :: struct {
	path:        string,
	kind:        Tar_Kind,
	mode:        u32,
	mtime:       u64,
	data:        []u8,
	link_target: string,
}

// tar_write encodes entries as a deterministic POSIX ustar archive.
@(require_results)
tar_write :: proc(entries: []Tar_Entry, allocator := context.allocator) -> ([]u8, Error) {
	out, aerr := make([dynamic]u8, 0, max(4096, len(entries) * 1024), allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	ok := false
	defer if !ok {
		delete(out)
	}
	for e in entries {
		hdr: [512]u8
		if !tar_fill_header(&hdr, e) {
			return nil, .Format_Overflow
		}
		if _, err := append(&out, ..hdr[:]); err != nil {
			return nil, .Alloc_Failed
		}
		if e.kind == .File && len(e.data) > 0 {
			if _, err := append(&out, ..e.data); err != nil {
				return nil, .Alloc_Failed
			}
			rem := len(e.data) % 512
			if rem != 0 {
				pad: [512]u8
				if _, err := append(&out, ..pad[:512 - rem]); err != nil {
					return nil, .Alloc_Failed
				}
			}
		}
	}
	// End-of-archive: two 512-byte zero blocks.
	trailer: [1024]u8
	if _, err := append(&out, ..trailer[:]); err != nil {
		return nil, .Alloc_Failed
	}
	ok = true
	return out[:], .None
}

@(private = "file")
tar_fill_header :: proc(hdr: ^[512]u8, e: Tar_Entry) -> bool {
	name, prefix, split_ok := tar_split_path(e.path)
	if !split_ok {
		return false
	}
	copy(hdr[0:100], name)
	if len(prefix) > 0 {
		copy(hdr[345:500], prefix)
	}
	if !tar_put_octal(hdr[100:108], u64(e.mode & 0o7777), 7) {
		return false
	}
	if !tar_put_octal(hdr[108:116], 0, 7) || !tar_put_octal(hdr[116:124], 0, 7) {
		return false
	}
	file_size := u64(len(e.data)) if e.kind == .File else u64(0)
	if !tar_put_octal(hdr[124:136], file_size, 11) {
		return false
	}
	if !tar_put_octal(hdr[136:148], e.mtime, 11) {
		return false
	}
	for i in 148 ..< 156 {
		hdr[i] = ' '
	}
	switch e.kind {
	case .File:
		hdr[156] = '0'
	case .Symlink:
		hdr[156] = '2'
		if len(e.link_target) > 100 {
			return false
		}
		copy(hdr[157:257], e.link_target)
	case .Dir:
		hdr[156] = '5'
	}
	copy(hdr[257:263], "ustar\x00")
	copy(hdr[263:265], "00")
	copy(hdr[265:297], "root")
	copy(hdr[297:329], "root")
	_ = tar_put_octal(hdr[329:337], 0, 7)
	_ = tar_put_octal(hdr[337:345], 0, 7)

	sum := u64(0)
	for b in hdr^ {
		sum += u64(b)
	}
	chk := fmt.bprintf(hdr[148:154], "%06o", sum)
	_ = chk
	hdr[154] = 0
	hdr[155] = ' '
	return true
}

@(private = "file")
tar_split_path :: proc(path: string) -> (name, prefix: string, ok: bool) {
	if len(path) == 0 {
		return "", "", false
	}
	if len(path) <= 100 {
		return path, "", true
	}
	// Find rightmost '/' where prefix <= 155 and suffix <= 100.
	start := max(0, len(path) - 101)
	for i := len(path) - 2; i >= start; i -= 1 {
		if path[i] == '/' {
			pre := path[:i]
			suf := path[i + 1:]
			if len(pre) > 0 && len(pre) <= 155 && len(suf) > 0 && len(suf) <= 100 {
				return suf, pre, true
			}
		}
	}
	return "", "", false
}

@(private = "file")
tar_put_octal :: proc(dst: []u8, val: u64, digits: int) -> bool {
	if len(dst) < digits + 1 {
		return false
	}
	v := val
	for i := digits - 1; i >= 0; i -= 1 {
		dst[i] = u8('0' + (v & 7))
		v >>= 3
	}
	if v != 0 {
		return false
	}
	dst[digits] = 0
	return true
}
