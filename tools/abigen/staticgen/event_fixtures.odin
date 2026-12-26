package staticgen

import "core:mem"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
make_valid_event_log :: proc(
	kind: Event_Kind,
	rng: ^u64,
	allocator: mem.Allocator,
) -> (topics: []types.Hash, data: []u8, err: abi.Error) {
	switch kind {
	case .Transfer:
		topics = make([]types.Hash, 3, allocator)
		topics[0] = Ev_TRANSFER_TOPIC0
		topics[1], err = encode_topic(abi.Type_Address{}, abi.Val_Address{value = rand_addr(rng)}, allocator)
		if err != .None {
			return
		}
		topics[2], err = encode_topic(abi.Type_Address{}, abi.Val_Address{value = rand_addr(rng)}, allocator)
		if err != .None {
			return
		}
		type_arr := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
		vals := [1]abi.Abi_Value{abi.Val_Uint{value = random_u256(rng)}}
		data, err = abi.encode_params(type_arr[:], vals[:], allocator)
		return
	case .TextNote:
		topics = make([]types.Hash, 2, allocator)
		topics[0] = Ev_TEXT_NOTE_TOPIC0
		topics[1], err = encode_topic(abi.Type_Address{}, abi.Val_Address{value = rand_addr(rng)}, allocator)
		if err != .None {
			return
		}
		type_arr := [2]abi.Abi_Type{abi.Type_String{}, abi.Type_Bytes{}}
		vals := [2]abi.Abi_Value{
			abi.Val_String{value = rand_string_value(rng, allocator)},
			abi.Val_Bytes{data = rand_byte_slice(rng, allocator)},
		}
		data, err = abi.encode_params(type_arr[:], vals[:], allocator)
		return
	case .DynamicIndexed:
		topics = make([]types.Hash, 4, allocator)
		topics[0] = Ev_DYNAMIC_INDEXED_TOPIC0
		fill_random_bytes(rng, topics[1][:])
		fill_random_bytes(rng, topics[2][:])
		fill_random_bytes(rng, topics[3][:])
		type_arr := [2]abi.Abi_Type{abi.Type_Address{}, abi.Type_Bytes{}}
		vals := [2]abi.Abi_Value{
			abi.Val_Address{value = rand_addr(rng)},
			abi.Val_Bytes{data = rand_byte_slice(rng, allocator)},
		}
		data, err = abi.encode_params(type_arr[:], vals[:], allocator)
		return
	case .AnonSale:
		topics = make([]types.Hash, 2, allocator)
		topics[0], err = encode_topic(abi.Type_Address{}, abi.Val_Address{value = rand_addr(rng)}, allocator)
		if err != .None {
			return
		}
		topics[1], err = encode_topic(abi.Type_Uint{bits = 256}, abi.Val_Uint{value = random_u256(rng)}, allocator)
		if err != .None {
			return
		}
		type_arr := [1]abi.Abi_Type{abi.Type_String{}}
		vals := [1]abi.Abi_Value{abi.Val_String{value = rand_string_value(rng, allocator)}}
		data, err = abi.encode_params(type_arr[:], vals[:], allocator)
		return
	case .IndexedOnly:
		topics = make([]types.Hash, 6, allocator)
		topics[0] = Ev_INDEXED_ONLY_TOPIC0
		topics[1], err = encode_topic(
			abi.Type_Uint{bits = 8},
			abi.Val_Uint{value = mask_u256(random_u256(rng), 8)},
			allocator,
		)
		if err != .None {
			return
		}
		topics[2], err = encode_topic(
			abi.Type_Int{bits = 16},
			abi.Val_Int{value = random_i256(rng, 16)},
			allocator,
		)
		if err != .None {
			return
		}
		topics[3], err = encode_topic(
			abi.Type_Bool{},
			abi.Val_Bool{value = (next_u64(rng) & 1) == 1},
			allocator,
		)
		if err != .None {
			return
		}
		topics[4], err = encode_topic(
			abi.Type_Fixed_Bytes{len = 5},
			random_fixed5(rng),
			allocator,
		)
		if err != .None {
			return
		}
		topics[5], err = encode_topic(abi.Type_Address{}, abi.Val_Address{value = rand_addr(rng)}, allocator)
		if err != .None {
			return
		}
		data = make([]u8, int(next_u64(rng) % 17), allocator)
		fill_random_bytes(rng, data)
		return
	case .Ping:
		topics = make([]types.Hash, 1, allocator)
		topics[0] = Ev_PING_TOPIC0
		data = make([]u8, int(next_u64(rng) % 17), allocator)
		fill_random_bytes(rng, data)
		return
	}
	return
}

@(private)
append_trailing :: proc(payload: []u8, rng: ^u64, allocator: mem.Allocator) -> []u8 {
	extra := int(next_u64(rng) % 17)
	out := make([]u8, len(payload) + extra, allocator)
	copy(out, payload)
	if extra > 0 {
		fill_random_bytes(rng, out[len(payload):])
	}
	return out
}

