package postgres

import "base:runtime"
import "core:mem"
import "core:net"
import "core:testing"
import "core:thread"
import "core:time"
import nloop "onaz:net/loop"
import tls "onaz:crypto/tls"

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

@(test)
test_quantum_postgres_blocking_poison :: proc(t: ^testing.T) {
	srv, ok := pg_quantum_start_server(t, "X25519MLKEM768")
	if !testing.expect(t, ok, "start hybrid server") {
		return
	}
	defer pg_quantum_stop_server(&srv)
	pa: Poison_Alloc
	poison_init(&pa)
	defer poison_check(t, &pa, "postgres blocking")
	alloc := mem.Allocator{data = &pa, procedure = poison_alloc_proc}
	conn: Conn
	conn.allocator = alloc
	defer _conn_cleanup(&conn)
	sock, serr := net.dial_tcp_from_hostname_with_port_override("127.0.0.1", srv.port)
	if !testing.expect(t, serr == nil, "dial server") {
		return
	}
	conn.socket = sock
	conn.socket_open = true
	if err := _conn_ensure_tls_recv(&conn, TLS_RECV_BASE); !testing.expect(t, err == .None, "alloc recv") {
		return
	}
	cfg := Conn_Config{
		host = "localhost",
		port = srv.port,
		server_name = "localhost",
		insecure_skip_verify = true,
		ssl_mode = .Direct,
		quantum_safe = true,
	}
	if err := _conn_tls_handshake(&conn, cfg, true); testing.expectf(t, err == .None, "hybrid handshake: %v", err) {
		testing.expect_value(t, tls.client_negotiated_group(&conn.tls_client), tls.Named_Group.X25519MLKEM768)
	}
}

@(private)
PG_Poison_Server :: struct {
	listen: net.TCP_Socket,
	done:   bool,
	failed: bool,
}

@(private)
pg_poison_server_thread :: proc(raw: rawptr) {
	srv := cast(^PG_Poison_Server)raw
	client, _, aerr := net.accept_tcp(srv.listen)
	if aerr != nil {
		srv.failed = true
		return
	}
	defer net.close(client)
	req: [8]u8 = {}
	got := 0
	for got < len(req) {
		n, rerr := net.recv_tcp(client, req[got:])
		if rerr != nil || n <= 0 {
			srv.failed = true
			return
		}
		got += n
	}
	one := [1]u8{'S'}
	if _, serr := net.send_tcp(client, one[:]); serr != nil {
		srv.failed = true
		return
	}
	time.sleep(30 * time.Millisecond)
	srv.done = true
}

@(private)
PG_Async_Poison_State :: struct {
	errors: int,
	closed: bool,
}

@(private)
pg_poison_on_error :: proc(c: ^Async_Conn, err: Error, user_data: rawptr) {
	(cast(^PG_Async_Poison_State)user_data).errors += 1
}

@(private)
pg_poison_on_close :: proc(c: ^Async_Conn, user_data: rawptr) {
	(cast(^PG_Async_Poison_State)user_data).closed = true
}

@(test)
test_quantum_postgres_async_poison :: proc(t: ^testing.T) {
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, lerr == nil, "listen") {
		return
	}
	ep, berr := net.bound_endpoint(listen)
	if !testing.expect(t, berr == nil, "bound endpoint") {
		net.close(listen)
		return
	}
	srv: PG_Poison_Server
	srv.listen = listen
	th := thread.create_and_start_with_data(rawptr(&srv), pg_poison_server_thread)
	defer {
		net.close(listen)
		thread.join(th)
		thread.destroy(th)
	}
	pa: Poison_Alloc
	poison_init(&pa)
	defer poison_check(t, &pa, "postgres async")
	alloc := mem.Allocator{data = &pa, procedure = poison_alloc_proc}
	l: nloop.Loop
	if !testing.expect_value(t, nloop.loop_init(&l, 64, 64, context.allocator), nloop.Error.None) {
		return
	}
	defer nloop.loop_destroy(&l)
	c: Async_Conn
	st: PG_Async_Poison_State
	cbs := Async_Conn_Callbacks{on_error = pg_poison_on_error, on_close = pg_poison_on_close, user_data = &st}
	tcfg := tls.Client_Config{server_name = "localhost", insecure_skip_verify = true}
	if err := async_conn_init(&c, &l, Core_Config{user = "u", database = "db", password = "p"}, tcfg, cbs, alloc, true); !testing.expect_value(t, err, Error.None) {
		return
	}
	err := async_conn_connect_tcp(&c, ep)
	if testing.expect_value(t, err, Error.None) {
		started := time.tick_now()
		for st.errors == 0 && !st.closed && time.tick_diff(started, time.tick_now()) < 5 * time.Second {
			_ = nloop.loop_run_once(&l, 10)
		}
		testing.expect(t, st.errors > 0 || st.closed, "async connection failed as expected")
	}
	async_conn_destroy(&c)
}
