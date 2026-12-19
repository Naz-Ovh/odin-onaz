package ws_codec

// Permessage-deflate (RFC 7692) over core:compress/deflate, plus the
// extension offer/response parameter handling.
//
// What core:compress/deflate provides (checked in
// /usr/local/Odin/core/compress/deflate): raw DEFLATE streams, a
// streaming Writer whose writer_flush performs a zlib-style sync flush
// (ends the current block, then an empty stored block, i.e. the trailing
// 00 00 ff ff), and a streaming Reader that keeps its LZ77 window.
// What it lacks is a message-boundary inflate for sync-flushed streams:
// its Reader only completes at a final block. The smallest missing piece
// therefore lives here: each compressed message is inflated by appending
// the stripped 00 00 ff ff plus one empty final stored block
// (01 00 00 ff ff), which terminates the stream cleanly, into a fresh
// Reader whose window is seeded with the previous plaintext history when
// context takeover applies. Compression uses one persistent Writer
// (context takeover) or a reset Writer per message (no takeover), which
// is the shared-compressor mode: low memory, no cross-message state.
//
// Window bits: the stdlib Writer always uses a 32 KiB window, so this
// codec cannot honour an outbound *_max_window_bits below 15 (it might
// emit distances the peer cannot resolve). Negotiation therefore never
// agrees to one: as a server we decline offers limiting our outbound
// server window (unless no-context takeover already removes the window),
// as a client we reject responses limiting our outbound client window,
// and codec_init rejects agreed parameters that do so. Inbound limits
// below 15 are accepted and bound the receive history kept.

import "base:runtime"
import "core:compress"
import deflate "core:compress/deflate"
import "core:fmt"
import "core:io"
import "core:strings"

// Permessage_Deflate is the set of permessage-deflate extension
// parameters. Window-bits fields are 0 when absent, -1 when present
// without a value (only meaningful for client_max_window_bits in an
// offer and server_max_window_bits in a response), or 8..15.
Permessage_Deflate :: struct {
	server_no_context_takeover: bool,
	client_no_context_takeover: bool,
	server_max_window_bits:     int,
	client_max_window_bits:     int,
}

// Deflate_Caps is what the server side offers to honour when negotiating
// with deflate_negotiate_server. Window-bits fields are 0 (meaning 15)
// or 8..15; server_max_window_bits below 15 is rejected (see file
// header), while client_max_window_bits bounds only the inbound
// direction and may be below 15.
Deflate_Caps :: struct {
	server_no_context_takeover: bool,
	client_no_context_takeover: bool,
	server_max_window_bits:     int,
	client_max_window_bits:     int,
}

HANDSHAKE_HEADER_NAME :: "Sec-WebSocket-Extensions"

@(require_results)
window_bits_valid :: proc "contextless" (v: int) -> bool {
	return v == 0 || v == -1 || (v >= 8 && v <= 15)
}

@(require_results)
caps_bits :: proc(v: int) -> (int, Error) {
	if v == 0 {
		return 15, .None
	}
	if v < 8 || v > 15 {
		return 0, .Invalid_Argument
	}
	return v, .None
}

// deflate_params_parse finds the permessage-deflate element in a
// Sec-WebSocket-Extensions header value (a comma-separated list) and
// parses its parameters. found is false when the extension is absent.
// Malformed parameters (duplicate, a value on a takeover flag, window
// bits outside 8..15) are Handshake errors; unknown parameters are
// ignored for forward compatibility.
@(require_results)
deflate_params_parse :: proc(value: []u8) -> (params: Permessage_Deflate, found: bool, err: Error) {
	start := 0
	in_quote := false
	for i := 0; i <= len(value); i += 1 {
		if i < len(value) {
			c := value[i]
			if c == '"' && (i == 0 || value[i - 1] != '\\') {
				in_quote = !in_quote
				continue
			}
			if c != ',' || in_quote {
				continue
			}
		}
		elem := trim_ows(value[start:i])
		start = i + 1
		if len(elem) == 0 {
			continue
		}
		name_end := len(elem)
		for j in 0 ..< len(elem) {
			if elem[j] == ';' {
				name_end = j
				break
			}
		}
		if bytes_eq_ignore_case(trim_ows(elem[:name_end]), "permessage-deflate") {
			p, perr := deflate_element_parse(elem)
			return p, true, perr
		}
		if i == len(value) {
			break
		}
	}
	return {}, false, .None
}

