// Allocation-free RESP multibulk command encoder with small-int digit tables.
package redis

import "base:intrinsics"
import "base:runtime"

@(private, rodata)
DIGIT_PAIRS := "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899"

@(private, require_results)
_dec_len :: #force_inline proc "contextless" (v: u64) -> int {
	if v < 10 { return 1 }
	if v < 100 { return 2 }
	n := 0
	x := v
	for x >= 100 {
		x /= 100
		n += 2
	}
	if x >= 10 { return n + 2 }
	return n + 1
}

// Bounds: caller ensures out[pos:pos+_dec_len(v)] is inside the allocation;
// idx starts at pos+n and shrinks exactly to pos; DIGIT_PAIRS has 200 bytes.
@(private, require_results)
_put_u64 :: #force_inline proc "contextless" (out: [^]u8, pos: int, v: u64) -> int #no_bounds_check {
	n := _dec_len(v)
	idx := pos + n
	x := v
	for x >= 100 {
		pair := int(x % 100) * 2
		idx -= 2
		out[idx] = DIGIT_PAIRS[pair]
		out[idx + 1] = DIGIT_PAIRS[pair + 1]
		x /= 100
	}
	if x >= 10 {
		pair := int(x) * 2
		idx -= 2
		out[idx] = DIGIT_PAIRS[pair]
		out[idx + 1] = DIGIT_PAIRS[pair + 1]
	} else {
		idx -= 1
		out[idx] = u8('0') + u8(x)
	}
	return pos + n
}

// Bounds: caller computes total bytes first and reserves capacity >= pos+total;
// writes stay inside [pos, pos+total); byte slices are immutable for the call.
@(private, require_results)
_put_arg_bytes :: #force_inline proc(out: [^]u8, pos: int, arg: []u8) -> int #no_bounds_check {
	n := len(arg)
	p := pos
	out[p] = '$'
	p += 1
	p = _put_u64(out, p, u64(n))
	out[p] = '\r'
	out[p + 1] = '\n'
	p += 2
	if n > 0 {
		intrinsics.mem_copy(&out[p], raw_data(arg), n)
		p += n
	}
	out[p] = '\r'
	out[p + 1] = '\n'
	p += 2
	return p
}

@(private, require_results)
_put_arg_str :: #force_inline proc(out: [^]u8, pos: int, arg: string) -> int #no_bounds_check {
	n := len(arg)
	p := pos
	out[p] = '$'
	p += 1
	p = _put_u64(out, p, u64(n))
	out[p] = '\r'
	out[p + 1] = '\n'
	p += 2
	if n > 0 {
		intrinsics.mem_copy(&out[p], raw_data(transmute([]u8)arg), n)
		p += n
	}
	out[p] = '\r'
	out[p + 1] = '\n'
	p += 2
	return p
}

@(private, require_results)
_encode_parts :: #force_inline proc(dst: ^[dynamic]u8, head: []string, tail: []string) -> Error {
	argc := len(head) + len(tail)
	if dst == nil || argc == 0 { return .Invalid_Argument }
	raw := (^runtime.Raw_Dynamic_Array)(dst)
	old_len := raw.len
	// Upper bound reserves once; exact bytes are written below without a second pass.
	bound: i64 = i64(old_len) + 24 + i64(argc) * 24
	for arg in head {
		n := i64(len(arg))
		if n > i64(max(int)) - bound { return .Invalid_Argument }
		bound += n
	}
	for arg in tail {
		n := i64(len(arg))
		if n > i64(max(int)) - bound { return .Invalid_Argument }
		bound += n
	}
	if bound > i64(max(int)) { return .Invalid_Argument }
	need := int(bound)
	if need > raw.cap {
		if rerr := non_zero_reserve(dst, int(bound)); rerr != nil { return .Out_Of_Memory }
	}
	out := raw_data(dst^)
	p := old_len
	out[p] = '*'
	p += 1
	p = _put_u64(out, p, u64(argc))
	out[p] = '\r'
	out[p + 1] = '\n'
	p += 2
	for arg in head { p = _put_arg_str(out, p, arg) }
	for arg in tail { p = _put_arg_str(out, p, arg) }
	raw.len = p
	return .None
}

// encode_cmd appends one RESP multibulk command from string arguments.
@(require_results)
encode_cmd :: #force_inline proc(dst: ^[dynamic]u8, args: ..string) -> Error {
	return _encode_parts(dst, args, nil)
}

// encode_cmd_bytes appends one RESP multibulk command from byte slices.
@(require_results)
encode_cmd_bytes :: proc(dst: ^[dynamic]u8, args: [][]u8) -> Error {
	if dst == nil || len(args) == 0 { return .Invalid_Argument }
	raw := (^runtime.Raw_Dynamic_Array)(dst)
	old_len := raw.len
	bound: i64 = i64(old_len) + 24 + i64(len(args)) * 24
	for arg in args {
		n := i64(len(arg))
		if n > i64(max(int)) - bound { return .Invalid_Argument }
		bound += n
	}
	if bound > i64(max(int)) { return .Invalid_Argument }
	need := int(bound)
	if need > raw.cap {
		if rerr := non_zero_reserve(dst, need); rerr != nil { return .Out_Of_Memory }
	}
	out := raw_data(dst^)
	p := old_len
	out[p] = '*'
	p += 1
	p = _put_u64(out, p, u64(len(args)))
	out[p] = '\r'
	out[p + 1] = '\n'
	p += 2
	for arg in args { p = _put_arg_bytes(out, p, arg) }
	raw.len = p
	return .None
}
