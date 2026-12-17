// Persistent fuzz corpus replay and deterministic packet/key/auth/channel
// fuzz campaign for onaz:net/ssh. Seeds live in testdata/fuzz/*.seed.
package ssh

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

Fuzz_Target :: enum u8 {
	Transport_Server,
	Transport_Client,
	Kexinit,
	Userauth,
	Channel,
	Agent,
	Private_Key,
	Known_Hosts,
}

Fuzz_Seed :: struct {
	data:   []u8,
	target: Fuzz_Target,
}

Fuzz_Context :: struct {
	host:      ^Private_Key,
	tr_send:   ^Transport,
	tr_client: ^Transport,
	tr_auth:   ^Transport,
	send:      []u8,
	out:       []u8,
	cm:        Channel_Manager,
	ids:       Agent_Identities,
	aes_gcm:   Packet_Cipher,
	chacha:    Packet_Cipher,
	ctr_etm:   Packet_Cipher,
}

fuzz_rand_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

fuzz_accept_host :: proc(key_blob: []u8, user_data: rawptr) -> bool {
	return true
}

fuzz_check_password :: proc(user, password: []u8, user_data: rawptr) -> bool {
	return false
}

fuzz_check_pubkey :: proc(user: []u8, pub: ^Public_Key, user_data: rawptr) -> bool {
	return false
}

fuzz_kbd_cb :: proc(
	user: []u8,
	responses: [][]u8,
	user_data: rawptr,
) -> (Kbd_Action, Kbd_Interactive_Request) {
	return .Fail, {}
}

fuzz_auth_callbacks :: proc() -> Server_Auth_Callbacks {
	return Server_Auth_Callbacks{
		user_data       = nil,
		allow_none      = false,
		check_password  = fuzz_check_password,
		check_pubkey    = fuzz_check_pubkey,
		kbd_interactive = fuzz_kbd_cb,
	}
}

fuzz_find_corpus_dir :: proc() -> (dir: string, ok: bool) {
	candidates := [3]string{"lib/net/ssh/testdata/fuzz", "net/ssh/testdata/fuzz", "testdata/fuzz"}
	for cand in candidates {
		if os.exists(cand) {
			return cand, true
		}
	}
	return "", false
}

fuzz_target_for_name :: proc(name: string) -> Fuzz_Target {
	if strings.has_prefix(name, "kex_reply_") {
		return .Transport_Client
	}
	if strings.has_prefix(name, "kexinit_") {
		return .Kexinit
	}
	if strings.has_prefix(name, "userauth_") {
		return .Userauth
	}
	if strings.has_prefix(name, "channel_") {
		return .Channel
	}
	if strings.has_prefix(name, "agent_") {
		return .Agent
	}
	if strings.has_prefix(name, "private_key_") {
		return .Private_Key
	}
	if strings.has_prefix(name, "known_hosts_") {
		return .Known_Hosts
	}
	return .Transport_Server
}

fuzz_load_corpus :: proc(allocator := context.allocator) -> (seeds: [64]Fuzz_Seed, count: int, ok: bool) {
	dir, found := fuzz_find_corpus_dir()
	if !found {
		return seeds, 0, false
	}
	entries, derr := os.read_all_directory_by_path(dir, allocator)
	if derr != nil {
		return seeds, 0, false
	}
	defer os.file_info_slice_delete(entries, allocator)
	files: [64]os.File_Info
	nfiles := 0
	for info in entries {
		if strings.has_suffix(info.name, ".seed") && nfiles < len(files) {
			files[nfiles] = info
			nfiles += 1
		}
	}
	for i in 1 ..< nfiles {
		key := files[i]
		j := i - 1
		for j >= 0 && files[j].name > key.name {
			files[j + 1] = files[j]
			j -= 1
		}
		files[j + 1] = key
	}
	for i in 0 ..< nfiles {
		data, rerr := os.read_entire_file(files[i].fullpath, allocator)
		if rerr != nil {
			continue
		}
		seeds[count] = Fuzz_Seed{data = data, target = fuzz_target_for_name(files[i].name)}
		count += 1
	}
	return seeds, count, count > 0
}

fuzz_free_corpus :: proc(seeds: ^[64]Fuzz_Seed, count: int, allocator := context.allocator) {
	for i in 0 ..< count {
		if len(seeds[i].data) > 0 {
			delete(seeds[i].data, allocator)
		}
	}
}

fuzz_drive_transport :: proc(tr: ^Transport, data: []u8, send: []u8) {
	recv := data
	for _ in 0 ..< 16 {
		if len(recv) == 0 {
			return
		}
		consumed, _, ev, err := transport_feed(tr, recv, send)
		if consumed < 0 || consumed > len(recv) {
			return
		}
		if consumed > 0 {
			recv = recv[consumed:]
		}
		if err == .Need_More_Data {
			return
		}
		if err != .None {
			return
		}
		if ev.kind == .Need_Flush && consumed > 0 {
			continue
		}
		if consumed == 0 {
			return
		}
	}
}

