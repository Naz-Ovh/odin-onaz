package eip5792

import "base:runtime"
import "core:strings"
import types "onaz:chain/evm/types"
// Deterministic binary recovery snapshot for Wallet_Calls_Handler.

@(private)
Rec_Writer :: struct { out: [dynamic]u8, err: Error }
@(private)
Rec_Reader :: struct { src: []u8, pos: int, err: Error }
@(private)
rec_put :: proc(w: ^Rec_Writer, data: []u8) {
	if w.err != .None || len(data) == 0 { return }
	_, err := append(&w.out, ..data)
	if err != nil { w.err = .Alloc_Failed }
}
@(private)
rec_put_u8 :: proc(w: ^Rec_Writer, v: u8) {
	b := [1]u8{v}
	rec_put(w, b[:])
}
@(private)
rec_put_u32 :: proc(w: ^Rec_Writer, v: u32) {
	b := [4]u8{u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)}
	rec_put(w, b[:])
}
@(private)
rec_put_u64 :: proc(w: ^Rec_Writer, v: u64) {
	b: [8]u8
	for i in 0 ..< 8 { b[i] = u8(v >> u64(8 * i)) }
	rec_put(w, b[:])
}
@(private)
rec_put_count :: proc(w: ^Rec_Writer, n: int) {
	if n < 0 || u64(n) > u64(max(u32)) { w.err = .Invalid_Size; return }
	rec_put_u32(w, u32(n))
}
@(private)
rec_put_slice :: proc(w: ^Rec_Writer, data: []u8) {
	if u64(len(data)) > u64(max(u32)) { w.err = .Invalid_Size; return }
	rec_put_u32(w, u32(len(data)))
	rec_put(w, data)
}
@(private)
rec_put_str :: proc(w: ^Rec_Writer, s: string) {
	rec_put_slice(w, transmute([]u8)s)
}
@(private)
rec_fail :: proc(r: ^Rec_Reader, err: Error) -> []u8 {
	if r.err == .None { r.err = err }
	return nil
}
@(private)
rec_get :: proc(r: ^Rec_Reader, n: int) -> []u8 {
	if r.err != .None { return nil }
	if n < 0 || r.pos < 0 || r.pos > len(r.src) || n > len(r.src) - r.pos {
		return rec_fail(r, .Invalid_Request)
	}
	out := r.src[r.pos:r.pos + n]
	r.pos += n
	return out
}
@(private)
rec_get_u8 :: proc(r: ^Rec_Reader) -> u8 {
	b := rec_get(r, 1)
	if b == nil { return 0 }
	return b[0]
}
@(private)
rec_get_u32 :: proc(r: ^Rec_Reader) -> u32 {
	b := rec_get(r, 4)
	if b == nil { return 0 }
	return u32(b[0]) | u32(b[1]) << 8 | u32(b[2]) << 16 | u32(b[3]) << 24
}
@(private)
rec_get_u64 :: proc(r: ^Rec_Reader) -> u64 {
	b := rec_get(r, 8)
	if b == nil { return 0 }
	v := u64(0)
	for i in 0 ..< 8 { v |= u64(b[i]) << u64(8 * i) }
	return v
}
@(private, require_results)
rec_remaining :: proc(r: ^Rec_Reader) -> int {
	if r.pos < 0 || r.pos > len(r.src) { return 0 }
	return len(r.src) - r.pos
}
// rec_has_room rejects a count before allocation unless the remaining snapshot
// bytes can hold count elements of at least min_size bytes each.
@(private, require_results)
rec_has_room :: proc(r: ^Rec_Reader, count: int, min_size: int) -> bool {
	if r.err != .None { return false }
	if count < 0 || min_size <= 0 || count > rec_remaining(r) / min_size {
		rec_fail(r, .Invalid_Request)
		return false
	}
	return true
}
@(private)
rec_get_str :: proc(r: ^Rec_Reader, allocator: runtime.Allocator) -> string {
	if r.err != .None { return "" }
	n32 := rec_get_u32(r)
	if r.err != .None { return "" }
	if u64(n32) > u64(max(int)) { rec_fail(r, .Invalid_Request); return "" }
	if !rec_has_room(r, int(n32), 1) { return "" }
	b := rec_get(r, int(n32))
	if r.err != .None || len(b) == 0 { return "" }
	out, cerr := strings.clone(string(b), allocator)
	if cerr != nil { rec_fail(r, .Alloc_Failed); return "" }
	return out
}
@(private)
rec_put_receipts :: proc(w: ^Rec_Writer, receipts: []Call_Receipt) {
	rec_put_count(w, len(receipts))
	for i in 0 ..< len(receipts) {
		rct := &receipts[i]
		rec_put_u64(w, rct.status)
		rec_put(w, rct.block_hash[:]); rec_put_u64(w, rct.block_number)
		rec_put_u64(w, rct.gas_used); rec_put(w, rct.transaction_hash[:])
		rec_put_count(w, len(rct.logs))
		for j in 0 ..< len(rct.logs) {
			log := &rct.logs[j]
			rec_put(w, log.address[:]); rec_put_count(w, len(log.topics))
			for k in 0 ..< len(log.topics) { rec_put(w, log.topics[k][:]) }
			rec_put_slice(w, log.data)
		}
	}
}
@(private)
rec_get_hash :: proc(r: ^Rec_Reader, dst: []u8) {
	b := rec_get(r, len(dst))
	if b != nil { copy(dst, b) }
}
@(private)
rec_get_log :: proc(r: ^Rec_Reader, log: ^Call_Log, allocator: runtime.Allocator) {
	rec_get_hash(r, log.address[:])
	topic32 := rec_get_u32(r)
	if r.err != .None || u64(topic32) > CALLS_STATUS_MAX_TOPICS {
		if r.err == .None { rec_fail(r, .Invalid_Size) }
		return
	}
	topic_count := int(topic32)
	if !rec_has_room(r, topic_count, 32) { return }
	if topic_count > 0 {
		topics, aerr := make([]types.Hash, topic_count, allocator)
		if aerr != nil { rec_fail(r, .Alloc_Failed); return }
		log.topics = topics
		for i in 0 ..< topic_count { rec_get_hash(r, log.topics[i][:]) }
		if r.err != .None { return }
	}
	data32 := rec_get_u32(r)
	if r.err != .None || u64(data32) > u64(max(int)) {
		if r.err == .None { rec_fail(r, .Invalid_Request) }
		return
	}
	if !rec_has_room(r, int(data32), 1) { return }
	if data32 > 0 {
		data, aerr := make([]u8, int(data32), allocator)
		if aerr != nil { rec_fail(r, .Alloc_Failed); return }
		log.data = data
		raw := rec_get(r, int(data32))
		if raw != nil { copy(log.data, raw) }
	}
}
@(private)
rec_get_receipts :: proc(r: ^Rec_Reader, allocator: runtime.Allocator) -> []Call_Receipt {
	count32 := rec_get_u32(r)
	if r.err != .None || u64(count32) > CALLS_STATUS_MAX_RECEIPTS {
		if r.err == .None { rec_fail(r, .Invalid_Size) }
		return nil
	}
	count := int(count32)
	if count == 0 { return nil }
	if !rec_has_room(r, count, 92) { return nil }
	out, aerr := make([]Call_Receipt, count, allocator)
	if aerr != nil { rec_fail(r, .Alloc_Failed); return nil }
	keep := false
	defer if !keep { calls_status_clear_receipts(out, allocator); delete(out, allocator) }
	for i in 0 ..< count {
		rct := &out[i]
		rct.status = rec_get_u64(r)
		if r.err == .None && rct.status > 1 { rec_fail(r, .Invalid_Request) }
		rec_get_hash(r, rct.block_hash[:])
		rct.block_number = rec_get_u64(r); rct.gas_used = rec_get_u64(r)
		rec_get_hash(r, rct.transaction_hash[:])
		logs32 := rec_get_u32(r)
		if r.err != .None || u64(logs32) > CALLS_STATUS_MAX_LOGS {
			if r.err == .None { rec_fail(r, .Invalid_Size) }
			return nil
		}
		if logs32 > 0 {
			if !rec_has_room(r, int(logs32), 28) { return nil }
			logs, lerr := make([]Call_Log, int(logs32), allocator)
			if lerr != nil { rec_fail(r, .Alloc_Failed); return nil }
			rct.logs = logs
			for j in 0 ..< int(logs32) {
				rec_get_log(r, &rct.logs[j], allocator)
				if r.err != .None { return nil }
			}
		}
		if r.err != .None { return nil }
	}
	keep = true
	return out
}
@(private)
rec_write_state :: proc(w: ^Rec_Writer, handler: ^Wallet_Calls_Handler) {
	rec_put_u64(w, handler.next_id)
	rec_put_count(w, len(handler.registry.entries))
	rec_put_count(w, handler.chain_count)
	for i in 0 ..< handler.chain_count {
		chain := &handler.chains[i]
		rec_put_u64(w, chain.chain_id)
		rec_put_u8(w, u8(chain.atomic))
		if chain.atomic_upgrade_approved { rec_put_u8(w, 1) } else { rec_put_u8(w, 0) }
		rec_put_count(w, len(chain.supported_capabilities))
		for name in chain.supported_capabilities { rec_put_str(w, name) }
	}
	rec_put_count(w, handler.auth_count)
	for i in 0 ..< handler.auth_count {
		auth := &handler.authorizations[i]
		rec_put_str(w, auth.origin); rec_put(w, auth.account[:])
	}
	rec_put_count(w, handler.batch_count)
	for i in 0 ..< handler.batch_count {
		batch := &handler.batches[i]
		rec_put_str(w, batch.origin); rec_put(w, batch.from[:])
		rec_put_u64(w, batch.result.chain_id); rec_put_str(w, batch.result.id)
		rec_put_u32(w, u32(batch.result.status))
		atomic_byte := u8(0)
		if batch.result.atomic { atomic_byte = 1 }
		rec_put_u8(w, atomic_byte)
		has_byte := u8(0)
		if batch.result.has_receipts { has_byte = 1 }
		rec_put_u8(w, has_byte)
		rec_put_receipts(w, batch.result.receipts)
	}
}
// export_recovery serializes full handler state deterministically for
// crash-safe host persistence. Returned bytes are caller-owned.
@(require_results)
export_recovery :: proc(handler: ^Wallet_Calls_Handler, allocator := context.allocator) -> ([]u8, Error) {
	if handler == nil { return nil, .Invalid_Request }
	w := Rec_Writer{}
	w.out.allocator = allocator
	keep := false
	defer if !keep { delete(w.out) }
	rec_put(&w, transmute([]u8)string(RECOVERY_MAGIC))
	rec_write_state(&w, handler)
	if w.err != .None { return nil, w.err }
	out := w.out[:]
	keep = true
	return out, .None
}
@(private, require_results)
rec_read_chains :: proc(r: ^Rec_Reader, h: ^Wallet_Calls_Handler, allocator: runtime.Allocator) -> Error {
	count32 := rec_get_u32(r)
	if r.err != .None { return r.err }
	if u64(count32) > WALLET_HANDLER_MAX_CHAINS { return .Invalid_Size }
	count := int(count32)
	if !rec_has_room(r, count, 14) { return r.err }
	if count > 0 {
		chains, aerr := make([]Handler_Chain, count, allocator)
		if aerr != nil { return .Alloc_Failed }
		h.chains = chains; h.chain_count = count
	}
	for i in 0 ..< count {
		chain := &h.chains[i]
		chain.chain_id = rec_get_u64(r)
		if chain.chain_id == 0 { return .Invalid_Request }
		for j in 0 ..< i { if h.chains[j].chain_id == chain.chain_id { return .Invalid_Request } }
		atomic_byte := rec_get_u8(r); approved_byte := rec_get_u8(r)
		if r.err != .None || atomic_byte > u8(Atomic_Capability.Unsupported) || approved_byte > 1 {
			return .Invalid_Request
		}
		chain.atomic = Atomic_Capability(atomic_byte)
		chain.atomic_upgrade_approved = approved_byte == 1
		cap32 := rec_get_u32(r)
		if r.err != .None || u64(cap32) > SEND_CALLS_MAX_CAPABILITIES { return .Invalid_Size }
		cap_count := int(cap32)
		if !rec_has_room(r, cap_count, 4) { return r.err }
		if cap_count > 0 {
			names, nerr := make([]string, cap_count, allocator)
			if nerr != nil { return .Alloc_Failed }
			chain.supported_capabilities = names
			for k in 0 ..< cap_count {
				name := rec_get_str(r, allocator)
				if r.err != .None { return r.err }
				chain.supported_capabilities[k] = name
				if len(name) == 0 || len(name) > SEND_CALLS_MAX_ID_BYTES || name == "atomic" {
					return .Invalid_Request
				}
				for j in 0 ..< k {
					if chain.supported_capabilities[j] == name { return .Invalid_Request }
				}
			}
		}
	}
	return r.err
}
@(private, require_results)
rec_read_auths :: proc(r: ^Rec_Reader, h: ^Wallet_Calls_Handler, allocator: runtime.Allocator) -> Error {
	count32 := rec_get_u32(r)
	if r.err != .None { return r.err }
	if u64(count32) > WALLET_HANDLER_MAX_AUTHS { return .Invalid_Size }
	count := int(count32)
	if !rec_has_room(r, count, 24) { return r.err }
	if count > 0 {
		auths, aerr := make([]Handler_Auth, count, allocator)
		if aerr != nil { return .Alloc_Failed }
		h.authorizations = auths; h.auth_count = count
	}
	for i in 0 ..< count {
		origin := rec_get_str(r, allocator)
		if r.err != .None { return r.err }
		if len(origin) == 0 || len(origin) > BATCH_REGISTRY_MAX_ORIGIN_BYTES {
			delete(origin, allocator); return .Invalid_Request
		}
		account: types.Address
		rec_get_hash(r, account[:])
		if r.err != .None { delete(origin, allocator); return r.err }
		if types.address_is_zero(account) { delete(origin, allocator); return .Invalid_Request }
		for j in 0 ..< i {
			if h.authorizations[j].origin == origin && h.authorizations[j].account == account {
				delete(origin, allocator); return .Invalid_Request
			}
		}
		h.authorizations[i] = Handler_Auth{origin = origin, account = account}
	}
	return r.err
}
@(private, require_results)
rec_read_batches :: proc(r: ^Rec_Reader, h: ^Wallet_Calls_Handler, allocator: runtime.Allocator) -> Error {
	count32 := rec_get_u32(r)
	if r.err != .None { return r.err }
	if u64(count32) > u64(len(h.batches)) { return .Bundle_Too_Large }
	count := int(count32)
	if !rec_has_room(r, count, 46) { return r.err }
	for _ in 0 ..< count {
		batch: Wallet_Batch
		keep := false
		defer if !keep { wallet_batch_destroy(&batch, allocator) }
		batch.origin = rec_get_str(r, allocator)
		if r.err != .None { return r.err }
		if len(batch.origin) == 0 || len(batch.origin) > BATCH_REGISTRY_MAX_ORIGIN_BYTES {
			return .Invalid_Request
		}
		rec_get_hash(r, batch.from[:])
		chain_id := rec_get_u64(r); id := rec_get_str(r, allocator)
		if r.err != .None { return r.err }
		batch.result.id = id
		if len(id) == 0 || len(id) > BATCH_REGISTRY_MAX_ID_BYTES { return .Invalid_Id }
		status_word := rec_get_u32(r)
		atomic_byte := rec_get_u8(r); has_byte := rec_get_u8(r)
		if r.err != .None || atomic_byte > 1 || has_byte > 1 { return .Invalid_Request }
		status := Calls_Status_Code.Pending
		switch status_word {
		case 100: status = .Pending
		case 200: status = .Confirmed
		case 400: status = .Failed
		case 500: status = .Reverted
		case 600: status = .Partial_Revert
		case: return .Invalid_Status
		}
		receipts := rec_get_receipts(r, allocator)
		if r.err != .None { return r.err }
		batch.result.version = EIP5792_VERSION
		batch.result.chain_id = chain_id; batch.result.status = status
		batch.result.atomic = atomic_byte == 1; batch.result.has_receipts = has_byte == 1
		batch.result.receipts = receipts
		if types.address_is_zero(batch.from) || chain_id == 0 ||
			wallet_handler_find_chain(h, chain_id) < 0 { return .Invalid_Request }
		switch status {
		case .Confirmed, .Reverted, .Partial_Revert:
			if !batch.result.has_receipts || len(receipts) == 0 { return .Invalid_Status }
		case .Pending, .Failed:
			if batch.result.has_receipts || len(receipts) != 0 { return .Invalid_Status }
		}
		if err := batch_registry_register(
			&h.registry, batch.origin, batch.from, chain_id, id, allocator,
		); err != .None { return err }
		h.batches[h.batch_count] = batch; h.batch_count += 1; keep = true
	}
	return .None
}
// import_recovery validates and atomically replaces handler state from an
// exported deterministic snapshot. Corrupt input leaves the handler unchanged.
@(require_results)
import_recovery :: proc(
	handler: ^Wallet_Calls_Handler, data: []u8, allocator := context.allocator,
) -> Error {
	if handler == nil { return .Invalid_Request }
	if len(data) < len(RECOVERY_MAGIC) || len(data) > WALLET_HANDLER_MAX_SNAPSHOT_BYTES {
		return .Invalid_Size
	}
	r := Rec_Reader{src = data}
	magic := rec_get(&r, len(RECOVERY_MAGIC))
	if r.err != .None || string(magic) != RECOVERY_MAGIC { return .Invalid_Request }
	tmp: Wallet_Calls_Handler
	keep := false
	defer if !keep { wallet_handler_cleanup(&tmp, allocator) }
	next_id := rec_get_u64(&r)
	capacity := rec_get_u32(&r)
	if r.err != .None { return r.err }
	if capacity == 0 || capacity > BATCH_REGISTRY_MAX_CAPACITY { return .Invalid_Request }
	batches, berr := make([]Wallet_Batch, int(capacity), allocator)
	if berr != nil { return .Alloc_Failed }
	tmp.batches = batches
	if rerr := batch_registry_init(&tmp.registry, int(capacity), allocator); rerr != .None { return rerr }
	if err := rec_read_chains(&r, &tmp, allocator); err != .None { return err }
	if err := rec_read_auths(&r, &tmp, allocator); err != .None { return err }
	if err := rec_read_batches(&r, &tmp, allocator); err != .None { return err }
	if r.pos != len(data) { return .Invalid_Request }
	tmp.next_id = next_id
	keep = true
	wallet_handler_cleanup(handler, allocator)
	handler^ = tmp
	return .None
}
