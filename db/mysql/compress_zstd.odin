package mysql

import "core:compress/deflate"
import zstd "onaz:compress/zstd"

ZSTD_COMPRESS_THRESHOLD :: 50
ZSTD_MAX_WINDOW_SIZE     :: 8 * 1024 * 1024

// zstd_wire_level normalizes the configured zstd level to the protocol byte.
zstd_wire_level :: proc(level: u8) -> u8 {
	return u8(zstd.normalize_level(int(level)))
}

// zstd_frame_write writes one zstd compressed frame, falling back to raw for small or incompressible payloads.
@(require_results)
zstd_frame_write :: proc(
	dst: []u8,
	payload: []u8,
	seq: u8,
	encoder: ^zstd.Encoder,
) -> (
	written: int,
	err: Error,
) {
	if len(payload) > MAX_PACKET_PAYLOAD {
		return 0, .Invalid_Argument
	}
	if len(payload) >= ZSTD_COMPRESS_THRESHOLD {
		if encoder == nil {
			return 0, .Invalid_Argument
		}
		bound := zstd.compress_bound(len(payload))
		if bound <= 0 {
			return 0, .Invalid_Argument
		}
		need := COMPRESSED_HEADER_SIZE + bound
		if len(dst) < need {
			return 0, .Output_Too_Small
		}
		cw, cerr := zstd.compress_into(encoder, dst[COMPRESSED_HEADER_SIZE:need], payload)
		if cerr != .None {
			if cerr == .Output_Too_Small {
				return 0, .Output_Too_Small
			}
			if cerr == .Out_Of_Memory {
				return 0, .Out_Of_Memory
			}
			return 0, .Protocol_Error
		}
		if cw > 0 && cw < len(payload) {
			if !encode_compressed_header(dst, cw, len(payload), seq) {
				return 0, .Protocol_Error
			}
			return COMPRESSED_HEADER_SIZE + cw, .None
		}
	}
	raw_need := COMPRESSED_HEADER_SIZE + len(payload)
	if len(dst) < raw_need {
		return 0, .Output_Too_Small
	}
	if !encode_compressed_header(dst, len(payload), 0, seq) {
		return 0, .Protocol_Error
	}
	if len(payload) > 0 {
		copy(dst[COMPRESSED_HEADER_SIZE:raw_need], payload)
	}
	return raw_need, .None
}

// zstd_frame_body_read decompresses one zstd compressed frame body into out.
@(require_results)
zstd_frame_body_read :: proc(
	body: []u8,
	uncompressed_len: int,
	out: ^[dynamic]u8,
	scratch: ^[dynamic]u8,
	decoder: ^zstd.Decoder,
) -> (
	err: Error,
) {
	if decoder == nil {
		return .Invalid_Argument
	}
	if uncompressed_len < 0 || uncompressed_len > MAX_PACKET_PAYLOAD {
		return .Protocol_Error
	}
	clear(scratch)
	if cap(scratch^) < uncompressed_len {
		reserve(scratch, uncompressed_len)
	}
	resize(scratch, uncompressed_len)
	written, derr := zstd.decompress_into(decoder, scratch^[:uncompressed_len], body)
	if derr != .None {
		if derr == .Out_Of_Memory {
			return .Out_Of_Memory
		}
		return .Protocol_Error
	}
	if written != uncompressed_len {
		return .Protocol_Error
	}
	append(out, ..scratch^[:written])
	return .None
}

// core_ensure_zstd_encoder lazily allocates the reusable zstd encoder after zstd negotiation.
@(require_results)
core_ensure_zstd_encoder :: proc(c: ^Core) -> Error {
	if c.zstd_encoder != nil {
		return .None
	}
	enc := new(zstd.Encoder)
	if enc == nil {
		return .Out_Of_Memory
	}
	cfg := zstd.Encoder_Config{level = int(zstd_wire_level(c.cfg.zstd_compression_level))}
	ierr := zstd.encoder_init(enc, cfg, context.allocator)
	if ierr != .None {
		free(enc)
		return .Out_Of_Memory if ierr == .Out_Of_Memory else .Protocol_Error
	}
	c.zstd_encoder = enc
	return .None
}

// core_ensure_zstd_decoder lazily allocates a bounded reusable zstd decoder after zstd negotiation.
@(require_results)
core_ensure_zstd_decoder :: proc(c: ^Core) -> Error {
	if c.zstd_decoder != nil {
		return .None
	}
	dec := new(zstd.Decoder)
	if dec == nil {
		return .Out_Of_Memory
	}
	cfg := zstd.Decoder_Config{max_window_size = ZSTD_MAX_WINDOW_SIZE}
	zstd.decoder_init(dec, cfg, context.allocator)
	c.zstd_decoder = dec
	return .None
}

// core_ensure_compression_encoder allocates the lazy encoder for the active compression mode.
@(require_results)
core_ensure_compression_encoder :: proc(c: ^Core) -> Error {
	switch c.compression_mode {
	case .None:
		return .None
	case .Zlib:
		if c.deflater == nil {
			c.deflater = new(deflate.Deflate)
			if c.deflater == nil {
				return .Out_Of_Memory
			}
		}
		return .None
	case .Zstd:
		return core_ensure_zstd_encoder(c)
	}
	return .Invalid_Argument
}

// core_zstd_destroy frees the lazy zstd encoder and decoder owned by c.
core_zstd_destroy :: proc(c: ^Core) {
	if c.zstd_encoder != nil {
		zstd.encoder_destroy(c.zstd_encoder)
		free(c.zstd_encoder)
		c.zstd_encoder = nil
	}
	if c.zstd_decoder != nil {
		zstd.decoder_destroy(c.zstd_decoder)
		free(c.zstd_decoder)
		c.zstd_decoder = nil
	}
}

// core_activate_compression enables the negotiated compression mode and resets its sequence.
core_activate_compression :: proc(c: ^Core) {
	if c == nil {
		return
	}
	switch {
	case c.capabilities & CLIENT_ZSTD_COMPRESSION_ALGORITHM != 0:
		c.compression_mode = .Zstd
		c.compression_active = true
		c.compress_seq = 0
	case c.capabilities & CLIENT_COMPRESS != 0:
		c.compression_mode = .Zlib
		c.compression_active = true
		c.compress_seq = 0
	case:
		c.compression_mode = .None
		c.compression_active = false
	}
}
