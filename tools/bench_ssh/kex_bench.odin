// Full in-memory client/server key exchange latency benchmarks.
package bench_ssh

import "core:fmt"
import "core:time"
import "onaz:net/ssh"

KEX_ITERS :: 200
KEX_WARMUP :: 10
KEX_BUF_SIZE :: 65536

Kex_Row :: struct {
	name:     string,
	wall_ms:  f64,
	cpu_ms:   f64,
	iters:    int,
	peak_kib: int,
	ok:       bool,
}

Kex_Peer :: struct {
	t:         ^ssh.Transport,
	recv:      [KEX_BUF_SIZE]u8,
	recv_len:  int,
	kex_count: int,
}

bench_accept_host :: proc(key_blob: []u8, user_data: rawptr) -> bool {
	return true
}

kex_flush_to :: proc(dst: ^Kex_Peer, data: []u8) -> bool {
	if dst.recv_len + len(data) > len(dst.recv) {
		return false
	}
	copy(dst.recv[dst.recv_len:dst.recv_len + len(data)], data)
	dst.recv_len += len(data)
	return true
}

kex_peer_step :: proc(p: ^Kex_Peer, other: ^Kex_Peer, out: []u8) -> bool {
	if p.recv_len == 0 {
		return true
	}
	consumed, written, ev, err := ssh.transport_feed(p.t, p.recv[:p.recv_len], out)
	if err != .None && err != .Need_More_Data {
		return false
	}
	if ev.kind == .KEX_Complete {
		p.kex_count += 1
	}
	if consumed > 0 {
		rem := p.recv_len - consumed
		for i in 0 ..< rem {
			p.recv[i] = p.recv[consumed + i]
		}
		p.recv_len = rem
	}
	if written > 0 && !kex_flush_to(other, out[:written]) {
		return false
	}
	return true
}

kex_pump :: proc(cp, sp: ^Kex_Peer, out: []u8) -> bool {
	for _ in 0 ..< 500 {
		if cp.kex_count >= 1 && sp.kex_count >= 1 {
			return true
		}
		before_c := cp.recv_len
		before_s := sp.recv_len
		if !kex_peer_step(sp, cp, out) || !kex_peer_step(cp, sp, out) {
			return false
		}
		if cp.kex_count >= 1 && sp.kex_count >= 1 {
			return true
		}
		if cp.recv_len == before_c && sp.recv_len == before_s && cp.kex_count == 0 && sp.kex_count == 0 {
			return false
		}
	}
	return false
}

kex_start_pair :: proc(
	c, s: ^ssh.Transport,
	cp, sp: ^Kex_Peer,
	host: ^ssh.Private_Key,
	kex_alg: string,
	out: []u8,
) -> bool {
	ccfg := ssh.Transport_Config{
		role            = .Client,
		verify_host_key = bench_accept_host,
		max_packet_size = 35000,
		kex_algorithms  = kex_alg,
	}
	scfg := ssh.Transport_Config{
		role            = .Server,
		host_key        = host,
		max_packet_size = 35000,
		kex_algorithms  = kex_alg,
	}
	if ssh.transport_init(c, ccfg) != .None || ssh.transport_init(s, scfg) != .None {
		return false
	}
	cp.t = c
	cp.recv_len = 0
	cp.kex_count = 0
	sp.t = s
	sp.recv_len = 0
	sp.kex_count = 0
	cn, ce := ssh.transport_start(c, out)
	if ce != .None || !kex_flush_to(sp, out[:cn]) {
		return false
	}
	sn, se := ssh.transport_start(s, out)
	if se != .None || !kex_flush_to(cp, out[:sn]) {
		return false
	}
	return true
}

kex_round :: proc(
	c, s: ^ssh.Transport,
	cp, sp: ^Kex_Peer,
	host: ^ssh.Private_Key,
	kex_alg: string,
	out: []u8,
) -> bool {
	if !kex_start_pair(c, s, cp, sp, host, kex_alg, out) {
		return false
	}
	return kex_pump(cp, sp, out)
}

bench_kex_one :: proc(name, kex_alg: string) -> Kex_Row {
	row := Kex_Row{name = name, iters = KEX_ITERS}
	host, herr := ssh.parse_openssh_private_key(transmute([]u8)string(PEM_ED_NONE), nil, context.allocator)
	if herr != .None {
		return row
	}
	defer ssh.private_key_destroy(&host)
	c := new(ssh.Transport)
	s := new(ssh.Transport)
	cp := new(Kex_Peer)
	sp := new(Kex_Peer)
	defer free(c)
	defer free(s)
	defer free(cp)
	defer free(sp)
	out := make([]u8, KEX_BUF_SIZE, context.allocator)
	defer delete(out)
	for _ in 0 ..< KEX_WARMUP {
		if !kex_round(c, s, cp, sp, &host, kex_alg, out) {
			return row
		}
	}
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	for _ in 0 ..< KEX_ITERS {
		if !kex_round(c, s, cp, sp, &host, kex_alg, out) {
			return row
		}
	}
	wall := time.duration_seconds(time.tick_diff(sw, time.tick_now()))
	cpu_total := self_cpu_seconds() - cpu0
	row.wall_ms = wall * 1000.0 / f64(KEX_ITERS)
	row.cpu_ms = cpu_total * 1000.0 / f64(KEX_ITERS)
	row.peak_kib = current_peak_rss_kb()
	row.ok = wall > 0
	return row
}

run_kex_benchmarks :: proc() -> bool {
	specs := [3]struct {
		name, alg: string,
	}{
		{"mlkem768x25519-sha256", ssh.KEX_ALG_MLKEM768_X25519_SHA256},
		{"curve25519-sha256", ssh.KEX_ALG_CURVE25519_SHA256},
		{"ecdh-sha2-nistp256", ssh.KEX_ALG_ECDH_SHA2_NISTP256},
	}
	fmt.println("")
	fmt.println("Full in-memory SSH handshake (client + Ed25519 server, transport_start through both KEX_Complete)")
	fmt.printfln("%-24s  %10s  %10s  %10s  %s", "KEX", "Wall ms", "CPU ms", "Iterations", PEAK_COLUMN)
	fmt.println("------------------------  ----------  ----------  ----------  ---------")
	all_ok := true
	for spec in specs {
		row := bench_kex_one(spec.name, spec.alg)
		if !row.ok {
			all_ok = false
		}
		fmt.printfln("%-24s  %10.3f  %10.3f  %10d  %9d", row.name, row.wall_ms, row.cpu_ms, row.iters, row.peak_kib)
	}
	return all_ok
}
