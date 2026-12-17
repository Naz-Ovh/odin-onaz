// Scans ELF payloads for GLIBC_<major>.<minor> version strings in
// `.dynstr` to determine the minimum glibc version required at runtime.
package pack_core

import "base:runtime"
import "core:bytes"
import "core:fmt"
import "core:strings"

// detect_glibc_floor returns the highest "<major>.<minor>" referenced by
// any ELF file in files, or .No_Glibc_Symbol when none are present.
@(require_results)
detect_glibc_floor :: proc(files: []File_Entry, allocator := context.allocator) -> (string, Error) {
	best_maj := u32(0)
	best_min := u32(0)
	found := false
	tag := transmute([]u8)string("GLIBC_")
	elf_magic := [4]u8{0x7f, 'E', 'L', 'F'}

	for f in files {
		if len(f.data) < 4 || !bytes.equal(f.data[:4], elf_magic[:]) {
			continue
		}
		at := 0
		for at < len(f.data) {
			idx := bytes.index(f.data[at:], tag)
			if idx < 0 {
				break
			}
			start := at + idx + len(tag)
			maj, min, ok := parse_glibc_pair(f.data[start:])
			if ok && (!found || maj > best_maj || (maj == best_maj && min > best_min)) {
				best_maj = maj
				best_min = min
				found = true
			}
			at = start
		}
	}
	if !found {
		return "", .No_Glibc_Symbol
	}
	out := fmt.aprintf("%d.%d", best_maj, best_min, allocator = allocator)
	if len(out) == 0 {
		return "", .Alloc_Failed
	}
	return out, .None
}

// glibc_floor_or_empty detects the ELF glibc floor or returns "" for
// payloads without dynamically linked ELF symbols (e.g. pure scripts).
@(require_results)
glibc_floor_or_empty :: proc(files: []File_Entry, allocator := context.allocator) -> (string, Error) {
	v, err := detect_glibc_floor(files, allocator)
	if err == .No_Glibc_Symbol {
		return "", .None
	}
	if err != .None {
		return "", err
	}
	return v, .None
}

@(private = "file")
parse_glibc_pair :: proc(data: []u8) -> (maj, min: u32, ok: bool) {
	m1, rest1, ok1 := parse_ascii_u32(data)
	if !ok1 || len(rest1) < 2 || rest1[0] != '.' {
		return 0, 0, false
	}
	m2, _, ok2 := parse_ascii_u32(rest1[1:])
	if !ok2 {
		return 0, 0, false
	}
	return m1, m2, true
}

@(private = "file")
parse_ascii_u32 :: proc(data: []u8) -> (val: u32, rest: []u8, ok: bool) {
	end := 0
	for end < len(data) && data[end] >= '0' && data[end] <= '9' {
		end += 1
	}
	if end == 0 || end > 9 {
		return 0, nil, false
	}
	acc := u32(0)
	for i in 0 ..< end {
		acc = acc * 10 + u32(data[i] - '0')
	}
	return acc, data[end:], true
}

// trim_leading_slash removes leading '/' characters cleanly.
@(require_results)
trim_leading_slash :: proc(s: string) -> string {
	return strings.trim_left(s, "/")
}

// clone_bytes copies a byte slice using allocator (safe for zero-len).
@(require_results)
clone_bytes :: proc(src: []u8, allocator: runtime.Allocator) -> ([]u8, bool) {
	if len(src) == 0 {
		return nil, true
	}
	dst, err := make([]u8, len(src), allocator)
	if err != nil || dst == nil {
		return nil, false
	}
	copy(dst, src)
	return dst, true
}