@(require_results)
deflate_element_parse :: proc(elem: []u8) -> (params: Permessage_Deflate, err: Error) {
	// Split on ';' (parameter values here are tokens or numbers).
	parts_start := 0
	first := true
	for i := 0; i <= len(elem); i += 1 {
		if i < len(elem) && elem[i] != ';' {
			continue
		}
		part := trim_ows(elem[parts_start:i])
		parts_start = i + 1
		if first {
			first = false
			continue
		}
		if len(part) == 0 {
			continue
		}
		eq := -1
		for j in 0 ..< len(part) {
			if part[j] == '=' {
				eq = j
				break
			}
		}
		name := part
		has_value := false
		val: []u8
		if eq >= 0 {
			name = trim_ows(part[:eq])
			val = trim_ows(part[eq + 1:])
			has_value = true
		}
		if !is_token_bytes(name) {
			return {}, .Handshake
		}
		switch {
		case bytes_eq_ignore_case(name, "server_no_context_takeover"):
			if has_value || params.server_no_context_takeover {
				return {}, .Handshake
			}
			params.server_no_context_takeover = true
		case bytes_eq_ignore_case(name, "client_no_context_takeover"):
			if has_value || params.client_no_context_takeover {
				return {}, .Handshake
			}
			params.client_no_context_takeover = true
		case bytes_eq_ignore_case(name, "server_max_window_bits"):
			if params.server_max_window_bits != 0 {
				return {}, .Handshake
			}
			v, verr := parse_window_bits(val, has_value)
			if verr != .None {
				return {}, verr
			}
			params.server_max_window_bits = v
		case bytes_eq_ignore_case(name, "client_max_window_bits"):
			if params.client_max_window_bits != 0 {
				return {}, .Handshake
			}
			v, verr := parse_window_bits(val, has_value)
			if verr != .None {
				return {}, verr
			}
			params.client_max_window_bits = v
		case:
			// Unknown extension parameter: ignore.
		}
	}
	return params, .None
}

@(require_results)
parse_window_bits :: proc(val: []u8, has_value: bool) -> (int, Error) {
	if !has_value {
		return -1, .None
	}
	if len(val) == 0 || len(val) > 2 {
		return 0, .Handshake
	}
	v := 0
	for c in val {
		if c < '0' || c > '9' {
			return 0, .Handshake
		}
		v = v * 10 + int(c - '0')
	}
	if v < 8 || v > 15 {
		return 0, .Handshake
	}
	return v, .None
}

// deflate_params_write writes one permessage-deflate extension element
// ("permessage-deflate; ...") to b.
@(require_results)
deflate_params_write :: proc(b: ^strings.Builder, p: Permessage_Deflate) -> Error {
	if b == nil || !window_bits_valid(p.server_max_window_bits) || !window_bits_valid(p.client_max_window_bits) {
		return .Invalid_Argument
	}
	strings.write_string(b, "permessage-deflate")
	if p.server_no_context_takeover {
		strings.write_string(b, "; server_no_context_takeover")
	}
	if p.client_no_context_takeover {
		strings.write_string(b, "; client_no_context_takeover")
	}
	if p.server_max_window_bits > 0 {
		fmt.sbprintf(b, "; server_max_window_bits=%d", p.server_max_window_bits)
	} else if p.server_max_window_bits == -1 {
		strings.write_string(b, "; server_max_window_bits")
	}
	if p.client_max_window_bits > 0 {
		fmt.sbprintf(b, "; client_max_window_bits=%d", p.client_max_window_bits)
	} else if p.client_max_window_bits == -1 {
		strings.write_string(b, "; client_max_window_bits")
	}
	return .None
}

