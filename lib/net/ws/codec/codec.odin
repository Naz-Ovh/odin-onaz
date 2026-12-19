package ws_codec

// The feed state machine: bytes in, events out, no I/O.
//
// feed contract: pass the next chunk of the byte stream; it returns how
// many bytes of this chunk were absorbed (consumed), one Event when a
// frame or reassembled message completed, and an Error. Advance your
// buffer by consumed and call again until err is Need_More with
// consumed == len(chunk): every byte of that chunk is then stored in the
// codec (split header, partial payload, or a non-final fragment) and
// may be discarded. When an event is returned, consumed ends exactly at
// the frame boundary. Need_More with a nil event also follows a
// non-final fragment, which is complete but yields no message yet.
//
// The zero-copy fast path: a whole unfragmented frame present in the
// current chunk returns a slice of the caller's buffer (unmasked in
// place). Only fragmented, partial or compressed frames are copied into
// the bounded fragment buffer. Errors are fatal: destroy the codec.

import deflate "core:compress/deflate"

// codec_init prepares c for role. opts.max_message 0 selects
// DEFAULT_MAX_MESSAGE. Nothing is allocated here; buffers grow lazily
// with allocator. c must not hold a live codec (destroy it first).
@(require_results)
codec_init :: proc(c: ^Codec, role: Role, opts := OPTS_DEFAULT, allocator := context.allocator) -> Error {
	if c == nil {
		return .Invalid_Argument
	}
	if opts.max_message < 0 {
		return .Invalid_Argument
	}
	if !window_bits_valid(opts.deflate.server_max_window_bits) || !window_bits_valid(opts.deflate.client_max_window_bits) {
		return .Invalid_Argument
	}
	// The compressor always uses a 32 KiB window, so agreed parameters
	// must not limit our outbound direction below 15 (see deflate.odin).
	outbound_bits := opts.deflate.server_max_window_bits if role == .Server else opts.deflate.client_max_window_bits
	outbound_no_ctx := opts.deflate.server_no_context_takeover if role == .Server else opts.deflate.client_no_context_takeover
	if !outbound_no_ctx && outbound_bits >= 8 && outbound_bits < 15 {
		return .Invalid_Argument
	}
	c^ = {}
	c.allocator = allocator
	c.role = role
	c.opts = opts
	c.max_message = opts.max_message
	if c.max_message == 0 {
		c.max_message = DEFAULT_MAX_MESSAGE
	}
	c.frag = dyn_with(allocator)
	c.history = dyn_with(allocator)
	c.inf_in = dyn_with(allocator)
	c.enc_scratch = dyn_with(allocator)
	c.comp_out = dyn_with(allocator)
	c.ready = true
	return .None
}

// codec_destroy releases every buffer owned by c and leaves the zero
// value. Safe on a zero Codec and on nil.
codec_destroy :: proc(c: ^Codec) {
	if c == nil {
		return
	}
	if c.comp_ready {
		deflate.writer_destroy(&c.comp_writer)
	}
	if c.rdr != nil {
		free(c.rdr, c.allocator)
	}
	delete(c.frag)
	delete(c.history)
	delete(c.inf_in)
	delete(c.enc_scratch)
	delete(c.comp_out)
	delete(c.inf_backing, c.allocator)
	delete(c.rdr_window, c.allocator)
	delete(c.comp_window, c.allocator)
	c^ = {}
}

reset_header :: proc(c: ^Codec) {
	c.hdr_buf = {}
	c.hdr_have = 0
	c.hdr_need = 0
	c.hdr = {}
}

// header_need_of computes the full header length from the second byte.
header_need_of :: proc "contextless" (b1: u8) -> int {
	n := 2
	len7 := b1 & 0x7f
	if len7 == 126 {
		n = 4
	} else if len7 == 127 {
		n = 10
	}
	if (b1 & 0x80) != 0 {
		n += 4
	}
	return n
}

// feed_header_phase copies header bytes into hdr_buf until the header is
// complete or data runs out. Returns bytes taken.
feed_header_phase :: proc(c: ^Codec, data: []u8) -> (taken: int) {
	for taken < len(data) {
		if c.hdr_have >= 2 && c.hdr_have >= c.hdr_need {
			break
		}
		want := 2 - c.hdr_have
		if c.hdr_have >= 2 {
			want = c.hdr_need - c.hdr_have
		}
		k := min(want, len(data) - taken)
		copy(c.hdr_buf[c.hdr_have:c.hdr_have + k], data[taken:taken + k])
		c.hdr_have += k
		taken += k
		if c.hdr_have == 2 && c.hdr_need == 0 {
			c.hdr_need = header_need_of(c.hdr_buf[1])
		}
	}
	return taken
}

