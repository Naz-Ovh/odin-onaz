package staticgen

import "core:mem"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
Event_Kind :: enum { Transfer, TextNote, DynamicIndexed, AnonSale, IndexedOnly, Ping }

@(private)
Error_Kind :: enum { Empty, Static, Dynamic, Nested }

@(private)
EV_TRANSFER_NAMES := [3]string{"address", "address", "uint256"}
@(private)
EV_TRANSFER_INDEXED := [3]bool{true, true, false}
@(private)
EV_TEXT_NOTE_NAMES := [3]string{"address", "string", "bytes"}
@(private)
EV_TEXT_NOTE_INDEXED := [3]bool{true, false, false}
@(private)
EV_DYNAMIC_INDEXED_NAMES := [5]string{"string", "uint256[2]", "(uint256,string)", "address", "bytes"}
@(private)
EV_DYNAMIC_INDEXED_INDEXED := [5]bool{true, true, true, false, false}
@(private)
EV_ANON_SALE_NAMES := [3]string{"address", "uint256", "string"}
@(private)
EV_ANON_SALE_INDEXED := [3]bool{true, true, false}
@(private)
EV_INDEXED_ONLY_NAMES := [5]string{"uint8", "int16", "bool", "bytes5", "address"}
@(private)
EV_INDEXED_ONLY_INDEXED := [5]bool{true, true, true, true, true}
@(private)
ERR_STATIC_NAMES := [3]string{"uint8", "address", "bytes4"}
@(private)
ERR_DYNAMIC_NAMES := [3]string{"string", "bytes", "(uint256,address)[]"}
@(private)
ERR_NESTED_NAMES := [2]string{"(bytes,string)", "uint256[2]"}

@(private)
event_names :: proc(kind: Event_Kind) -> []string {
	switch kind {
	case .Transfer:
		return EV_TRANSFER_NAMES[:]
	case .TextNote:
		return EV_TEXT_NOTE_NAMES[:]
	case .DynamicIndexed:
		return EV_DYNAMIC_INDEXED_NAMES[:]
	case .AnonSale:
		return EV_ANON_SALE_NAMES[:]
	case .IndexedOnly:
		return EV_INDEXED_ONLY_NAMES[:]
	case .Ping:
		return nil
	}
	return nil
}

@(private)
event_indexed :: proc(kind: Event_Kind) -> []bool {
	switch kind {
	case .Transfer:
		return EV_TRANSFER_INDEXED[:]
	case .TextNote:
		return EV_TEXT_NOTE_INDEXED[:]
	case .DynamicIndexed:
		return EV_DYNAMIC_INDEXED_INDEXED[:]
	case .AnonSale:
		return EV_ANON_SALE_INDEXED[:]
	case .IndexedOnly:
		return EV_INDEXED_ONLY_INDEXED[:]
	case .Ping:
		return nil
	}
	return nil
}

@(private)
event_name :: proc(kind: Event_Kind) -> string {
	switch kind {
	case .Transfer:
		return "Transfer"
	case .TextNote:
		return "TextNote"
	case .DynamicIndexed:
		return "DynamicIndexed"
	case .AnonSale:
		return "AnonSale"
	case .IndexedOnly:
		return "IndexedOnly"
	case .Ping:
		return "Ping"
	}
	return ""
}

@(private)
event_is_anonymous :: proc(kind: Event_Kind) -> bool {
	return kind == .AnonSale
}

@(private)
error_names :: proc(kind: Error_Kind) -> []string {
	switch kind {
	case .Empty:
		return nil
	case .Static:
		return ERR_STATIC_NAMES[:]
	case .Dynamic:
		return ERR_DYNAMIC_NAMES[:]
	case .Nested:
		return ERR_NESTED_NAMES[:]
	}
	return nil
}

@(private)
error_selector :: proc(kind: Error_Kind) -> [4]u8 {
	switch kind {
	case .Empty:
		return Ev_EMPTY_ERROR_SELECTOR
	case .Static:
		return Ev_STATIC_ERROR_SELECTOR
	case .Dynamic:
		return Ev_DYNAMIC_ERROR_SELECTOR
	case .Nested:
		return Ev_NESTED_ERROR_SELECTOR
	}
	return {}
}

