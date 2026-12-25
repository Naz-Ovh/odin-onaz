package client

import types "onaz:chain/evm/types"

// Checked ERC-7769 estimate/send params JSON codec for committed User_Operation
// values and explicit signature bytes. All sizing and writing uses caller
// buffers, stack storage and explicit lengths; no heap, dispatch, signing or
// retries occur here. Addresses and bytes are lowercase hex; empty bytes are
// encoded as "0x". EntryPoint v0.8 EIP-7702 operations encode an optional
// pre-verified authorization as eip7702Auth; this encoder never recovers keys.

Bundler_Request_Method :: enum u8 {
	Unknown = 0,
	Estimate_User_Operation_Gas,
	Send_User_Operation,
}

Bundler_Codec_Error :: enum {
	None,
	Invalid_Method,
	Unsupported_7702_Authorization,
	Invalid_Factory,
	Out_Of_Range,
	Buffer_Too_Small,
	Aliasing,
}

Bundler_Request_Error :: union {
	Bundler_Codec_Error,
	User_Operation_Error,
}

@(private)
Bundler_Layout :: struct {
	factory_present:   bool,
	factory_marker:    bool,
	factory:           types.Address,
	factory_data:      []u8,
	paymaster_present: bool,
	paymaster:         types.Address,
	paymaster_data:    []u8,
	signature:         []u8,
	has_authorization: bool,
	size:              int,
}

@(private)
Bundler_Size_State :: struct {
	total: int,
	ok:    bool,
}

@(private)
Bundler_Write_State :: struct {
	dst: []u8,
	pos: int,
}

@(private)
BUNDLER_PREFIX_SENDER :: `"sender":"0x`
@(private)
BUNDLER_PREFIX_NONCE :: `,"nonce":"`
@(private)
BUNDLER_PREFIX_FACTORY :: `,"factory":"0x`
@(private)
BUNDLER_PREFIX_FACTORY_DATA :: `,"factoryData":"0x`
@(private)
BUNDLER_PREFIX_CALL_DATA :: `,"callData":"0x`
@(private)
BUNDLER_PREFIX_CALL_GAS :: `,"callGasLimit":"`
@(private)
BUNDLER_PREFIX_VERIFICATION_GAS :: `,"verificationGasLimit":"`
@(private)
BUNDLER_PREFIX_PRE_VERIFICATION_GAS :: `,"preVerificationGas":"`
@(private)
BUNDLER_PREFIX_MAX_FEE :: `,"maxFeePerGas":"`
@(private)
BUNDLER_PREFIX_MAX_PRIORITY_FEE :: `,"maxPriorityFeePerGas":"`
@(private)
BUNDLER_PREFIX_PAYMASTER :: `,"paymaster":"0x`
@(private)
BUNDLER_PREFIX_PAYMASTER_VERIFICATION_GAS :: `,"paymasterVerificationGasLimit":"`
@(private)
BUNDLER_PREFIX_PAYMASTER_POST_OP_GAS :: `,"paymasterPostOpGasLimit":"`
@(private)
BUNDLER_PREFIX_PAYMASTER_DATA :: `,"paymasterData":"0x`
@(private)
BUNDLER_PREFIX_SIGNATURE :: `,"signature":"0x`

@(private)
bundler_size_add :: proc(state: ^Bundler_Size_State, delta: int) {
	if !state.ok {
		return
	}
	if delta < 0 || state.total > max(int) - delta {
		state.ok = false
		return
	}
	state.total += delta
}

@(private)
bundler_quantity_len :: proc(value: types.U256) -> int {
	be := types.u256_to_be_bytes(value)
	start := 32
	for i in 0 ..< 32 {
		if be[i] != 0 {
			start = i
			break
		}
	}
	if start == 32 {
		return 3
	}
	n := 2
	if be[start] < 0x10 {
		n += 1
	} else {
		n += 2
	}
	n += (31 - start) * 2
	return n
}

@(private)
bundler_size_address_field :: proc(state: ^Bundler_Size_State, prefix: string) {
	bundler_size_add(state, len(prefix))
	bundler_size_add(state, 40)
	bundler_size_add(state, 1)
}

@(private)
bundler_size_quantity_field :: proc(state: ^Bundler_Size_State, prefix: string, value: types.U256) {
	bundler_size_add(state, len(prefix))
	bundler_size_add(state, bundler_quantity_len(value))
	bundler_size_add(state, 1)
}

@(private)
bundler_size_bytes_field :: proc(state: ^Bundler_Size_State, prefix: string, n: int) {
	if n < 0 || n > max(int) / 2 {
		state.ok = false
		return
	}
	bundler_size_add(state, len(prefix))
	bundler_size_add(state, n * 2)
	bundler_size_add(state, 1)
}

