// Sans-I/O SSH user authentication (RFC 4252 and RFC 4256): client
// writers that frame requests through the transport, server request
// handling driven by caller callbacks, and reply parsing.
package ssh

// Auth_Method names one SSH userauth method.
Auth_Method :: enum u8 {
	None,
	Public_Key,
	Password,
	Keyboard_Interactive,
}

// Auth_State tracks a userauth exchange on either side.
Auth_State :: enum u8 {
	Idle,
	Service_Requested,
	Authenticating,
	Authenticated,
	Failed,
}

// Client_Auth_Kind selects the high-tier client authentication method.
Client_Auth_Kind :: enum u8 {
	None,
	Password,
	Public_Key,
}

// Client_Auth carries one high-tier client credential.
Client_Auth :: struct {
	kind:        Client_Auth_Kind,
	password:    string,
	private_key: ^Private_Key,
	algorithm:   string,
}

// Kbd_Prompt is one keyboard-interactive challenge prompt.
Kbd_Prompt :: struct {
	text: string,
	echo: bool,
}

// Kbd_Action is the server keyboard-interactive callback decision.
Kbd_Action :: enum u8 {
	Fail,
	More,
	Success,
}

// Kbd_Interactive_Request is the challenge a callback asks the server to send.
Kbd_Interactive_Request :: struct {
	name:        string,
	instruction: string,
	prompts:     []Kbd_Prompt,
}

// Kbd_Interactive_Callback receives the client responses (nil on the first
// round) and returns the next challenge or a final decision.
Kbd_Interactive_Callback :: proc(
	user: []u8,
	responses: [][]u8,
	user_data: rawptr,
) -> (Kbd_Action, Kbd_Interactive_Request)

// Server_Auth_Callbacks supplies every authentication decision; the package
// never spawns shells, reads passwd files or runs OS authentication itself.
Server_Auth_Callbacks :: struct {
	user_data:       rawptr,
	allow_none:      bool,
	check_password:  proc(user, password: []u8, user_data: rawptr) -> bool,
	check_pubkey:    proc(user: []u8, pub: ^Public_Key, user_data: rawptr) -> bool,
	kbd_interactive: Kbd_Interactive_Callback,
}

// Server_Auth holds the server-side userauth state for one connection.
Server_Auth :: struct {
	callbacks:   Server_Auth_Callbacks,
	state:       Auth_State,
	kbd_active:  bool,
	initialized: bool,
	user_buf:    [MAX_AUTH_USER]u8,
	user_len:    int,
}

MAX_AUTH_USER :: 256
MAX_AUTH_PROMPTS :: 16
MAX_AUTH_KBD_RESPONSES :: 32
AUTH_SERVICE_USERAUTH :: "ssh-userauth"
AUTH_SERVICE_CONNECTION :: "ssh-connection"

// Auth_Reply_Kind classifies a parsed server userauth reply.
Auth_Reply_Kind :: enum u8 {
	None,
	Success,
	Failure,
	Public_Key_OK,
	Info_Request,
	Banner,
}

// Auth_Prompt is one borrowed keyboard-interactive prompt.
Auth_Prompt :: struct {
	prompt: []u8,
	echo:   bool,
}

// Auth_Reply holds one parsed server userauth reply; slices borrow the packet.
Auth_Reply :: struct {
	kind:         Auth_Reply_Kind,
	methods:      []u8,
	partial:      bool,
	algorithm:    []u8,
	key_blob:     []u8,
	message:      []u8,
	name:         []u8,
	instruction:  []u8,
	prompts:      [MAX_AUTH_PROMPTS]Auth_Prompt,
	prompt_count: int,
}

@(private, require_results)
read_string_strict :: proc(r: ^Wire_Reader) -> ([]u8, Error) {
	s, err := reader_string(r)
	if err != .None {
		return nil, .Protocol_Error
	}
	return s, .None
}