// validate_header_policy applies codec policy to a decoded header:
// masking by role, RSV1 only for negotiated deflate on a data start
// frame, fragment ordering, and size caps.
@(require_results)
validate_header_policy :: proc(c: ^Codec, hdr: Frame_Header) -> Error {
	if c.role == .Server && !hdr.masked {
		return .Protocol
	}
	if c.role == .Client && hdr.masked {
		return .Protocol
	}
	if hdr.rsv1 {
		if !c.opts.permessage_deflate {
			return .Protocol
		}
		if hdr.opcode == .Continuation || opcode_is_control(hdr.opcode) {
			return .Protocol
		}
	}
	switch hdr.opcode {
	case .Text, .Binary:
		if c.frag_active {
			return .Protocol
		}
	case .Continuation:
		if !c.frag_active {
			return .Protocol
		}
	case .Close, .Ping, .Pong:
	}
	cur: u64
	compressed_msg := false
	if c.frag_active {
		cur = u64(len(c.frag))
		compressed_msg = c.frag_compressed
	} else {
		compressed_msg = hdr.rsv1
	}
	if hdr.opcode == .Text || hdr.opcode == .Binary || hdr.opcode == .Continuation {
		limit := u64(c.max_message)
		if compressed_msg {
			limit += COMPRESSED_SLACK
		}
		if cur > limit || hdr.payload_len > limit - cur {
			return .Too_Large
		}
	}
	return .None
}

// parse_and_validate decodes the accumulated header and applies codec
// policy. On success c.hdr holds the header.
@(require_results)
parse_and_validate :: proc(c: ^Codec) -> Error {
	hdr, _, err := frame_header_decode(c.hdr_buf[:c.hdr_need])
	if err != .None {
		return err
	}
	if perr := validate_header_policy(c, hdr); perr != .None {
		return perr
	}
	c.hdr = hdr
	return .None
}

// start_payload arms the Payload state for the header in c.hdr.
start_payload :: proc(c: ^Codec) -> Error {
	c.payload_left = int(c.hdr.payload_len)
	c.mask_done = 0
	c.state = .Payload
	if opcode_is_control(c.hdr.opcode) {
		c.ctrl_have = 0
		return .None
	}
	if c.hdr.opcode != .Continuation {
		clear(&c.frag)
		c.frag_active = true
		c.frag_kind = .Text if c.hdr.opcode == .Text else .Binary
		c.frag_compressed = c.hdr.rsv1
		c.utf8 = {}
	}
	return .None
}

// copy_payload absorbs up to payload_left bytes of the current frame
// into the fragment or control buffer, unmasking in place in data first.
// complete is true when the frame payload has fully arrived.
copy_payload :: proc(c: ^Codec, data: []u8) -> (taken: int, complete: bool, err: Error) {
	take := min(c.payload_left, len(data))
	chunk := data[:take]
	if c.hdr.masked {
		mask_apply(chunk, c.hdr.mask_key, c.mask_done)
	}
	if opcode_is_control(c.hdr.opcode) {
		copy(c.ctrl_buf[c.ctrl_have:], chunk)
		c.ctrl_have += take
	} else {
		append(&c.frag, ..chunk)
		if !c.frag_compressed && c.frag_kind == .Text {
			if !utf8_validate_stream(&c.utf8, chunk) {
				return take, false, .UTF8
			}
		}
	}
	c.payload_left -= take
	c.mask_done += take
	return take, c.payload_left == 0, .None
}

// control_event builds the event for one control frame payload
// (zero-copy slice or the control buffer).
@(require_results)
control_event :: proc(opcode: Opcode, payload: []u8) -> (Event, Error) {
	switch opcode {
	case .Ping:
		return Ping{data = payload}, .None
	case .Pong:
		return Pong{data = payload}, .None
	case .Close:
		if len(payload) == 0 {
			return Close{code = 1005}, .None
		}
		if len(payload) == 1 {
			return nil, .Protocol
		}
		code := (u16(payload[0]) << 8) | u16(payload[1])
		if !close_code_valid(code) {
			return nil, .Protocol
		}
		reason := payload[2:]
		if !utf8_validate(reason) {
			return nil, .UTF8
		}
		return Close{code = code, reason = reason}, .None
	case .Continuation, .Text, .Binary:
		return nil, .Protocol
	}
	return nil, .Protocol
}

