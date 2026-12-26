#+build linux
package onaz_tls

import "core:bytes"
import "core:encoding/hex"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

interop_alpn_protos: [1]string = {"http/1.1"}

Interop_Scenario :: struct {
	name:          string,
	ciphersuite:   string,
	groups:        string,
	alpn:          string,
	suite:         Cipher_Suite,
	expect_hrr:    bool,
	use_hybrid:    bool,
	group:         Named_Group,
}

interop_verify_cert :: proc(certs_der: [][]u8, server_name: string, user_data: rawptr) -> bool {
	_ = user_data
	return len(certs_der) == 1 && len(certs_der[0]) > 0 && server_name == "localhost"
}

interop_generate_cert :: proc(t: ^testing.T, cert_path, key_path: string) -> bool {
	cmd := []string{
		"openssl", "req", "-x509", "-newkey", "ec",
		"-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
		"-keyout", key_path, "-out", cert_path,
		"-days", "1", "-subj", "/CN=localhost",
		"-addext", "subjectAltName=DNS:localhost",
	}
	state, out, errout, err := os.process_exec(os.Process_Desc{command = cmd}, context.allocator)
	defer delete(out)
	defer delete(errout)
	if err != nil || !state.success {
		testing.expectf(t, false, "openssl req failed: %v %s", err, string(errout))
		return false
	}
	return true
}

interop_free_port :: proc() -> (int, bool) {
	sock, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if lerr != nil {
		return 0, false
	}
	ep, berr := net.bound_endpoint(sock)
	net.close(sock)
	if berr != nil || ep.port <= 0 {
		return 0, false
	}
	return ep.port, true
}

interop_dial :: proc(port: int) -> (net.TCP_Socket, bool) {
	ep := net.Endpoint{address = net.IP4_Loopback, port = port}
	for _ in 0 ..< 200 {
		sock, err := net.dial_tcp(ep)
		if err == nil {
			return sock, true
		}
		time.sleep(5 * time.Millisecond)
	}
	return {}, false
}

interop_write_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

interop_stop_server :: proc(p: os.Process) {
	_, werr := os.process_wait(p, 0)
	if werr == .Timeout {
		_ = os.process_kill(p)
		_, _ = os.process_wait(p)
	}
}

interop_pump_handshake :: proc(
	t: ^testing.T,
	sock: net.TCP_Socket,
	client: ^Client,
	sc: Interop_Scenario,
	hybrid_state: ^X25519MLKEM768_State,
) -> (flushes: int, ok: bool) {
	cfg := Client_Config{
		server_name = "localhost",
		alpn = interop_alpn_protos[:],
		verify_cert = interop_verify_cert,
	}
	if sc.use_hybrid {
		cfg.hybrid = hybrid_state
	}
	if err := client_init(client, cfg); err != .None {
		testing.expectf(t, false, "client_init: %v", err)
		return 0, false
	}
	send_buf: [MAX_CIPHERTEXT_RECORD]u8 = {}
	recv_buf: [32768]u8 = {}
	n, herr := client_start_handshake(client, send_buf[:])
	if herr != .None || !interop_write_all(sock, send_buf[:n]) {
		testing.expectf(t, false, "start handshake failed: %v", herr)
		return 0, false
	}
	recv_len := 0
	for _ in 0 ..< 2000 {
		consumed, out_n, ev, ferr := client_feed(client, recv_buf[:recv_len], send_buf[:])
		if ev.kind == .Need_Flush {
			flushes += 1
		}
		if consumed > 0 {
			copy(recv_buf[:recv_len - consumed], recv_buf[consumed:recv_len])
			recv_len -= consumed
		}
		if out_n > 0 && !interop_write_all(sock, send_buf[:out_n]) {
			testing.expect(t, false, "socket write failed during handshake")
			return flushes, false
		}
		if ferr == .None && ev.kind == .Handshake_Complete {
			if client_state(client) != .Connected {
				testing.expect(t, false, "handshake complete but not connected")
				return flushes, false
			}
			return flushes, true
		}
		if ferr != .None && ferr != .Need_More_Data {
			testing.expectf(t, false, "handshake error: %v alert=%d", ferr, ev.alert_desc)
			return flushes, false
		}
		if ferr == .Need_More_Data || (ferr == .None && consumed == 0 && out_n == 0) {
			if recv_len >= len(recv_buf) {
				testing.expect(t, false, "receive buffer full")
				return flushes, false
			}
			rn, rerr := net.recv_tcp(sock, recv_buf[recv_len:])
			if rerr != nil || rn <= 0 {
				testing.expectf(t, false, "socket read failed during handshake: %v", rerr)
				return flushes, false
			}
			recv_len += rn
		}
	}
	testing.expect(t, false, "handshake did not finish")
	return flushes, false
}