@(private, require_results)
read_u32_strict :: proc(r: ^Wire_Reader) -> (u32, Error) {
	v, err := reader_u32(r)
	if err != .None {
		return 0, .Protocol_Error
	}
	return v, .None
}

@(private, require_results)
read_bool_strict :: proc(r: ^Wire_Reader) -> (bool, Error) {
	v, err := reader_bool(r)
	if err != .None {
		return false, .Protocol_Error
	}
	return v, .None
}

@(private, require_results)
read_name_list_strict :: proc(r: ^Wire_Reader) -> ([]u8, Error) {
	list, err := reader_name_list(r)
	if err != .None {
		return nil, .Protocol_Error
	}
	return list, .None
}

@(private, require_results)
read_end_strict :: proc(r: ^Wire_Reader) -> Error {
	if reader_remaining(r) != 0 {
		return .Protocol_Error
	}
	return .None
}

@(private, require_results)
pubkey_alg_matches_kind :: proc(algorithm: string, kind: Key_Type) -> bool {
	switch kind {
	case .Ed25519:
		return algorithm == SIG_ALG_ED25519
	case .ECDSA_P256:
		return algorithm == SIG_ALG_ECDSA_P256
	case .ECDSA_P384:
		return algorithm == SIG_ALG_ECDSA_P384
	case .RSA:
		return algorithm == "ssh-rsa" || algorithm == SIG_ALG_RSA_SHA2_256 ||
			algorithm == SIG_ALG_RSA_SHA2_512
	}
	return false
}

@(private, require_results)
pubkey_request_algorithm :: proc(pub: ^Public_Key, algorithm: string) -> (string, Error) {
	if pub == nil || !pub.valid {
		return "", .Invalid_Key
	}
	if len(algorithm) != 0 {
		if !pubkey_alg_matches_kind(algorithm, pub.kind) {
			return "", .Unsupported_Algorithm
		}
		return algorithm, .None
	}
	switch pub.kind {
	case .Ed25519:
		return SIG_ALG_ED25519, .None
	case .ECDSA_P256:
		return SIG_ALG_ECDSA_P256, .None
	case .ECDSA_P384:
		return SIG_ALG_ECDSA_P384, .None
	case .RSA:
		return SIG_ALG_RSA_SHA2_512, .None
	}
	return "", .Invalid_Key
}

// auth_request_service writes SSH_MSG_SERVICE_REQUEST for service.
@(require_results)
auth_request_service :: proc(t: ^Transport, send_buf: []u8, service: string = AUTH_SERVICE_USERAUTH) -> (written: int, err: Error) {
	payload: [512]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	writer_u8(&w, SSH_MSG_SERVICE_REQUEST) or_return
	writer_string_str(&w, service) or_return
	return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
}

// auth_try_none writes a "none" userauth request.
@(require_results)
auth_try_none :: proc(t: ^Transport, send_buf: []u8, user: string) -> (written: int, err: Error) {
	payload: [2048]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	writer_u8(&w, SSH_MSG_USERAUTH_REQUEST) or_return
	writer_string_str(&w, user) or_return
	writer_string_str(&w, AUTH_SERVICE_CONNECTION) or_return
	writer_string_str(&w, "none") or_return
	return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
}

// auth_try_password writes a password userauth request; a non-empty
// new_password requests a password change.
@(require_results)
auth_try_password :: proc(
	t: ^Transport,
	send_buf: []u8,
	user: string,
	password: string,
	new_password: string = "",
) -> (written: int, err: Error) {
	payload: [4096]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	writer_u8(&w, SSH_MSG_USERAUTH_REQUEST) or_return
	writer_string_str(&w, user) or_return
	writer_string_str(&w, AUTH_SERVICE_CONNECTION) or_return
	writer_string_str(&w, "password") or_return
	writer_bool(&w, len(new_password) != 0) or_return
	writer_string_str(&w, password) or_return
	if len(new_password) != 0 {
		writer_string_str(&w, new_password) or_return
	}
	return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
}

