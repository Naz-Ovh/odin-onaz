package main

import "onaz:encoding/base58"

import "core:fmt"

// High-level encode/decode, then the same work through the low-level
// *_into procs with caller-owned buffers. No input files are read.
main :: proc() {
	data := transmute([]u8)string("hello world")
	// High level: one call each way.
	encoded := base58.encode(data)
	defer delete(encoded)
	decoded, err := base58.decode(encoded)
	defer delete(decoded)
	if err != .None {
		fmt.println("decode failed")
		return
	}
	fmt.printfln("high: %s -> %s -> %s", data, encoded, decoded)
	// Low level: fixed caller buffers, exact lengths come back.
	enc_buf: [32]u8
	n, eerr := base58.encode_into(enc_buf[:], data)
	if eerr != .None {
		fmt.println("encode_into failed")
		return
	}
	dec_buf: [32]u8
	dn, derr := base58.decode_into(dec_buf[:], string(enc_buf[:n]))
	if derr != .None {
		fmt.println("decode_into failed")
		return
	}
	fmt.printfln("low:  %s -> %s", enc_buf[:n], dec_buf[:dn])
	// Base58Check (payload + 4-byte double-SHA256 checksum).
	payload: [21]u8
	payload[1] = 0x01
	checked := base58.check_encode(payload[:])
	defer delete(checked)
	back, cerr := base58.check_decode(checked)
	defer delete(back)
	if cerr != .None {
		fmt.println("check_decode failed")
		return
	}
	fmt.printfln("check: %s (payload %d bytes)", checked, len(back))
}