// deflate_params_format formats p as an extension element string owned
// by the caller (delete with allocator).
@(require_results)
deflate_params_format :: proc(p: Permessage_Deflate, allocator := context.allocator) -> (string, Error) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	if err := deflate_params_write(&b, p); err != .None {
		return "", err
	}
	s, cerr := strings.clone(strings.to_string(b), allocator)
	if cerr != nil {
		return "", .Out_Of_Memory
	}
	return s, .None
}

// deflate_negotiate_server picks the response parameters for a client
// offer, honouring caps. A takeover flag is echoed only when the offer
// carried it and caps accept it. Window bits: our outbound (server)
// window cannot go below 15, so an offer with server_max_window_bits
// below 15 is declined with a Handshake error (the caller then proceeds
// without the extension) unless server_no_context_takeover was offered
// and accepted, which removes the window entirely; a caps value below
// 15 for our outbound direction is an Invalid_Argument. The inbound
// (client) window is answered with min(offered, caps), omitted at 15.
@(require_results)
deflate_negotiate_server :: proc(offer: Permessage_Deflate, caps: Deflate_Caps) -> (resp: Permessage_Deflate, err: Error) {
	if offer.server_max_window_bits == -1 {
		return {}, .Handshake // an offer must carry a value here
	}
	if caps.server_max_window_bits != 0 && caps.server_max_window_bits < 15 {
		return {}, .Invalid_Argument // cannot honour a smaller outbound window
	}
	if _, cerr := caps_bits(caps.server_max_window_bits); cerr != .None {
		return {}, cerr
	}
	cli_cap, cerr2 := caps_bits(caps.client_max_window_bits)
	if cerr2 != .None {
		return {}, cerr2
	}
	srv_no_ctx := offer.server_no_context_takeover && caps.server_no_context_takeover
	if srv_no_ctx {
		resp.server_no_context_takeover = true
	} else if offer.server_max_window_bits > 0 && offer.server_max_window_bits < 15 {
		return {}, .Handshake // would limit our outbound window below 15: decline
	}
	// server_max_window_bits == 15 (or absent) is the default: omitted.
	if offer.client_no_context_takeover && caps.client_no_context_takeover {
		resp.client_no_context_takeover = true
	} else if offer.client_max_window_bits != 0 {
		base := offer.client_max_window_bits
		if base == -1 {
			base = 15
		}
		chosen := min(base, cli_cap)
		if chosen < 15 {
			resp.client_max_window_bits = chosen
		}
	}
	return resp, .None
}

// deflate_response_check validates a server response against the client
// offer: every response parameter must have been offered, window bits
// in the response must not exceed the offered value, an offer must
// carry a value for server_max_window_bits, and a response limiting our
// outbound client window below 15 is rejected (this compressor cannot
// honour it; a smaller server window is the server's own promise and
// is accepted, bounding the history kept).
@(require_results)
deflate_response_check :: proc(offer: Permessage_Deflate, resp: Permessage_Deflate) -> Error {
	if offer.server_max_window_bits == -1 {
		return .Handshake
	}
	if resp.server_no_context_takeover && !offer.server_no_context_takeover {
		return .Handshake
	}
	if resp.client_no_context_takeover && !offer.client_no_context_takeover {
		return .Handshake
	}
	if resp.server_max_window_bits != 0 {
		if offer.server_max_window_bits == 0 {
			return .Handshake
		}
		sb := resp.server_max_window_bits
		if sb == -1 {
			// Valueless in a response means "as offered"; acceptable.
			sb = offer.server_max_window_bits
		}
		if sb < 8 || sb > 15 {
			return .Handshake
		}
		if offer.server_max_window_bits > 0 && sb > offer.server_max_window_bits {
			return .Handshake
		}
	}
	if resp.client_max_window_bits != 0 {
		if offer.client_max_window_bits == 0 {
			return .Handshake
		}
		cb := resp.client_max_window_bits
		if cb == -1 {
			cb = 15
		}
		if cb < 8 || cb > 15 {
			return .Handshake
		}
		if cb < 15 {
			return .Handshake // limits our outbound client window below 15
		}
		if offer.client_max_window_bits > 0 && cb > offer.client_max_window_bits {
			return .Handshake
		}
	}
	return .None
}

