package client

import "core:fmt"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
Old_Target :: enum {
	U64,
	U256,
	Hash,
	Fee,
}

@(private)
old_diff_rng :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(private)
old_diff_replace_first :: proc(base, old, new: string) -> (string, bool) {
	idx := strings.index(base, old)
	if idx < 0 {
		return "", false
	}
	b := strings.builder_make()
	strings.write_string(&b, base[:idx])
	strings.write_string(&b, new)
	strings.write_string(&b, base[idx + len(old):])
	return strings.to_string(b), true
}

@(private)
old_diff_replace_any :: proc(base: string, olds, news: []string) -> (string, bool) {
	for old, i in olds {
		if out, ok := old_diff_replace_first(base, old, news[i]); ok {
			return out, true
		}
	}
	return "", false
}

@(private, require_results)
old_diff_base :: proc(target: Old_Target, variant: int) -> string {
	switch target {
	case .U64:
		base := [?]string{`"0x2a"`, `42`, `"0xde0b6b3a7640000"`, `18446744073709551615`}
		return base[variant % len(base)]
	case .U256:
		base := [?]string{`"0x2a"`, `42`, `"0xde0b6b3a7640000"`, `"0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"`}
		return base[variant % len(base)]
	case .Hash:
		base := [?]string{
			`"0x1111111111111111111111111111111111111111111111111111111111111111"`,
			`"0x1111111111111111111111111111111111111111111111111111111111111111"`,
			`42`,
			`null`,
		}
		return base[variant % len(base)]
	case .Fee:
		base := [?]string{
			`{"oldestBlock":"0x1","baseFeePerGas":["0x60","0x64"],"gasUsedRatio":[0.67],"reward":[["0x7"]]}`,
			`{"reward":[["0x7"]],"gasUsedRatio":[0.67],"baseFeePerGas":["0x60","0x64"],"oldestBlock":"0x1"}`,
			`{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5],"reward":null}`,
			`{"oldestBlock":1,"baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5]}`,
		}
		return base[variant % len(base)]
	}
	return ""
}

@(private)
old_diff_mutate :: proc(base: string, op: int, rng: ^u64) -> string {
	n := len(base)
	switch op {
	case 0:
		cut := int(old_diff_rng(rng) % u64(n))
		return strings.clone(base[:cut])
	case 1:
		buf := make([]u8, n)
		copy(buf, transmute([]u8)base)
		idx := int(old_diff_rng(rng) % u64(n))
		bytes := [?]u8{'\\', '"', 0x01, 0xff, 0x80, ',', ':', '}', ']', 'x', '{', '['}
		buf[idx] = bytes[int(old_diff_rng(rng) % u64(len(bytes)))]
		return string(buf)
	case 2:
		pos := int(old_diff_rng(rng) % u64(n + 1))
		tokens := [?]string{
			`null`, `true`, `false`, `0`, `-1`, `1e2`, `[]`, `{}`, `"x"`,
			`"0x"`, `"0x01"`, `"0x\q"`, `"\u0030"`, `,"zz":0`, `,"oldestBlock":null`,
			`,"gasUsedRatio":1`, ` }`, `,`,
		}
		tok := tokens[int(old_diff_rng(rng) % u64(len(tokens)))]
		b := strings.builder_make()
		strings.write_string(&b, base[:pos])
		strings.write_string(&b, tok)
		strings.write_string(&b, base[pos:])
		return strings.to_string(b)
	case 3:
		start := int(old_diff_rng(rng) % u64(n))
		span := 1 + int(old_diff_rng(rng) % 6)
		end := min(n, start + span)
		b := strings.builder_make()
		strings.write_string(&b, base[:start])
		strings.write_string(&b, base[end:])
		return strings.to_string(b)
	case 4:
		olds := [?]string{`"oldestBlock":"0x1"`, `"gasUsedRatio":[0.67]`, `"0x2a"`, `"0x1111`}
		news := [?]string{
			`"oldestBlock":"0x1","oldestBlock":"0x2"`,
			`"gasUsedRatio":[0.67],"gasUsedRatio":[0.5]`,
			`"0x2a","0x2b"`,
			`"0x1111`,
		}
		if out, ok := old_diff_replace_any(base, olds[:], news[:]); ok {
			return out
		}
		return strings.clone(base)
	case 5:
		olds := [?]string{`"oldestBlock"`, `"baseFeePerGas"`, `"address"`, `"0x2a"`}
		news := [?]string{`"oldestBloc\u006b"`, `"baseFeePerGa\u0073"`, `"addre\u0073s"`, `"0x\u0032a"`}
		if out, ok := old_diff_replace_any(base, olds[:], news[:]); ok {
			return out
		}
		return strings.clone(base)
	}
	return old_diff_mutate_tail(base, op, rng)
}