// complete_control builds the event for a control payload assembled in
// c.ctrl_buf.
complete_control :: proc(c: ^Codec, payload: []u8) -> (Event, Error) {
	return control_event(c.hdr.opcode, payload)
}

// complete_compressed_message stages compressed bytes, inflates into frag,
// verifies text, and returns the completed Message event.
@(private, require_results)
complete_compressed_message :: proc(c: ^Codec, compressed: []u8) -> (Event, Error) {
	if err := prepare_inflate_input(c, compressed); err != .None {
		return nil, err
	}
	compressed_len := len(compressed)
	clear(&c.frag)
	if rerr := reserve(&c.frag, compressed_len); rerr != nil {
		return nil, .Out_Of_Memory
	}
	if err := inflate_prepared(c, &c.frag); err != .None {
		return nil, err
	}
	if c.frag_kind == .Text && !utf8_validate(c.frag[:]) {
		c.frag_active = false
		return nil, .UTF8
	}
	c.frag_active = false
	return Message{kind = c.frag_kind, data = c.frag[:]}, .None
}

// complete_whole_compressed handles a whole compressed data frame already
// present in the caller buffer: unmask payload in place, arm assembly state,
// and complete the message through the shared compressed path.
@(private, require_results)
complete_whole_compressed :: proc(c: ^Codec, hdr: Frame_Header, payload: []u8) -> (Event, Error) {
	if hdr.masked {
		mask_apply(payload, hdr.mask_key, 0)
	}
	c.frag_active = true
	c.frag_kind = .Text if hdr.opcode == .Text else .Binary
	c.frag_compressed = true
	c.utf8 = {}
	return complete_compressed_message(c, payload)
}

// complete_message finishes a data message whose (possibly compressed)
// bytes are fully assembled in c.frag: decompress if needed, verify
// text, and produce the Message event. Non-final frames return a nil
// event with Need_More.
complete_message :: proc(c: ^Codec) -> (Event, Error) {
	if !c.hdr.fin {
		return nil, .Need_More
	}
	if c.frag_compressed {
		return complete_compressed_message(c, c.frag[:])
	}
	if c.frag_kind == .Text {
		if !utf8_validate_finish(&c.utf8) {
			c.frag_active = false
			return nil, .UTF8
		}
	}
	ev := Message{kind = c.frag_kind, data = c.frag[:]}
	c.frag_active = false
	return ev, .None
}

// finish_frame dispatches a completed frame in the general (copied or
// zero-length) path, where c.hdr still describes the frame.
@(require_results)
finish_frame :: proc(c: ^Codec) -> (Event, Error) {
	if opcode_is_control(c.hdr.opcode) {
		return complete_control(c, c.ctrl_buf[:c.ctrl_have])
	}
	return complete_message(c)
}