codec_send_no_takeover :: proc(c: ^Codec) -> bool {
	if c.role == .Server {
		return c.opts.deflate.server_no_context_takeover
	}
	return c.opts.deflate.client_no_context_takeover
}

codec_recv_no_takeover :: proc(c: ^Codec) -> bool {
	if c.role == .Server {
		return c.opts.deflate.client_no_context_takeover
	}
	return c.opts.deflate.server_no_context_takeover
}

codec_recv_history_keep :: proc(c: ^Codec) -> int {
	bits := 15
	v := c.opts.deflate.client_max_window_bits if c.role == .Server else c.opts.deflate.server_max_window_bits
	if v > 0 {
		bits = v
	}
	if bits > 15 {
		bits = 15
	}
	return 1 << uint(bits)
}

map_deflate_error :: proc(err: deflate.Error) -> Error {
	if err == nil {
		return .None
	}
	_, is_alloc := err.(runtime.Allocator_Error)
	if is_alloc {
		return .Out_Of_Memory
	}
	return .Deflate
}

source_stream_proc :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	s := (^Source)(stream_data)
	#partial switch mode {
	case .Read:
		if s.pos >= len(s.data) {
			return 0, .EOF
		}
		k := min(len(p), len(s.data) - s.pos)
		copy(p, s.data[s.pos:s.pos + k])
		s.pos += k
		return i64(k), nil
	case .Query:
		return io.query_utility({.Read, .Query})
	}
	return 0, .Unsupported
}

sink_stream_proc :: proc(stream_data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	s := (^Sink)(stream_data)
	#partial switch mode {
	case .Write:
		if s.out == nil {
			return 0, .Unsupported
		}
		if _, aerr := append(s.out, ..p); aerr != nil {
			// Mark allocator failure for compress_payload; io.Error has no OOM.
			s.out = nil
			return 0, .Unknown
		}
		return i64(len(p)), nil
	case .Query:
		return io.query_utility({.Write, .Query})
	}
	return 0, .Unsupported
}

dyn_with :: proc(allocator: runtime.Allocator) -> [dynamic]u8 {
	d: [dynamic]u8
	d.allocator = allocator
	return d
}

@(private)
INFLATE_TAIL :: [9]u8{0x00, 0x00, 0xff, 0xff, 0x01, 0x00, 0x00, 0xff, 0xff}

ensure_inflate_buffers :: proc(c: ^Codec) -> Error {
	if c.rdr_window == nil {
		// 32 KiB history plus a 128 KiB decode chunk plus slack.
		w, werr := make([]u8, 32768 + 131072 + 1024, c.allocator)
		if werr != nil {
			return .Out_Of_Memory
		}
		c.rdr_window = w
	}
	if c.rdr == nil {
		r, rerr := new(deflate.Reader, c.allocator)
		if rerr != nil {
			return .Out_Of_Memory
		}
		c.rdr = r
	}
	return .None
}

// prepare_inflate_input stages compressed bytes plus the restored
// sync-flush tail and an empty final stored block for inflate_prepared.
prepare_inflate_input :: proc(c: ^Codec, compressed: []u8) -> Error {
	if len(compressed) > max(int) - len(INFLATE_TAIL) {
		return .Too_Large
	}
	total := len(compressed) + len(INFLATE_TAIL)
	clear(&c.inf_in)
	if rerr := reserve(&c.inf_in, total); rerr != nil {
		clear(&c.inf_in)
		return .Out_Of_Memory
	}
	if _, aerr := append(&c.inf_in, ..compressed); aerr != nil {
		clear(&c.inf_in)
		return .Out_Of_Memory
	}
	tail := INFLATE_TAIL
	if _, aerr := append(&c.inf_in, ..tail[:]); aerr != nil {
		clear(&c.inf_in)
		return .Out_Of_Memory
	}
	return .None
}

