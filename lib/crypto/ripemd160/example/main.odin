package main

import ripemd160 "onaz:crypto/ripemd160"

import "core:fmt"

// print_digest prints a digest as hex.
print_digest :: proc(label: string, d: ripemd160.Digest) {
	fmt.print(label)
	for b in d {
		fmt.printf("%02x", b)
	}
	fmt.println("")
}

// High level: one-shot hash and hash160. Low level: the same digest
// through the streaming Context in odd-sized chunks.
main :: proc() {
	msg := transmute([]u8)string("abc")
	print_digest("hash:    ", ripemd160.hash(msg))
	print_digest("hash160: ", ripemd160.hash160(msg))
	ctx: ripemd160.Context
	ripemd160.init(&ctx)
	ripemd160.update(&ctx, msg[:1])
	ripemd160.update(&ctx, msg[1:])
	out: ripemd160.Digest
	ripemd160.final(&ctx, &out)
	print_digest("stream:  ", out)
}
