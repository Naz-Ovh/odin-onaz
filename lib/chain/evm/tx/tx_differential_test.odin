package tx

import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

// Differential tests against the frozen pre-T27 encoder and decoder
// (old_tx_*_test.odin): 100,000 generated and mutated transactions plus
// allocation-failure sweeps.

@(private)
Diff_Scratch :: struct {
	access_items: [3]Access_List_Item,
	keys:         [3][3]types.Hash,
	auths:        [3]Signed_Authorization,
	input:        [800]u8,
}

@(private)
diff_next :: proc(s: ^u64) -> u64 {
	x := s^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	s^ = x
	return x
}

@(private)
diff_u256 :: proc(s: ^u64, kind: int) -> types.U256 {
	u: types.U256
	switch kind % 5 {
	case 0:
		return {}
	case 1:
		u.limbs[0] = diff_next(s) & 0xff
	case 2:
		u.limbs[0] = diff_next(s) & 0xffff_ffff_ffff_ffff
	case 3:
		n := int(diff_next(s) % 4) + 1
		for i in 0 ..< n {
			u.limbs[i] = diff_next(s)
		}
	case 4:
		for i in 0 ..< 4 {
			u.limbs[i] = diff_next(s)
		}
	}
	return u
}

@(private)
diff_addr :: proc(s: ^u64) -> types.Address {
	a: types.Address
	for i in 0 ..< 20 {
		a[i] = u8(diff_next(s))
	}
	return a
}

@(private)
diff_hash :: proc(s: ^u64) -> types.Hash {
	h: types.Hash
	for i in 0 ..< 4 {
		v := diff_next(s)
		for j in 0 ..< 8 {
			h[i * 8 + j] = u8(v >> uint(j * 8))
		}
	}
	return h
}

@(private)
diff_signature :: proc(s: ^u64) -> types.Signature {
	sig := types.Signature{
		r        = diff_u256(s, 3),
		s        = diff_u256(s, 3),
		y_parity = u8(diff_next(s) % 4),
	}
	// Keep valid signatures common while still exercising invalid parity.
	if sig.y_parity > 1 && diff_next(s) & 1 == 0 {
		sig.y_parity = 0
	}
	return sig
}