// inflate_prepared inflates the staged input in place into out, capping
// the output at c.max_message (the zip-bomb guard). History is seeded
// from c.history when context takeover applies to this direction and
// updated on success.
inflate_prepared :: proc(c: ^Codec, out: ^[dynamic]u8) -> Error {
	if err := ensure_inflate_buffers(c); err != .None {
		return err
	}
	input := c.inf_in[:]
	ctx := compress.init_context_from_slice(&input)
	defer compress.destroy_context(&ctx)
	iopts := compress.Options{buffer = c.rdr_window}
	if rerr := deflate.reader_init(c.rdr, (^compress.Context)(rawptr(&ctx)), .Raw, -1, iopts, c.allocator); rerr != nil {
		return map_deflate_error(rerr)
	}
	defer deflate.reader_destroy(c.rdr)
	takeover := !codec_recv_no_takeover(c)
	if takeover && len(c.history) > 0 {
		hist := c.history[:]
		if len(hist) > len(c.rdr.window) {
			hist = hist[len(hist) - len(c.rdr.window):]
		}
		copy(c.rdr.window, hist)
		c.rdr.written = len(hist)
		c.rdr.flushed = len(hist)
	}
	tmp: [8192]u8
	for {
		n, rerr := deflate.reader_read(c.rdr, tmp[:])
		if n > 0 {
			if len(out) > c.max_message - n {
				return .Too_Large
			}
			append(out, ..tmp[:n])
		}
		if rerr != nil {
			if rerr == io.Error.EOF {
				break
			}
			return map_deflate_error(rerr)
		}
		if n == 0 {
			return .Deflate
		}
	}
	if takeover {
		update_history(c, out[:])
	}
	return .None
}

update_history :: proc(c: ^Codec, data: []u8) {
	keep := codec_recv_history_keep(c)
	if keep <= 0 {
		return
	}
	if len(data) >= keep {
		clear(&c.history)
		append(&c.history, ..data[len(data) - keep:])
		return
	}
	append(&c.history, ..data)
	if len(c.history) > keep {
		excess := len(c.history) - keep
		copy(c.history[:], c.history[excess:])
		resize(&c.history, keep)
	}
}

ensure_compressor :: proc(c: ^Codec) -> Error {
	if c.comp_ready {
		return .None
	}
	if c.comp_window == nil {
		// Above the Writer minimum (2*32 KiB history + 64 KiB block).
		w, werr := make([]u8, 1 << 18, c.allocator)
		if werr != nil {
			return .Out_Of_Memory
		}
		c.comp_window = w
	}
	c.comp_sink.out = &c.comp_out
	w := io.Writer{procedure = sink_stream_proc, data = &c.comp_sink}
	opts := compress.Options{buffer = c.comp_window}
	if err := deflate.writer_init(&c.comp_writer, w, .Raw, .Default, opts, c.allocator); err != nil {
		return map_deflate_error(err)
	}
	c.comp_ready = true
	return .None
}

reset_compressor :: proc(c: ^Codec) -> Error {
	if c.comp_ready {
		deflate.writer_destroy(&c.comp_writer)
		c.comp_ready = false
	}
	return ensure_compressor(c)
}

@(private)
output_aliases_input :: proc(data: []u8, out: ^[dynamic]u8) -> bool {
	if out == nil || len(data) == 0 || cap(out^) <= 0 {
		return false
	}
	base := uintptr(raw_data(out^[:]))
	start := uintptr(raw_data(data))
	if base == 0 || start == 0 {
		return false
	}
	if start >= base {
		return start - base < uintptr(cap(out^))
	}
	return base - start < uintptr(len(data))
}