@(private, require_results)
bundler_ranges_overlap :: proc(a: rawptr, a_len: int, b: rawptr, b_len: int) -> bool {
	if a == nil || b == nil || a_len <= 0 || b_len <= 0 {
		return false
	}
	ap := uintptr(a)
	bp := uintptr(b)
	al := uintptr(a_len)
	bl := uintptr(b_len)
	if ap <= bp {
		return bp - ap < al
	}
	return ap - bp < bl
}

@(private, require_results)
bundler_layout_aliases_dst :: proc(
	op: ^User_Operation,
	signature: []u8,
	dst: []u8,
	size: int,
) -> bool {
	written := raw_data(dst)
	if bundler_ranges_overlap(written, size, rawptr(op), size_of(User_Operation)) {
		return true
	}
	if bundler_ranges_overlap(written, size, raw_data(op.init_code), len(op.init_code)) ||
		bundler_ranges_overlap(written, size, raw_data(op.call_data), len(op.call_data)) ||
		bundler_ranges_overlap(written, size, raw_data(op.paymaster_data), len(op.paymaster_data)) ||
		bundler_ranges_overlap(written, size, raw_data(signature), len(signature)) {
		return true
	}
	if auth := op.eip7702_auth; auth != nil {
		if bundler_ranges_overlap(
			written, size, rawptr(auth), size_of(Bundler_7702_Authorization),
		) {
			return true
		}
	}
	return false
}

@(private, require_results)
bundler_request_layout :: proc(
	method: Bundler_Request_Method,
	op: ^User_Operation,
	signature: []u8,
) -> (Bundler_Layout, Bundler_Request_Error) {
	switch method {
	case .Estimate_User_Operation_Gas, .Send_User_Operation:
	case .Unknown:
		return {}, Bundler_Request_Error(Bundler_Codec_Error.Invalid_Method)
	}
	if op == nil {
		return {}, Bundler_Request_Error(User_Operation_Error.Null_Operation)
	}
	marker := user_op_is_7702_marker(op.init_code)
	if op.version == .V07 && (marker || op.eip7702_auth != nil) {
		return {}, Bundler_Request_Error(Bundler_Codec_Error.Unsupported_7702_Authorization)
	}
	if _, has_7702 := op.eip7702.?; has_7702 && op.version == .V07 {
		return {}, Bundler_Request_Error(Bundler_Codec_Error.Unsupported_7702_Authorization)
	}
	if uerr := user_operation_check_aa94(op); uerr != .None {
		return {}, Bundler_Request_Error(uerr)
	}
	layout := Bundler_Layout{signature = signature}
	if marker {
		layout.factory_present = true
		layout.factory_marker = true
		if len(op.init_code) > 20 {
			layout.factory_data = op.init_code[20:]
		}
	} else if len(op.init_code) > 0 {
		if len(op.init_code) < 20 {
			return {}, Bundler_Request_Error(Bundler_Codec_Error.Invalid_Factory)
		}
		layout.factory_present = true
		copy(layout.factory[:], op.init_code[:20])
		layout.factory_data = op.init_code[20:]
	}
	if paymaster, has_paymaster := op.paymaster.?; has_paymaster {
		layout.paymaster_present = true
		layout.paymaster = paymaster
		layout.paymaster_data = op.paymaster_data
	}
	if op.eip7702_auth != nil {
		layout.has_authorization = true
	}
	size := Bundler_Size_State{ok = true}
	bundler_size_add(&size, 1) // [
	bundler_size_add(&size, 1) // {
	bundler_size_address_field(&size, BUNDLER_PREFIX_SENDER)
	bundler_size_quantity_field(&size, BUNDLER_PREFIX_NONCE, op.nonce)
	if layout.factory_present {
		bundler_size_add(&size, len(BUNDLER_PREFIX_FACTORY))
		if layout.factory_marker {
			bundler_size_add(&size, 4)
		} else {
			bundler_size_add(&size, 40)
		}
		bundler_size_add(&size, 1)
		bundler_size_bytes_field(&size, BUNDLER_PREFIX_FACTORY_DATA, len(layout.factory_data))
	}
	bundler_size_bytes_field(&size, BUNDLER_PREFIX_CALL_DATA, len(op.call_data))
	bundler_size_quantity_field(&size, BUNDLER_PREFIX_CALL_GAS, op.call_gas_limit)
	bundler_size_quantity_field(&size, BUNDLER_PREFIX_VERIFICATION_GAS, op.verification_gas_limit)
	bundler_size_quantity_field(&size, BUNDLER_PREFIX_PRE_VERIFICATION_GAS, op.pre_verification_gas)
	bundler_size_quantity_field(&size, BUNDLER_PREFIX_MAX_FEE, op.max_fee_per_gas)
	bundler_size_quantity_field(&size, BUNDLER_PREFIX_MAX_PRIORITY_FEE, op.max_priority_fee_per_gas)
	if layout.paymaster_present {
		bundler_size_address_field(&size, BUNDLER_PREFIX_PAYMASTER)
		bundler_size_quantity_field(
			&size, BUNDLER_PREFIX_PAYMASTER_VERIFICATION_GAS, op.paymaster_verification_gas_limit,
		)
		bundler_size_quantity_field(
			&size, BUNDLER_PREFIX_PAYMASTER_POST_OP_GAS, op.paymaster_post_op_gas_limit,
		)
		bundler_size_bytes_field(&size, BUNDLER_PREFIX_PAYMASTER_DATA, len(layout.paymaster_data))
	}
	bundler_size_bytes_field(&size, BUNDLER_PREFIX_SIGNATURE, len(layout.signature))
	if layout.has_authorization && op.eip7702_auth != nil {
		bundler_7702_size_field(&size, op.eip7702_auth)
	}
	bundler_size_add(&size, 1) // }
	bundler_size_add(&size, 1) // ,
	bundler_size_add(&size, 3) // "0x
	bundler_size_add(&size, 40)
	bundler_size_add(&size, 1) // "
	bundler_size_add(&size, 1) // ]
	if !size.ok {
		return {}, Bundler_Request_Error(Bundler_Codec_Error.Out_Of_Range)
	}
	layout.size = size.total
	return layout, nil
}

