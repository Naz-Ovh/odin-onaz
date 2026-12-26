package postgres

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:testing"
import "core:time"
import tls "onaz:crypto/tls"

PG_Quantum_Server :: struct {
	process: os.Process,
	running: bool,
	dir:     string,
	cert:    string,
	key:     string,
	port:    int,
}

pg_quantum_free_port :: proc() -> (int, bool) {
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

pg_quantum_must_exec :: proc(t: ^testing.T, cmd: []string) -> bool {
	state, out, errout, err := os.process_exec(os.Process_Desc{command = cmd}, context.allocator)
	defer runtime.delete(out)
	defer runtime.delete(errout)
	if err != nil || !state.success {
		testing.expectf(t, false, "command failed: %v %s", err, string(errout))
		return false
	}
	return true
}

pg_quantum_start_server :: proc(t: ^testing.T, groups: string) -> (s: PG_Quantum_Server, ok: bool) {
	port, pok := pg_quantum_free_port()
	if !testing.expect(t, pok, "free port") {
		return
	}
	dir, derr := os.make_directory_temp("/tmp", "onaz-pg-quantum-*", context.allocator)
	if !testing.expectf(t, derr == nil, "temp dir: %v", derr) {
		return
	}
	s.dir = dir
	s.port = port
	s.cert = fmt.aprintf("%s/cert.pem", dir)
	s.key = fmt.aprintf("%s/key.pem", dir)
	defer if !ok {
		pg_quantum_stop_server(&s)
	}
	if !pg_quantum_must_exec(t, []string{
		"openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
		"-nodes", "-keyout", s.key, "-out", s.cert, "-days", "1",
		"-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1",
	}) {
		return
	}
	accept := fmt.aprintf("127.0.0.1:%d", port)
	defer runtime.delete(accept)
	null_file, nerr := os.open("/dev/null", {.Write})
	if !testing.expect(t, nerr == nil, "open /dev/null") {
		return
	}
	defer os.close(null_file)
	cmd := []string{
		"openssl", "s_server", "-accept", accept, "-cert", s.cert, "-key", s.key,
		"-tls1_3", "-groups", groups, "-www",
	}
	s.process, derr = os.process_start(os.Process_Desc{command = cmd, stdout = null_file, stderr = null_file})
	if !testing.expectf(t, derr == nil, "start s_server: %v", derr) {
		return
	}
	s.running = true
	time.sleep(120 * time.Millisecond)
	ok = true
	return
}

pg_quantum_stop_server :: proc(s: ^PG_Quantum_Server) {
	if s.running {
		_ = os.process_kill(s.process)
		_, _ = os.process_wait(s.process)
		s.running = false
	}
	if len(s.dir) > 0 {
		_ = os.remove_all(s.dir)
	}
	if len(s.dir) > 0 { runtime.delete(s.dir) }
	if len(s.cert) > 0 { runtime.delete(s.cert) }
	if len(s.key) > 0 { runtime.delete(s.key) }
	s^ = {}
}

PG_Quantum_Alloc :: struct {
	backing:      runtime.Allocator,
	state_size:   int,
	state_ptr:    rawptr,
	state_allocs: int,
	state_frees:  int,
	fail_state:   bool,
}

pg_quantum_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	st := cast(^PG_Quantum_Alloc)data
	if st.fail_state && (mode == .Alloc || mode == .Alloc_Non_Zeroed) && size == st.state_size {
		return nil, .Out_Of_Memory
	}
	result, err := st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, loc)
	if err != nil {
		return result, err
	}
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if size == st.state_size {
			st.state_ptr = raw_data(result)
			st.state_allocs += 1
		}
	case .Free:
		if old_memory != nil && old_memory == st.state_ptr {
			st.state_ptr = nil
			st.state_frees += 1
		}
	case .Free_All:
		st.state_ptr = nil
	case .Resize, .Resize_Non_Zeroed, .Query_Features, .Query_Info:
	}
	return result, err
}

