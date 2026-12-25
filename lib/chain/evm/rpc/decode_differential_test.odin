package evm_rpc

import "core:fmt"
import "core:testing"
import types "onaz:chain/evm/types"

@(private, require_results)
diff_eq_bytes :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private, require_results)
diff_eq_log :: proc(a, b: Log) -> bool {
	if a.address != b.address || len(a.topics) != len(b.topics) {
		return false
	}
	if a.removed != b.removed {
		return false
	}
	for i in 0 ..< len(a.topics) {
		if a.topics[i] != b.topics[i] {
			return false
		}
	}
	if !diff_eq_bytes(a.data, b.data) {
		return false
	}
	ab, aok := a.block_number.?
	bb, bok := b.block_number.?
	if aok != bok || (aok && ab != bb) {
		return false
	}
	ah, ahok := a.block_hash.?
	bh, bhok := b.block_hash.?
	if ahok != bhok || (ahok && ah != bh) {
		return false
	}
	at, atok := a.transaction_hash.?
	bt, btok := b.transaction_hash.?
	if atok != btok || (atok && at != bt) {
		return false
	}
	ai, aiok := a.transaction_index.?
	bi, biok := b.transaction_index.?
	if aiok != biok || (aiok && ai != bi) {
		return false
	}
	al, alok := a.log_index.?
	bl, blok := b.log_index.?
	return alok == blok && (!alok || al == bl)
}

@(private, require_results)
diff_eq_logs :: proc(a, b: []Log) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if !diff_eq_log(a[i], b[i]) {
			return false
		}
	}
	return true
}

@(private, require_results)
diff_eq_receipt :: proc(a, b: Receipt) -> bool {
	if a.transaction_hash != b.transaction_hash ||
		a.transaction_index != b.transaction_index ||
		a.from != b.from ||
		a.cumulative_gas_used != b.cumulative_gas_used ||
		a.gas_used != b.gas_used || !diff_eq_logs(a.logs, b.logs) {
		return false
	}
	if (a.block_hash != b.block_hash) || (a.to != b.to) || (a.contract_address != b.contract_address) {
		return false
	}
	ah, aok := a.block_hash.?
	bh, bok := b.block_hash.?
	if aok != bok || (aok && ah != bh) {
		return false
	}
	an, anok := a.block_number.?
	bn, bnok := b.block_number.?
	if anok != bnok || (anok && an != bn) {
		return false
	}
	at, atok := a.to.?
	bt, btok := b.to.?
	if atok != btok || (atok && at != bt) {
		return false
	}
	ac, acok := a.contract_address.?
	bc, bcok := b.contract_address.?
	if acok != bcok || (acok && ac != bc) {
		return false
	}
	ae, aeok := a.effective_gas_price.?
	be, beok := b.effective_gas_price.?
	if aeok != beok || (aeok && !types.u256_eq(ae, be)) {
		return false
	}
	as, asok := a.status.?
	bs, bsok := b.status.?
	if asok != bsok || (asok && as != bs) {
		return false
	}
	aty, atyok := a.tx_type.?
	bty, btyok := b.tx_type.?
	return atyok == btyok && (!atyok || aty == bty)
}