// auth_try_keyboard_interactive writes a keyboard-interactive request.
@(require_results)
auth_try_keyboard_interactive :: proc(
	t: ^Transport,
	send_buf: []u8,
	user: string,
	language: string = "",
	submethods: string = "",
) -> (written: int, err: Error) {
	payload: [2048]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	writer_u8(&w, SSH_MSG_USERAUTH_REQUEST) or_return
	writer_string_str(&w, user) or_return
	writer_string_str(&w, AUTH_SERVICE_CONNECTION) or_return
	writer_string_str(&w, "keyboard-interactive") or_return
	writer_string_str(&w, language) or_return
	writer_string_str(&w, submethods) or_return
	return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
}

// auth_try_pubkey_query writes a publickey query (boolean FALSE).
@(require_results)
auth_try_pubkey_query :: proc(
	t: ^Transport,
	send_buf: []u8,
	user: string,
	pub: ^Public_Key,
	algorithm: string = "",
) -> (written: int, err: Error) {
	alg, aerr := pubkey_request_algorithm(pub, algorithm)
	if aerr != .None {
		return 0, aerr
	}
	blob: [MAX_PUBLIC_KEY_BLOB]u8 = {}
	blob_len, berr := public_key_serialize(pub, blob[:])
	if berr != .None {
		return 0, berr
	}
	payload: [4096]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	writer_u8(&w, SSH_MSG_USERAUTH_REQUEST) or_return
	writer_string_str(&w, user) or_return
	writer_string_str(&w, AUTH_SERVICE_CONNECTION) or_return
	writer_string_str(&w, "publickey") or_return
	writer_bool(&w, false) or_return
	writer_string_str(&w, alg) or_return
	writer_string(&w, blob[:blob_len]) or_return
	return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
}

// auth_build_pubkey_prefix writes the signed-request prefix shared by the
// client signer and the server verifier.
@(private, require_results)
auth_build_pubkey_prefix :: proc(
	w: ^Wire_Writer,
	user: string,
	alg: string,
	key_blob: []u8,
	with_signature_flag: bool,
) -> Error {
	writer_u8(w, SSH_MSG_USERAUTH_REQUEST) or_return
	writer_string_str(w, user) or_return
	writer_string_str(w, AUTH_SERVICE_CONNECTION) or_return
	writer_string_str(w, "publickey") or_return
	writer_bool(w, with_signature_flag) or_return
	writer_string_str(w, alg) or_return
	writer_string(w, key_blob) or_return
	return .None
}

// auth_try_pubkey_sign writes a signed publickey userauth request.
@(require_results)
auth_try_pubkey_sign :: proc(
	t: ^Transport,
	send_buf: []u8,
	user: string,
	priv: ^Private_Key,
	algorithm: string = "",
) -> (written: int, err: Error) {
	if t == nil || !t.initialized {
		return 0, .Invalid_State
	}
	if priv == nil || !priv.valid {
		return 0, .Invalid_Key
	}
	pub, perr := private_key_public(priv)
	if perr != .None {
		return 0, perr
	}
	alg, aerr := pubkey_request_algorithm(&pub, algorithm)
	if aerr != .None {
		return 0, aerr
	}
	blob: [MAX_PUBLIC_KEY_BLOB]u8 = {}
	blob_len, berr := public_key_serialize(&pub, blob[:])
	if berr != .None {
		return 0, berr
	}
	payload: [8192]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	if e := auth_build_pubkey_prefix(&w, user, alg, blob[:blob_len], true); e != .None {
		return 0, e
	}
	prefix_len := writer_len(&w)
	signed: [8192]u8 = {}
	sw: Wire_Writer
	writer_init(&sw, signed[:])
	writer_string(&sw, t.session_id[:t.session_id_len]) or_return
	writer_bytes(&sw, payload[:prefix_len]) or_return
	sig: [1024]u8 = {}
	sig_len, serr := sign(priv, alg, signed[:writer_len(&sw)], sig[:])
	if serr != .None {
		return 0, serr
	}
	writer_string(&w, sig[:sig_len]) or_return
	return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
}