@(private)
old_diff_mutate_tail :: proc(base: string, op: int, rng: ^u64) -> string {
	n := len(base)
	switch op {
	case 6:
		olds := [?]string{`"0x64"`, `0.67`, `"0x2a"`, `"0x1111111111111111111111111111111111111111111111111111111111111111"`}
		news := [?]string{`{}`, `"bad"`, `[1]`, `0`}
		if out, ok := old_diff_replace_any(base, olds[:], news[:]); ok {
			return out
		}
		return strings.clone(base)
	case 7:
		olds := [?]string{`"0x64"`, `"0x2a"`, `0.67`, `"0x1111111111111111111111111111111111111111111111111111111111111111"`}
		news := [?]string{`null`, `null`, `null`, `null`}
		if out, ok := old_diff_replace_any(base, olds[:], news[:]); ok {
			return out
		}
		return strings.clone(base)
	case 8:
		depth := 64 + int(old_diff_rng(rng) % 4)
		b := strings.builder_make()
		for _ in 0 ..< depth {
			strings.write_byte(&b, '[')
		}
		strings.write_string(&b, base)
		for _ in 0 ..< depth {
			strings.write_byte(&b, ']')
		}
		return strings.to_string(b)
	case 9:
		pos := int(old_diff_rng(rng) % u64(n + 1))
		seqs := [?]string{"\xff", "\xc0\x80", "\xed\xa0\x80", "\x01", "\xf4\x90\x80\x80"}
		seq := seqs[int(old_diff_rng(rng) % u64(len(seqs)))]
		b := strings.builder_make()
		strings.write_string(&b, base[:pos])
		strings.write_string(&b, seq)
		strings.write_string(&b, base[pos:])
		return strings.to_string(b)
	case 10:
		tails := [?]string{" x", " 0", " {}", " null", " ,", "\n\tx", " []", "   "}
		tail := tails[int(old_diff_rng(rng) % u64(len(tails)))]
		b := strings.builder_make()
		strings.write_string(&b, base)
		strings.write_string(&b, tail)
		return strings.to_string(b)
	case 11:
		idx := strings.index_byte(base, '{')
		if idx < 0 {
			return strings.clone(base)
		}
		b := strings.builder_make()
		strings.write_string(&b, base[:idx + 1])
		strings.write_string(&b, `"zz":0,"zz":1,`)
		strings.write_string(&b, base[idx + 1:])
		return strings.to_string(b)
	case 12:
		olds := [?]string{`"oldestBlock":"0x1"`, `"0x2a"`, `"0x2a"`, `"0x2a"`}
		news := [?]string{`"oldestBlock":18446744073709551615`, `18446744073709551615`, `"0x2a"`, `18446744073709551615`}
		if out, ok := old_diff_replace_any(base, olds[:], news[:]); ok {
			return out
		}
		return strings.clone(base)
	case:
		return strings.clone(base)
	}
}

@(private)
old_diff_err_kind :: proc(err: rpc.Error) -> rpc.Decode_Error {
	if err == nil {
		return .None
	}
	if de, ok := err.(rpc.Decode_Error); ok {
		return de
	}
	return .Invalid_Json
}

@(private)
old_diff_allowed_u256_hash :: proc(target: Old_Target, raw: string, old_err, new_err: rpc.Error) -> bool {
	if target != .U256 && target != .Hash {
		return false
	}
	trimmed := strings.trim_space(raw)
	ok := old_diff_err_kind(old_err)
	nk := old_diff_err_kind(new_err)
	if ok == .Wrong_Type && nk == .None {
		return len(trimmed) > 0 && trimmed[0] == '"'
	}
	if ok == .Wrong_Type && nk == .Invalid_Json {
		return len(trimmed) > 0 && (trimmed[0] == '[' || trimmed[0] == '{')
	}
	return false
}

