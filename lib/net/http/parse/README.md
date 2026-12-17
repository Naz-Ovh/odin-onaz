# onaz:net/http/parse

A pure, zero-copy, zero-allocation HTTP/1.x head parser and in-place
chunked decoder. No I/O, no allocator, no global state (the only module
state is the read-only token and hex tables). Returned strings slice into the input
buffer and live exactly as long as that buffer does.

Import it as `import "onaz:net/http/parse"` with `-collection:onaz=.`.

## API

- `Status :: enum { Complete, Incomplete, Invalid, Too_Many_Headers, Too_Large }`
- `Header :: struct { name, value: string }`
- `Request_Line :: struct { method, target: string, minor_version, header_count: int }`
- `Response_Line :: struct { status: u16, reason: string, minor_version, header_count: int }`
- `parse_request(buf, out, headers, last_len := 0, max_head := MAX_HEAD_BYTES) -> (consumed, Status)`
  parses a request line plus headers. It accepts one optional leading
  empty line, multiple spaces between request-line tokens, token method
  names, printable request targets (rejecting CTLs/DEL), and
  `HTTP/1.<digit>` versions.
- `parse_response(buf, out, headers, last_len := 0, max_head := MAX_HEAD_BYTES) -> (consumed, Status)`
  parses a status line plus headers (`HTTP/1.x`, status 100..599, optional
  reason phrase).
- `parse_headers(buf, headers, last_len := 0, max_head := MAX_HEAD_BYTES) -> (consumed, Status)`
  parses a header block starting at the first header name and ending at
  the blank line.
- `headers_count(headers)` returns the filled entry count for
  `parse_headers` output (which zeroes the first unused entry as a
  sentinel). `parse_request` and `parse_response` report the count in
  `out.header_count` and do not touch entries past it.
- `header_get(headers, name) -> (value, ok)` case-insensitive first match.
- `parse_content_length(headers) -> (Maybe(u64), ok)` checks every
  Content-Length header, rejecting conflicts, garbage and overflow.
- `parse_u64_decimal(s) -> (u64, ok)` strict unsigned decimal.
- `Chunked_Decoder`, `decode_chunked(&dec, buf) -> (decoded, leftover, Status)`,
  `chunked_in_data(&dec)` implement the incremental in-place chunked
  transfer decoder with picohttpparser's overhead-abuse guard (100 KB of
  overhead with less than 1/4 data is `Invalid`). Decoded bytes are
  compacted into `buf[:decoded]`; on `Complete`, `buf[decoded:decoded+leftover]`
  holds any bytes after the chunked body (or trailers when
  `dec.consume_trailer` is true).
- Limits: `MAX_HEAD_BYTES :: 256 * 1024`, `MAX_HEADERS :: 128`; the
  caller's `headers` slice length is also the header-count cap.
- `last_len` is the length of the previously seen buffer when more bytes
  were appended. When non-zero the parser first runs a fast completeness
  check over the newly arrived tail (picohttpparser's slowloris guard)
  and returns `Incomplete` without a full reparse if the blank line has
  not arrived yet.

## Strict rules (RFC 9112)

- Header names must be non-empty RFC 9110 tokens; whitespace before the
  colon is rejected.
- Values reject CTLs (0x00-0x1F) except HTAB and reject DEL (0x7F); MSB
  bytes are accepted. Leading and trailing OWS around a value is
  stripped.
- CRLF and bare LF line endings are accepted; a bare CR is invalid.
- Obsolete line folding (a header line beginning with SP or HTAB) is
  rejected as `Invalid`.
- `max_head` bounds the head length: a head that needs more bytes is
  `Too_Large`. A buffer may contain body bytes after a complete head;
  only the head counts toward the limit.

The SIMD scanner uses 16-byte lanes (SSE2/NEON) with a 32-byte AVX2
path when the compile target has AVX2, plus an overlapping 16-byte tail
load for short remaining ranges and a scalar fallback (token table)
when no hardware SIMD is available; it builds for every target,
including `js_wasm32`. The chunked decoder uses a tight single-loop fast
path for ordinary chunks and falls back to the incremental state machine
for extensions, trailers and split boundaries. Zero-allocation is verified by tests under
`mem.Tracking_Allocator`.

## Example

See `example/main.odin` (no network needed):

    odin run net/http/parse/example -collection:onaz=.

```odin
import "onaz:net/http/parse"

headers: [32]parse.Header
line: parse.Response_Line
consumed, status := parse.parse_response(buf, &line, headers[:])
if status == .Complete {
	value, ok := parse.header_get(headers[:line.header_count], "Content-Length")
	// consumed bytes are the response head; body starts at buf[consumed:]
}
```

`net/http` is built on this package for response heads.