// feed absorbs one chunk of the stream. See the file header for the
// consumed/Need_More contract. data must be mutable: masked payloads
// are unmasked in place.
feed :: proc(c: ^Codec, data_in: []u8) -> (consumed: int, ev: Event, err: Error) {
	if c == nil || !c.ready {
		return 0, nil, .Invalid_Argument
	}
	data := data_in
	// Direct fast path: with no split header pending, decode the header
	// straight from the receive buffer (no header copy, no second parse)
	// for whole unmasked-in-place data frames and control frames. Split,
	// fragmented, compressed and partial frames fall through to the
	// general state machine below.
	if c.state == .Header && c.hdr_have == 0 && len(data) >= 2 {
		// Ultra-fast common case: server reading a whole masked,
		// unfragmented, uncompressed data frame with a 2- or 4-byte
		// length header already in the receive buffer. Decode the few
		// header bytes directly, unmask the payload in place and return
		// the zero-copy Message without building a header struct. Every
		// other shape falls through to the general decoder below.
		if c.role == .Server && !c.frag_active {
			b0 := data[0]
			b1 := data[1]
			op := b0 & 0x0f
			if (b0 & 0xf0) == 0x80 && (b1 & 0x80) != 0 && (op == 1 || op == 2) {
				kind := Message_Kind.Text if op == 1 else Message_Kind.Binary
				len7 := int(b1 & 0x7f)
				if len7 <= 125 {
					if len(data) >= 6 + len7 && len7 <= c.max_message {
						payload := data[6:6 + len7]
						if len7 > 0 {
							mask_apply(payload, [4]u8{data[2], data[3], data[4], data[5]}, 0)
						}
						if kind == .Text && !utf8_validate(payload) {
							return 6 + len7, nil, .UTF8
						}
						return 6 + len7, Message{kind = kind, data = payload}, .None
					}
				} else if len7 == 126 && len(data) >= 4 {
					plen := (int(data[2]) << 8) | int(data[3])
					if plen >= 126 && plen <= c.max_message && len(data) >= 8 + plen {
						payload := data[8:8 + plen]
						mask_apply(payload, [4]u8{data[4], data[5], data[6], data[7]}, 0)
						if kind == .Text && !utf8_validate(payload) {
							return 8 + plen, nil, .UTF8
						}
						return 8 + plen, Message{kind = kind, data = payload}, .None
					}
				}
			}
		}
		hdr, hlen, herr := frame_header_decode(data)
		if herr == .None {
			if perr := validate_header_policy(c, hdr); perr != .None {
				return hlen, nil, perr
			}
			plen := int(hdr.payload_len)
			fits := plen <= len(data) - hlen
			is_data := hdr.opcode == .Text || hdr.opcode == .Binary
			if is_data && hdr.fin && !hdr.rsv1 && !c.frag_active && fits {
				payload := data[hlen:hlen + plen]
				if hdr.masked && plen > 0 {
					mask_apply(payload, hdr.mask_key, 0)
				}
				kind := Message_Kind.Text if hdr.opcode == .Text else Message_Kind.Binary
				if kind == .Text && !utf8_validate(payload) {
					return hlen + plen, nil, .UTF8
				}
				return hlen + plen, Message{kind = kind, data = payload}, .None
			}
			if is_data && hdr.fin && hdr.rsv1 && !c.frag_active && plen > 0 && fits {
				cev, cerr := complete_whole_compressed(c, hdr, data[hlen:hlen + plen])
				reset_header(c)
				return hlen + plen, cev, cerr
			}
			if opcode_is_control(hdr.opcode) && fits {
				payload := data[hlen:hlen + plen]
				if hdr.masked && plen > 0 {
					mask_apply(payload, hdr.mask_key, 0)
				}
				cev, cerr := control_event(hdr.opcode, payload)
				return hlen + plen, cev, cerr
			}
		}
	}
	if c.state == .Payload {
		taken, complete, cerr := copy_payload(c, data)
		consumed += taken
		if cerr != .None {
			return consumed, nil, cerr
		}
		if !complete {
			return consumed, nil, .Need_More
		}
		c.state = .Header
		fev, ferr := finish_frame(c)
		reset_header(c)
		return consumed, fev, ferr
	}
	taken := feed_header_phase(c, data)
	consumed += taken
	data = data[taken:]
	if c.hdr_have < 2 || c.hdr_have < c.hdr_need {
		return consumed, nil, .Need_More
	}
	if perr := parse_and_validate(c); perr != .None {
		return consumed, nil, perr
	}
	plen := int(c.hdr.payload_len)
	is_data := c.hdr.opcode == .Text || c.hdr.opcode == .Binary
	// Zero-copy fast path: whole unfragmented plain data frame here.
	if is_data && c.hdr.fin && !c.hdr.rsv1 && !c.frag_active && plen > 0 && len(data) >= plen {
		payload := data[:plen]
		if c.hdr.masked {
			mask_apply(payload, c.hdr.mask_key, 0)
		}
		kind := Message_Kind.Text if c.hdr.opcode == .Text else Message_Kind.Binary
		reset_header(c)
		if kind == .Text && !utf8_validate(payload) {
			return consumed + plen, nil, .UTF8
		}
		return consumed + plen, Message{kind = kind, data = payload}, .None
	}
	if opcode_is_control(c.hdr.opcode) && plen > 0 && len(data) >= plen {
		payload := data[:plen]
		if c.hdr.masked {
			mask_apply(payload, c.hdr.mask_key, 0)
		}
		fev, ferr := complete_control(c, payload)
		reset_header(c)
		return consumed + plen, fev, ferr
	}
	// General path: arm assembly (also handles zero-length frames).
	if serr := start_payload(c); serr != .None {
		return consumed, nil, serr
	}
	c.hdr_have = 0
	c.hdr_need = 0
	if plen == 0 {
		c.state = .Header
		fev, ferr := finish_frame(c)
		reset_header(c)
		return consumed, fev, ferr
	}
	taken2, complete, cerr := copy_payload(c, data)
	consumed += taken2
	if cerr != .None {
		return consumed, nil, cerr
	}
	if !complete {
		return consumed, nil, .Need_More
	}
	c.state = .Header
	fev, ferr := finish_frame(c)
	reset_header(c)
	return consumed, fev, ferr
}
