package main

// Throughput probe for onaz:net/ws/codec. Unmasked parse rows are
// header-only (zero-copy never touches payload bytes), so they report
// frames/s; GB/s is reported only where payload bytes are touched
// (unmasking here, deflate round trips below).
// Run: odin run tools/bench_ws -collection:onaz=.

import "core:fmt"
import "core:time"
import wc "onaz:net/ws/codec"

bench_parse :: proc(label: string, payload_len: int, masked: bool, iters: int) {
	frame := make([]u8, payload_len + 16)
	defer delete(frame)
	payload := make([]u8, payload_len)
	defer delete(payload)
	for i in 0 ..< payload_len {
		payload[i] = u8('a' + i % 26)
	}
	key := wc.generate_mask_key()
	n, err := wc.encode_frame_ex(frame, .Binary, payload, true, false, key, masked)
	if err != .None {
		fmt.println(label, "encode failed:", err)
		return
	}
	frame = frame[:n]
	c: wc.Codec
	defer wc.codec_destroy(&c)
	role := wc.Role.Client if !masked else wc.Role.Server
	if wc.codec_init(&c, role) != .None {
		return
	}
	// Masked rows cycle through a ring of frame copies: each feed unmasks
	// in place (toggling the payload), so no per-iteration memcpy dilutes
	// the unmask measurement. Payload correctness is not checked here.
	ring_count := 8
	ring := make([][]u8, ring_count)
	defer {
		for cpy in ring {
			delete(cpy)
		}
		delete(ring)
	}
	for i in 0 ..< ring_count {
		f := make([]u8, len(frame))
		copy(f, frame)
		ring[i] = f
	}
	start := time.tick_now()
	for it in 0 ..< iters {
		src := frame
		if masked {
			src = ring[it % ring_count]
		}
		_, ev, ferr := wc.feed(&c, src)
		if ferr != .None || ev == nil {
			fmt.println(label, "feed failed:", ferr)
			return
		}
	}
	elapsed := time.tick_since(start)
	secs := time.duration_seconds(elapsed)
	bytes := f64(payload_len) * f64(iters)
	rate := bytes / secs / 1e9
	unit := "GB/s (payload touched)"
	if !masked {
		rate = f64(iters) / secs
		unit = "frames/s (header only)"
	}
	fmt.printf("%-28s %8d iters  %10.3f %s  (%d B msgs)\n", label, iters, rate, unit, payload_len)
}

bench_deflate :: proc(payload_len: int, iters: int) {
	cli: wc.Codec
	srv: wc.Codec
	defer wc.codec_destroy(&cli)
	defer wc.codec_destroy(&srv)
	opts := wc.Options{permessage_deflate = true}
	e1 := wc.codec_init(&cli, .Client, opts); _ = e1
	e2 := wc.codec_init(&srv, .Server, opts); _ = e2
	payload := make([]u8, payload_len)
	defer delete(payload)
	for i in 0 ..< payload_len {
		payload[i] = u8('a' + (i / 9) % 26)
	}
	frame := make([]u8, payload_len + 4096)
	defer delete(frame)
	key := wc.generate_mask_key()
	start := time.tick_now()
	for _ in 0 ..< iters {
		n, err := wc.encode_message(&cli, frame, .Binary, payload, key, true)
		if err != .None {
			fmt.println("deflate encode failed:", err)
			return
		}
		_, ev, ferr := wc.feed(&srv, frame[:n])
		if ferr != .None || ev == nil {
			fmt.println("deflate feed failed:", ferr)
			return
		}
	}
	elapsed := time.tick_since(start)
	secs := time.duration_seconds(elapsed)
	fmt.printf("%-28s %8d iters  %10.0f round trips/s  (%d B msgs)\n", "deflate round trip", iters, f64(iters) / secs, payload_len)
}

main :: proc() {
	fmt.println("== parse (zero-copy, unmasked) ==")
	bench_parse("parse 64 B (header only)", 64, false, 200000)
	bench_parse("parse 4 KiB (header only)", 4096, false, 20000)
	bench_parse("parse 1 MiB (header only)", 1 << 20, false, 200)
	fmt.println("== parse + unmask (masked client frames) ==")
	bench_parse("parse+unmask 64 B", 64, true, 200000)
	bench_parse("parse+unmask 4 KiB", 4096, true, 20000)
	bench_parse("parse+unmask 1 MiB", 1 << 20, true, 200)
	fmt.println("== permessage-deflate round trips ==")
	bench_deflate(64, 20000)
	bench_deflate(4096, 2000)
	bench_deflate(1 << 20, 20)
}