@(private)
diff_make_tx :: proc(s: ^u64, sc: ^Diff_Scratch) -> Signed_Tx {
	input_len := int(diff_next(s) % 90)
	switch diff_next(s) % 17 {
	case 0:
		input_len = 55
	case 1:
		input_len = 56
	case 2:
		input_len = 255
	case 3:
		input_len = 256
	case 4:
		input_len = 700
	}
	for i in 0 ..< input_len {
		sc.input[i] = u8(diff_next(s))
	}
	input := sc.input[:input_len]
	to: Maybe(types.Address) = diff_addr(s)
	if diff_next(s) & 3 == 0 {
		to = nil
	}
	n_al := int(diff_next(s) % 4)
	access := sc.access_items[:n_al]
	for i in 0 ..< n_al {
		sc.access_items[i].address = diff_addr(s)
		nk := int(diff_next(s) % 4)
		for j in 0 ..< nk {
			sc.keys[i][j] = diff_hash(s)
		}
		sc.access_items[i].storage_keys = sc.keys[i][:nk]
	}
	n_au := int(diff_next(s) % 3)
	auth := sc.auths[:n_au]
	for i in 0 ..< n_au {
		sig := diff_signature(s)
		if sig.y_parity > 1 && diff_next(s) & 1 == 0 {
			sig.y_parity = 1
		}
		sc.auths[i] = Signed_Authorization{
			auth = Authorization{
				chain_id = diff_u256(s, 1),
				address  = diff_addr(s),
				nonce    = diff_next(s),
			},
			signature = sig,
		}
	}
	sig := diff_signature(s)
	chain := diff_next(s)
	if diff_next(s) & 31 == 0 {
		chain = max(u64)
	}
	tx: Tx
	switch diff_next(s) % 4 {
	case 0:
		cid: Maybe(u64) = chain
		if diff_next(s) & 7 == 0 {
			cid = nil
		}
		tx = Legacy_Tx{
			chain_id  = cid,
			nonce     = diff_next(s),
			gas_price = diff_u256(s, int(diff_next(s) % 5)),
			gas_limit = diff_next(s),
			to        = to,
			value     = diff_u256(s, int(diff_next(s) % 5)),
			input     = input,
		}
	case 1:
		tx = Eip2930_Tx{
			chain_id    = chain,
			nonce       = diff_next(s),
			gas_price   = diff_u256(s, int(diff_next(s) % 5)),
			gas_limit   = diff_next(s),
			to          = to,
			value       = diff_u256(s, int(diff_next(s) % 5)),
			input       = input,
			access_list = access,
		}
	case 2:
		tx = Eip1559_Tx{
			chain_id                 = chain,
			nonce                    = diff_next(s),
			max_priority_fee_per_gas = diff_u256(s, int(diff_next(s) % 5)),
			max_fee_per_gas          = diff_u256(s, int(diff_next(s) % 5)),
			gas_limit                = diff_next(s),
			to                       = to,
			value                    = diff_u256(s, int(diff_next(s) % 5)),
			input                    = input,
			access_list              = access,
		}
	case 3:
		tx = Eip7702_Tx{
			chain_id                 = chain,
			nonce                    = diff_next(s),
			max_priority_fee_per_gas = diff_u256(s, int(diff_next(s) % 5)),
			max_fee_per_gas          = diff_u256(s, int(diff_next(s) % 5)),
			gas_limit                = diff_next(s),
			to                       = diff_addr(s),
			value                    = diff_u256(s, int(diff_next(s) % 5)),
			input                    = input,
			access_list              = access,
			authorization_list       = auth,
		}
	}
	return Signed_Tx{tx = tx, signature = sig}
}

@(private)
diff_bytes_eq :: proc(a, b: []u8) -> bool {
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

@(private)
diff_signature_eq :: proc(a, b: types.Signature) -> bool {
	return a == b
}

@(private)
diff_keys_eq :: proc(a, b: []types.Hash) -> bool {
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

@(private)
diff_access_eq :: proc(a, b: []Access_List_Item) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i].address != b[i].address || !diff_keys_eq(a[i].storage_keys, b[i].storage_keys) {
			return false
		}
	}
	return true
}

@(private)
diff_auth_eq :: proc(a, b: []Signed_Authorization) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i].auth != b[i].auth || !diff_signature_eq(a[i].signature, b[i].signature) {
			return false
		}
	}
	return true
}

@(private)
diff_stx_eq :: proc(a, b: Signed_Tx) -> bool {
	if !diff_signature_eq(a.signature, b.signature) {
		return false
	}
	#partial switch av in a.tx {
	case Legacy_Tx:
		bv, ok := b.tx.(Legacy_Tx)
		return ok && av.chain_id == bv.chain_id && av.nonce == bv.nonce &&
			av.gas_price == bv.gas_price && av.gas_limit == bv.gas_limit &&
			av.to == bv.to && av.value == bv.value && diff_bytes_eq(av.input, bv.input)
	case Eip2930_Tx:
		bv, ok := b.tx.(Eip2930_Tx)
		return ok && av.chain_id == bv.chain_id && av.nonce == bv.nonce &&
			av.gas_price == bv.gas_price && av.gas_limit == bv.gas_limit &&
			av.to == bv.to && av.value == bv.value && diff_bytes_eq(av.input, bv.input) &&
			diff_access_eq(av.access_list, bv.access_list)
	case Eip1559_Tx:
		bv, ok := b.tx.(Eip1559_Tx)
		return ok && av.chain_id == bv.chain_id && av.nonce == bv.nonce &&
			av.max_priority_fee_per_gas == bv.max_priority_fee_per_gas &&
			av.max_fee_per_gas == bv.max_fee_per_gas && av.gas_limit == bv.gas_limit &&
			av.to == bv.to && av.value == bv.value && diff_bytes_eq(av.input, bv.input) &&
			diff_access_eq(av.access_list, bv.access_list)
	case Eip7702_Tx:
		bv, ok := b.tx.(Eip7702_Tx)
		return ok && av.chain_id == bv.chain_id && av.nonce == bv.nonce &&
			av.max_priority_fee_per_gas == bv.max_priority_fee_per_gas &&
			av.max_fee_per_gas == bv.max_fee_per_gas && av.gas_limit == bv.gas_limit &&
			av.to == bv.to && av.value == bv.value && diff_bytes_eq(av.input, bv.input) &&
			diff_access_eq(av.access_list, bv.access_list) &&
			diff_auth_eq(av.authorization_list, bv.authorization_list)
	}
	return false
}