@(private, require_results)
diff_eq_tx :: proc(a, b: Transaction_Info) -> bool {
	if a.hash != b.hash || a.from != b.from || a.nonce != b.nonce ||
		a.gas != b.gas || !types.u256_eq(a.value, b.value) ||
		!diff_eq_bytes(a.input, b.input) {
		return false
	}
	if a.to != b.to || a.gas_price != b.gas_price ||
		a.max_fee_per_gas != b.max_fee_per_gas ||
		a.max_priority_fee_per_gas != b.max_priority_fee_per_gas {
		return false
	}
	at, atok := a.to.?
	bt, btok := b.to.?
	if atok != btok || (atok && at != bt) {
		return false
	}
	ap, apok := a.gas_price.?
	bp, bpok := b.gas_price.?
	if apok != bpok || (apok && !types.u256_eq(ap, bp)) {
		return false
	}
	am, amok := a.max_fee_per_gas.?
	bm, bmok := b.max_fee_per_gas.?
	if amok != bmok || (amok && !types.u256_eq(am, bm)) {
		return false
	}
	amp, ampok := a.max_priority_fee_per_gas.?
	bmp, bmpok := b.max_priority_fee_per_gas.?
	if ampok != bmpok || (ampok && !types.u256_eq(amp, bmp)) {
		return false
	}
	an, anok := a.block_number.?
	bn, bnok := b.block_number.?
	if anok != bnok || (anok && an != bn) {
		return false
	}
	ah, ahok := a.block_hash.?
	bh, bhok := b.block_hash.?
	if ahok != bhok || (ahok && ah != bh) {
		return false
	}
	ai, aiok := a.transaction_index.?
	bi, biok := b.transaction_index.?
	if aiok != biok || (aiok && ai != bi) {
		return false
	}
	aty, atyok := a.tx_type.?
	bty, btyok := b.tx_type.?
	if atyok != btyok || (atyok && aty != bty) {
		return false
	}
	ac, acok := a.chain_id.?
	bc, bcok := b.chain_id.?
	return acok == bcok && (!acok || ac == bc)
}

@(private, require_results)
diff_eq_block :: proc(a, b: Block_Header) -> bool {
	if a.parent_hash != b.parent_hash || a.timestamp != b.timestamp ||
		a.gas_limit != b.gas_limit || a.gas_used != b.gas_used ||
		a.miner != b.miner {
		return false
	}
	if a.number != b.number || a.hash != b.hash ||
		a.base_fee_per_gas != b.base_fee_per_gas {
		return false
	}
	an, anok := a.number.?
	bn, bnok := b.number.?
	if anok != bnok || (anok && an != bn) {
		return false
	}
	ah, ahok := a.hash.?
	bh, bhok := b.hash.?
	if ahok != bhok || (ahok && ah != bh) {
		return false
	}
	ab, abok := a.base_fee_per_gas.?
	bb, bbok := b.base_fee_per_gas.?
	if abok != bbok || (abok && !types.u256_eq(ab, bb)) {
		return false
	}
	if len(a.transactions) != len(b.transactions) ||
		len(a.transaction_hashes) != len(b.transaction_hashes) {
		return false
	}
	for i in 0 ..< len(a.transactions) {
		if !diff_eq_tx(a.transactions[i], b.transactions[i]) {
			return false
		}
	}
	for i in 0 ..< len(a.transaction_hashes) {
		if a.transaction_hashes[i] != b.transaction_hashes[i] {
			return false
		}
	}
	return true
}

@(private, require_results)
diff_eq_fee :: proc(a, b: Fee_History) -> bool {
	if a.oldest_block != b.oldest_block ||
		len(a.base_fee_per_gas) != len(b.base_fee_per_gas) ||
		len(a.gas_used_ratio) != len(b.gas_used_ratio) ||
		len(a.reward) != len(b.reward) {
		return false
	}
	for i in 0 ..< len(a.base_fee_per_gas) {
		if !types.u256_eq(a.base_fee_per_gas[i], b.base_fee_per_gas[i]) {
			return false
		}
	}
	for i in 0 ..< len(a.gas_used_ratio) {
		if a.gas_used_ratio[i] != b.gas_used_ratio[i] {
			return false
		}
	}
	for i in 0 ..< len(a.reward) {
		if len(a.reward[i]) != len(b.reward[i]) {
			return false
		}
		for j in 0 ..< len(a.reward[i]) {
			if !types.u256_eq(a.reward[i][j], b.reward[i][j]) {
				return false
			}
		}
	}
	return true
}

@(private)
diff_err_kind :: proc(err: Error) -> Decode_Error {
	if err == nil {
		return .None
	}
	if de, ok := err.(Decode_Error); ok {
		return de
	}
	return .Invalid_Json
}