@(private)
bundler_write_string :: proc(state: ^Bundler_Write_State, text: string) {
	copy(state.dst[state.pos:state.pos + len(text)], text)
	state.pos += len(text)
}

@(private)
bundler_write_hex :: proc(dst: []u8, data: []u8) -> int {
	digits := types.HEX_DIGITS_LOWER
	pos := 0
	for byte in data {
		dst[pos] = digits[byte >> 4]
		dst[pos + 1] = digits[byte & 0x0f]
		pos += 2
	}
	return pos
}

@(private)
bundler_write_quantity :: proc(dst: []u8, value: types.U256) -> int {
	be := types.u256_to_be_bytes(value)
	start := 32
	for i in 0 ..< 32 {
		if be[i] != 0 {
			start = i
			break
		}
	}
	if start == 32 {
		dst[0] = '0'
		dst[1] = 'x'
		dst[2] = '0'
		return 3
	}
	dst[0] = '0'
	dst[1] = 'x'
	pos := 2
	digits := types.HEX_DIGITS_LOWER
	first := be[start]
	if first < 0x10 {
		dst[pos] = digits[first]
		pos += 1
	} else {
		dst[pos] = digits[first >> 4]
		dst[pos + 1] = digits[first & 0x0f]
		pos += 2
	}
	for i in start + 1 ..< 32 {
		byte := be[i]
		dst[pos] = digits[byte >> 4]
		dst[pos + 1] = digits[byte & 0x0f]
		pos += 2
	}
	return pos
}

@(private)
bundler_write_address_field :: proc(state: ^Bundler_Write_State, prefix: string, addr: types.Address) {
	bundler_write_string(state, prefix)
	local_addr := addr
	pos := bundler_write_hex(state.dst[state.pos:state.pos + 40], local_addr[:])
	state.pos += pos
	state.dst[state.pos] = '"'
	state.pos += 1
}

@(private)
bundler_write_bytes_field :: proc(state: ^Bundler_Write_State, prefix: string, data: []u8) {
	bundler_write_string(state, prefix)
	pos := bundler_write_hex(state.dst[state.pos:state.pos + len(data) * 2], data)
	state.pos += pos
	state.dst[state.pos] = '"'
	state.pos += 1
}

@(private)
bundler_write_quantity_field :: proc(state: ^Bundler_Write_State, prefix: string, value: types.U256) {
	bundler_write_string(state, prefix)
	pos := bundler_write_quantity(state.dst[state.pos:state.pos + bundler_quantity_len(value)], value)
	state.pos += pos
	state.dst[state.pos] = '"'
	state.pos += 1
}