@(private)
diff_check_decode :: proc(t: ^testing.T, raw: []u8, tag: string) {
	old_dec, old_err := old_signed_tx_decode(raw, context.allocator)
	new_dec, new_err := signed_tx_decode(raw, context.allocator)
	if old_err != new_err {
		testing.expectf(t, false, "%s decode error mismatch old=%v new=%v", tag, old_err, new_err)
	}
	if old_err == .None {
		if !diff_stx_eq(old_dec, new_dec) {
			testing.expectf(t, false, "%s decoded value mismatch", tag)
		}
		signed_tx_destroy(&old_dec, context.allocator)
		signed_tx_destroy(&new_dec, context.allocator)
	}
}

@(test)
test_tx_differential_100k :: proc(t: ^testing.T) {
	sc: Diff_Scratch
	state: u64 = 0x9E37_79B9_7F4A_7C15
	mut_buf: [4096]u8
	short_buf: [4096]u8
	for iter in 0 ..< 100_000 {
		stx := diff_make_tx(&state, &sc)

		// Signed encode (allocating and caller buffer) against the old code.
		old_raw, old_err := old_signed_tx_encode(stx, context.allocator)
		new_raw, new_err := signed_tx_encode(stx, context.allocator)
		if old_err != new_err || (old_err == .None && !diff_bytes_eq(old_raw, new_raw)) {
			testing.expectf(t, false, "signed encode mismatch at %d: old=%v new=%v", iter, old_err, new_err)
		}
		if old_err == .None {
			old_written, old_berr := old_signed_tx_encode_buf(stx, short_buf[:len(old_raw)])
			new_written, new_berr := signed_tx_encode_buf(stx, short_buf[:len(new_raw)])
			if old_berr != new_berr || (old_berr == .None && !diff_bytes_eq(old_written, new_written)) {
				testing.expectf(t, false, "signed encode_buf mismatch at %d", iter)
			}
			if iter % 11 == 0 {
				old_h, old_herr := old_signed_tx_hash(stx, context.allocator)
				new_h, new_herr := signed_tx_hash(stx, context.allocator)
				if old_herr != new_herr || old_h != new_h {
					testing.expectf(t, false, "signed hash mismatch at %d", iter)
				}
			}
		}
		if old_err == .None {
			diff_check_decode(t, old_raw, "generated")
			// Mutated raw inputs exercise every strictness branch.
			n := len(old_raw)
			if n > 0 && n < len(mut_buf) {
				copy(mut_buf[:n], old_raw)
				mut_kind := diff_next(&state) % 5
				switch mut_kind {
				case 0:
					pos := int(diff_next(&state) % u64(n))
					mut_buf[pos] ~= u8(1 << (diff_next(&state) % 8))
				case 1:
					n = int(diff_next(&state) % u64(n + 1))
				case 2:
					mut_buf[n] = u8(diff_next(&state))
					n += 1
				case 3:
					pos := int(diff_next(&state) % u64(n))
					mut_buf[pos] = u8(diff_next(&state))
				case 4:
					if n > 1 {
						pos := int(diff_next(&state) % u64(n - 1))
						for k in pos ..< n - 1 {
							mut_buf[k] = mut_buf[k + 1]
						}
						n -= 1
					}
				}
				diff_check_decode(t, mut_buf[:n], "mutated")
			}
			delete(old_raw, context.allocator)
			delete(new_raw, context.allocator)
		}

		// Unsigned encode, signing hash and buffer form.
		old_u, old_uerr := old_tx_encode_unsigned(stx.tx, context.allocator)
		new_u, new_uerr := tx_encode_unsigned(stx.tx, context.allocator)
		if old_uerr != new_uerr || (old_uerr == .None && !diff_bytes_eq(old_u, new_u)) {
			testing.expectf(t, false, "unsigned encode mismatch at %d: old=%v new=%v", iter, old_uerr, new_uerr)
		}
		if old_uerr == .None {
			old_ub, old_uberr := old_tx_encode_unsigned_buf(stx.tx, short_buf[:len(old_u)])
			new_ub, new_uberr := tx_encode_unsigned_buf(stx.tx, short_buf[:len(new_u)])
			if old_uberr != new_uberr || (old_uberr == .None && !diff_bytes_eq(old_ub, new_ub)) {
				testing.expectf(t, false, "unsigned encode_buf mismatch at %d", iter)
			}
			if iter % 11 == 0 {
				old_sh, old_sherr := old_tx_signing_hash(stx.tx, context.allocator)
				new_sh, new_sherr := tx_signing_hash(stx.tx, context.allocator)
				if old_sherr != new_sherr || old_sh != new_sh {
					testing.expectf(t, false, "signing hash mismatch at %d", iter)
				}
			}
			delete(old_u, context.allocator)
			delete(new_u, context.allocator)
		}
	}
}

