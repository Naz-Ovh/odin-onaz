// Guarded-buffer regression tests for compact/pretty/njson emit writes.
package njson

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"

@(private)
Ut_Emit_Block :: struct { off, size: int }

@(private)
Ut_Emit_Guard :: struct {
	data:    [2 * 1024 * 1024]u8,
	off:     int,
	blocks:  [512]Ut_Emit_Block,
	nblocks: int,
}

@(private)
ut_emit_guard_reset :: proc(g: ^Ut_Emit_Guard) {
	g.off = 0
	g.nblocks = 0
}

@(private)
ut_emit_guard_alloc :: proc(
	ad: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	g := (^Ut_Emit_Guard)(ad)
	al := max(alignment, 16)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size < 0 || g.nblocks >= len(g.blocks) {
			return nil, .Out_Of_Memory
		}
		start := (g.off + al - 1) & ~(al - 1)
		guard := 128
		if start > len(g.data) - size - guard {
			return nil, .Out_Of_Memory
		}
		if (mode == .Resize || mode == .Resize_Non_Zeroed) && old_memory != nil && old_size > 0 {
			n := min(old_size, size)
			dst := ([^]u8)(&g.data[start])
			src := ([^]u8)(old_memory)
			for i in 0 ..< n { dst[i] = src[i] }
		} else {
			for i in 0 ..< size { g.data[start + i] = 0 }
		}
		for i in size ..< size + guard { g.data[start + i] = 0xAA }
		g.blocks[g.nblocks] = Ut_Emit_Block{start, size}
		g.nblocks += 1
		g.off = start + size + guard
		return g.data[start:start + size], nil
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return nil, nil
	}
	return nil, nil
}

@(private)
ut_emit_guard_check :: proc(g: ^Ut_Emit_Guard) -> (ok: bool, block: int, size: int, bad: int) {
	for bi in 0 ..< g.nblocks {
		b := g.blocks[bi]
		for i in b.size ..< b.size + 128 {
			if g.data[b.off + i] != 0xAA {
				return false, bi, b.size, i
			}
		}
	}
	return true, 0, 0, 0
}

@(private)
ut_emit_case_value :: proc(i: int) -> string {
	values := [?]string{
		"null",
		"true",
		"false",
		"-9223372036854775808",
		"18446744073709551615",
		"1e15",
		"-1.2345678901234567e200",
		`"plain"`,
		`"a\"b\u0001"`,
		`[1,"x"]`,
		`{"a":1}`,
		`""`,
		`"ab"`,
		`"0123456789012345678901234567890"`,
		`"01234567890123456789012345678901"`,
		`"012345678901234567890123456789012"`,
		`"a\"b\\c\n\u0001plain_tail_longer_than_32_bytes_0123456789"`,
	}
	return values[i % len(values)]
}

@(private)
ut_emit_case_key_source :: proc(b: ^strings.Builder, klen, density: int) {
	strings.write_byte(b, '"')
	for i in 0 ..< klen {
		escaped := density == 2 || (density == 1 && i % 4 == 0)
		if escaped {
			strings.write_string(b, `\u0001`)
		} else {
			strings.write_byte(b, 'k')
		}
	}
	strings.write_byte(b, '"')
}

// ut_emit_case_json builds one object member with a prefix that consumes the
// 64-byte reserve slack so every key/value write reaches the boundary.
@(private)
ut_emit_case_json :: proc(b: ^strings.Builder, klen, density, value_idx: int) {
	strings.write_byte(b, '{')
	for i in 0 ..< 6 {
		if i > 0 { strings.write_byte(b, ',') }
		strings.write_string(b, `"p":1e15`)
	}
	strings.write_byte(b, ',')
	ut_emit_case_key_source(b, klen, density)
	strings.write_byte(b, ':')
	strings.write_string(b, ut_emit_case_value(value_idx))
	strings.write_byte(b, '}')
}