interop_parse_exporter_secret :: proc(data: []u8, client_random: []u8, out_secret: []u8) -> bool {
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if !strings.has_prefix(line, "EXPORTER_SECRET ") {
			continue
		}
		rest := line[len("EXPORTER_SECRET "):]
		sp := strings.index_byte(rest, ' ')
		if sp < 0 {
			return false
		}
		rnd_buf: [32]u8 = {}
		rnd_hex := rest[:sp]
		rnd, rok := hex.decode_into_buffer(transmute([]u8)rnd_hex, rnd_buf[:])
		if !rok || len(rnd) != 32 || !bytes.equal(rnd, client_random) {
			return false
		}
		sec_hex := strings.trim_space(rest[sp + 1:])
		sec, sok := hex.decode_into_buffer(transmute([]u8)sec_hex, out_secret)
		return sok && len(sec) == len(out_secret)
	}
	return false
}

interop_check_exporter :: proc(t: ^testing.T, client: ^Client, keylog_path: string) -> bool {
	exp: [32]u8 = {}
	if err := client_channel_binding_exporter(client, exp[:]); err != .None {
		testing.expectf(t, false, "exporter failed: %v", err)
		return false
	}
	secret_len := client.hash_len
	secret: [48]u8 = {}
	found := false
	for _ in 0 ..< 100 {
		data, rerr := os.read_entire_file(keylog_path, context.allocator)
		if rerr == nil {
			if interop_parse_exporter_secret(data, client.random[:], secret[:secret_len]) {
				found = true
			}
			delete(data)
		}
		if found {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	if !found {
		testing.expect(t, false, "EXPORTER_SECRET not found in OpenSSL keylog")
		return false
	}
	testing.expect(t, bytes.equal(secret[:secret_len], client.exporter_master[:secret_len]), "exporter master matches OpenSSL")
	empty: [48]u8 = ---
	derived: [48]u8 = ---
	expected: [32]u8 = {}
	key_schedule_empty_hash(client.hash_algo, empty[:])
	derive_secret(client.hash_algo, secret[:secret_len], "EXPORTER-Channel-Binding", empty[:secret_len], derived[:secret_len])
	hkdf_expand_label(client.hash_algo, derived[:secret_len], "exporter", empty[:secret_len], expected[:])
	testing.expect(t, bytes.equal(exp[:], expected[:]), "tls-exporter matches OpenSSL derived value")
	return bytes.equal(exp[:], expected[:])
}

interop_pump_app :: proc(t: ^testing.T, sock: net.TCP_Socket, client: ^Client) -> bool {
	req := transmute([]u8)string("GET / HTTP/1.0\r\n\r\n")
	send_buf: [MAX_CIPHERTEXT_RECORD]u8 = {}
	rn, err := client_encrypt(client, send_buf[:], req)
	if err != .None || !interop_write_all(sock, send_buf[:rn]) {
		testing.expectf(t, false, "client_encrypt/write failed: %v", err)
		return false
	}
	recv_buf: [32768]u8 = {}
	recv_len := 0
	for _ in 0 ..< 500 {
		consumed, out_n, ev, ferr := client_feed(client, recv_buf[:recv_len], send_buf[:])
		got_http := false
		if ferr == .None && ev.kind == .Application_Data {
			got_http = strings.index(string(ev.data), "HTTP/") >= 0
		}
		if consumed > 0 {
			copy(recv_buf[:recv_len - consumed], recv_buf[consumed:recv_len])
			recv_len -= consumed
		}
		if out_n > 0 {
			_ = interop_write_all(sock, send_buf[:out_n])
		}
		if got_http {
			return true
		}
		if ferr == .Close_Notify {
			break
		}
		if ferr != .None && ferr != .Need_More_Data {
			testing.expectf(t, false, "app feed error: %v", ferr)
			return false
		}
		if ferr == .Need_More_Data || (ferr == .None && consumed == 0 && out_n == 0) {
			if recv_len >= len(recv_buf) {
				break
			}
			bytes_read, rerr := net.recv_tcp(sock, recv_buf[recv_len:])
			if rerr != nil || bytes_read <= 0 {
				break
			}
			recv_len += bytes_read
		}
	}
	testing.expect(t, false, "no HTTP response from openssl s_server")
	return false
}

interop_run_scenario :: proc(t: ^testing.T, dir, cert, key: string, sc: Interop_Scenario, idx: int) -> bool {
	port, pok := interop_free_port()
	if !pok {
		testing.expect(t, false, "no free loopback port")
		return false
	}
	accept := fmt.aprintf("127.0.0.1:%d", port)
	defer delete(accept)
	keylog := fmt.aprintf("%s/keylog_%d.log", dir, idx)
	defer delete(keylog)
	cmd := []string{
		"openssl", "s_server", "-accept", accept,
		"-cert", cert, "-key", key, "-tls1_3",
		"-ciphersuites", sc.ciphersuite, "-groups", sc.groups,
		"-alpn", sc.alpn, "-keylogfile", keylog,
		"-www", "-naccept", "1",
	}
	null_file, nerr := os.open("/dev/null", {.Write})
	if nerr != nil {
		testing.expectf(t, false, "open /dev/null failed: %v", nerr)
		return false
	}
	defer os.close(null_file)
	srv_proc, perr := os.process_start(os.Process_Desc{command = cmd, stdout = null_file, stderr = null_file})
	if perr != nil {
		testing.expectf(t, false, "openssl s_server start failed: %v", perr)
		return false
	}
	defer interop_stop_server(srv_proc)
	sock, dok := interop_dial(port)
	if !dok {
		testing.expect(t, false, "could not connect to openssl s_server")
		return false
	}
	defer net.close(sock)
	client: Client
	hybrid_state: X25519MLKEM768_State = {}
	defer x25519mlkem768_clear(&hybrid_state)
	flushes, hok := interop_pump_handshake(t, sock, &client, sc, &hybrid_state)
	if !hok {
		return false
	}
	defer client_reset(&client)
	testing.expect_value(t, client_negotiated_cipher(&client), sc.suite)
	testing.expectf(t, client_negotiated_alpn(&client) == sc.alpn, "%s ALPN mismatch", sc.name)
	testing.expect_value(t, client_negotiated_group(&client), sc.group)
	testing.expect_value(t, client.hrr_done, sc.expect_hrr)
	if sc.use_hybrid {
		expect_zero(t, state_bytes(&hybrid_state), "hybrid state zero after interop handshake")
	}
	if sc.expect_hrr {
		testing.expectf(t, flushes >= 1, "%s expected HelloRetryRequest flush", sc.name)
	}
	if !interop_check_exporter(t, &client, keylog) {
		return false
	}
	if !interop_pump_app(t, sock, &client) {
		return false
	}
	return true
}

@(test)
test_live_openssl_interop :: proc(t: ^testing.T) {
	env_buf: [64]u8 = {}
	if os.get_env(env_buf[:], "ONAZ_LIVE_TLS_INTEROP") != "1" {
		fmt.println("skipping live OpenSSL interop (set ONAZ_LIVE_TLS_INTEROP=1)")
		return
	}
	dir, derr := os.make_directory_temp("/tmp", "onaz-tls-interop-*", context.allocator)
	if derr != nil {
		testing.expectf(t, false, "temp dir failed: %v", derr)
		return
	}
	defer {
		_ = os.remove_all(dir)
		delete(dir)
	}
	cert_path := fmt.aprintf("%s/cert.pem", dir)
	defer delete(cert_path)
	key_path := fmt.aprintf("%s/key.pem", dir)
	defer delete(key_path)
	if !interop_generate_cert(t, cert_path, key_path) {
		return
	}
	scenarios := [7]Interop_Scenario{
		{"AES-128-GCM X25519", "TLS_AES_128_GCM_SHA256", "X25519", "http/1.1", .TLS_AES_128_GCM_SHA256, false, false, .X25519},
		{"AES-256-GCM X25519", "TLS_AES_256_GCM_SHA384", "X25519", "http/1.1", .TLS_AES_256_GCM_SHA384, false, false, .X25519},
		{"ChaCha20-Poly1305 X25519", "TLS_CHACHA20_POLY1305_SHA256", "X25519", "http/1.1", .TLS_CHACHA20_POLY1305_SHA256, false, false, .X25519},
		{"AES-128-GCM P-256 HRR", "TLS_AES_128_GCM_SHA256", "P-256", "http/1.1", .TLS_AES_128_GCM_SHA256, true, false, .SECP256R1},
		{"AES-128-GCM X25519MLKEM768", "TLS_AES_128_GCM_SHA256", "X25519MLKEM768", "http/1.1", .TLS_AES_128_GCM_SHA256, false, true, .X25519MLKEM768},
		{"AES-128-GCM X25519 hybrid offered", "TLS_AES_128_GCM_SHA256", "X25519", "http/1.1", .TLS_AES_128_GCM_SHA256, false, true, .X25519},
		{"AES-128-GCM P-256 HRR hybrid offered", "TLS_AES_128_GCM_SHA256", "P-256", "http/1.1", .TLS_AES_128_GCM_SHA256, true, true, .SECP256R1},
	}
	for sc, idx in scenarios {
		if !interop_run_scenario(t, dir, cert_path, key_path, sc, idx) {
			return
		}
	}
}