@(test)
test_async_tx_decode_differential :: proc(t: ^testing.T) {
	targets := [4]Old_Target{.U64, .U256, .Hash, .Fee}
	rng := u64(0x243f6a8885a308d3)
	allowed := 0
	unexpected := 0
	for i in 0 ..< 20_000 {
		target := targets[i % len(targets)]
		variant := (i / len(targets)) % 4
		op := (i / 16) % 13
		base := old_diff_base(target, variant)
		raw := old_diff_mutate(base, op, &rng)
		switch target {
		case .U64:
			old_v, old_err := old_async_tx_decode_result_u64(raw, context.allocator)
			new_v, new_err := async_tx_decode_result_u64(raw, context.allocator)
			if old_err == nil && new_err == nil {
				testing.expect_value(t, old_v, new_v)
			} else if old_err != nil || new_err != nil {
				ok := old_diff_err_kind(old_err) == old_diff_err_kind(new_err)
				if !ok {
					unexpected += 1
					if unexpected <= 10 {
						fmt.eprintfln("DIFF U64 old=%v new=%v raw=%q", old_err, new_err, raw)
					}
				}
				testing.expect(t, ok)
			}
		case .U256:
			old_v, old_err := old_async_tx_decode_result_u256(raw, context.allocator)
			new_v, new_err := async_tx_decode_result_u256(raw, context.allocator)
			if old_err == nil && new_err == nil {
				testing.expect(t, types.u256_eq(old_v, new_v))
			} else if old_err == nil || new_err == nil {
				if old_diff_allowed_u256_hash(target, raw, old_err, new_err) {
					allowed += 1
				} else {
					unexpected += 1
					if unexpected <= 10 {
						fmt.eprintfln("DIFF U256 success old=%v new=%v raw=%q", old_err, new_err, raw)
					}
				}
			} else {
				ok := old_diff_err_kind(old_err) == old_diff_err_kind(new_err)
				if !ok && old_diff_allowed_u256_hash(target, raw, old_err, new_err) {
					allowed += 1
					ok = true
				}
				if !ok {
					unexpected += 1
					if unexpected <= 10 {
						fmt.eprintfln("DIFF U256 err old=%v new=%v raw=%q", old_err, new_err, raw)
					}
				}
				testing.expect(t, ok)
			}
		case .Hash:
			old_v, old_err := old_async_tx_decode_result_hash(raw, context.allocator)
			new_v, new_err := async_tx_decode_result_hash(raw, context.allocator)
			if old_err == nil && new_err == nil {
				testing.expect_value(t, old_v, new_v)
			} else if old_err == nil || new_err == nil {
				if old_diff_allowed_u256_hash(target, raw, old_err, new_err) {
					allowed += 1
				} else {
					unexpected += 1
					if unexpected <= 10 {
						fmt.eprintfln("DIFF Hash success old=%v new=%v raw=%q", old_err, new_err, raw)
					}
				}
			} else {
				ok := old_diff_err_kind(old_err) == old_diff_err_kind(new_err)
				if !ok && old_diff_allowed_u256_hash(target, raw, old_err, new_err) {
					allowed += 1
					ok = true
				}
				if !ok {
					unexpected += 1
					if unexpected <= 10 {
						fmt.eprintfln("DIFF Hash err old=%v new=%v raw=%q", old_err, new_err, raw)
					}
				}
				testing.expect(t, ok)
			}
		case .Fee:
			old_v, old_err := old_async_tx_decode_fee_probe(raw, context.allocator)
			new_v, new_err := async_tx_decode_fee_probe(raw, context.allocator)
			if old_err == nil && new_err == nil {
				testing.expect_value(t, old_v.probed, new_v.probed)
				testing.expect_value(t, old_v.has_base, new_v.has_base)
				testing.expect(t, types.u256_eq(old_v.base, new_v.base))
				testing.expect_value(t, old_v.has_reward, new_v.has_reward)
				testing.expect(t, types.u256_eq(old_v.reward, new_v.reward))
			} else if old_err != nil || new_err != nil {
				// Both must refuse the reply; a doubly malformed one may name another reason.
				ok := old_err != nil && new_err != nil
				if !ok {
					unexpected += 1
					if unexpected <= 10 {
						fmt.eprintfln("DIFF Fee old=%v new=%v op=%d raw=%q", old_err, new_err, op, raw)
					}
				}
				testing.expect(t, ok)
			}
		}
		delete(raw)
	}
	testing.expect_value(t, unexpected, 0)
	fmt.printfln("async_tx_decode differential mutations=20000 allowed_whitespace_string=%d unexpected=%d", allowed, unexpected)
}
