package ws_codec

// Stateless decoding of a frame that arrived whole, so a server connection needs no Codec
// until a frame is split, fragmented or compressed.

// decode_whole decodes one masked frame that is complete in data and needs no state: an
// unfragmented, uncompressed data frame of at most max_message bytes, or a control frame.
// The payload is unmasked in place. consumed is 0 when a Codec must take the bytes, also for
// every header it would reject. Do not call it while a fragmented message is open.
@(require_results)
decode_whole :: #force_inline proc(data: []u8, max_message: int) -> (consumed: int, ev: Event, err: Error) {
	if len(data) < 6 {
		return 0, nil, .Need_More
	}
	b0 := data[0]
	b1 := data[1]
	op := b0 & 0x0f
	// FIN set, RSV clear, masked.
	if (b0 & 0xf0) != 0x80 || (b1 & 0x80) == 0 {
		return 0, nil, .Need_More
	}
	plen := int(b1 & 0x7f)
	head := 6
	switch plen {
	case 126:
		if len(data) < 8 {
			return 0, nil, .Need_More
		}
		plen = (int(data[2]) << 8) | int(data[3])
		head = 8
		if plen < 126 {
			return 0, nil, .Need_More
		}
	case 127:
		if len(data) < 14 {
			return 0, nil, .Need_More
		}
		value: u64
		for i in 2 ..< 10 {
			value = (value << 8) | u64(data[i])
		}
		// Values with the top bit set or below 65536 are protocol errors.
		if value < 65536 || value > u64(max(int)) {
			return 0, nil, .Need_More
		}
		plen = int(value)
		head = 14
	}
	if plen > len(data) - head {
		return 0, nil, .Need_More
	}
	end := head + plen
	payload := data[head:end]
	key := [4]u8{data[head - 4], data[head - 3], data[head - 2], data[head - 1]}
	switch op {
	case 0x1, 0x2:
		if plen > max_message {
			return 0, nil, .Need_More
		}
		kind := Message_Kind.Text if op == 0x1 else Message_Kind.Binary
		if !unmask_data(payload, key, kind) {
			return end, nil, .UTF8
		}
		return end, Message{kind = kind, data = payload}, .None
	case 0x8, 0x9, 0xa:
		if head != 6 || plen > MAX_CONTROL_PAYLOAD {
			return 0, nil, .Need_More
		}
		mask_apply(payload, key, 0)
		cev, cerr := control_event(Opcode(op), payload)
		return end, cev, cerr
	}
	return 0, nil, .Need_More
}

// codec_idle reports whether c holds nothing of an unfinished frame or message.
codec_idle :: proc "contextless" (c: ^Codec) -> bool {
	return c.state == .Header && c.hdr_have == 0 && !c.frag_active
}

// codec_reuse readies an idle codec without permessage-deflate for another connection. Its
// buffers and allocator are kept. max_message 0 selects DEFAULT_MAX_MESSAGE.
codec_reuse :: proc(c: ^Codec, role: Role, max_message: int) {
	c.role = role
	c.opts = {max_message = max_message}
	c.max_message = max_message != 0 ? max_message : DEFAULT_MAX_MESSAGE
	reset_header(c)
	c.state = .Header
	c.payload_left = 0
	c.mask_done = 0
	c.ctrl_have = 0
	clear(&c.frag)
	c.frag_active = false
	c.utf8 = {}
}
