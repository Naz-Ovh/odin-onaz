package ono_compress

import "core:mem"
import "core:compress/deflate"
import zstdpkg "onaz:compress/zstd"
import "onaz:ono/request"

Static_Header :: request.Static_Header

Type_Pattern :: struct {
	prefix:   string,
	suffix:   string,
	wildcard: bool,
}

Zstd_Slot :: struct {
	enc:       zstdpkg.Encoder,
	ready:     bool,
	max_input: int,
}

Loop :: struct {
	allocator: mem.Allocator,
	used:      bool,
	zstd:      [3]Zstd_Slot,
	gzip:      ^deflate.Deflate,
}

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

ZSTD_SMALL_MAX :: 2048

ZSTD_MEDIUM_MAX :: 16384
