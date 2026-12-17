// In-place transport packet cipher benchmarks over 16 KiB payloads.
package bench_ssh

import "core:fmt"
import "core:time"
import "onaz:net/ssh"

CIPHER_PAYLOAD :: 16384
CIPHER_ENC_ITERS :: 4096
CIPHER_DEC_BATCH :: 256
CIPHER_DEC_PASSES :: 8
CIPHER_MAX_PACKET :: 35000

Cipher_Row :: struct {
	name:       string,
	enc_cpu_ms: f64,
	enc_mbs:    f64,
	dec_cpu_ms: f64,
	dec_mbs:    f64,
	peak_kib:   int,
	ok:         bool,
}

fill_pattern_bytes :: proc(buf: []u8, seed: u8) {
	for i in 0 ..< len(buf) {
		buf[i] = u8((int(seed) + i * 7 + 3) & 0xff)
	}
}

cipher_setup_pair :: proc(
	send, recv: ^ssh.Packet_Cipher,
	cipher_name, mac_name: string,
	key, iv, mac_key: []u8,
) -> bool {
	if ssh.cipher_setup(send, cipher_name, mac_name, key, iv, mac_key) != .None {
		return false
	}
	if ssh.cipher_setup(recv, cipher_name, mac_name, key, iv, mac_key) != .None {
		return false
	}
	return true
}

cipher_encrypt_cost :: proc(
	send: ^ssh.Packet_Cipher,
	plaintext: []u8,
	out: []u8,
	max_packet: int,
) -> (cpu_ms, mbs: f64, ok: bool) {
	for i in 0 ..< 16 {
		n, err := ssh.packet_encrypt(send, u32(i), plaintext, out, max_packet)
		if err != .None || n <= 0 {
			return 0, 0, false
		}
	}
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	for i in 0 ..< CIPHER_ENC_ITERS {
		n, err := ssh.packet_encrypt(send, u32(i + 16), plaintext, out, max_packet)
		if err != .None || n <= 0 {
			return 0, 0, false
		}
	}
	wall := time.duration_seconds(time.tick_diff(sw, time.tick_now()))
	cpu_ms = (self_cpu_seconds() - cpu0) * 1000.0
	mbs = f64(len(plaintext)) * f64(CIPHER_ENC_ITERS) / wall / 1.0e6
	return cpu_ms, mbs, wall > 0
}

cipher_decrypt_pass :: proc(
	recv: ^ssh.Packet_Cipher,
	work: []u8,
	wire_size: int,
	plaintext_len: int,
	max_packet: int,
) -> bool {
	for j in 0 ..< CIPHER_DEC_BATCH {
		packet := work[j * wire_size:(j + 1) * wire_size]
		_, plen, err := ssh.packet_decrypt_in_place(recv, u32(j), packet, max_packet)
		if err != .None || plen != plaintext_len {
			return false
		}
	}
	return true
}

cipher_decrypt_cost :: proc(
	cipher_name, mac_name: string,
	key, iv, mac_key: []u8,
	plaintext: []u8,
	batch, work: []u8,
	wire_size: int,
	max_packet: int,
) -> (cpu_ms, mbs: f64, ok: bool) {
	send, recv: ssh.Packet_Cipher
	defer ssh.cipher_reset(&send)
	defer ssh.cipher_reset(&recv)
	if !cipher_setup_pair(&send, &recv, cipher_name, mac_name, key, iv, mac_key) {
		return 0, 0, false
	}
	for j in 0 ..< CIPHER_DEC_BATCH {
		out := batch[j * wire_size:(j + 1) * wire_size]
		n, err := ssh.packet_encrypt(&send, u32(j), plaintext, out, max_packet)
		if err != .None || n != wire_size {
			return 0, 0, false
		}
	}
	cpu_total := 0.0
	wall_total := 0.0
	for pass in 0 ..< CIPHER_DEC_PASSES {
		copy(work, batch)
		ssh.cipher_reset(&recv)
		if ssh.cipher_setup(&recv, cipher_name, mac_name, key, iv, mac_key) != .None {
			return 0, 0, false
		}
		if pass == 0 {
			if !cipher_decrypt_pass(&recv, work, wire_size, len(plaintext), max_packet) {
				return 0, 0, false
			}
			continue
		}
		cpu0 := self_cpu_seconds()
		sw := time.tick_now()
		if !cipher_decrypt_pass(&recv, work, wire_size, len(plaintext), max_packet) {
			return 0, 0, false
		}
		wall_total += time.duration_seconds(time.tick_diff(sw, time.tick_now()))
		cpu_total += self_cpu_seconds() - cpu0
	}
	timed_bytes := f64(CIPHER_DEC_BATCH) * f64(len(plaintext)) * f64(CIPHER_DEC_PASSES - 1)
	cpu_ms = cpu_total * 1000.0
	mbs = timed_bytes / wall_total / 1.0e6
	return cpu_ms, mbs, wall_total > 0
}