@(test)
test_quantum_postgres_handshake :: proc(t: ^testing.T) {
	// On: hybrid-only server, state allocated and freed; memory returns to baseline.
	on_srv, on_ok := pg_quantum_start_server(t, "X25519MLKEM768")
	if !testing.expect(t, on_ok, "start hybrid server") {
		return
	}
	defer pg_quantum_stop_server(&on_srv)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	qstate := PG_Quantum_Alloc{
		backing    = mem.tracking_allocator(&track),
		state_size = size_of(tls.X25519MLKEM768_State),
	}
	qalloc := mem.Allocator{data = &qstate, procedure = pg_quantum_alloc_proc}
	conn: Conn
	conn.allocator = qalloc
	defer _conn_cleanup(&conn)
	sock, serr := net.dial_tcp_from_hostname_with_port_override("127.0.0.1", on_srv.port)
	if !testing.expect(t, serr == nil, "dial server") {
		return
	}
	conn.socket = sock
	conn.socket_open = true
	if err := _conn_ensure_tls_recv(&conn, TLS_RECV_BASE); !testing.expect(t, err == .None, "prealloc recv") {
		return
	}
	baseline := track.current_memory_allocated
	cfg := Conn_Config{
		host = "localhost",
		port = on_srv.port,
		server_name = "localhost",
		insecure_skip_verify = true,
		ssl_mode = .Direct,
		quantum_safe = true,
	}
	herr := _conn_tls_handshake(&conn, cfg, true)
	if testing.expectf(t, herr == .None, "hybrid handshake failed: %v", herr) {
		testing.expect_value(t, tls.client_negotiated_group(&conn.tls_client), tls.Named_Group.X25519MLKEM768)
		testing.expect_value(t, qstate.state_allocs, 1)
		testing.expect_value(t, qstate.state_frees, 1)
		testing.expect(t, qstate.state_ptr == nil, "hybrid state freed")
		testing.expect_value(t, track.current_memory_allocated, baseline)
	}

	// Allocation failure of the 6 KB state is Out_Of_Memory before any socket use.
	fail_state := PG_Quantum_Alloc{
		backing    = context.allocator,
		state_size = size_of(tls.X25519MLKEM768_State),
		fail_state = true,
	}
	fail_alloc := mem.Allocator{data = &fail_state, procedure = pg_quantum_alloc_proc}
	bad: Conn
	bad.allocator = fail_alloc
	bad_cfg := Conn_Config{host = "localhost", server_name = "localhost", insecure_skip_verify = true, ssl_mode = .Direct, quantum_safe = true}
	testing.expect_value(t, _conn_tls_handshake(&bad, bad_cfg, true), .Out_Of_Memory)

	// Off: classic X25519 server uses ordinary exchange with no state allocation.
	off_srv, off_ok := pg_quantum_start_server(t, "X25519")
	if !testing.expect(t, off_ok, "start x25519 server") {
		return
	}
	defer pg_quantum_stop_server(&off_srv)
	off_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&off_track, context.allocator)
	defer mem.tracking_allocator_destroy(&off_track)
	off_state := PG_Quantum_Alloc{
		backing    = mem.tracking_allocator(&off_track),
		state_size = size_of(tls.X25519MLKEM768_State),
	}
	off_alloc := mem.Allocator{data = &off_state, procedure = pg_quantum_alloc_proc}
	off_conn: Conn
	off_conn.allocator = off_alloc
	defer _conn_cleanup(&off_conn)
	off_sock, off_serr := net.dial_tcp_from_hostname_with_port_override("127.0.0.1", off_srv.port)
	if !testing.expect(t, off_serr == nil, "dial off server") {
		return
	}
	off_conn.socket = off_sock
	off_conn.socket_open = true
	if err := _conn_ensure_tls_recv(&off_conn, TLS_RECV_BASE); !testing.expect(t, err == .None, "prealloc off recv") {
		return
	}
	off_cfg := Conn_Config{
		host = "localhost",
		port = off_srv.port,
		server_name = "localhost",
		insecure_skip_verify = true,
		ssl_mode = .Direct,
	}
	if err := _conn_tls_handshake(&off_conn, off_cfg, true); testing.expectf(t, err == .None, "off handshake failed: %v", err) {
		testing.expect_value(t, tls.client_negotiated_group(&off_conn.tls_client), tls.Named_Group.X25519)
		testing.expect_value(t, off_state.state_allocs, 0)
		testing.expect_value(t, off_state.state_frees, 0)
	}
}
