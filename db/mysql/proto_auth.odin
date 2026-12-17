package mysql

import tls "onaz:crypto/tls"

@(private)
parse_ok_packet :: proc(data: []u8) -> (ok: OK_Packet, valid: bool) {
	if len(data) < 1 || data[0] != 0x00 {
		return {}, false
	}
	pos := 1
	affected, an, aok := read_lenenc_int(data[pos:])
	if !aok { return {}, false }
	pos += an
	last, ln, lok := read_lenenc_int(data[pos:])
	if !lok { return {}, false }
	pos += ln
	if len(data) - pos < 4 { return {}, false }
	status, _ := read_u16_le(data[pos:pos + 2])
	warnings, _ := read_u16_le(data[pos + 2:pos + 4])
	pos += 4
	ok.affected_rows = affected
	ok.last_insert_id = last
	ok.status_flags = status
	ok.warnings = warnings
	if pos < len(data) {
		ok.info = string(data[pos:])
	}
	return ok, true
}

@(private)
parse_err_packet :: proc(data: []u8) -> (e: ERR_Packet, valid: bool) {
	if len(data) < 3 || data[0] != 0xff {
		return {}, false
	}
	code, _ := read_u16_le(data[1:3])
	e.code = code
	if len(data) >= 9 && data[3] == '#' {
		e.sql_state_marker = '#'
		e.sql_state = string(data[4:9])
		e.message = string(data[9:])
	} else {
		e.message = string(data[3:])
	}
	return e, true
}

@(private)
is_eof_packet :: proc(data: []u8) -> bool {
	return len(data) >= 1 && data[0] == 0xfe && len(data) < 9
}

@(private)
parse_eof_packet :: proc(data: []u8) -> (warnings: u16, status: u16, valid: bool) {
	if !is_eof_packet(data) {
		return 0, 0, false
	}
	if len(data) == 1 {
		return 0, 0, true
	}
	if len(data) < 5 {
		return 0, 0, false
	}
	warnings, _ = read_u16_le(data[1:3])
	status, _ = read_u16_le(data[3:5])
	return warnings, status, true
}

@(private)
parse_greeting :: proc(data: []u8) -> (g: Greeting_Info, ok: bool) {
	if len(data) < 1 || data[0] != 10 {
		return {}, false
	}
	pos := 1
	vpos := pos
	for pos < len(data) && data[pos] != 0 {
		pos += 1
	}
	if pos >= len(data) || pos - vpos > len(g.version) {
		return {}, false
	}
	g.version_len = pos - vpos
	copy(g.version[:g.version_len], data[vpos:pos])
	pos += 1
	if len(data) - pos < 4 + 8 + 1 + 2 {
		return {}, false
	}
	pos += 4
	part1 := data[pos:pos + 8]
	pos += 8
	pos += 1
	cap_low, _ := read_u16_le(data[pos:pos + 2])
	pos += 2
	if len(data) - pos < 1 + 2 + 2 {
		g.caps = u32(cap_low)
		copy(g.scramble[:8], part1)
		g.scramble_len = 8
		g.plugin_len = 0
		return g, true
	}
	pos += 1
	pos += 2
	cap_high, _ := read_u16_le(data[pos:pos + 2])
	pos += 2
	g.caps = u32(cap_low) | (u32(cap_high) << 16)
	auth_len := 0
	if g.caps & CLIENT_PLUGIN_AUTH != 0 {
		if len(data) - pos < 1 { return {}, false }
		auth_len = int(data[pos])
		pos += 1
	}
	if len(data) - pos < 10 {
		return {}, false
	}
	pos += 10
	part2: []u8 = nil
	if g.caps & CLIENT_SECURE_CONNECTION != 0 {
		plen := 13
		if auth_len > 0 {
			plen = max(13, auth_len - 8)
		}
		if len(data) - pos < plen {
			return {}, false
		}
		part2 = data[pos:pos + plen]
		pos += plen
	}
	total_sc := 8 + len(part2)
	if total_sc > len(g.scramble) {
		return {}, false
	}
	copy(g.scramble[:8], part1)
	if len(part2) > 0 {
		copy(g.scramble[8:8 + len(part2)], part2)
	}
	if auth_len > 0 {
		want := auth_len - 1
		if want < 0 { want = 0 }
		if want > len(g.scramble) { want = len(g.scramble) }
		g.scramble_len = min(want, total_sc)
	} else {
		g.scramble_len = total_sc
		if g.scramble_len > 0 && g.scramble[g.scramble_len - 1] == 0 {
			g.scramble_len -= 1
		}
	}
	if g.caps & CLIENT_PLUGIN_AUTH != 0 {
		ps, pn, pok := read_nul_str(data[pos:])
		if !pok || len(ps) > len(g.plugin) {
			return {}, false
		}
		copy(g.plugin[:len(ps)], ps)
		g.plugin_len = len(ps)
		pos += pn
	}
	return g, true
}

