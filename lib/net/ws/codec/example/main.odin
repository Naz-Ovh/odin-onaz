package main

// Offline demo: an in-memory client/server loopback through the codec.
// No network, no files. The high-level API is encode_message + feed;
// the low-level frame procs are shown at the end.

import "core:fmt"
import wc "onaz:net/ws/codec"

feed_all :: proc(c: ^wc.Codec, stream: []u8) -> wc.Event {
	data := stream
	for {
		n, ev, err := wc.feed(c, data)
		if err == .Need_More {
			return nil
		}
		if err != .None {
			fmt.println("feed error:", err)
			return nil
		}
		if ev != nil {
			return ev
		}
		data = data[n:]
	}
}

main :: proc() {
	// Handshake primitive.
	acc: [wc.ACCEPT_KEY_LEN]u8
	n, aerr := wc.accept_key("dGhlIHNhbXBsZSBub25jZQ==", acc[:])
	if aerr == .None {
		fmt.printf("accept key: %s\n", acc[:n])
	}

	client: wc.Codec
	server: wc.Codec
	defer wc.codec_destroy(&client)
	defer wc.codec_destroy(&server)
	opts := wc.Options{permessage_deflate = true}
	if wc.codec_init(&client, .Client, opts) != .None {
		return
	}
	if wc.codec_init(&server, .Server, opts) != .None {
		return
	}

	// High-level: client encodes one masked text frame, server decodes.
	frame: [1024]u8
	key := wc.generate_mask_key()
	sent, serr := wc.encode_message(&client, frame[:], .Text, transmute([]u8)string("Hello, codec!"), key)
	if serr != .None {
		fmt.println("encode failed:", serr)
		return
	}
	ev := feed_all(&server, frame[:sent])
	if msg, ok := ev.(wc.Message); ok {
		fmt.printf("server received (%v): %s\n", msg.kind, msg.data)
	}

	// High-level with permessage-deflate compression.
	long := transmute([]u8)string("compress me compress me compress me compress me compress me compress me")
	sent2, serr2 := wc.encode_message(&client, frame[:], .Text, long, key, true)
	if serr2 != .None {
		fmt.println("compressed encode failed:", serr2)
		return
	}
	fmt.printf("compressed %d bytes on the wire (plain would be %d + header)\n", sent2, len(long))
	ev2 := feed_all(&server, frame[:sent2])
	if msg, ok := ev2.(wc.Message); ok {
		fmt.printf("server inflated %d bytes, match=%v\n", len(msg.data), string(msg.data) == string(long))
	}

	// Low-level: stateless frame encode/decode (RFC 6455 masked vector).
	raw: [16]u8
	vkey := [4]u8{0x37, 0xfa, 0x21, 0x3d}
	vn, verr := wc.encode_frame(raw[:], .Text, transmute([]u8)string("Hello"), true, true, vkey)
	if verr == .None {
		fmt.print("masked Hello frame:")
		for b in raw[:vn] {
			fmt.printf(" %02x", b)
		}
		fmt.println()
		hdr, hlen, herr := wc.frame_header_decode(raw[:vn])
		if herr == .None && hdr.masked {
			payload := raw[hlen:vn]
			wc.mask_apply(payload, hdr.mask_key, 0)
			fmt.printf("decoded: %s (opcode %v, %d payload bytes)\n", payload, hdr.opcode, hdr.payload_len)
		}
	}

	// Stateless permessage-deflate helpers.
	comp, cerr := wc.compress_permessage(long)
	if cerr == .None {
		defer delete(comp)
		back, derr := wc.decompress_permessage(comp, 1 << 20)
		if derr == .None {
			defer delete(back)
			fmt.printf("one-shot deflate round trip: %d -> %d -> %d bytes, match=%v\n", len(long), len(comp), len(back), string(back) == string(long))
		}
	}
}
