package evm_rpc

import "core:strings"

@(private)
Diff_Target :: enum {
	Logs,
	Receipt,
	Block,
	Tx,
	Fee,
}

@(private)
Diff_Op :: enum {
	Truncate,
	Flip,
	Insert,
	Delete,
	Duplicate_Known,
	Escape_Key,
	Wrong_Type,
	Null,
	Deep,
	Bad_Utf8,
	Trailing,
	Unknown_Dup,
	Full_U64,
	Key_Order,
	Key_Chaos,
}

@(private)
DIF_HASH :: "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"
DIF_BLOCK_HASH :: "0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6"
DIF_ADDR :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
DIF_TO :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
DIF_TOPIC :: "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

@(private)
diff_reordered :: proc(target: Diff_Target) -> string {
	b := strings.builder_make()
	w := proc(bb: ^strings.Builder, parts: ..string) {
		for p in parts {
			strings.write_string(bb, p)
		}
	}
	switch target {
	case .Logs:
		w(&b, "[{")
		w(&b, `"removed":false,"logIndex":"0x0","transactionIndex":"0x1","transactionHash":"`, DIF_HASH,
			`","blockHash":"`, DIF_BLOCK_HASH, `","blockNumber":"0x10","data":"0x1234","topics":["`,
			DIF_TOPIC, `"],"address":"`, DIF_TO, `"}]`)
	case .Receipt:
		w(&b, `{"type":"0x2","status":"0x1","to":"`, DIF_TO,
			`","transactionIndex":"0x0","transactionHash":"`, DIF_HASH,
			`","logs":[{"removed":false,"logIndex":"0x0","transactionIndex":"0x1","transactionHash":"`, DIF_HASH,
			`","blockHash":"`, DIF_BLOCK_HASH, `","blockNumber":"0x10","data":"0x1234","topics":["`,
			DIF_TOPIC, `"],"address":"`, DIF_TO, `"}],"gasUsed":"0x5208","from":"`, DIF_ADDR,
			`","effectiveGasPrice":"0x3b9aca00","cumulativeGasUsed":"0x5208","contractAddress":null,"blockNumber":"0x10","blockHash":"`,
			DIF_BLOCK_HASH, `"}`)
	case .Block:
		w(&b, `{"transactions":[{"chainId":"0x1","maxPriorityFeePerGas":"0x3b9aca00","maxFeePerGas":"0x77359400","type":"0x2","value":"0xde0b6b3a7640000","to":"`,
			DIF_TO, `","transactionIndex":"0x0","nonce":"0x2a","input":"0xa9059cbb","hash":"`, DIF_HASH,
			`","gasPrice":"0x3b9aca00","gas":"0x5208","from":"`, DIF_ADDR,
			`","blockNumber":"0x10","blockHash":"`, DIF_BLOCK_HASH, `"}],"miner":"`, DIF_ADDR,
			`","hash":"`, DIF_BLOCK_HASH,
			`","gasUsed":"0x5208","gasLimit":"0x1c9c380","baseFeePerGas":"0x3b9aca00","number":"0x10","parentHash":"`,
			DIF_HASH, `","timestamp":"0x66f0c0a0"}`)
	case .Tx:
		w(&b, `{"value":"0xde0b6b3a7640000","type":"0x2","to":"`, DIF_TO,
			`","transactionIndex":"0x0","nonce":"0x2a","maxPriorityFeePerGas":"0x3b9aca00","maxFeePerGas":"0x77359400","input":"0xa9059cbb","hash":"`,
			DIF_HASH, `","gasPrice":"0x3b9aca00","gas":"0x5208","from":"`, DIF_ADDR,
			`","chainId":"0x1","blockNumber":"0x10","blockHash":"`, DIF_BLOCK_HASH, `"}`)
	case .Fee:
		w(&b, `{"reward":[["0x1"],["0x2"]],"gasUsedRatio":[0.25,0.5],"baseFeePerGas":["0x1","0x2","0x3"],"oldestBlock":"0x10"}`)
	}
	return strings.to_string(b)
}