@(private)
plugin_kind_from_name :: proc(name: string) -> Auth_Plugin_Kind {
	switch name {
	case "", "mysql_native_password": return .Native
	case "caching_sha2_password":     return .Caching_SHA2
	case "client_ed25519", "ed25519": return .Ed25519
	case "mysql_clear_password":      return .Clear_Password
	}
	return .Unknown
}

@(private)
compute_auth_response :: proc(
	kind: Auth_Plugin_Kind,
	password: string,
	scramble: []u8,
	allow_cleartext: bool,
	secure: bool,
	out: []u8,
) -> (
	n: int,
	err: Error,
) {
	switch kind {
	case .Native:
		ok: bool
		n, ok = auth_native_password(password, scramble, out)
		return n, .None if ok else .Output_Too_Small
	case .Caching_SHA2:
		ok: bool
		n, ok = auth_caching_sha2_password(password, scramble, out)
		return n, .None if ok else .Output_Too_Small
	case .Ed25519:
		ok: bool
		n, ok = auth_ed25519(password, scramble, out)
		return n, .None if ok else .Output_Too_Small
	case .Clear_Password:
		if !secure && !allow_cleartext {
			return 0, .Auth_Failed
		}
		ok: bool
		n, ok = auth_caching_sha2_cleartext(password, out)
		return n, .None if ok else .Output_Too_Small
	case .Unknown:
		return 0, .Unsupported_Auth_Plugin
	}
	return 0, .Unsupported_Auth_Plugin
}

@(private)
build_handshake_response :: proc(
	cfg: Client_Config,
	caps: u32,
	plugin_name: string,
	auth_data: []u8,
	out: ^[dynamic]u8,
) -> Error {
	clear(out)
	buf_put_u32_le(out, caps)
	buf_put_u32_le(out, 0x01000000)
	buf_put_u8(out, 45)
	for _ in 0 ..< 23 {
		buf_put_u8(out, 0)
	}
	buf_put_nul_str(out, transmute([]u8)cfg.user)
	if caps & CLIENT_PLUGIN_AUTH_LENENC_CLIENT_DATA != 0 {
		buf_put_lenenc_str(out, auth_data)
	} else if caps & CLIENT_SECURE_CONNECTION != 0 {
		if len(auth_data) > 255 {
			return .Protocol_Error
		}
		buf_put_u8(out, u8(len(auth_data)))
		buf_put_bytes(out, auth_data)
	} else {
		buf_put_bytes(out, auth_data)
		buf_put_u8(out, 0)
	}
	if caps & CLIENT_CONNECT_WITH_DB != 0 {
		buf_put_nul_str(out, transmute([]u8)cfg.database)
	}
	if caps & CLIENT_PLUGIN_AUTH != 0 {
		buf_put_nul_str(out, transmute([]u8)plugin_name)
	}
	if caps & CLIENT_CONNECT_ATTRS != 0 {
		total := 0
		for attr in cfg.connect_attrs {
			kl := len(attr.key)
			vl := len(attr.value)
			total += lenenc_int_size(u64(kl)) + kl + lenenc_int_size(u64(vl)) + vl
			if total < 0 {
				return .Invalid_Argument
			}
		}
		buf_put_lenenc_int(out, u64(total))
		for attr in cfg.connect_attrs {
			buf_put_lenenc_str(out, transmute([]u8)attr.key)
			buf_put_lenenc_str(out, transmute([]u8)attr.value)
		}
	}
	if caps & CLIENT_ZSTD_COMPRESSION_ALGORITHM != 0 {
		buf_put_u8(out, zstd_wire_level(cfg.zstd_compression_level))
	}
	return .None
}