fuzz_feed_server :: proc(tr: ^Transport, data: []u8, send: []u8, host: ^Private_Key) {
	cfg := Transport_Config{
		role            = .Server,
		ident           = DEFAULT_IDENT,
		host_key        = host,
		max_packet_size = 35000,
	}
	if transport_init(tr, cfg) != .None {
		return
	}
	_, _ = transport_start(tr, send)
	fuzz_drive_transport(tr, data, send)
	transport_reset(tr)
}

fuzz_feed_client :: proc(tr: ^Transport, data: []u8, send: []u8) {
	cfg := Transport_Config{
		role            = .Client,
		ident           = DEFAULT_IDENT,
		verify_host_key = fuzz_accept_host,
		max_packet_size = 35000,
	}
	if transport_init(tr, cfg) != .None {
		return
	}
	_, _ = transport_start(tr, send)
	fuzz_drive_transport(tr, data, send)
	transport_reset(tr)
}

fuzz_packet_checks :: proc(ctx: ^Fuzz_Context, data: []u8) {
	if len(data) == 0 || len(data) > 8192 {
		return
	}
	pkt: [8192]u8 = {}
	copy(pkt[:len(data)], data)
	_, _ = packet_peek_length(&ctx.aes_gcm, 0, pkt[:len(data)], 35000)
	_, _, _ = packet_decrypt_in_place(&ctx.aes_gcm, 0, pkt[:len(data)], 35000)
	copy(pkt[:len(data)], data)
	_, _, _ = packet_decrypt_in_place(&ctx.chacha, 0, pkt[:len(data)], 35000)
	copy(pkt[:len(data)], data)
	_, _, _ = packet_decrypt_in_place(&ctx.ctr_etm, 0, pkt[:len(data)], 35000)
}

fuzz_exercise_userauth :: proc(ctx: ^Fuzz_Context, data: []u8) {
	sa: Server_Auth = {}
	if server_auth_init(&sa, fuzz_auth_callbacks()) != .None {
		return
	}
	service := [16]u8{0, 0, 0, 12, 's', 's', 'h', '-', 'u', 's', 'e', 'r', 'a', 'u', 't', 'h'}
	_, _ = server_auth_handle_packet(&sa, ctx.tr_auth, SSH_MSG_SERVICE_REQUEST, service[:], ctx.out)
	mt := data[0]
	_, _ = server_auth_handle_packet(&sa, ctx.tr_auth, mt, data[1:], ctx.out)
}

fuzz_exercise_seed :: proc(ctx: ^Fuzz_Context, data: []u8, target: Fuzz_Target) {
	if len(data) == 0 {
		return
	}
	switch target {
	case .Transport_Server:
		fuzz_feed_server(ctx.tr_send, data, ctx.send, ctx.host)
		fuzz_packet_checks(ctx, data)
	case .Transport_Client:
		fuzz_feed_client(ctx.tr_client, data, ctx.send)
		fuzz_packet_checks(ctx, data)
	case .Kexinit:
		_, _ = parse_kexinit_payload(data)
	case .Userauth:
		fuzz_exercise_userauth(ctx, data)
	case .Channel:
		_, _ = channel_handle_packet(&ctx.cm, data[0], data[1:])
	case .Agent:
		_ = agent_parse_identities_answer(data, &ctx.ids)
		_, _ = agent_parse_sign_response(data)
	case .Private_Key:
		kp, kerr := parse_openssh_private_key(data, nil, context.allocator)
		if kerr == .None {
			private_key_destroy(&kp)
		}
	case .Known_Hosts:
		_, _, _ = parse_known_hosts_line(string(data), "example.com")
		_, _, _ = parse_known_hosts_line(string(data), "*.example.net")
	}
}

fuzz_init_ciphers :: proc(ctx: ^Fuzz_Context) -> bool {
	key: [64]u8 = {}
	iv: [16]u8 = {}
	mac: [64]u8 = {}
	for i in 0 ..< len(key) {
		key[i] = u8(i * 5 + 1)
	}
	for i in 0 ..< len(iv) {
		iv[i] = u8(i * 3 + 7)
	}
	for i in 0 ..< len(mac) {
		mac[i] = u8(i * 9 + 2)
	}
	if cipher_setup(&ctx.aes_gcm, "aes256-gcm@openssh.com", "none", key[:32], iv[:12], nil) != .None {
		return false
	}
	if cipher_setup(&ctx.chacha, "chacha20-poly1305@openssh.com", "none", key[:64], iv[:0], nil) != .None {
		return false
	}
	if cipher_setup(&ctx.ctr_etm, "aes256-ctr", "hmac-sha2-256-etm@openssh.com", key[:32], iv[:16], mac[:32]) != .None {
		return false
	}
	return true
}