bench_cipher_one :: proc(name, cipher_name, mac_name: string) -> Cipher_Row {
	row := Cipher_Row{name = name}
	ck, cok := ssh.cipher_kind_from_name(cipher_name)
	mk, mok := ssh.mac_kind_from_name(mac_name)
	if !cok || !mok {
		return row
	}
	params := ssh.cipher_params(ck)
	mac_key_len, _, _ := ssh.mac_params(mk)
	key: [64]u8 = {}
	iv: [16]u8 = {}
	mac_key: [64]u8 = {}
	fill_pattern_bytes(key[:params.key_len], 11)
	fill_pattern_bytes(iv[:params.iv_len], 29)
	fill_pattern_bytes(mac_key[:mac_key_len], 47)
	plaintext := make([]u8, CIPHER_PAYLOAD, context.allocator)
	defer delete(plaintext)
	fill_pattern_bytes(plaintext, 5)
	send, recv: ssh.Packet_Cipher
	defer ssh.cipher_reset(&send)
	defer ssh.cipher_reset(&recv)
	if !cipher_setup_pair(&send, &recv, cipher_name, mac_name, key[:params.key_len], iv[:params.iv_len], mac_key[:mac_key_len]) {
		return row
	}
	wire_size, werr := ssh.packet_wire_size(&send, len(plaintext), CIPHER_MAX_PACKET)
	if werr != .None || wire_size <= 0 {
		return row
	}
	out := make([]u8, wire_size, context.allocator)
	defer delete(out)
	reset_peak_rss()
	enc_cpu, enc_mbs, enc_ok := cipher_encrypt_cost(&send, plaintext, out, CIPHER_MAX_PACKET)
	if !enc_ok {
		return row
	}
	row.enc_cpu_ms = enc_cpu
	row.enc_mbs = enc_mbs
	row.peak_kib = current_peak_rss_kb()
	ssh.cipher_reset(&send)
	batch := make([]u8, CIPHER_DEC_BATCH * wire_size, context.allocator)
	defer delete(batch)
	work := make([]u8, len(batch), context.allocator)
	defer delete(work)
	dec_cpu, dec_mbs, dec_ok := cipher_decrypt_cost(
		cipher_name, mac_name, key[:params.key_len], iv[:params.iv_len], mac_key[:mac_key_len],
		plaintext, batch, work, wire_size, CIPHER_MAX_PACKET,
	)
	if !dec_ok {
		return row
	}
	row.dec_cpu_ms = dec_cpu
	row.dec_mbs = dec_mbs
	row.peak_kib = max(row.peak_kib, current_peak_rss_kb())
	row.ok = enc_mbs > 0 && dec_mbs > 0
	return row
}

run_cipher_benchmarks :: proc() -> bool {
	specs := [3]struct {
		name, cipher, mac: string,
	}{
		{"aes256-gcm@openssh.com", "aes256-gcm@openssh.com", "none"},
		{"chacha20-poly1305@openssh.com", "chacha20-poly1305@openssh.com", "none"},
		{"aes256-ctr + hmac-sha2-256-etm@openssh.com", "aes256-ctr", "hmac-sha2-256-etm@openssh.com"},
	}
	fmt.println("")
	fmt.println("Transport packet throughput (16 KiB payload, 4096 encrypt / 1792 decrypt packets, padding and tag included)")
	fmt.printfln("%-45s  %10s  %9s  %10s  %9s  %s", "Cipher", "Enc CPU ms", "Enc MB/s", "Dec CPU ms", "Dec MB/s", PEAK_COLUMN)
	fmt.println("---------------------------------------------  ----------  ---------  ----------  ---------  ---------")
	all_ok := true
	for spec in specs {
		row := bench_cipher_one(spec.name, spec.cipher, spec.mac)
		if !row.ok {
			all_ok = false
		}
		fmt.printfln(
			"%-45s  %10.2f  %9.1f  %10.2f  %9.1f  %9d",
			row.name, row.enc_cpu_ms, row.enc_mbs, row.dec_cpu_ms, row.dec_mbs, row.peak_kib,
		)
	}
	return all_ok
}