@(private)
build_ssl_request :: proc(caps: u32, out: ^[dynamic]u8) {
	clear(out)
	buf_put_u32_le(out, caps | CLIENT_SSL)
	buf_put_u32_le(out, 0x01000000)
	buf_put_u8(out, 45)
	for _ in 0 ..< 23 {
		buf_put_u8(out, 0)
	}
}

@(private)
handshake_response_bound :: proc(c: ^Core) -> int {
	n := 64 + len(c.cfg.user) + len(c.cfg.database) + len(c.cfg.password) + 65
	for attr in c.cfg.connect_attrs {
		n += 2 * (len(attr.key) + len(attr.value)) + 18
	}
	return n
}

@(private)
select_client_capabilities :: proc(c: ^Core, server_caps: u32) -> (caps: u32, err: Error) {
	caps = CLIENT_LONG_PASSWORD | CLIENT_LONG_FLAG | CLIENT_PROTOCOL_41 | CLIENT_TRANSACTIONS |
		CLIENT_SECURE_CONNECTION
	if server_caps & CLIENT_PLUGIN_AUTH != 0 {
		caps |= CLIENT_PLUGIN_AUTH
		if server_caps & CLIENT_PLUGIN_AUTH_LENENC_CLIENT_DATA != 0 {
			caps |= CLIENT_PLUGIN_AUTH_LENENC_CLIENT_DATA
		}
	}
	if c.cfg.database != "" && server_caps & CLIENT_CONNECT_WITH_DB != 0 {
		caps |= CLIENT_CONNECT_WITH_DB
	}
	if c.cfg.multi_results && server_caps & CLIENT_MULTI_RESULTS != 0 {
		caps |= CLIENT_MULTI_RESULTS
	}
	if c.cfg.multi_statements && server_caps & CLIENT_MULTI_STATEMENTS != 0 {
		caps |= CLIENT_MULTI_STATEMENTS | CLIENT_MULTI_RESULTS
	}
	if len(c.cfg.connect_attrs) > 0 && server_caps & CLIENT_CONNECT_ATTRS != 0 {
		caps |= CLIENT_CONNECT_ATTRS
	}
	if c.cfg.compress_zstd && server_caps & CLIENT_ZSTD_COMPRESSION_ALGORITHM != 0 {
		caps |= CLIENT_ZSTD_COMPRESSION_ALGORITHM
	} else if c.cfg.compress_zlib && server_caps & CLIENT_COMPRESS != 0 {
		caps |= CLIENT_COMPRESS
	}
	if c.cfg.allow_load_data_local && server_caps & CLIENT_LOCAL_FILES != 0 {
		caps |= CLIENT_LOCAL_FILES
	}
	if c.cfg.use_tls {
		if server_caps & CLIENT_SSL == 0 {
			return 0, .Protocol_Error
		}
		caps |= CLIENT_SSL
	}
	return caps, .None
}

@(private)
store_greeting :: proc(c: ^Core, g: ^Greeting_Info, caps: u32) {
	c.server_capabilities = g.caps
	c.capabilities = caps
	c.server_version_buf = {}
	copy(c.server_version_buf[:g.version_len], g.version[:g.version_len])
	c.server_version = string(c.server_version_buf[:g.version_len])
	c.scramble = {}
	c.scramble_len = g.scramble_len
	copy(c.scramble[:g.scramble_len], g.scramble[:g.scramble_len])
	plugin_name := string(g.plugin[:g.plugin_len])
	if plugin_name == "" {
		plugin_name = "mysql_native_password"
	}
	c.auth_plugin_buf = {}
	copy(c.auth_plugin_buf[:len(plugin_name)], transmute([]u8)plugin_name)
	c.auth_plugin = string(c.auth_plugin_buf[:len(plugin_name)])
	c.auth_plugin_kind = plugin_kind_from_name(plugin_name)
}

