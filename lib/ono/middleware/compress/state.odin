package ono_compress

import "core:mem"
import "core:compress/deflate"
import zstdpkg "onaz:compress/zstd"
import "onaz:ono/request"

Static_Header :: request.Static_Header

// Internal: one media type pattern: a prefix, a suffix and an optional "*" between them.
Type_Pattern :: struct {
	prefix:   string,
	suffix:   string,
	wildcard: bool,
}

// Internal: one reusable zstd encoder of a loop, sized for its max_input.
Zstd_Slot :: struct {
	enc:       zstdpkg.Encoder,
	ready:     bool,
	max_input: int,
}

// Internal: the compressor state of one loop: zstd slots by answer size and one gzip state.
Loop :: struct {
	allocator: mem.Allocator,
	used:      bool,
	zstd:      [3]Zstd_Slot,
	gzip:      ^deflate.Deflate,
}

// Internal: the prepared state of the compression middleware.
Data :: struct {
	skip:                Skip,
	encodings:           []Encoding,
	zstd_level:          int,
	gzip_level:          deflate.Deflate_Level,
	min_bytes:           int,
	loop_slot:           int,
	types:               []Type_Pattern,
	compressed:          []Type_Pattern,
	enc_zstd:            Static_Header,
	enc_gzip:            Static_Header,
	vary:                Static_Header,
}

// Internal: the largest body a small-table zstd slot takes, in bytes.
ZSTD_SMALL_MAX :: 2048

// Internal: the largest body a medium-table zstd slot takes, in bytes.
ZSTD_MEDIUM_MAX :: 16384
