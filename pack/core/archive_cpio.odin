// SVR4 CPIO `newc` (070701) archive writer used inside RPM v4 packages.
// 110-byte ASCII hex headers, 4-byte aligned names and bodies, ending
// with `TRAILER!!!`.
package pack_core

import "core:fmt"

Cpio_Entry :: struct {
	path:        string,
	mode:        u32,
	mtime:       u64,
	data:        []u8,
	link_target: string,
	is_dir:      bool,
}

CPIO_IFDIR :: u32(0o040000)
CPIO_IFREG :: u32(0o100000)
CPIO_IFLNK :: u32(0o120000)

// cpio_newc_write encodes entries in SVR4 `newc` (070701) CPIO format.
@(require_results)
cpio_newc_write :: proc(entries: []Cpio_Entry, allocator := context.allocator) -> ([]u8, Error) {
	out, aerr := make([dynamic]u8, 0, max(4096, len(entries) * 512), allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	ok := false
	defer if !ok {
		delete(out)
	}

	ino := u32(1)
	for e in entries {
		payload := e.data
		mode := e.mode & 0o7777
		nlink := u32(1)
		if len(e.link_target) > 0 {
			mode |= CPIO_IFLNK
			payload = transmute([]u8)e.link_target
		} else if e.is_dir {
			mode |= CPIO_IFDIR
			payload = nil
			nlink = 2
		} else {
			mode |= CPIO_IFREG
		}
		if len(e.path) == 0 || u64(len(payload)) > u64(max(u32)) {
			return nil, .Format_Overflow
		}
		if err := cpio_append_record(&out, ino, mode, nlink, e.mtime, e.path, payload); err != .None {
			return nil, err
		}
		ino += 1
	}

	if err := cpio_append_record(&out, 0, 0, 1, 0, "TRAILER!!!", nil); err != .None {
		return nil, err
	}
	ok = true
	return out[:], .None
}

@(private = "file")
cpio_append_record :: proc(out: ^[dynamic]u8, ino, mode, nlink: u32, mtime: u64, name: string, payload: []u8) -> Error {
	namesize := len(name) + 1
	filesize := len(payload)
	hdr: [110]u8
	_ = fmt.bprintf(
		hdr[:],
		"070701%08x%08x%08x%08x%08x%08x%08x%08x%08x%08x%08x%08x%08x",
		ino,
		mode,
		u32(0),
		u32(0),
		nlink,
		u32(mtime & 0xFFFF_FFFF),
		u32(filesize),
		u32(0),
		u32(0),
		u32(0),
		u32(0),
		u32(namesize),
		u32(0),
	)
	if _, err := append(out, ..hdr[:]); err != nil {
		return .Alloc_Failed
	}
	if _, err := append(out, ..transmute([]u8)name); err != nil {
		return .Alloc_Failed
	}
	if _, err := append(out, u8(0)); err != nil {
		return .Alloc_Failed
	}
	if err := cpio_pad4(out, 110 + namesize); err != .None {
		return err
	}
	if filesize > 0 {
		if _, err := append(out, ..payload); err != nil {
			return .Alloc_Failed
		}
		if err := cpio_pad4(out, filesize); err != .None {
			return err
		}
	}
	return .None
}

@(private = "file")
cpio_pad4 :: proc(out: ^[dynamic]u8, unaligned: int) -> Error {
	rem := unaligned % 4
	if rem == 0 {
		return .None
	}
	zeros: [4]u8
	if _, err := append(out, ..zeros[:4 - rem]); err != nil {
		return .Alloc_Failed
	}
	return .None
}