// auth_reply_kbd_interactive writes SSH_MSG_USERAUTH_INFO_RESPONSE.
@(require_results)
auth_reply_kbd_interactive :: proc(t: ^Transport, send_buf: []u8, responses: []string) -> (written: int, err: Error) {
	if len(responses) > MAX_AUTH_KBD_RESPONSES {
		return 0, .Invalid_Argument
	}
	payload: [4096]u8 = {}
	w: Wire_Writer
	writer_init(&w, payload[:])
	writer_u8(&w, SSH_MSG_USERAUTH_INFO_RESPONSE) or_return
	writer_u32(&w, u32(len(responses))) or_return
	for response in responses {
		writer_string_str(&w, response) or_return
	}
	return transport_write_packet(t, send_buf, payload[:writer_len(&w)])
}

@(private, require_results)
auth_parse_info_request :: proc(r: ^Wire_Reader, payload_start: int, reply: ^Auth_Reply) -> Error {
	// The first two strings were already read as name/instruction by the
	// caller branch; this helper parses the full payload from the start.
	rd: Wire_Reader
	reader_init(&rd, r.data[payload_start:])
	reply.name = read_string_strict(&rd) or_return
	reply.instruction = read_string_strict(&rd) or_return
	_ = read_string_strict(&rd) or_return
	count, cerr := read_u32_strict(&rd)
	if cerr != .None {
		return cerr
	}
	if count > MAX_AUTH_PROMPTS {
		return .Protocol_Error
	}
	for i in 0 ..< int(count) {
		p, perr := read_string_strict(&rd)
		if perr != .None {
			return perr
		}
		echo, eerr := read_bool_strict(&rd)
		if eerr != .None {
			return eerr
		}
		reply.prompts[i] = Auth_Prompt{prompt = p, echo = echo}
	}
	reply.prompt_count = int(count)
	reply.kind = .Info_Request
	return read_end_strict(&rd)
}

// auth_parse_reply parses a server userauth reply message payload (without
// the leading message-type byte, which is passed as msg_type).
@(require_results)
auth_parse_reply :: proc(msg_type: u8, payload: []u8, reply: ^Auth_Reply) -> Error {
	if reply == nil {
		return .Invalid_Argument
	}
	reply^ = {}
	switch msg_type {
	case SSH_MSG_USERAUTH_SUCCESS:
		reply.kind = .Success
		rd: Wire_Reader
		reader_init(&rd, payload)
		return read_end_strict(&rd)
	case SSH_MSG_USERAUTH_FAILURE:
		rd: Wire_Reader
		reader_init(&rd, payload)
		methods, merr := read_name_list_strict(&rd)
		if merr != .None {
			return merr
		}
		partial, perr := read_bool_strict(&rd)
		if perr != .None {
			return perr
		}
		if e := read_end_strict(&rd); e != .None {
			return e
		}
		reply.kind = .Failure
		reply.methods = methods
		reply.partial = partial
		return .None
	case SSH_MSG_USERAUTH_BANNER:
		rd: Wire_Reader
		reader_init(&rd, payload)
		msg, merr := read_string_strict(&rd)
		if merr != .None {
			return merr
		}
		_, lerr := read_string_strict(&rd)
		if lerr != .None {
			return lerr
		}
		if e := read_end_strict(&rd); e != .None {
			return e
		}
		reply.kind = .Banner
		reply.message = msg
		return .None
	case SSH_MSG_USERAUTH_PK_OK:
		rd: Wire_Reader
		reader_init(&rd, payload)
		first, ferr := read_string_strict(&rd)
		if ferr != .None {
			return ferr
		}
		second, serr := read_string_strict(&rd)
		if serr != .None {
			return serr
		}
		if reader_remaining(&rd) == 0 {
			reply.kind = .Public_Key_OK
			reply.algorithm = first
			reply.key_blob = second
			return .None
		}
		return auth_parse_info_request(&rd, 0, reply)
	case:
		return .Protocol_Error
	}
}
