package redis

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:testing"
import "core:time"
import tls "onaz:crypto/tls"

@(private)
Redis_Quantum_Env :: struct {
	dir:       string,
	cert:      string,
	key:       string,
	processes: [2]os.Process,
	ports:     [2]int,
	running:   [2]bool,
}

@(private)
redis_quantum_free_port :: proc() -> (int, bool) {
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

@(private)
redis_quantum_exec :: proc(t: ^testing.T, cmd: []string) -> bool {
	state, out, errout, err := os.process_exec(os.Process_Desc{command = cmd}, context.allocator)
	defer runtime.delete(out)
	defer runtime.delete(errout)
	if err != nil || !state.success {
		testing.expectf(t, false, "command failed: %v %s", err, string(errout))
		return false
	}
	return true
}

@(private)
redis_quantum_start :: proc(t: ^testing.T, groups: string) -> (env: Redis_Quantum_Env, ok: bool) {
	dir, derr := os.make_directory_temp("/tmp", "onaz-redis-quantum-*", context.allocator)
	if !testing.expectf(t, derr == nil, "temp dir: %v", derr) {
		return
	}
	env.dir = dir
	env.cert = fmt.aprintf("%s/cert.pem", dir)
	env.key = fmt.aprintf("%s/key.pem", dir)
	if !redis_quantum_exec(t, []string{
		"openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
		"-nodes", "-keyout", env.key, "-out", env.cert, "-days", "1",
		"-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1",
	}) {
		return
	}
	port, pok := redis_quantum_free_port()
	if !testing.expect(t, pok, "free port") {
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
		"openssl", "s_server", "-accept", accept, "-cert", env.cert, "-key", env.key,
		"-tls1_3", "-groups", groups, "-www",
	}
	sp, perr := os.process_start(os.Process_Desc{command = cmd, stdout = null_file, stderr = null_file})
	if !testing.expectf(t, perr == nil, "start s_server: %v", perr) {
		return
	}
	env.processes[0] = sp
	env.running[0] = true
	env.ports[0] = port
	time.sleep(120 * time.Millisecond)
	// Keep SSL_CERT_FILE pointed at this self-signed cert for cert_store.
	_ = os.set_env("SSL_CERT_FILE", env.cert)
	ok = true
	return
}

@(private)
redis_quantum_start_second :: proc(t: ^testing.T, env: ^Redis_Quantum_Env, idx: int, groups: string) -> bool {
	port, pok := redis_quantum_free_port()
	if !testing.expect(t, pok, "free port") {
		return false
	}
	accept := fmt.aprintf("127.0.0.1:%d", port)
	defer runtime.delete(accept)
	null_file, nerr := os.open("/dev/null", {.Write})
	if !testing.expect(t, nerr == nil, "open /dev/null") {
		return false
	}
	defer os.close(null_file)
	cmd := []string{
		"openssl", "s_server", "-accept", accept, "-cert", env.cert, "-key", env.key,
		"-tls1_3", "-groups", groups, "-www",
	}
	sp, perr := os.process_start(os.Process_Desc{command = cmd, stdout = null_file, stderr = null_file})
	if !testing.expectf(t, perr == nil, "start s_server: %v", perr) {
		return false
	}
	env.processes[idx] = sp
	env.running[idx] = true
	env.ports[idx] = port
	time.sleep(120 * time.Millisecond)
	return true
}

@(private)
redis_quantum_stop :: proc(env: ^Redis_Quantum_Env) {
	for i in 0 ..< len(env.running) {
		if env.running[i] {
			_ = os.process_kill(env.processes[i])
			_, _ = os.process_wait(env.processes[i])
			env.running[i] = false
		}
	}
	_ = os.unset_env("SSL_CERT_FILE")
	if len(env.dir) > 0 {
		_ = os.remove_all(env.dir)
	}
	if len(env.dir) > 0 { runtime.delete(env.dir) }
	if len(env.cert) > 0 { runtime.delete(env.cert) }
	if len(env.key) > 0 { runtime.delete(env.key) }
	env^ = {}
}

@(private)
Redis_Quantum_Alloc :: struct {
	backing:      runtime.Allocator,
	state_size:   int,
	state_ptr:    rawptr,
	state_allocs: int,
	state_frees:  int,
	fail_state:   bool,
}

@(private)
redis_quantum_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	st := cast(^Redis_Quantum_Alloc)data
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
test_quantum_redis_blocking :: proc(t: ^testing.T) {
	env, ok := redis_quantum_start(t, "X25519MLKEM768")
	if !testing.expect(t, ok, "start hybrid server") {
		return
	}
	defer redis_quantum_stop(&env)
	if !redis_quantum_start_second(t, &env, 1, "X25519") {
		return
	}
	// Blocking on: hybrid handshake, state allocated and freed, server does not
	// need to speak Redis because startup is empty.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	qstate := Redis_Quantum_Alloc{
		backing    = mem.tracking_allocator(&track),
		state_size = size_of(tls.X25519MLKEM768_State),
	}
	qalloc := mem.Allocator{data = &qstate, procedure = redis_quantum_alloc_proc}
	conn: Conn
	opts := Connect_Options{host = "127.0.0.1", port = u16(env.ports[0]), use_tls = true, quantum_safe = true}
	if err := connect(&conn, opts, qalloc); testing.expectf(t, err == .None, "redis hybrid connect: %v", err) {
		testing.expect_value(t, tls.client_negotiated_group(&conn.tls_client), tls.Named_Group.X25519MLKEM768)
		testing.expect_value(t, qstate.state_allocs, 1)
		testing.expect_value(t, qstate.state_frees, 1)
		testing.expect(t, qstate.state_ptr == nil, "redis state freed after handshake")
		testing.expect_value(t, close(&conn), Error.None)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
	}
	// Poison allocator catches writes into the freed hybrid state.
	pa: Poison_Alloc
	poison_init(&pa)
	defer poison_check(t, &pa, "redis blocking")
	palloc := mem.Allocator{data = &pa, procedure = poison_alloc_proc}
	pconn: Conn
	if perr := connect(&pconn, opts, palloc); testing.expectf(t, perr == .None, "redis poison connect: %v", perr) {
		testing.expect_value(t, tls.client_negotiated_group(&pconn.tls_client), tls.Named_Group.X25519MLKEM768)
		testing.expect_value(t, close(&pconn), Error.None)
	}

	// Allocation failure is Out_Of_Memory.
	fail_state := Redis_Quantum_Alloc{
		backing    = context.allocator,
		state_size = size_of(tls.X25519MLKEM768_State),
		fail_state = true,
	}
	fail_alloc := mem.Allocator{data = &fail_state, procedure = redis_quantum_alloc_proc}
	bad: Conn
	bad_opts := Connect_Options{host = "127.0.0.1", port = u16(env.ports[0]), use_tls = true, quantum_safe = true}
	testing.expect_value(t, connect(&bad, bad_opts, fail_alloc), .Out_Of_Memory)

	// Blocking off: classic X25519.
	off_conn: Conn
	off_opts := Connect_Options{host = "127.0.0.1", port = u16(env.ports[1]), use_tls = true}
	if err := connect(&off_conn, off_opts, context.allocator); testing.expectf(t, err == .None, "redis off connect: %v", err) {
		testing.expect_value(t, tls.client_negotiated_group(&off_conn.tls_client), tls.Named_Group.X25519)
		testing.expect_value(t, close(&off_conn), Error.None)
	}
}