fuzz_context_init :: proc(
	ctx: ^Fuzz_Context,
	host: ^Private_Key,
	send, out: []u8,
	allocator: mem.Allocator,
) -> bool {
	ctx.host = host
	ctx.send = send
	ctx.out = out
	ctx.tr_send = new(Transport, allocator)
	ctx.tr_client = new(Transport, allocator)
	ctx.tr_auth = new(Transport, allocator)
	if ctx.tr_send == nil || ctx.tr_client == nil || ctx.tr_auth == nil {
		return false
	}
	if channel_manager_init(&ctx.cm, channel_default_config(), allocator) != .None {
		return false
	}
	if !fuzz_init_ciphers(ctx) {
		return false
	}
	cfg := Transport_Config{role = .Server, ident = DEFAULT_IDENT, host_key = host, max_packet_size = 35000}
	if transport_init(ctx.tr_auth, cfg) != .None {
		return false
	}
	_, _ = transport_start(ctx.tr_auth, send)
	return true
}

fuzz_context_destroy :: proc(ctx: ^Fuzz_Context, allocator: mem.Allocator) {
	channel_manager_destroy(&ctx.cm)
	cipher_reset(&ctx.aes_gcm)
	cipher_reset(&ctx.chacha)
	cipher_reset(&ctx.ctr_etm)
	transport_reset(ctx.tr_auth)
	if ctx.tr_auth != nil {
		free(ctx.tr_auth, allocator)
	}
	if ctx.tr_client != nil {
		free(ctx.tr_client, allocator)
	}
	if ctx.tr_send != nil {
		free(ctx.tr_send, allocator)
	}
}

fuzz_mutate :: proc(base: []u8, dst: []u8, state: ^u64) -> int {
	n := min(len(base), len(dst))
	copy(dst[:n], base[:n])
	if n > 0 {
		r := fuzz_rand_next(state)
		if (r & 3) == 0 {
			cut := int(fuzz_rand_next(state) % u64(n))
			n = cut
		}
		flips := 1 + int(fuzz_rand_next(state) % 6)
		for _ in 0 ..< flips {
			if n == 0 {
				break
			}
			idx := int(fuzz_rand_next(state) % u64(n))
			dst[idx] ~= u8(1 + (fuzz_rand_next(state) & 0xfe))
		}
		if (r & 31) == 0 && n < len(dst) {
			extra := 1 + int(fuzz_rand_next(state) % 8)
			for _ in 0 ..< extra {
				if n >= len(dst) {
					break
				}
				dst[n] = u8(fuzz_rand_next(state))
				n += 1
			}
		}
	}
	return n
}

fuzz_env_iters :: proc() -> int {
	buf: [64]u8 = {}
	value := os.get_env_buf(buf[:], "ONAZ_FUZZ_SSH_ITERS")
	if len(value) == 0 {
		return 500
	}
	parsed := 0
	for c in value {
		if c < '0' || c > '9' || parsed > 100000000 {
			return 500
		}
		parsed = parsed * 10 + int(c - '0')
	}
	if parsed <= 0 {
		return 500
	}
	return parsed
}

@(test)
test_ssh_fuzz_corpus_replay :: proc(t: ^testing.T) {
	seeds, count, ok := fuzz_load_corpus(context.allocator)
	if !ok || count < 24 {
		testing.expectf(t, false, "expected at least 24 fuzz seeds, got %d", count)
		fuzz_free_corpus(&seeds, count, context.allocator)
		return
	}
	defer fuzz_free_corpus(&seeds, count, context.allocator)
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	send := make([]u8, 16384, context.allocator)
	defer delete(send, context.allocator)
	out := make([]u8, 16384, context.allocator)
	defer delete(out, context.allocator)
	ctx: Fuzz_Context = {}
	testing.expect(t, fuzz_context_init(&ctx, &host, send, out, context.allocator))
	defer fuzz_context_destroy(&ctx, context.allocator)
	for i in 0 ..< count {
		fuzz_exercise_seed(&ctx, seeds[i].data, seeds[i].target)
	}
	testing.expectf(t, count >= 24 && count <= 64, "replayed %d seeds", count)
}

@(test)
test_ssh_fuzz_campaign :: proc(t: ^testing.T) {
	seeds, count, ok := fuzz_load_corpus(context.allocator)
	if !ok || count < 24 {
		testing.expectf(t, false, "expected at least 24 fuzz seeds, got %d", count)
		fuzz_free_corpus(&seeds, count, context.allocator)
		return
	}
	defer fuzz_free_corpus(&seeds, count, context.allocator)
	host, herr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, herr, Error.None)
	defer private_key_destroy(&host)
	send := make([]u8, 16384, context.allocator)
	defer delete(send, context.allocator)
	out := make([]u8, 16384, context.allocator)
	defer delete(out, context.allocator)
	ctx: Fuzz_Context = {}
	testing.expect(t, fuzz_context_init(&ctx, &host, send, out, context.allocator))
	defer fuzz_context_destroy(&ctx, context.allocator)
	iters := fuzz_env_iters()
	state: u64 = 0x6a09e667f3bcc909
	buffer: [8192]u8 = {}
	for iter in 0 ..< iters {
		seed := &seeds[iter % count]
		state ~= u64(iter)
		n := fuzz_mutate(seed.data, buffer[:], &state)
		fuzz_exercise_seed(&ctx, buffer[:n], seed.target)
		if iter % 32 == 0 {
			fuzz_packet_checks(&ctx, buffer[:n])
		}
	}
	testing.expectf(t, iters >= 1, "ran %d fuzz iterations", iters)
}