@(private)
make_event_ref :: proc(kind: Event_Kind, type_arr: []abi.Abi_Type, allocator: mem.Allocator) -> abi.Abi_Event {
	indexed := event_indexed(kind)
	inputs := make([]abi.Abi_Param, len(type_arr), allocator)
	for i in 0 ..< len(type_arr) {
		inputs[i] = abi.Abi_Param{name = "", type = type_arr[i], indexed = indexed[i]}
	}
	return abi.Abi_Event{name = event_name(kind), inputs = inputs, anonymous = event_is_anonymous(kind)}
}

@(private)
encode_topic :: proc(t: abi.Abi_Type, v: abi.Abi_Value, allocator: mem.Allocator) -> (types.Hash, abi.Error) {
	type_arr := [1]abi.Abi_Type{t}
	vals := [1]abi.Abi_Value{v}
	data, err := abi.encode_params(type_arr[:], vals[:], allocator)
	if err != .None {
		return {}, err
	}
	hash: types.Hash
	copy(hash[:], data[:32])
	return hash, .None
}

@(private)
random_fixed4 :: proc(rng: ^u64) -> abi.Abi_Value {
	buf: [4]u8
	fill_random_bytes(rng, buf[:])
	return fixed_value(buf)
}

@(private)
random_fixed5 :: proc(rng: ^u64) -> abi.Abi_Value {
	buf: [5]u8
	fill_random_bytes(rng, buf[:])
	return fixed_value(buf)
}

@(private)
ref_error_values :: proc(
	kind: Error_Kind,
	type_arr: []abi.Abi_Type,
	data: []u8,
	allocator: mem.Allocator,
) -> ([]abi.Abi_Value, abi.Error) {
	if len(data) < 4 {
		return nil, .Input_Too_Short
	}
	sel: [4]u8
	copy(sel[:], data[:4])
	if sel != error_selector(kind) {
		return nil, .Selector_Mismatch
	}
	return abi.decode_params(type_arr, data[4:], allocator)
}

@(private)
event_check :: proc(
	kind: Event_Kind,
	ref: abi.Abi_Event,
	topics: []types.Hash,
	data: []u8,
	allocator: mem.Allocator,
) -> (bool, abi.Error, abi.Error) {
	ev_vals, werr := abi.decode_event_log(ref, topics, data, allocator)
	switch kind {
	case .Transfer:
		got, g := Ev_Transfer_decode(topics, data, allocator)
		if g != werr || g != .None {
			return g == werr, g, werr
		}
		from, ok0 := dec_want_addr(ev_vals[0])
		to, ok1 := dec_want_addr(ev_vals[1])
		value, ok2 := dec_want_uint(ev_vals[2])
		return ok0 && ok1 && ok2 && got.from == from && got.to == to &&
			types.u256_eq(got.value, value), g, werr
	case .TextNote:
		got, g := Ev_Text_Note_decode(topics, data, allocator)
		if g != werr || g != .None {
			return g == werr, g, werr
		}
		sender, ok0 := dec_want_addr(ev_vals[0])
		text, ok1 := dec_want_string(ev_vals[1])
		blob, ok2 := dec_want_bytes(ev_vals[2])
		return ok0 && ok1 && ok2 && got.sender == sender && got.text == text &&
			same_bytes(got.data, blob), g, werr
	case .DynamicIndexed:
		got, g := Ev_Dynamic_Indexed_decode(topics, data, allocator)
		if g != werr || g != .None {
			return g == werr, g, werr
		}
		note, ok0 := ev_vals[0].(abi.Val_Fixed_Bytes)
		pair, ok1 := ev_vals[1].(abi.Val_Fixed_Bytes)
		meta, ok2 := ev_vals[2].(abi.Val_Fixed_Bytes)
		who, ok3 := dec_want_addr(ev_vals[3])
		body, ok4 := dec_want_bytes(ev_vals[4])
		return ok0 && ok1 && ok2 && ok3 && ok4 && same_bytes(got.note[:], note.data[:32]) &&
			same_bytes(got.pair[:], pair.data[:32]) && same_bytes(got.meta[:], meta.data[:32]) &&
			got.who == who && same_bytes(got.body, body), g, werr
	case .AnonSale:
		got, g := Ev_Anon_Sale_decode(topics, data, allocator)
		if g != werr || g != .None {
			return g == werr, g, werr
		}
		buyer, ok0 := dec_want_addr(ev_vals[0])
		amount, ok1 := dec_want_uint(ev_vals[1])
		memo, ok2 := dec_want_string(ev_vals[2])
		return ok0 && ok1 && ok2 && got.buyer == buyer &&
			types.u256_eq(got.amount, amount) && got.memo == memo, g, werr
	case .IndexedOnly:
		got, g := Ev_Indexed_Only_decode(topics, data, allocator)
		if g != werr || g != .None {
			return g == werr, g, werr
		}
		a, ok0 := dec_want_uint(ev_vals[0])
		b, ok1 := dec_want_int(ev_vals[1])
		c, ok2 := dec_want_bool(ev_vals[2])
		d, ok3 := ev_vals[3].(abi.Val_Fixed_Bytes)
		e, ok4 := dec_want_addr(ev_vals[4])
		return ok0 && ok1 && ok2 && ok3 && ok4 && types.u256_eq(got.a, a) &&
			got.b.limbs == b.limbs && got.c == c && same_bytes(got.d[:], d.data[:5]) &&
			got.e == e, g, werr
	case .Ping:
		_, g := Ev_Ping_decode(topics, data, allocator)
		return g == werr, g, werr
	}
	return false, .None, werr
}

