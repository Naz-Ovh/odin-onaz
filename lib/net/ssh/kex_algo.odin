// SSH KEXINIT proposal parsing and algorithm negotiation.
package ssh

// parse_kexinit_payload parses a complete KEXINIT message payload (including
// the leading SSH_MSG_KEXINIT byte).
@(require_results)
parse_kexinit_payload :: proc(payload: []u8) -> (Kex_Proposals, Error) {
	p: Kex_Proposals = {}
	if len(payload) < 1 || payload[0] != SSH_MSG_KEXINIT {
		return p, .Protocol_Error
	}
	r: Wire_Reader
	reader_init(&r, payload[1:])
	_, cerr := reader_take(&r, 16)
	if cerr != .None {
		return p, .Protocol_Error
	}
	fields := [10]^[]u8{
		&p.kex, &p.host_key, &p.enc_c2s, &p.enc_s2c, &p.mac_c2s, &p.mac_s2c,
		&p.comp_c2s, &p.comp_s2c, &p.lang_c2s, &p.lang_s2c,
	}
	for f in fields {
		v, err := reader_name_list(&r)
		if err != .None {
			return p, .Protocol_Error
		}
		f^ = v
	}
	follows, ferr := reader_bool(&r)
	if ferr != .None {
		return p, .Protocol_Error
	}
	reserved, rerr := reader_u32(&r)
	if rerr != .None || reader_expect_end(&r) != .None {
		return p, .Protocol_Error
	}
	p.first_kex_follows = follows
	p.reserved = reserved
	return p, .None
}

// negotiate_kex selects the first client-preferred algorithm for every
// category, negotiating c2s and s2c directions independently.
@(require_results)
negotiate_kex :: proc(client, server, peer: ^Kex_Proposals, initial: bool) -> (Kex_Negotiated, Error) {
	n: Kex_Negotiated = {}
	pos := 0
	for {
		name, ok := next_name(client.kex, &pos)
		if !ok {
			break
		}
		if m, mok := kex_method_from_name(string(name)); mok && name_list_contains(server.kex, string(name)) {
			n.method = m
			break
		}
	}
	if n.method == .None {
		return n, .Unsupported_Algorithm
	}
	pos = 0
	for {
		name, ok := next_name(client.host_key, &pos)
		if !ok {
			break
		}
		if a, aok := host_key_alg_from_name(string(name)); aok && name_list_contains(server.host_key, string(name)) {
			n.host_key_alg = a
			break
		}
	}
	if n.host_key_alg == .None {
		return n, .Unsupported_Algorithm
	}
	n.cipher_c2s = choose_cipher(client.enc_c2s, server.enc_c2s)
	n.cipher_s2c = choose_cipher(client.enc_s2c, server.enc_s2c)
	if n.cipher_c2s == .None || n.cipher_s2c == .None {
		return n, .Unsupported_Algorithm
	}
	if cipher_is_aead(n.cipher_c2s) {
		n.mac_c2s = .None
	} else {
		n.mac_c2s = choose_mac(client.mac_c2s, server.mac_c2s)
		if n.mac_c2s == .None {
			return n, .Unsupported_Algorithm
		}
	}
	if cipher_is_aead(n.cipher_s2c) {
		n.mac_s2c = .None
	} else {
		n.mac_s2c = choose_mac(client.mac_s2c, server.mac_s2c)
		if n.mac_s2c == .None {
			return n, .Unsupported_Algorithm
		}
	}
	if !name_list_contains(client.comp_c2s, "none") || !name_list_contains(server.comp_c2s, "none") ||
		!name_list_contains(client.comp_s2c, "none") || !name_list_contains(server.comp_s2c, "none") {
		return n, .Unsupported_Algorithm
	}
	n.strict_kex = initial &&
		name_list_contains(client.kex, KEX_STRICT_C) &&
		name_list_contains(server.kex, KEX_STRICT_S)
	if peer.first_kex_follows {
		kex_first := name_list_first(peer.kex)
		hk_first := name_list_first(peer.host_key)
		if string(kex_first) != kex_method_name(n.method) || string(hk_first) != host_key_alg_name(n.host_key_alg) {
			n.skip_first_packet = true
		}
	}
	return n, .None
}

@(private, require_results)
next_name :: proc(list: []u8, pos: ^int) -> ([]u8, bool) {
	if pos^ >= len(list) {
		return nil, false
	}
	start := pos^
	for pos^ < len(list) && list[pos^] != ',' {
		pos^ += 1
	}
	name := list[start:pos^]
	if pos^ < len(list) {
		pos^ += 1
	}
	return name, true
}

@(private, require_results)
choose_cipher :: proc(client_list, server_list: []u8) -> Cipher_Kind {
	pos := 0
	for {
		name, ok := next_name(client_list, &pos)
		if !ok {
			break
		}
		if k, kok := cipher_kind_from_name(string(name)); kok && k != .None && name_list_contains(server_list, string(name)) {
			return k
		}
	}
	return .None
}

@(private, require_results)
choose_mac :: proc(client_list, server_list: []u8) -> Mac_Kind {
	pos := 0
	for {
		name, ok := next_name(client_list, &pos)
		if !ok {
			break
		}
		if k, kok := mac_kind_from_name(string(name)); kok && k != .None && name_list_contains(server_list, string(name)) {
			return k
		}
	}
	return .None
}

// name_list_contains reports whether list contains the exact SSH name.
@(require_results)
name_list_contains :: proc(list: []u8, name: string) -> bool {
	if len(list) == 0 || len(name) == 0 {
		return false
	}
	start := 0
	for i in 0 ..= len(list) {
		if i != len(list) && list[i] != ',' {
			continue
		}
		if slice_equals_str(list[start:i], name) {
			return true
		}
		start = i + 1
	}
	return false
}

@(private, require_results)
name_list_first :: proc(list: []u8) -> []u8 {
	for i in 0 ..< len(list) {
		if list[i] == ',' {
			return list[:i]
		}
	}
	return list
}

@(private, require_results)
slice_equals_str :: proc(b: []u8, s: string) -> bool {
	if len(b) != len(s) {
		return false
	}
	for i in 0 ..< len(b) {
		if b[i] != s[i] {
			return false
		}
	}
	return true
}
