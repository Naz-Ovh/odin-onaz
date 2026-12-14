// Standard Unix `ar` archive writer (dpkg-deb compatible: `!<arch>\n`,
// space-padded 60-byte headers without GNU `/` name terminator, odd
// member bodies padded with `\n`).
package pack_core

import "core:fmt"

Ar_Member :: struct {
	name: string,
	data: []u8,
}

// ar_write writes an `ar` archive compatible with dpkg and binutils ar.
@(require_results)
ar_write :: proc(members: []Ar_Member, mtime: u64, allocator := context.allocator) -> ([]u8, Error) {
	total := 8
	for m in members {
		if len(m.name) == 0 || len(m.name) > 16 || u64(len(m.data)) > 9_999_999_999 {
			return nil, .Format_Overflow
		}
		total += 60 + len(m.data) + (len(m.data) & 1)
	}
	out, aerr := make([dynamic]u8, 0, total, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	ok := false
	defer if !ok {
		delete(out)
	}
	if _, err := append(&out, ..transmute([]u8)string("!<arch>\n")); err != nil {
		return nil, .Alloc_Failed
	}
	for m in members {
		hdr: [60]u8
		for i in 0 ..< 60 {
			hdr[i] = ' '
		}
		copy(hdr[0:16], m.name)
		// 12-char mtime, 6-char uid, 6-char gid, 8-char mode (100644), 10-char size, "`\n".
		_ = fmt.bprintf(hdr[16:28], "%d", mtime)
		// bprintf writes trailing bytes only across formatted runes; spaces remain right-padded.
		hdr[28] = '0'
		hdr[34] = '0'
		copy(hdr[40:48], "100644")
		_ = fmt.bprintf(hdr[48:58], "%d", len(m.data))
		hdr[58] = '`'
		hdr[59] = '\n'
		// Clear any NUL inserted by fmt.bprintf inside fixed-width fields.
		for i in 0 ..< 58 {
			if hdr[i] == 0 {
				hdr[i] = ' '
			}
		}
		if _, err := append(&out, ..hdr[:]); err != nil {
			return nil, .Alloc_Failed
		}
		if len(m.data) > 0 {
			if _, err := append(&out, ..m.data); err != nil {
				return nil, .Alloc_Failed
			}
			if len(m.data) % 2 == 1 {
				if _, err := append(&out, u8('\n')); err != nil {
					return nil, .Alloc_Failed
				}
			}
		}
	}
	ok = true
	return out[:], .None
}