@(private)
make_valid_error_data :: proc(
	kind: Error_Kind,
	rng: ^u64,
	allocator: mem.Allocator,
) -> ([]u8, abi.Error) {
	selector := error_selector(kind)
	payload: []u8
	switch kind {
	case .Empty:
		data := make([]u8, 4 + int(next_u64(rng) % 17), allocator)
		copy(data[:4], selector[:])
		if len(data) > 4 {
			fill_random_bytes(rng, data[4:])
		}
		return data, .None
	case .Static:
		type_arr := [3]abi.Abi_Type{abi.Type_Uint{bits = 8}, abi.Type_Address{}, abi.Type_Fixed_Bytes{len = 4}}
		vals := [3]abi.Abi_Value{
			abi.Val_Uint{value = mask_u256(random_u256(rng), 8)},
			abi.Val_Address{value = rand_addr(rng)},
			random_fixed4(rng),
		}
		data, err := abi.encode_params(type_arr[:], vals[:], allocator)
		if err != .None {
			return nil, err
		}
		payload = data
	case .Dynamic:
		item_count := int(next_u64(rng) % 8)
		items := make([]abi.Abi_Value, item_count, allocator)
		for i in 0 ..< item_count {
			fields := make([]abi.Abi_Value, 2, allocator)
			fields[0] = abi.Val_Uint{value = random_u256(rng)}
			fields[1] = abi.Val_Address{value = rand_addr(rng)}
			items[i] = abi.Val_Tuple{fields = fields}
		}
		comps := [2]abi.Abi_Param{
			{name = "id", type = abi.Type_Uint{bits = 256}},
			{name = "owner", type = abi.Type_Address{}},
		}
		tuple_t := abi.Type_Tuple{components = comps[:]}
		elem_abi: abi.Abi_Type = tuple_t
		arr_t := abi.Type_Array{elem = &elem_abi}
		type_arr := [3]abi.Abi_Type{abi.Type_String{}, abi.Type_Bytes{}, arr_t}
		vals := [3]abi.Abi_Value{
			abi.Val_String{value = rand_string_value(rng, allocator)},
			abi.Val_Bytes{data = rand_byte_slice(rng, allocator)},
			abi.Val_Array{items = items},
		}
		data, err := abi.encode_params(type_arr[:], vals[:], allocator)
		if err != .None {
			return nil, err
		}
		payload = data
	case .Nested:
		info_comps := [2]abi.Abi_Param{
			{name = "data", type = abi.Type_Bytes{}},
			{name = "label", type = abi.Type_String{}},
		}
		info_fields := make([]abi.Abi_Value, 2, allocator)
		info_fields[0] = abi.Val_Bytes{data = rand_byte_slice(rng, allocator)}
		info_fields[1] = abi.Val_String{value = rand_string_value(rng, allocator)}
		pair_items := [2]abi.Abi_Value{
			abi.Val_Uint{value = random_u256(rng)},
			abi.Val_Uint{value = random_u256(rng)},
		}
		u256_abi: abi.Abi_Type = abi.Type_Uint{bits = 256}
		type_arr := [2]abi.Abi_Type{
			abi.Type_Tuple{components = info_comps[:]},
			abi.Type_Fixed_Array{elem = &u256_abi, len = 2},
		}
		vals := [2]abi.Abi_Value{
			abi.Val_Tuple{fields = info_fields},
			abi.Val_Array{items = pair_items[:]},
		}
		data, err := abi.encode_params(type_arr[:], vals[:], allocator)
		if err != .None {
			return nil, err
		}
		payload = data
	}
	full := make([]u8, 4 + len(payload), allocator)
	copy(full[:4], selector[:])
	copy(full[4:], payload)
	return append_trailing(full, rng, allocator), .None
}

@(private)
mutate_event_log :: proc(
	base_topics: []types.Hash,
	base_data: []u8,
	rng: ^u64,
	allocator: mem.Allocator,
) -> (topics: []types.Hash, data: []u8) {
	op := next_u64(rng) % 7
	topics = make([]types.Hash, len(base_topics), allocator)
	copy(topics, base_topics)
	switch op {
	case 0, 1, 2, 6:
		data = mutate_data(base_data, rng, allocator)
	case 3:
		data = mutate_data(base_data, rng, allocator)
		if len(topics) > 0 {
			idx := int(next_u64(rng) % u64(len(topics)))
			for i in 0 ..< 32 {
				topics[idx][i] = u8(next_u64(rng) & 0xff)
			}
		}
	case 4:
		data = make([]u8, len(base_data), allocator)
		copy(data, base_data)
		if len(topics) > 0 && (next_u64(rng) & 1) == 0 {
			topics = topics[:len(topics) - 1]
		} else {
			extra := make([]types.Hash, len(topics) + 1, allocator)
			copy(extra, topics)
			fill_random_bytes(rng, extra[len(topics)][:])
			topics = extra
		}
	case 5:
		data = make([]u8, len(base_data), allocator)
		copy(data, base_data)
		if len(topics) > 0 {
			idx := int(next_u64(rng) % u64(len(topics)))
			byte_idx := int(next_u64(rng) % 32)
			topics[idx][byte_idx] ~= u8(1) << uint(next_u64(rng) % 8)
		}
	}
	return topics, data
}
