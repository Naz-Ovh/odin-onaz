package mysql

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:testing"
import "core:time"
import nloop "onaz:net/loop"
import tls "onaz:crypto/tls"

@(private)
MySQL_Quantum_Server :: struct {
	process: os.Process,
	running: bool,
	dir:     string,
	script:  string,
	cert:    string,
	key:     string,
	ready:   string,
	port:    int,
}

@(private)
mysql_quantum_free_port :: proc() -> (int, bool) {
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
mysql_quantum_exec :: proc(t: ^testing.T, cmd: []string) -> bool {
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
MYSQL_TLS_MOCK_SCRIPT :: `
import socket, ssl, struct, sys
ready, port, cert, key = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
CAPS = 0x00000001 | 0x00000004 | 0x00000008 | 0x00000080 | 0x00000200 | 0x00002000 | 0x00008000 | 0x00010000 | 0x00020000 | 0x00080000 | 0x00100000 | 0x00200000 | 0x00000800
SCRAMBLE = bytes(range(1, 21))
def send_pkt(sock, payload, seq):
    sock.sendall(len(payload).to_bytes(3, 'little') + bytes([seq]) + payload)
def recv_exact(sock, n):
    data = b''
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise EOFError()
        data += chunk
    return data
def recv_pkt(sock):
    hdr = recv_exact(sock, 4)
    n = hdr[0] | (hdr[1] << 8) | (hdr[2] << 16)
    return recv_exact(sock, n), hdr[3]
def greeting():
    p = bytearray([10]) + b'8.0.36-test\x00' + struct.pack('<I', 1234)
    p += SCRAMBLE[:8] + b'\x00' + struct.pack('<H', CAPS & 0xffff)
    p += bytes([45]) + struct.pack('<H', 2) + struct.pack('<H', CAPS >> 16)
    p += bytes([len(SCRAMBLE) + 1]) + b'\x00' * 10
    p += SCRAMBLE[8:] + b'\x00' + b'mysql_native_password\x00'
    return bytes(p)
srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(('127.0.0.1', port))
srv.listen(1)
open(ready, 'w').write('1')
client, _ = srv.accept()
try:
    send_pkt(client, greeting(), 0)
    req, seq = recv_pkt(client)
    if seq != 1 or len(req) < 32 or (int.from_bytes(req[:4], 'little') & 0x800) == 0:
        raise ValueError('bad ssl request')
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert, key)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_3
    tls = ctx.wrap_socket(client, server_side=True)
    resp, seq = recv_pkt(tls)
    if seq != 2:
        raise ValueError('bad handshake response')
    send_pkt(tls, b'\x00\x00\x00' + struct.pack('<HH', 2, 0), 3)
    while True:
        data = tls.recv(4096)
        if not data or data[4] == 1:
            break
finally:
    try:
        client.close()
    except Exception:
        pass
    srv.close()
`

@(private)
mysql_quantum_start :: proc(t: ^testing.T) -> (srv: MySQL_Quantum_Server, ok: bool) {
	port, pok := mysql_quantum_free_port()
	if !testing.expect(t, pok, "free port") {
		return
	}
	dir, derr := os.make_directory_temp("/tmp", "onaz-mysql-quantum-*", context.allocator)
	if !testing.expectf(t, derr == nil, "temp dir: %v", derr) {
		return
	}
	srv.dir = dir
	srv.port = port
	srv.script = fmt.aprintf("%s/mock.py", dir)
	srv.cert = fmt.aprintf("%s/cert.pem", dir)
	srv.key = fmt.aprintf("%s/key.pem", dir)
	srv.ready = fmt.aprintf("%s/ready", dir)
	defer if !ok {
		mysql_quantum_stop(&srv)
	}
	if werr := os.write_entire_file(srv.script, MYSQL_TLS_MOCK_SCRIPT); !testing.expectf(t, werr == nil, "write mock script: %v", werr) {
		return
	}
	if !mysql_quantum_exec(t, []string{
		"openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
		"-nodes", "-keyout", srv.key, "-out", srv.cert, "-days", "1",
		"-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1",
	}) {
		return
	}
	port_str := fmt.aprintf("%d", port)
	defer runtime.delete(port_str)
	sp, perr := os.process_start(os.Process_Desc{
		command = []string{"python3", srv.script, srv.ready, port_str, srv.cert, srv.key},
	})
	if !testing.expectf(t, perr == nil, "start python mock: %v", perr) {
		return
	}
	srv.process = sp
	srv.running = true
	started := time.tick_now()
	for !os.exists(srv.ready) {
		if time.tick_diff(started, time.tick_now()) >= 5 * time.Second {
			testing.expect(t, false, "mysql tls mock did not become ready")
			return
		}
		time.sleep(5 * time.Millisecond)
	}
	ok = true
	return
}

@(private)
mysql_quantum_stop :: proc(srv: ^MySQL_Quantum_Server) {
	if srv.running {
		_ = os.process_kill(srv.process)
		_, _ = os.process_wait(srv.process)
		srv.running = false
	}
	if len(srv.dir) > 0 {
		_ = os.remove_all(srv.dir)
	}
	for s in ([4]string{srv.dir, srv.script, srv.cert, srv.key}) {
		if len(s) > 0 { runtime.delete(s) }
	}
	if len(srv.ready) > 0 { runtime.delete(srv.ready) }
	srv^ = {}
}

@(private)
Poison_Block :: struct {
	ptr:   rawptr,
	size:  int,
	freed: bool,
}

@(private)
Poison_Alloc :: struct {
	backing: runtime.Allocator,
	blocks:  [dynamic]Poison_Block,
	bad:     int,
}

@(private)
poison_init :: proc(pa: ^Poison_Alloc, backing := context.allocator) {
	pa.backing = backing
	pa.blocks = make([dynamic]Poison_Block, 0, 16, context.allocator)
	pa.bad = 0
}

@(private)
poison_find :: proc(pa: ^Poison_Alloc, ptr: rawptr) -> int {
	for blk, i in pa.blocks {
		if blk.ptr == ptr && !blk.freed {
			return i
		}
	}
	return -1
}

@(private)
poison_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	pa := cast(^Poison_Alloc)data
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		res, err := pa.backing.procedure(pa.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err != nil {
			return res, err
		}
		if raw_data(res) != nil {
			append(&pa.blocks, Poison_Block{ptr = raw_data(res), size = size})
		}
		return res, nil
	case .Free:
		if old_memory == nil {
			return nil, nil
		}
		idx := poison_find(pa, old_memory)
		if idx < 0 {
			pa.bad += 1
			return nil, nil
		}
		blk := &pa.blocks[idx]
		mem.set(blk.ptr, 0xDD, blk.size)
		blk.freed = true
		return nil, nil
	case .Resize, .Resize_Non_Zeroed:
		if old_memory == nil {
			alloc_mode := mem.Allocator_Mode.Alloc if mode == .Resize else .Alloc_Non_Zeroed
			res, err := pa.backing.procedure(pa.backing.data, alloc_mode, size, alignment, nil, 0, loc)
			if err != nil {
				return res, err
			}
			if raw_data(res) != nil {
				append(&pa.blocks, Poison_Block{ptr = raw_data(res), size = size})
			}
			return res, nil
		}
		idx := poison_find(pa, old_memory)
		if idx < 0 {
			pa.bad += 1
			return nil, .Invalid_Pointer
		}
		if size == 0 {
			blk := &pa.blocks[idx]
			mem.set(blk.ptr, 0xDD, blk.size)
			blk.freed = true
			return nil, nil
		}
		alloc_mode := mem.Allocator_Mode.Alloc if mode == .Resize else .Alloc_Non_Zeroed
		res, err := pa.backing.procedure(pa.backing.data, alloc_mode, size, alignment, nil, 0, loc)
		if err != nil {
			return res, err
		}
		blk := &pa.blocks[idx]
		take := min(blk.size, size)
		copy(([^]u8)(raw_data(res))[:take], ([^]u8)(blk.ptr)[:take])
		mem.set(blk.ptr, 0xDD, blk.size)
		blk.freed = true
		append(&pa.blocks, Poison_Block{ptr = raw_data(res), size = size})
		return res, nil
	case .Free_All:
		for &blk in pa.blocks {
			if !blk.freed {
				mem.set(blk.ptr, 0xDD, blk.size)
				blk.freed = true
			}
		}
		return nil, nil
	case .Query_Features, .Query_Info:
		return pa.backing.procedure(pa.backing.data, mode, size, alignment, old_memory, old_size, loc)
	}
	return nil, nil
}

@(private)
poison_check :: proc(t: ^testing.T, pa: ^Poison_Alloc, label: string) {
	bad_bytes := 0
	bad_blocks := 0
	freed_blocks := 0
	state_freed := 0
	for blk in pa.blocks {
		if !blk.freed {
			continue
		}
		freed_blocks += 1
		if blk.size == size_of(tls.X25519MLKEM768_State) {
			state_freed += 1
		}
		written := 0
		for v in ([^]u8)(blk.ptr)[:blk.size] {
			if v != 0xDD {
				written += 1
			}
		}
		if written > 0 {
			bad_blocks += 1
			bad_bytes += written
		}
	}
	for blk in pa.blocks {
		_, _ = pa.backing.procedure(pa.backing.data, .Free, 0, 0, blk.ptr, blk.size)
	}
	delete(pa.blocks)
	testing.expectf(t, pa.bad == 0, "%s: %d bad frees", label, pa.bad)
	testing.expectf(t, freed_blocks > 0, "%s: no freed blocks observed", label)
	testing.expectf(t, state_freed > 0, "%s: hybrid state block was not freed", label)
	testing.expectf(t, bad_bytes == 0, "%s: %d bytes written after free in %d blocks", label, bad_bytes, bad_blocks)
}

@(private)
mysql_quantum_cfg :: proc() -> Client_Config {
	cfg := Client_Config{user = "u", password = "p", database = "db", use_tls = true, quantum_safe = true}
	cfg.tls_config = tls.Client_Config{server_name = "localhost", insecure_skip_verify = true}
	return cfg
}

@(test)
test_quantum_mysql_blocking_poison :: proc(t: ^testing.T) {
	srv, ok := mysql_quantum_start(t)
	if !ok {
		return
	}
	defer mysql_quantum_stop(&srv)
	pa: Poison_Alloc
	poison_init(&pa)
	defer poison_check(t, &pa, "mysql blocking")
	alloc := mem.Allocator{data = &pa, procedure = poison_alloc_proc}
	conn: Conn
	if err := conn_init(&conn, alloc); testing.expect_value(t, err, Error.None) {
		cfg := mysql_quantum_cfg()
		if cerr := conn_connect(&conn, "127.0.0.1", srv.port, cfg); testing.expectf(t, cerr == .None, "mysql blocking connect: %v", cerr) {
			testing.expect_value(t, tls.client_negotiated_group(&conn.core.tls_client), tls.Named_Group.X25519MLKEM768)
		}
		conn_close(&conn)
		conn_destroy(&conn)
	}
}

@(private)
MySQL_Async_Poison_State :: struct {
	ready:  bool,
	errors: int,
	closed: bool,
}

@(private)
mysql_poison_on_ready :: proc(c: ^Async_Conn, user_data: rawptr) {
	(cast(^MySQL_Async_Poison_State)user_data).ready = true
}

@(private)
mysql_poison_on_error :: proc(c: ^Async_Conn, err: Error, user_data: rawptr) {
	(cast(^MySQL_Async_Poison_State)user_data).errors += 1
}

@(private)
mysql_poison_on_close :: proc(c: ^Async_Conn, user_data: rawptr) {
	(cast(^MySQL_Async_Poison_State)user_data).closed = true
}

@(test)
test_quantum_mysql_async_poison :: proc(t: ^testing.T) {
	srv, ok := mysql_quantum_start(t)
	if !ok {
		return
	}
	defer mysql_quantum_stop(&srv)
	pa: Poison_Alloc
	poison_init(&pa)
	defer poison_check(t, &pa, "mysql async")
	alloc := mem.Allocator{data = &pa, procedure = poison_alloc_proc}
	l: nloop.Loop
	if !testing.expect_value(t, nloop.loop_init(&l, 64, 64, context.allocator), nloop.Error.None) {
		return
	}
	defer nloop.loop_destroy(&l)
	c: Async_Conn
	st: MySQL_Async_Poison_State
	cbs := Async_Conn_Callbacks{
		on_ready = mysql_poison_on_ready,
		on_error = mysql_poison_on_error,
		on_close = mysql_poison_on_close,
		user_data = &st,
	}
	if err := async_conn_init(&c, &l, mysql_quantum_cfg(), cbs, alloc); !testing.expect_value(t, err, Error.None) {
		return
	}
	ep := net.Endpoint{address = net.IP4_Loopback, port = srv.port}
	if err := async_conn_connect_tcp(&c, ep); testing.expect_value(t, err, Error.None) {
		started := time.tick_now()
		for !st.ready && st.errors == 0 && !st.closed && time.tick_diff(started, time.tick_now()) < 5 * time.Second {
			_ = nloop.loop_run_once(&l, 10)
		}
		if testing.expectf(t, st.ready, "mysql async connect ready (errors=%d closed=%v)", st.errors, st.closed) {
			testing.expect_value(t, tls.client_negotiated_group(&c.core.tls_client), tls.Named_Group.X25519MLKEM768)
		}
	}
	async_conn_destroy(&c)
}