// compress_payload compresses data into out (the stripped permessage-
// deflate payload) using the codec compressor: persistent across calls
// with context takeover, reset per call without it. If data overlaps out's
// backing storage, output is staged in comp_out until compression finishes.
compress_payload :: proc(c: ^Codec, data: []u8, out: ^[dynamic]u8) -> Error {
	if codec_send_no_takeover(c) {
		if err := reset_compressor(c); err != .None {
			return err
		}
	} else if err := ensure_compressor(c); err != .None {
		return err
	}
	staged := output_aliases_input(data, out)
	target := out
	if staged {
		clear(&c.comp_out)
		target = &c.comp_out
	}
	clear(out)
	c.comp_sink.out = target
	defer c.comp_sink.out = &c.comp_out
	n, werr := deflate.writer_write(&c.comp_writer, data)
	if werr != nil {
		oom := c.comp_sink.out == nil
		clear(out)
		if oom {
			return .Out_Of_Memory
		}
		return map_deflate_error(werr)
	}
	if n != len(data) {
		clear(out)
		return .Deflate
	}
	if ferr := deflate.writer_flush(&c.comp_writer); ferr != nil {
		oom := c.comp_sink.out == nil
		clear(out)
		if oom {
			return .Out_Of_Memory
		}
		return map_deflate_error(ferr)
	}
	m := len(target)
	if m < 4 || target[m - 4] != 0x00 || target[m - 3] != 0x00 || target[m - 2] != 0xff || target[m - 1] != 0xff {
		clear(out)
		return .Deflate
	}
	trimmed := m - 4
	if staged {
		if _, aerr := append(out, ..c.comp_out[:trimmed]); aerr != nil {
			clear(out)
			return .Out_Of_Memory
		}
	} else if rerr := resize(out, trimmed); rerr != nil {
		clear(out)
		return .Out_Of_Memory
	}
	return .None
}

// compress_permessage is the stateless one-shot compressor: it returns
// the stripped permessage-deflate payload for one message with no
// context takeover. The result is owned by the caller (delete with
// allocator). Empty input compresses to a single zero byte; callers
// normally send empty messages uncompressed instead.
@(require_results)
compress_permessage :: proc(data: []u8, allocator := context.allocator) -> (out: []u8, err: Error) {
	c: Codec
	defer codec_destroy(&c)
	opts := Options{permessage_deflate = true}
	if cerr := codec_init(&c, .Server, opts, allocator); cerr != .None {
		return nil, cerr
	}
	buf := dyn_with(allocator)
	if perr := compress_payload(&c, data, &buf); perr != .None {
		delete(buf)
		return nil, perr
	}
	return buf[:], .None
}

// decompress_permessage is the stateless one-shot inflater (no context
// takeover). max_output caps the result (0 = DEFAULT_MAX_MESSAGE); the
// result is owned by the caller (delete with allocator).
@(require_results)
decompress_permessage :: proc(data: []u8, max_output: int, allocator := context.allocator) -> (out: []u8, err: Error) {
	c: Codec
	defer codec_destroy(&c)
	opts := Options{
		max_message        = max_output,
		permessage_deflate = true,
		deflate            = Permessage_Deflate{server_no_context_takeover = true, client_no_context_takeover = true},
	}
	if cerr := codec_init(&c, .Client, opts, allocator); cerr != .None {
		return nil, cerr
	}
	c.inf_in = dyn_with(allocator)
	if perr := prepare_inflate_input(&c, data); perr != .None {
		return nil, perr
	}
	buf := dyn_with(allocator)
	if ierr := inflate_prepared(&c, &buf); ierr != .None {
		delete(buf)
		return nil, ierr
	}
	return buf[:], .None
}

// encode_message is the high-level one-call sender: it writes one
// complete data frame for data into dst and returns its length. With
// compress = true (extension negotiated) the payload is permessage-
// deflate compressed with RSV1 set; empty data is sent uncompressed.
// Masking follows the role: a Client always masks (pass a key from
// generate_mask_key; any key including zeros is valid), a Server never
// masks and ignores mask_key. Text data must be valid UTF-8.
@(require_results)
encode_message :: proc(
	c: ^Codec,
	dst: []u8,
	kind: Message_Kind,
	data: []u8,
	mask_key: [4]u8,
	compress := false,
) -> (n: int, err: Error) {
	if c == nil || !c.ready {
		return 0, .Invalid_Argument
	}
	if kind == .Text && !utf8_validate(data) {
		return 0, .UTF8
	}
	masked := c.role == .Client
	payload := data
	rsv1 := false
	if compress {
		if !c.opts.permessage_deflate {
			return 0, .Invalid_Argument
		}
		if len(data) > 0 {
			if cerr := compress_payload(c, data, &c.enc_scratch); cerr != .None {
				return 0, cerr
			}
			payload = c.enc_scratch[:]
			rsv1 = true
		}
	}
	opcode := Opcode.Text if kind == .Text else Opcode.Binary
	return encode_frame_ex(dst, opcode, payload, true, rsv1, mask_key, masked)
}