@(private, require_results)
diff_fixture :: proc(target: Diff_Target, reordered: bool) -> string {
	if reordered {
		return diff_reordered(target)
	}
	switch target {
	case .Logs: return HARD_LOGS_JSON
	case .Receipt: return HARD_RECEIPT_JSON
	case .Block: return HARD_BLOCK_JSON
	case .Tx: return HARD_TX_JSON
	case .Fee: return HARD_FEE_JSON
	}
	return ""
}

@(private)
diff_rng_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(private, require_results)
diff_replace_first :: proc(base, old, new: string) -> (string, bool) {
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

@(private, require_results)
diff_replace_any :: proc(base: string, olds, news: []string) -> (string, bool) {
	for old, i in olds {
		if out, ok := diff_replace_first(base, old, news[i]); ok {
			return out, true
		}
	}
	return "", false
}

@(private, require_results)
diff_mutate :: proc(
	base: string,
	target: Diff_Target,
	op: Diff_Op,
	rng: ^u64,
) -> (string, Diff_Op) {
	n := len(base)
	switch op {
	case .Truncate:
		cut := int(diff_rng_next(rng) % u64(n))
		return strings.clone(base[:cut]), op
	case .Flip:
		buf := make([]u8, n)
		copy(buf, transmute([]u8)base)
		idx := int(diff_rng_next(rng) % u64(n))
		bytes := [?]u8{'\\', '"', 0x01, 0xff, 0x80, ',', ':', '}', ']', 'x', '{', '['}
		buf[idx] = bytes[int(diff_rng_next(rng) % u64(len(bytes)))]
		return string(buf), op
	case .Insert:
		pos := int(diff_rng_next(rng) % u64(n + 1))
		tokens := [?]string{
			`null`, `true`, `false`, `0`, `-1`, `1e2`, `[]`, `{}`, `"x"`,
			`"0x"`, `"0x01"`, `"0x\q"`, `"\u0030"`, `,"zz":0`, `,"zz":null`,
			`,"gasUs\u0065d":"0x1"`, ` }`, `,`,
		}
		tok := tokens[int(diff_rng_next(rng) % u64(len(tokens)))]
		b := strings.builder_make()
		strings.write_string(&b, base[:pos])
		strings.write_string(&b, tok)
		strings.write_string(&b, base[pos:])
		return strings.to_string(b), op
	case .Delete:
		start := int(diff_rng_next(rng) % u64(n))
		span := 1 + int(diff_rng_next(rng) % 6)
		end := min(n, start + span)
		b := strings.builder_make()
		strings.write_string(&b, base[:start])
		strings.write_string(&b, base[end:])
		return strings.to_string(b), op
	case .Duplicate_Known:
		olds := [?]string{`"removed":false`, `"gasUsed":"0x5208"`, `"nonce":"0x2a"`, `"timestamp":"0x66f0c0a0"`, `"oldestBlock":"0x10"`}
		news := [?]string{
			`"removed":false,"removed":true`,
			`"gasUsed":"0x5208","gasUsed":"0x5209"`,
			`"nonce":"0x2a","nonce":"0x2b"`,
			`"timestamp":"0x66f0c0a0","timestamp":"0x66f0c0a1"`,
			`"oldestBlock":"0x10","oldestBlock":"0x11"`,
		}
		if out, ok := diff_replace_any(base, olds[:], news[:]); ok {
			return out, op
		}
		return strings.clone(base), op
	case .Escape_Key:
		olds := [?]string{`"address"`, `"gasUsed"`, `"blockHash"`, `"oldestBlock"`, `"value"`, `"removed"`}
		news := [?]string{`"addre\u0073s"`, `"gasUs\u0065d"`, `"blockHa\u0073h"`, `"oldestBloc\u006b"`, `"valu\u0065"`, `"remove\u0064"`}
		if out, ok := diff_replace_any(base, olds[:], news[:]); ok {
			return out, op
		}
		return strings.clone(base), op
	case .Wrong_Type:
		olds := [?]string{`"0x5208"`, `"0x2a"`, `"0x10"`, `0.25`, `false`, `"0x1"`, `"` + DIF_TO + `"`}
		news := [?]string{`{}`, `"bad"`, `true`, `"half"`, `"no"`, `[]`, `123`}
		if out, ok := diff_replace_any(base, olds[:], news[:]); ok {
			return out, op
		}
		return strings.clone(base), op
	case .Null:
		olds := [?]string{`"0x1234"`, `"0x5208"`, `"` + DIF_TOPIC + `"`, `[0.25,0.5]`, `["0x1","0x2","0x3"]`}
		news := [?]string{`null`, `null`, `null`, `null`, `null`}
		if out, ok := diff_replace_any(base, olds[:], news[:]); ok {
			return out, op
		}
		return strings.clone(base), op
	case .Deep:
		depth := 64 + int(diff_rng_next(rng) % 4)
		b := strings.builder_make()
		strings.write_byte(&b, '{')
		strings.write_string(&b, `"zz":`)
		for _ in 0 ..< depth {
			strings.write_byte(&b, '[')
		}
		strings.write_byte(&b, '0')
		for _ in 0 ..< depth {
			strings.write_byte(&b, ']')
		}
		strings.write_byte(&b, ',')
		strings.write_string(&b, base[1:])
		return strings.to_string(b), op
	case .Bad_Utf8:
		pos := int(diff_rng_next(rng) % u64(n + 1))
		seqs := [?]string{"\xff", "\xc0\x80", "\xed\xa0\x80", "\x01", "\xf4\x90\x80\x80"}
		seq := seqs[int(diff_rng_next(rng) % u64(len(seqs)))]
		b := strings.builder_make()
		strings.write_string(&b, base[:pos])
		strings.write_string(&b, seq)
		strings.write_string(&b, base[pos:])
		return strings.to_string(b), op
	case .Trailing:
		tails := [?]string{" x", " 0", " {}", " null", " ,", "\n\tx", " []"}
		return strings.concatenate([]string{base, tails[int(diff_rng_next(rng) % u64(len(tails)))]}), op
	case .Unknown_Dup:
		idx := strings.index_byte(base, '{')
		if idx < 0 {
			return strings.clone(base), op
		}
		b := strings.builder_make()
		strings.write_string(&b, base[:idx + 1])
		strings.write_string(&b, `"zz":0,"zz":1,`)
		strings.write_string(&b, base[idx + 1:])
		return strings.to_string(b), op
	case .Full_U64:
		olds := [?]string{`"gasUsed":"0x5208"`, `"blockNumber":"0x10"`, `"oldestBlock":"0x10"`, `"timestamp":"0x66f0c0a0"`}
		news := [?]string{`"gasUsed":18446744073709551615`, `"blockNumber":18446744073709551615`, `"oldestBlock":18446744073709551615`, `"timestamp":18446744073709551615`}
		if out, ok := diff_replace_any(base, olds[:], news[:]); ok {
			return out, op
		}
		return strings.clone(base), op
	case .Key_Order:
		return strings.clone(base), op
	case .Key_Chaos:
		out := diff_reordered(target)
		esc_olds := [?]string{`"address"`, `"gasUsed"`, `"blockHash"`, `"oldestBlock"`, `"value"`, `"removed"`}
		esc_news := [?]string{`"addre\u0073s"`, `"gasUs\u0065d"`, `"blockHa\u0073h"`, `"oldestBloc\u006b"`, `"valu\u0065"`, `"remove\u0064"`}
		if next, ok := diff_replace_any(out, esc_olds[:], esc_news[:]); ok {
			delete(out)
			out = next
		}
		brace := strings.index_byte(out, '{')
		if brace >= 0 {
			b := strings.builder_make()
			strings.write_string(&b, out[:brace + 1])
			strings.write_string(&b, `"zz":0,"zz":1,`)
			strings.write_string(&b, out[brace + 1:])
			delete(out)
			out = strings.to_string(b)
		}
		return out, op
	}
	return strings.clone(base), op
}