@(test)
test_emit_guarded_sweep_compact_boundaries :: proc(t: ^testing.T) {
	guard := new(Ut_Emit_Guard)
	defer free(guard)
	alloc := runtime.Allocator{procedure = ut_emit_guard_alloc, data = guard}
	deltas := [?]int{0, 1, 2, 3, 8, 16, 24, 32, 40, 48, 56, 64, 72}
	for klen in 0 ..= 80 {
		for density in 0 ..< 3 {
			for vi in 0 ..< 17 {
				b: strings.Builder
				strings.builder_init(&b)
				ut_emit_case_json(&b, klen, density, vi)
				src := strings.to_string(b)
				doc, perr := parse(src)
				testing.expect_value(t, perr.code, Error_Code.None)
				if perr.code != .None {
					strings.builder_destroy(&b)
					continue
				}
				enc, merr := emit(&doc, EMIT_DEFAULT)
				testing.expect_value(t, merr, Marshal_Error.None)
				total := len(enc)
				delete(enc)
				for d in deltas {
					target := total - d
					if target < 0 { target = 0 }
					ut_emit_guard_reset(guard)
					buf: [dynamic]u8
					buf.allocator = alloc
					if target > 0 {
						if rerr := non_zero_reserve(&buf, target); rerr != .None {
							testing.expect(t, false, "guard reserve failed")
							continue
						}
					}
					eerr, _ := emit_compact(&doc, &buf)
					testing.expect_value(t, eerr, Marshal_Error.None)
					ok, block, size, bad := ut_emit_guard_check(guard)
					if !ok {
						fmt.printfln("emit_compact overflow: klen=%d density=%d vi=%d target=%d block=%d size=%d bad=%d", klen, density, vi, target, block, size, bad)
					}
					testing.expect(t, ok, "emit_compact wrote past its allocation")
				}
				document_destroy(&doc)
				strings.builder_destroy(&b)
			}
		}
	}
}

@(test)
test_emit_guarded_emit_bytes_and_pretty :: proc(t: ^testing.T) {
	guard := new(Ut_Emit_Guard)
	defer free(guard)
	alloc := runtime.Allocator{procedure = ut_emit_guard_alloc, data = guard}
	opts_list := [?]Emit_Opts{
		EMIT_DEFAULT,
		{indent = 2},
		{escape_html = true},
		{indent = 1, escape_html = true},
	}
	for klen in 0 ..= 80 {
		for density in 0 ..< 3 {
			for vi in 0 ..< 17 {
				b: strings.Builder
				strings.builder_init(&b)
				ut_emit_case_json(&b, klen, density, vi)
				src := strings.to_string(b)
				doc, perr := parse(src)
				testing.expect_value(t, perr.code, Error_Code.None)
				if perr.code == .None {
					for opts in opts_list {
						ut_emit_guard_reset(guard)
						_, merr := emit_bytes(&doc, opts, alloc)
						testing.expect_value(t, merr, Marshal_Error.None)
						ok, block, size, bad := ut_emit_guard_check(guard)
						if !ok {
							fmt.printfln("emit_bytes overflow: klen=%d density=%d vi=%d indent=%d html=%t block=%d size=%d bad=%d", klen, density, vi, opts.indent, opts.escape_html, block, size, bad)
						}
						testing.expect(t, ok, "emit wrote past its allocation")
					}
					document_destroy(&doc)
				}
				strings.builder_destroy(&b)
			}
		}
	}
}

@(test)
test_emit_compact_proof_overflow_case :: proc(t: ^testing.T) {
	src := `{"a":1e15,"a":1e15,"a":1e15,"a":1e15,"\u0001\u0001\u0001\u0001\u0001\u0001\u0001\u0001\u0001\u0001":1e15}`
	doc, perr := parse(src)
	testing.expect_value(t, perr.code, Error_Code.None)
	defer document_destroy(&doc)
	guard := new(Ut_Emit_Guard)
	defer free(guard)
	alloc := runtime.Allocator{procedure = ut_emit_guard_alloc, data = guard}
	_, merr := emit_bytes(&doc, EMIT_DEFAULT, alloc)
	testing.expect_value(t, merr, Marshal_Error.None)
	ok, block, size, bad := ut_emit_guard_check(guard)
	if !ok {
		fmt.printfln("proof overflow: block=%d size=%d bad=%d", block, size, bad)
	}
	testing.expect(t, ok, "proof case wrote past its allocation")
}