@(private)
Diff_Fail_State :: struct {
	track:   ^mem.Tracking_Allocator,
	fail_at: int,
	used:    int,
}

@(private)
diff_fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	st := cast(^Diff_Fail_State)data
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		if st.used >= st.fail_at {
			return nil, .Out_Of_Memory
		}
		st.used += 1
	}
	return mem.tracking_allocator_proc(st.track, mode, size, alignment, old_memory, old_size, loc)
}

@(private)
diff_oom_decode_sweep :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, raw: []u8) {
	saw_oom, saw_ok := false, false
	for fail_at in 0 ..< 256 {
		mem.tracking_allocator_reset(track)
		st := Diff_Fail_State{track = track, fail_at = fail_at}
		fa := mem.Allocator{procedure = diff_fail_alloc_proc, data = &st}
		dec, err := signed_tx_decode(raw, fa)
		if err == .None {
			saw_ok = true
			signed_tx_destroy(&dec, fa)
		} else if err == .Alloc_Failed {
			saw_oom = true
		} else {
			testing.expectf(t, false, "decode OOM gave unexpected error %v at %d", err, fail_at)
		}
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.bad_free_array), 0)
		if saw_ok {
			break
		}
	}
	testing.expect(t, saw_oom)
	testing.expect(t, saw_ok)
}