@(private)
handle_greeting :: proc(c: ^Core, payload: []u8, send_buf: []u8) -> (written: int, ev: Event, err: Error) {
	g, gok := parse_greeting(payload)
	if !gok {
		return 0, {}, .Protocol_Error
	}
	caps, cerr := select_client_capabilities(c, g.caps)
	if cerr != .None {
		return 0, {}, cerr
	}
	plugin_name := string(g.plugin[:g.plugin_len])
	if plugin_name == "" {
		plugin_name = "mysql_native_password"
	}
	kind := plugin_kind_from_name(plugin_name)
	if kind == .Unknown {
		return 0, {}, .Unsupported_Auth_Plugin
	}
	if c.cfg.use_tls {
		if len(send_buf) < 4096 {
			return 0, {}, .Output_Too_Small
		}
		build_ssl_request(caps, &c.cmd_buf)
		sw, next_seq, serr := core_emit_packet(c, send_buf, c.cmd_buf[:], 1)
		if serr != .None {
			return 0, {}, serr
		}
		store_greeting(c, &g, caps)
		tls_cfg := c.cfg.tls_config
		if tls_cfg.server_name == "" {
			tls_cfg.server_name = "localhost"
		}
		terr := tls.client_init(&c.tls_client, tls_cfg)
		if terr != .None {
			return 0, {}, map_tls_error(terr)
		}
		hsw, hs_err := tls.client_start_handshake(&c.tls_client, send_buf[sw:])
		if hs_err != .None {
			return 0, {}, map_tls_error(hs_err)
		}
		c.sequence_id = next_seq
		c.tls_started = true
		c.tls_handshake_done = false
		c.tls_active = false
		c.state = .Wait_TLS
		return sw + hsw, Event{kind = .Need_TLS}, .None
	}
	auth_buf: [512]u8 = ---
	auth_len, aerr := compute_auth_response(kind, c.cfg.password, g.scramble[:g.scramble_len],
		c.cfg.allow_cleartext_auth, false, auth_buf[:])
	if aerr != .None {
		return 0, {}, aerr
	}
	berr := build_handshake_response(c.cfg, caps, plugin_name, auth_buf[:auth_len], &c.cmd_buf)
	if berr != .None {
		return 0, {}, berr
	}
	sw, next_seq, serr := core_emit_packet(c, send_buf, c.cmd_buf[:], 1)
	if serr != .None {
		return 0, {}, serr
	}
	store_greeting(c, &g, caps)
	c.sequence_id = next_seq
	core_activate_compression(c)
	c.state = .Wait_Auth
	return sw, Event{kind = .Need_Flush}, .None
}

@(private)
emit_auth_packet :: proc(c: ^Core, send_buf: []u8, payload: []u8) -> (written: int, next_seq: u8, err: Error) {
	return core_emit_packet(c, send_buf, payload, c.sequence_id + 1)
}

@(private)
handle_auth_switch :: proc(c: ^Core, payload: []u8, send_buf: []u8) -> (written: int, ev: Event, err: Error) {
	rest := payload[1:]
	plugin_u8, plugin_step, pok := read_nul_str(rest)
	plugin_name: string
	plugin_kind: Auth_Plugin_Kind
	scramble_src: []u8
	if pok {
		plugin_name = string(plugin_u8)
		plugin_kind = plugin_kind_from_name(plugin_name)
		scramble_src = rest[plugin_step:]
	} else {
		plugin_name = "mysql_native_password"
		plugin_kind = .Native
		scramble_src = rest
	}
	if plugin_kind == .Unknown {
		return 0, {}, .Unsupported_Auth_Plugin
	}
	if len(scramble_src) == 0 || len(scramble_src) > len(c.scramble) {
		return 0, {}, .Protocol_Error
	}
	scramble_len := len(scramble_src)
	expected := 32 if plugin_kind == .Ed25519 else 20
	if scramble_len > expected && scramble_src[scramble_len - 1] == 0 {
		scramble_len -= 1
	}
	new_scramble: [64]u8 = ---
	copy(new_scramble[:scramble_len], scramble_src[:scramble_len])
	auth_buf: [512]u8 = ---
	auth_len, aerr := compute_auth_response(plugin_kind, c.cfg.password, new_scramble[:scramble_len],
		c.cfg.allow_cleartext_auth, c.tls_active, auth_buf[:])
	if aerr != .None {
		return 0, {}, aerr
	}
	sw, next_seq, serr := emit_auth_packet(c, send_buf, auth_buf[:auth_len])
	if serr != .None {
		return 0, {}, serr
	}
	c.scramble = {}
	copy(c.scramble[:scramble_len], new_scramble[:scramble_len])
	c.scramble_len = scramble_len
	c.auth_plugin_buf = {}
	copy(c.auth_plugin_buf[:len(plugin_name)], transmute([]u8)plugin_name)
	c.auth_plugin = string(c.auth_plugin_buf[:len(plugin_name)])
	c.auth_plugin_kind = plugin_kind
	c.sequence_id = next_seq
	return sw, Event{kind = .Need_Flush}, .None
}

