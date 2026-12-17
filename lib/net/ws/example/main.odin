package main

import "core:fmt"
import "onaz:net/ws"

// This example runs offline. It demonstrates the low-level frame codec
// round trip; the high-level API is shown below in a comment:
//
//	conn, err := ws.connect("wss://example.com/socket",
//		ws.Connect_Options{subprotocols = []string{"chat"}})
//	if err != .None { return }
//	defer ws.conn_destroy(&conn)
//	ws.send_text(&conn, "hello")
//	msg, rerr := ws.recv(&conn, context.allocator)
//	if rerr == .None {
//		defer delete(msg.data, context.allocator)
//	}
//	ws.close(&conn, 1000, "bye")

main :: proc() {
	payload := transmute([]u8)string("Hello")
	key := [4]u8{0x37, 0xfa, 0x21, 0x3d}
	frame: [64]u8
	n, err := ws.frame_encode(frame[:], .Text, payload, key, true)
	if err != .None {
		fmt.println("encode failed:", err)
		return
	}
	fmt.print("encoded frame:")
	for i in 0 ..< n {
		fmt.printf(" %02x", frame[i])
	}
	fmt.println()

	hdr, consumed, derr := ws.frame_header_decode(frame[:n])
	if derr != .None {
		fmt.println("header decode failed:", derr)
		return
	}
	decoded: [64]u8
	copy(decoded[:int(hdr.payload_len)], frame[consumed:n])
	ws.mask_apply(decoded[:int(hdr.payload_len)], hdr.mask_key, 0)
	if !ws.utf8_validate(decoded[:int(hdr.payload_len)]) {
		fmt.println("invalid UTF-8")
		return
	}
	fmt.printf("decoded text: %s (len=%d, opcode=%v)\n", decoded[:int(hdr.payload_len)], hdr.payload_len, hdr.opcode)
}
