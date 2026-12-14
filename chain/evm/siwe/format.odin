package siwe

import "core:strconv"
import "core:strings"
import types "onaz:chain/evm/types"

@(private, require_results)
validate_message :: proc(msg: Message) -> Error {
	if len(msg.domain) == 0 || !valid_authority(msg.domain) {
		return .Invalid_Domain
	}
	if s, has := msg.scheme.?; has {
		if !valid_scheme(s) {
			return .Invalid_Scheme
		}
	}
	if msg.version != "1" {
		return .Invalid_Version
	}
	if !valid_nonce(msg.nonce) {
		return .Invalid_Nonce
	}
	if _, ok := parse_date_time(msg.issued_at); !ok {
		return .Invalid_Time_Format
	}
	if stmt, has := msg.statement.?; has {
		if !valid_statement(stmt) {
			return .Invalid_Statement
		}
	}
	if !valid_uri(msg.uri) {
		return .Invalid_Uri
	}
	if exp, has := msg.expiration_time.?; has {
		if _, ok := parse_date_time(exp); !ok {
			return .Invalid_Time_Format
		}
	}
	if nb, has := msg.not_before.?; has {
		if _, ok := parse_date_time(nb); !ok {
			return .Invalid_Time_Format
		}
	}
	if rid, has := msg.request_id.?; has {
		if !valid_request_id(rid) {
			return .Invalid_Request_Id
		}
	}
	if resources, has := msg.resources.?; has {
		for r in resources {
			if !valid_uri(r) {
				return .Invalid_Resource
			}
		}
	}
	return .None
}

// format renders a Message as the byte-exact EIP-4361 text. It validates
// every field first and returns an owned string allocated with allocator.
@(require_results)
format :: proc(msg: Message, allocator := context.allocator) -> (string, Error) {
	if err := validate_message(msg); err != .None {
		return "", err
	}
	b, berr := strings.builder_make(allocator)
	if berr != nil {
		return "", .Alloc_Failed
	}
	ok := false
	defer if !ok {
		strings.builder_destroy(&b)
	}
	if scheme, has := msg.scheme.?; has {
		strings.write_string(&b, scheme)
		strings.write_string(&b, "://")
	}
	strings.write_string(&b, msg.domain)
	strings.write_string(&b, HEADER_SUFFIX)
	strings.write_byte(&b, '\n')
	addr_buf: [42]u8
	strings.write_string(&b, types.address_to_checksum_buf(msg.address, &addr_buf))
	strings.write_byte(&b, '\n')
	if statement, has := msg.statement.?; has {
		strings.write_byte(&b, '\n')
		strings.write_string(&b, statement)
		strings.write_string(&b, "\n\n")
	} else {
		strings.write_string(&b, "\n\n")
	}
	strings.write_string(&b, "URI: ")
	strings.write_string(&b, msg.uri)
	strings.write_byte(&b, '\n')
	strings.write_string(&b, "Version: ")
	strings.write_string(&b, msg.version)
	strings.write_byte(&b, '\n')
	strings.write_string(&b, "Chain ID: ")
	id_buf: [24]u8
	id_str, _ := strconv.write_uint(id_buf[:], msg.chain_id, 10)
	strings.write_string(&b, id_str)
	strings.write_byte(&b, '\n')
	strings.write_string(&b, "Nonce: ")
	strings.write_string(&b, msg.nonce)
	strings.write_byte(&b, '\n')
	strings.write_string(&b, "Issued At: ")
	strings.write_string(&b, msg.issued_at)
	write_optional_fields(&b, msg)
	ok = true
	return strings.to_string(b), .None
}

@(private)
write_optional_fields :: proc(b: ^strings.Builder, msg: Message) {
	if exp, has := msg.expiration_time.?; has {
		strings.write_string(b, "\nExpiration Time: ")
		strings.write_string(b, exp)
	}
	if nb, has := msg.not_before.?; has {
		strings.write_string(b, "\nNot Before: ")
		strings.write_string(b, nb)
	}
	if rid, has := msg.request_id.?; has {
		strings.write_string(b, "\nRequest ID: ")
		strings.write_string(b, rid)
	}
	if resources, has := msg.resources.?; has {
		strings.write_string(b, "\nResources:")
		for r in resources {
			strings.write_string(b, "\n- ")
			strings.write_string(b, r)
		}
	}
}
