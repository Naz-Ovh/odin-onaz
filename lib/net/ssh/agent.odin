// Sans-I/O OpenSSH ssh-agent client wire codec (PROTOCOL.agent):
// length-prefixed identity listing and sign request/response messages.
package ssh

// Agent message type bytes (draft-miller-ssh-agent / PROTOCOL.agent).
SSH_AGENT_FAILURE :: u8(5)
SSH_AGENT_SUCCESS :: u8(6)
SSH_AGENTC_REQUEST_IDENTITIES :: u8(11)
SSH_AGENT_IDENTITIES_ANSWER :: u8(12)
SSH_AGENTC_SIGN_REQUEST :: u8(13)
SSH_AGENT_SIGN_RESPONSE :: u8(14)

// Sign-request flags for RSA SHA-2 signature selection.
SSH_AGENT_RSA_SHA2_256 :: u32(2)
SSH_AGENT_RSA_SHA2_512 :: u32(4)

MAX_AGENT_IDENTITIES :: 64

// Agent_Identity is one borrowed identity entry from an agent answer.
Agent_Identity :: struct {
	key_blob: []u8,
	comment:  []u8,
}

// Agent_Identities holds parsed identities; slices borrow the answer message.
Agent_Identities :: struct {
	count:      int,
	identities: [MAX_AGENT_IDENTITIES]Agent_Identity,
}

// agent_write_request_identities writes a length-prefixed request-identities
// message (5 bytes: uint32 length 1, byte 11).
@(require_results)
agent_write_request_identities :: proc(out: []u8) -> (written: int, err: Error) {
	w: Wire_Writer
	writer_init(&w, out)
	writer_u32(&w, 1) or_return
	writer_u8(&w, SSH_AGENTC_REQUEST_IDENTITIES) or_return
	return writer_len(&w), .None
}

// agent_write_sign_request writes a length-prefixed sign request for
// key_blob and data with the given agent flags.
@(require_results)
agent_write_sign_request :: proc(
	out: []u8,
	key_blob: []u8,
	data: []u8,
	flags: u32,
) -> (written: int, err: Error) {
	body_len := u64(1) + 4 + u64(len(key_blob)) + 4 + u64(len(data)) + 4
	if body_len > u64(max(u32)) {
		return 0, .Invalid_Argument
	}
	w: Wire_Writer
	writer_init(&w, out)
	writer_u32(&w, u32(body_len)) or_return
	writer_u8(&w, SSH_AGENTC_SIGN_REQUEST) or_return
	writer_string(&w, key_blob) or_return
	writer_string(&w, data) or_return
	writer_u32(&w, flags) or_return
	return writer_len(&w), .None
}

@(private, require_results)
agent_frame_payload :: proc(msg: []u8) -> (payload: []u8, err: Error) {
	if len(msg) < 4 {
		return nil, .Need_More_Data
	}
	r: Wire_Reader
	reader_init(&r, msg)
	length, lerr := reader_u32(&r)
	if lerr != .None {
		return nil, .Need_More_Data
	}
	if length == 0 {
		return nil, .Protocol_Error
	}
	if u64(length) > u64(len(msg) - 4) {
		return nil, .Need_More_Data
	}
	return msg[4:4 + int(length)], .None
}

// agent_parse_identities_answer parses a length-prefixed
// SSH_AGENT_IDENTITIES_ANSWER into borrowed entries in out.
@(require_results)
agent_parse_identities_answer :: proc(msg: []u8, out: ^Agent_Identities) -> Error {
	if out == nil {
		return .Invalid_Argument
	}
	out^ = {}
	payload, ferr := agent_frame_payload(msg)
	if ferr != .None {
		return ferr
	}
	if len(payload) < 1 {
		return .Protocol_Error
	}
	if payload[0] == SSH_AGENT_FAILURE {
		return .Agent_Error
	}
	if payload[0] != SSH_AGENT_IDENTITIES_ANSWER {
		return .Agent_Error
	}
	r: Wire_Reader
	reader_init(&r, payload[1:])
	count, cerr := read_u32_strict(&r)
	if cerr != .None {
		return cerr
	}
	if count > MAX_AGENT_IDENTITIES {
		return .Protocol_Error
	}
	for i in 0 ..< int(count) {
		blob, berr := read_string_strict(&r)
		if berr != .None {
			return berr
		}
		comment, merr := read_string_strict(&r)
		if merr != .None {
			return merr
		}
		out.identities[i] = Agent_Identity{key_blob = blob, comment = comment}
	}
	out.count = int(count)
	return read_end_strict(&r)
}

// agent_parse_sign_response parses a length-prefixed SSH_AGENT_SIGN_RESPONSE
// and returns the borrowed signature blob (algorithm string + signature).
@(require_results)
agent_parse_sign_response :: proc(msg: []u8) -> (signature: []u8, err: Error) {
	payload, ferr := agent_frame_payload(msg)
	if ferr != .None {
		return nil, ferr
	}
	if len(payload) < 1 {
		return nil, .Protocol_Error
	}
	if payload[0] == SSH_AGENT_FAILURE {
		return nil, .Agent_Error
	}
	if payload[0] != SSH_AGENT_SIGN_RESPONSE {
		return nil, .Agent_Error
	}
	r: Wire_Reader
	reader_init(&r, payload[1:])
	sig, serr := read_string_strict(&r)
	if serr != .None {
		return nil, serr
	}
	if e := read_end_strict(&r); e != .None {
		return nil, e
	}
	return sig, .None
}