@(test)
test_tx_differential_alloc_failure_sweep :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	sc: Diff_Scratch
	state: u64 = 0xD1B5_4A32_D192_ED03
	for i in 0 ..< len(sc.input[:32]) {
		sc.input[i] = u8(diff_next(&state))
	}
	for i in 0 ..< 2 {
		sc.access_items[i] = Access_List_Item{address = diff_addr(&state), storage_keys = sc.keys[i][:2 - i]}
		sc.auths[i] = Signed_Authorization{
			auth = Authorization{chain_id = types.u256_from_u64(1), address = diff_addr(&state), nonce = u64(i)},
			signature = types.Signature{r = types.u256_from_u64(u64(i + 1)), s = types.u256_from_u64(u64(i + 2)), y_parity = 0},
		}
	}
	for i in 0 ..< 2 {
		sc.keys[i][0] = diff_hash(&state)
		sc.keys[i][1] = diff_hash(&state)
	}
	addr := diff_addr(&state)
	access := sc.access_items[:2]
	auth := sc.auths[:2]
	sig := types.Signature{r = types.u256_from_u64(1), s = types.u256_from_u64(2), y_parity = 1}
	for kind in 0 ..< 4 {
		tx: Tx
		switch kind {
		case 0:
			tx = Legacy_Tx{chain_id = 1, nonce = 7, gas_price = types.u256_from_u64(5), gas_limit = 21000, to = addr, value = types.u256_from_u64(11), input = sc.input[:32]}
		case 1:
			tx = Eip2930_Tx{chain_id = 1, nonce = 7, gas_price = types.u256_from_u64(5), gas_limit = 21000, to = addr, value = types.u256_from_u64(11), input = sc.input[:32], access_list = access}
		case 2:
			tx = Eip1559_Tx{chain_id = 1, nonce = 7, max_priority_fee_per_gas = types.u256_from_u64(5), max_fee_per_gas = types.u256_from_u64(9), gas_limit = 21000, to = addr, value = types.u256_from_u64(11), input = sc.input[:32], access_list = access}
		case 3:
			tx = Eip7702_Tx{chain_id = 1, nonce = 7, max_priority_fee_per_gas = types.u256_from_u64(5), max_fee_per_gas = types.u256_from_u64(9), gas_limit = 60000, to = addr, value = types.u256_from_u64(11), input = sc.input[:32], access_list = access, authorization_list = auth}
		}
		stx := Signed_Tx{tx = tx, signature = sig}
		raw, rerr := signed_tx_encode(stx, context.allocator)
		testing.expect_value(t, rerr, Error.None)
		if rerr != .None {
			continue
		}
		diff_oom_decode_sweep(t, &track, raw)
		uraw, uerr := tx_encode_unsigned(tx, context.allocator)
		testing.expect_value(t, uerr, Error.None)
		for fail_at in 0 ..< 2 {
			mem.tracking_allocator_reset(&track)
			st := Diff_Fail_State{track = &track, fail_at = fail_at}
			fa := mem.Allocator{procedure = diff_fail_alloc_proc, data = &st}
			out, oerr := signed_tx_encode(stx, fa)
			if fail_at == 0 {
				testing.expect_value(t, oerr, Error.Alloc_Failed)
				testing.expect(t, out == nil)
			} else {
				testing.expect_value(t, oerr, Error.None)
				if oerr == .None {
					testing.expect(t, diff_bytes_eq(out, raw))
					delete(out, fa)
				}
			}
			testing.expect_value(t, track.current_memory_allocated, i64(0))
			testing.expect_value(t, len(track.bad_free_array), 0)
			mem.tracking_allocator_reset(&track)
			st2 := Diff_Fail_State{track = &track, fail_at = fail_at}
			fa2 := mem.Allocator{procedure = diff_fail_alloc_proc, data = &st2}
			uout, uoerr := tx_encode_unsigned(tx, fa2)
			if fail_at == 0 {
				testing.expect_value(t, uoerr, Error.Alloc_Failed)
				testing.expect(t, uout == nil)
			} else {
				testing.expect_value(t, uoerr, Error.None)
				if uoerr == .None {
					testing.expect(t, diff_bytes_eq(uout, uraw))
					delete(uout, fa2)
				}
			}
			testing.expect_value(t, track.current_memory_allocated, i64(0))
			testing.expect_value(t, len(track.bad_free_array), 0)
		}
		delete(raw, context.allocator)
		delete(uraw, context.allocator)
	}
}