@(private)
bundler_write_layout :: proc(layout: ^Bundler_Layout, op: ^User_Operation, dst: []u8) {
	state := Bundler_Write_State{dst = dst[:layout.size]}
	bundler_write_string(&state, "[{")
	bundler_write_address_field(&state, BUNDLER_PREFIX_SENDER, op.sender)
	bundler_write_quantity_field(&state, BUNDLER_PREFIX_NONCE, op.nonce)
	if layout.factory_present {
		if layout.factory_marker {
			bundler_write_string(&state, BUNDLER_PREFIX_FACTORY)
			bundler_write_string(&state, "7702")
			state.dst[state.pos] = '"'
			state.pos += 1
		} else {
			bundler_write_address_field(&state, BUNDLER_PREFIX_FACTORY, layout.factory)
		}
		bundler_write_bytes_field(&state, BUNDLER_PREFIX_FACTORY_DATA, layout.factory_data)
	}
	bundler_write_bytes_field(&state, BUNDLER_PREFIX_CALL_DATA, op.call_data)
	bundler_write_quantity_field(&state, BUNDLER_PREFIX_CALL_GAS, op.call_gas_limit)
	bundler_write_quantity_field(&state, BUNDLER_PREFIX_VERIFICATION_GAS, op.verification_gas_limit)
	bundler_write_quantity_field(&state, BUNDLER_PREFIX_PRE_VERIFICATION_GAS, op.pre_verification_gas)
	bundler_write_quantity_field(&state, BUNDLER_PREFIX_MAX_FEE, op.max_fee_per_gas)
	bundler_write_quantity_field(
		&state, BUNDLER_PREFIX_MAX_PRIORITY_FEE, op.max_priority_fee_per_gas,
	)
	if layout.paymaster_present {
		bundler_write_address_field(&state, BUNDLER_PREFIX_PAYMASTER, layout.paymaster)
		bundler_write_quantity_field(
			&state, BUNDLER_PREFIX_PAYMASTER_VERIFICATION_GAS,
			op.paymaster_verification_gas_limit,
		)
		bundler_write_quantity_field(
			&state, BUNDLER_PREFIX_PAYMASTER_POST_OP_GAS,
			op.paymaster_post_op_gas_limit,
		)
		bundler_write_bytes_field(&state, BUNDLER_PREFIX_PAYMASTER_DATA, layout.paymaster_data)
	}
	bundler_write_bytes_field(&state, BUNDLER_PREFIX_SIGNATURE, layout.signature)
	if layout.has_authorization && op.eip7702_auth != nil {
		bundler_7702_write_field(&state, op.eip7702_auth)
	}
	bundler_write_string(&state, "},\"0x")
	bundler_write_address_field(&state, "", op.entry_point)
	bundler_write_string(&state, "]")
}

// bundler_request_params_size returns the exact params-array JSON size for
// eth_estimateUserOperationGas or eth_sendUserOperation. It enforces
// user_operation_check_aa94, factory/paymaster pairing and stored EIP-7702
// authorization values; it never recovers an authority.
@(require_results)
bundler_request_params_size :: proc(
	method: Bundler_Request_Method,
	op: ^User_Operation,
	signature: []u8,
) -> (int, Bundler_Request_Error) {
	layout, err := bundler_request_layout(method, op, signature)
	if err != nil {
		return 0, err
	}
	return layout.size, nil
}

// bundler_request_params_buf writes the exact params array into dst. Sizing,
// validation and overlap checks all run before the first write, so errors
// leave dst untouched.
@(require_results)
bundler_request_params_buf :: proc(
	method: Bundler_Request_Method,
	op: ^User_Operation,
	signature: []u8,
	dst: []u8,
) -> ([]u8, Bundler_Request_Error) {
	layout, err := bundler_request_layout(method, op, signature)
	if err != nil {
		return nil, err
	}
	if len(dst) < layout.size {
		return nil, Bundler_Request_Error(Bundler_Codec_Error.Buffer_Too_Small)
	}
	if bundler_layout_aliases_dst(op, signature, dst, layout.size) {
		return nil, Bundler_Request_Error(Bundler_Codec_Error.Aliasing)
	}
	bundler_write_layout(&layout, op, dst)
	return dst[:layout.size], nil
}

@(require_results)
bundler_request_estimate_params_size :: proc(
	op: ^User_Operation,
	signature: []u8,
) -> (int, Bundler_Request_Error) {
	return bundler_request_params_size(.Estimate_User_Operation_Gas, op, signature)
}

@(require_results)
bundler_request_estimate_params_buf :: proc(
	op: ^User_Operation,
	signature: []u8,
	dst: []u8,
) -> ([]u8, Bundler_Request_Error) {
	return bundler_request_params_buf(.Estimate_User_Operation_Gas, op, signature, dst)
}

@(require_results)
bundler_request_send_params_size :: proc(
	op: ^User_Operation,
	signature: []u8,
) -> (int, Bundler_Request_Error) {
	return bundler_request_params_size(.Send_User_Operation, op, signature)
}

@(require_results)
bundler_request_send_params_buf :: proc(
	op: ^User_Operation,
	signature: []u8,
	dst: []u8,
) -> ([]u8, Bundler_Request_Error) {
	return bundler_request_params_buf(.Send_User_Operation, op, signature, dst)
}