@(private, require_results)
diff_allowed_mismatch :: proc(op: Diff_Op, old_err, new_err: Error) -> bool {
	ok := diff_err_kind(old_err)
	nk := diff_err_kind(new_err)
	if op == .Full_U64 && ok == .Invalid_Quantity &&
		(nk == .None || nk == .Overflow) {
		return true
	}
	if op == .Unknown_Dup && ok == .Invalid_Json && nk == .None {
		return true
	}
	if op == .Key_Chaos && ok == .Invalid_Json && nk == .None {
		return true
	}
	return false
}

@(private)
diff_record_non_success :: proc(
	t: ^testing.T,
	target: Diff_Target,
	raw: string,
	op: Diff_Op,
	old_err, new_err: Error,
	allowed: ^int,
	unexpected: ^int,
) {
	ok := diff_err_kind(old_err) == diff_err_kind(new_err)
	if !ok && diff_allowed_mismatch(op, old_err, new_err) {
		allowed^ += 1
		ok = true
	}
	if !ok {
		unexpected^ += 1
		if unexpected^ <= 20 {
			fmt.eprintfln(
				"DIFF %v old=%v new=%v op=%v raw=%q",
				target, old_err, new_err, op, raw,
			)
		}
	}
	testing.expect(t, ok)
}

@(private)
diff_value_mismatch :: proc(
	t: ^testing.T,
	target: Diff_Target,
	raw: string,
	op: Diff_Op,
	unexpected: ^int,
) {
	unexpected^ += 1
	if unexpected^ <= 20 {
		fmt.eprintfln("DIFF %v value op=%v raw=%q", target, op, raw)
	}
	testing.expect(t, false)
}

@(private)
diff_check_logs :: proc(
	t: ^testing.T,
	raw: string,
	op: Diff_Op,
	allowed: ^int,
	unexpected: ^int,
) {
	old_logs, old_err := dom_decode_result_logs(raw, context.allocator)
	new_logs, new_err := decode_result_logs(raw, context.allocator)
	defer {
		if old_err == nil { logs_destroy(&old_logs, context.allocator) }
		if new_err == nil { logs_destroy(&new_logs, context.allocator) }
	}
	if old_err != nil || new_err != nil {
		diff_record_non_success(t, .Logs, raw, op, old_err, new_err, allowed, unexpected)
		return
	}
	if !diff_eq_logs(old_logs, new_logs) {
		diff_value_mismatch(t, .Logs, raw, op, unexpected)
	}
}

@(private)
diff_check_receipt :: proc(
	t: ^testing.T,
	raw: string,
	op: Diff_Op,
	allowed: ^int,
	unexpected: ^int,
) {
	old_r, old_err := dom_decode_result_receipt(raw, context.allocator)
	new_r, new_err := decode_result_receipt(raw, context.allocator)
	defer {
		if old_err == nil {
			if rv, ok := old_r.?; ok { receipt_destroy(&rv, context.allocator) }
		}
		if new_err == nil {
			if rv, ok := new_r.?; ok { receipt_destroy(&rv, context.allocator) }
		}
	}
	if old_err != nil || new_err != nil {
		diff_record_non_success(t, .Receipt, raw, op, old_err, new_err, allowed, unexpected)
		return
	}
	orv, ook := old_r.?
	nrv, nok := new_r.?
	if ook != nok || (ook && !diff_eq_receipt(orv, nrv)) {
		diff_value_mismatch(t, .Receipt, raw, op, unexpected)
	}
}

@(private)
diff_check_block :: proc(
	t: ^testing.T,
	raw: string,
	op: Diff_Op,
	allowed: ^int,
	unexpected: ^int,
) {
	old_b, old_err := dom_decode_result_block(raw, context.allocator)
	new_b, new_err := decode_result_block(raw, context.allocator)
	defer {
		if old_err == nil {
			if bv, ok := old_b.?; ok { block_header_destroy(&bv, context.allocator) }
		}
		if new_err == nil {
			if bv, ok := new_b.?; ok { block_header_destroy(&bv, context.allocator) }
		}
	}
	if old_err != nil || new_err != nil {
		diff_record_non_success(t, .Block, raw, op, old_err, new_err, allowed, unexpected)
		return
	}
	ob, ook := old_b.?
	nb, nok := new_b.?
	if ook != nok || (ook && !diff_eq_block(ob, nb)) {
		diff_value_mismatch(t, .Block, raw, op, unexpected)
	}
}

