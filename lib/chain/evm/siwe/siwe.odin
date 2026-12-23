package siwe

import "base:runtime"
import "core:strings"
import types "onaz:chain/evm/types"

// EIP-4361 Sign-In with Ethereum message types and errors.
Error :: enum {
	None,
	Empty_Message,
	Invalid_Header,
	Invalid_Scheme,
	Invalid_Domain,
	Invalid_Address,
	Invalid_Statement,
	Invalid_Uri,
	Invalid_Version,
	Invalid_Chain_Id,
	Invalid_Nonce,
	Invalid_Time_Format,
	Invalid_Request_Id,
	Invalid_Resource,
	Invalid_Field,
	Trailing_Data,
	Alloc_Failed,
	Domain_Mismatch,
	Nonce_Mismatch,
	Scheme_Mismatch,
	Chain_Id_Mismatch,
	Address_Mismatch,
	Expired,
	Not_Yet_Valid,
	Invalid_Signature,
	Malformed_Response,
	Signature_Mismatch,
	Crypto_Error,
	Signer_Error,
	Random_Failed,
	Rpc_Error,
}

// Message is a complete EIP-4361 message. Required fields are plain
// strings/values; optional fields use Maybe so absent and present-empty
// values stay distinct for byte-exact formatting. Strings returned by
// parse are owned by the message; release them with message_destroy.
Message :: struct {
	scheme:          Maybe(string),
	domain:          string,
	address:         types.Address,
	statement:       Maybe(string),
	uri:             string,
	version:         string,
	chain_id:        u64,
	nonce:           string,
	issued_at:       string,
	expiration_time: Maybe(string),
	not_before:      Maybe(string),
	request_id:      Maybe(string),
	resources:       Maybe([]string),
}

// Verify_Options binds a message to the relying party's expected domain,
// nonce and optional context. Empty domain/nonce/scheme skip that check;
// Maybe fields are checked only when present.
Verify_Options :: struct {
	domain:   string,
	nonce:    string,
	scheme:   string,
	chain_id: Maybe(u64),
	address:  Maybe(types.Address),
}

// message_destroy releases every owned string/slice in msg and clears it.
// It is safe on a zero Message and nil pointer.
message_destroy :: proc(msg: ^Message, allocator := context.allocator) {
	if msg == nil {
		return
	}
	if v, ok := msg.scheme.?; ok {
		free_string(v, allocator)
	}
	free_string(msg.domain, allocator)
	if v, ok := msg.statement.?; ok {
		free_string(v, allocator)
	}
	free_string(msg.uri, allocator)
	free_string(msg.nonce, allocator)
	free_string(msg.issued_at, allocator)
	if v, ok := msg.expiration_time.?; ok {
		free_string(v, allocator)
	}
	if v, ok := msg.not_before.?; ok {
		free_string(v, allocator)
	}
	if v, ok := msg.request_id.?; ok {
		free_string(v, allocator)
	}
	if list, ok := msg.resources.?; ok {
		destroy_string_list(list, allocator)
	}
	msg^ = {}
}

@(private)
free_string :: proc(s: string, allocator: runtime.Allocator) {
	if len(s) > 0 {
		delete(s, allocator)
	}
}

@(private)
destroy_string_list :: proc(list: []string, allocator: runtime.Allocator) {
	for item in list {
		free_string(item, allocator)
	}
	if len(list) > 0 {
		delete(list, allocator)
	}
}

@(private, require_results)
clone_string :: proc(s: string, allocator := context.allocator) -> (string, Error) {
	if len(s) == 0 {
		return "", .None
	}
	out, aerr := strings.clone(s, allocator)
	if aerr != nil {
		return "", .Alloc_Failed
	}
	return out, .None
}
