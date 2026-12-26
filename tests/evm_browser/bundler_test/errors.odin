#+build js
package main

import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Error_Record is the JS-visible flattened view of the last owned error.
Error_Record :: struct {
	kind:    i32,
	variant: i32,
	code:    i64,
	message: string,
	data:    string,
}

@(private)
bt_clear_error :: proc(s: ^Test_State) {
	switch s.error_source {
	case 1:
		client.bundler_error_destroy(&s.bundler_error, s.alloc)
	case 2:
		client.error_destroy(&s.client_error, s.alloc)
	case 0:
	}
	s.error_source = 0
	s.bundler_error = nil
	s.client_error = nil
	s.last_error = {}
}

@(private, require_results)
bt_describe_bundler_error :: proc(err: client.Bundler_Error) -> Error_Record {
	rec: Error_Record
	if err == nil {
		return rec
	}
	switch v in err {
	case client.Bundler_Client_Error:
		rec.kind = 1
		rec.variant = i32(v)
	case client.Bundler_Codec_Error:
		rec.kind = 2
		rec.variant = i32(v)
	case client.User_Operation_Error:
		rec.kind = 3
		rec.variant = i32(v)
	case client.Bundler_Gas_Error:
		rec.kind = 4
		rec.variant = i32(v)
	case rpc.Rpc_Error:
		rec.kind = 5
		rec.code = v.code
		rec.message = v.message
		rec.data = v.data
	case rpc.Transport_Error:
		rec.kind = 6
		rec.variant = i32(v)
	case rpc.Decode_Error:
		rec.kind = 7
		rec.variant = i32(v)
	}
	return rec
}

@(private, require_results)
bt_describe_client_error :: proc(err: client.Error) -> Error_Record {
	rec: Error_Record
	if err == nil {
		return rec
	}
	switch v in err {
	case client.Client_Error:
		rec.kind = 8
		rec.variant = i32(v)
	case client.Eip1193_Error:
		rec.kind = 9
		rec.code = v.code
		rec.message = v.message
	case client.Revert:
		rec.kind = 10
	case rpc.Transport_Error:
		rec.kind = 6
		rec.variant = i32(v)
	case rpc.Rpc_Error:
		rec.kind = 5
		rec.code = v.code
		rec.message = v.message
		rec.data = v.data
	case rpc.Decode_Error:
		rec.kind = 7
		rec.variant = i32(v)
	case tx.Error:
		rec.kind = 11
		rec.variant = i32(v)
	case signer.Error:
		rec.kind = 12
		rec.variant = i32(v)
	case abi.Error:
		rec.kind = 13
		rec.variant = i32(v)
	case types.Error:
		rec.kind = 14
		rec.variant = i32(v)
	}
	return rec
}

@(private)
bt_record_bundler_error :: proc(s: ^Test_State, err: client.Bundler_Error) {
	bt_clear_error(s)
	if err == nil {
		return
	}
	s.bundler_error = err
	s.error_source = 1
	s.last_error = bt_describe_bundler_error(err)
}

@(private)
bt_record_client_error :: proc(s: ^Test_State, err: client.Error) {
	bt_clear_error(s)
	if err == nil {
		return
	}
	s.client_error = err
	s.error_source = 2
	s.last_error = bt_describe_client_error(err)
}

@(private, require_results)
bt_own_client_from_rpc :: proc(err: rpc.Error) -> client.Error {
	if err == nil {
		return nil
	}
	switch v in err {
	case rpc.Transport_Error:
		return client.Error(v)
	case rpc.Rpc_Error:
		return client.Error(v)
	case rpc.Decode_Error:
		return client.Error(v)
	}
	return client.Client_Error.Internal
}

@(export, link_name="bt_last_error_class")
bt_last_error_class :: proc() -> i32 {
	return test_state.last_error.kind
}

@(export, link_name="bt_last_error_variant")
bt_last_error_variant :: proc() -> i32 {
	return test_state.last_error.variant
}

@(export, link_name="bt_last_error_code")
bt_last_error_code :: proc() -> i64 {
	return test_state.last_error.code
}

@(export, link_name="bt_last_error_message_ptr")
bt_last_error_message_ptr :: proc() -> u32 {
	if len(test_state.last_error.message) == 0 {
		return 0
	}
	return u32(uintptr(raw_data(test_state.last_error.message)))
}

@(export, link_name="bt_last_error_message_len")
bt_last_error_message_len :: proc() -> i32 {
	return i32(len(test_state.last_error.message))
}

@(export, link_name="bt_last_error_data_ptr")
bt_last_error_data_ptr :: proc() -> u32 {
	if len(test_state.last_error.data) == 0 {
		return 0
	}
	return u32(uintptr(raw_data(test_state.last_error.data)))
}

@(export, link_name="bt_last_error_data_len")
bt_last_error_data_len :: proc() -> i32 {
	return i32(len(test_state.last_error.data))
}