@(private)
diff_check_tx :: proc(
	t: ^testing.T,
	raw: string,
	op: Diff_Op,
	allowed: ^int,
	unexpected: ^int,
) {
	old_tx, old_err := dom_decode_result_transaction(raw, context.allocator)
	new_tx, new_err := decode_result_transaction(raw, context.allocator)
	defer {
		if old_err == nil {
			if tv, ok := old_tx.?; ok { transaction_info_destroy(&tv, context.allocator) }
		}
		if new_err == nil {
			if tv, ok := new_tx.?; ok { transaction_info_destroy(&tv, context.allocator) }
		}
	}
	if old_err != nil || new_err != nil {
		diff_record_non_success(t, .Tx, raw, op, old_err, new_err, allowed, unexpected)
		return
	}
	ot, ook := old_tx.?
	nt, nok := new_tx.?
	if ook != nok || (ook && !diff_eq_tx(ot, nt)) {
		diff_value_mismatch(t, .Tx, raw, op, unexpected)
	}
}

@(private)
diff_check_fee :: proc(
	t: ^testing.T,
	raw: string,
	op: Diff_Op,
	allowed: ^int,
	unexpected: ^int,
) {
	old_f, old_err := dom_decode_result_fee_history(raw, 2, 1, context.allocator)
	new_f, new_err := decode_result_fee_history(raw, 2, 1, context.allocator)
	defer {
		if old_err == nil { fee_history_destroy(&old_f, context.allocator) }
		if new_err == nil { fee_history_destroy(&new_f, context.allocator) }
	}
	if old_err != nil || new_err != nil {
		diff_record_non_success(t, .Fee, raw, op, old_err, new_err, allowed, unexpected)
		return
	}
	if !diff_eq_fee(old_f, new_f) {
		diff_value_mismatch(t, .Fee, raw, op, unexpected)
	}
}

@(private)
diff_check :: proc(
	t: ^testing.T,
	target: Diff_Target,
	raw: string,
	op: Diff_Op,
	allowed: ^int,
	unexpected: ^int,
) {
	switch target {
	case .Logs: diff_check_logs(t, raw, op, allowed, unexpected)
	case .Receipt: diff_check_receipt(t, raw, op, allowed, unexpected)
	case .Block: diff_check_block(t, raw, op, allowed, unexpected)
	case .Tx: diff_check_tx(t, raw, op, allowed, unexpected)
	case .Fee: diff_check_fee(t, raw, op, allowed, unexpected)
	}
}

@(test)
test_decode_differential_mutations :: proc(t: ^testing.T) {
	targets := [5]Diff_Target{.Logs, .Receipt, .Block, .Tx, .Fee}
	ops := [15]Diff_Op{
		.Truncate, .Flip, .Insert, .Delete, .Duplicate_Known, .Escape_Key,
		.Wrong_Type, .Null, .Deep, .Bad_Utf8, .Trailing, .Unknown_Dup,
		.Full_U64, .Key_Order, .Key_Chaos,
	}
	rng := u64(0x9e3779b97f4a7c15)
	allowed := 0
	unexpected := 0
	count := 0
	for i in 0 ..< 20_000 {
		target := targets[i % 5]
		op := ops[(i / 5) % len(ops)]
		reordered := op == .Key_Order || (i % 2 == 1)
		base := diff_fixture(target, reordered)
		mutated, used_op := diff_mutate(base, target, op, &rng)
		if reordered {
			delete(base)
		}
		diff_check(t, target, mutated, used_op, &allowed, &unexpected)
		delete(mutated)
		count += 1
	}
	testing.expect_value(t, count, 20_000)
	testing.expect(t, unexpected == 0)
	fmt.printfln("differential mutations=%d allowed_differences=%d unexpected=%d", count, allowed, unexpected)
}