@(private)
error_check :: proc(
	kind: Error_Kind,
	type_arr: []abi.Abi_Type,
	data: []u8,
	allocator: mem.Allocator,
) -> (bool, abi.Error, abi.Error) {
	ref_vals, werr := ref_error_values(kind, type_arr, data, allocator)
	switch kind {
	case .Empty:
		_, g := Ev_Empty_Error_decode(data, allocator)
		return g == werr, g, werr
	case .Static:
		got, g := Ev_Static_Error_decode(data, allocator)
		if g != werr || g != .None {
			return g == werr, g, werr
		}
		code, ok0 := dec_want_uint(ref_vals[0])
		who, ok1 := dec_want_addr(ref_vals[1])
		tag, ok2 := ref_vals[2].(abi.Val_Fixed_Bytes)
		return ok0 && ok1 && ok2 && types.u256_eq(got.code, code) && got.who == who &&
			same_bytes(got.tag[:], tag.data[:4]), g, werr
	case .Dynamic:
		got, g := Ev_Dynamic_Error_decode(data, allocator)
		if g != werr || g != .None {
			return g == werr, g, werr
		}
		message, ok0 := dec_want_string(ref_vals[0])
		payload, ok1 := dec_want_bytes(ref_vals[1])
		items, ok2 := dec_want_array(ref_vals[2])
		if !ok0 || !ok1 || !ok2 || len(items) != len(got.items) ||
			got.message != message || !same_bytes(got.payload, payload) {
			return false, g, werr
		}
		for i in 0 ..< len(items) {
			t, tok := items[i].(abi.Val_Tuple)
			if !tok || len(t.fields) != 2 {
				return false, g, werr
			}
			id, iok := dec_want_uint(t.fields[0])
			owner, ook := dec_want_addr(t.fields[1])
			if !iok || !ook || !types.u256_eq(got.items[i].id, id) ||
				got.items[i].owner != owner {
				return false, g, werr
			}
		}
		return true, g, werr
	case .Nested:
		got, g := Ev_Nested_Error_decode(data, allocator)
		if g != werr || g != .None {
			return g == werr, g, werr
		}
		info, tok := ref_vals[0].(abi.Val_Tuple)
		pair, pok := dec_want_array(ref_vals[1])
		if !tok || !pok || len(info.fields) != 2 || len(pair) != 2 {
			return false, g, werr
		}
		blob, bok := dec_want_bytes(info.fields[0])
		label, lok := dec_want_string(info.fields[1])
		p0, p0ok := dec_want_uint(pair[0])
		p1, p1ok := dec_want_uint(pair[1])
		return bok && lok && p0ok && p1ok && same_bytes(got.info.data, blob) &&
			got.info.label == label && types.u256_eq(got.pair[0], p0) &&
			types.u256_eq(got.pair[1], p1), g, werr
	}
	return false, .None, werr
}