@(private)
handle_auth :: proc(c: ^Core, payload: []u8, send_buf: []u8) -> (written: int, ev: Event, err: Error) {
	if len(payload) == 0 {
		return 0, {}, .Protocol_Error
	}
	switch payload[0] {
	case 0x00:
		ok_pkt, ok := parse_ok_packet(payload)
		if !ok {
			return 0, {}, .Protocol_Error
		}
		c.sequence_id = 0
		c.state = .Ready
		return 0, Event{kind = .Ready, ok = ok_pkt}, .None
	case 0xff:
		ep, ok := parse_err_packet(payload)
		if !ok {
			return 0, {}, .Protocol_Error
		}
		c.state = .Failed
		c.sequence_id += 1
		return 0, Event{kind = .ERR, err_packet = ep}, .Auth_Failed
	case 0xfe:
		return handle_auth_switch(c, payload, send_buf)
	case 0x01:
		if len(payload) < 2 {
			return 0, {}, .Protocol_Error
		}
		if c.auth_plugin_kind != .Caching_SHA2 {
			return 0, {}, .Protocol_Error
		}
		switch payload[1] {
		case 0x03:
			c.sequence_id += 1
			return 0, Event{kind = .None}, .None
		case 0x04:
			if c.tls_active || c.cfg.allow_cleartext_auth {
				auth_buf: [512]u8 = ---
				clen, cok := auth_caching_sha2_cleartext(c.cfg.password, auth_buf[:])
				if !cok {
					return 0, {}, .Output_Too_Small
				}
				sw, next_seq, serr := emit_auth_packet(c, send_buf, auth_buf[:clen])
				if serr != .None {
					return 0, {}, serr
				}
				c.sequence_id = next_seq
				c.state = .Wait_Auth
				return sw, Event{kind = .Need_Flush}, .None
			}
			req := [1]u8{0x02}
			sw, next_seq, serr := emit_auth_packet(c, send_buf, req[:])
			if serr != .None {
				return 0, {}, serr
			}
			c.sequence_id = next_seq
			c.state = .Wait_Public_Key
			return sw, Event{kind = .Need_Flush}, .None
		case:
			return 0, {}, .Protocol_Error
		}
	case:
		return 0, {}, .Protocol_Error
	}
}

@(private)
handle_public_key :: proc(c: ^Core, payload: []u8, send_buf: []u8) -> (written: int, ev: Event, err: Error) {
	if len(payload) < 2 {
		return 0, {}, .Protocol_Error
	}
	key: []u8
	if payload[0] == 0x01 {
		key = payload[1:]
	} else if payload[0] == '-' {
		key = payload
	} else {
		return 0, {}, .Protocol_Error
	}
	out: [1024]u8 = ---
	clen, cok := auth_caching_sha2_rsa(c.cfg.password, c.scramble[:c.scramble_len], key, out[:])
	if !cok {
		return 0, {}, .Auth_Failed
	}
	sw, next_seq, serr := emit_auth_packet(c, send_buf, out[:clen])
	if serr != .None {
		return 0, {}, serr
	}
	c.sequence_id = next_seq
	c.state = .Wait_Auth
	return sw, Event{kind = .Need_Flush}, .None
}

