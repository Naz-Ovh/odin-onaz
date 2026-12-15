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

// parse_and_validate decodes the accumulated header and applies codec
// policy: masking by role, RSV1 only for negotiated deflate on a data
// start frame, fragment ordering, and size caps. On success c.hdr holds
// the header.
@(require_results)
parse_and_validate :: proc(c: ^Codec) -> Error {
	hdr, _, err := frame_header_decode(c.hdr_buf[:c.hdr_need])
	if err != .None {
		return err
	}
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
		if compressed_msg {
			if cur + hdr.payload_len > u64(c.max_message) + COMPRESSED_SLACK {
				return .Too_Large
			}
		} else if cur + hdr.payload_len > u64(c.max_message) {
			return .Too_Large
		}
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

// complete_control builds the event for a control payload in payload
// (zero-copy slice or the control buffer).
complete_control :: proc(c: ^Codec, payload: []u8) -> (Event, Error) {
	switch c.hdr.opcode {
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

// complete_message finishes a data message whose (possibly compressed)
// bytes are fully assembled in c.frag: decompress if needed, verify
// text, and produce the Message event. Non-final frames return a nil
// event with Need_More.
complete_message :: proc(c: ^Codec) -> (Event, Error) {
	if !c.hdr.fin {
		return nil, .Need_More
	}
	if c.frag_compressed {
		// Stage the compressed bytes into inf_in (prepare copies), so
		// frag can be cleared and reused as the decompressed output.
		prepare_inflate_input(c, c.frag[:])
		clear(&c.frag)
		if err := inflate_prepared(c, &c.frag); err != .None {
			return nil, err
		}
		if c.frag_kind == .Text && !utf8_validate(c.frag[:]) {
			c.frag_active = false
			return nil, .UTF8
		}
	} else if c.frag_kind == .Text {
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
