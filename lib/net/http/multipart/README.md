# onaz:net/http/multipart

Pure-Odin, sans-I/O RFC 7578 / RFC 2046 `multipart/form-data` streaming
parser, one-shot DOM parser and encoder. It imports no OS or network package
and builds for native and `js_wasm32` targets.

Import it as `import "onaz:net/http/multipart"` with `-collection:onaz=lib`.

## Layout

| File | Responsibility |
| --- | --- |
| `types.odin` | Public types, defaults, boundary validation, `parse_content_type_boundary`, bounded header block and `Content-Disposition` / RFC 5987 `filename*` parsing. |
| `simd.odin` | Portable `core:simd` 32/16-byte anchor scanners with a scalar fallback. |
| `parser.odin` | Incremental pull parser with zero-copy payload views and overlap staging. |
| `form.odin` | One-shot DOM `parse_all`, `Form`, `form_value`, `form_file`, `form_destroy`. |
| `writer.odin` | Streaming CRLF writer with escaped field names/filenames. |
| `multipart_test.odin` | Unit, 1-byte chunk torture, split boundary, limit, injection and tracking-allocator tests. |

## Streaming parser

`Parser` is a valid zero value. Initialize it with a boundary and optional
limits/allocator, then pull events:

```odin
p: multipart.Parser
multipart.parser_init(&p, "boundary") or_return
defer multipart.parser_destroy(&p)

for len(input) > 0 {
	ev, consumed, err := multipart.parser_step(&p, input)
	if err != .None {
		return err
	}
	input = input[consumed:]
	switch ev.kind {
	case .Need_More:
		// request/read the next chunk, call parser_step again
	case .Part_Start:
		// ev.meta.name, ev.meta.filename, ev.meta.content_type, ev.meta.headers
	case .Part_Data:
		// ev.data is a zero-copy view into the caller input chunk
	case .Part_End:
	case .Done:
		// final boundary seen; epilogue is ignored
	}
}
// At true stream end, call parser_step(&p, nil, true) until Done.
```

- `parser_step(p, input, eof) -> (ev, consumed, err)` never copies bulk
  payload bytes into parser storage. Only a trailing overlap of at most
  `len(boundary) + 6` bytes is staged when a boundary may be split across
  input chunks.
- `Need_More` always consumes all remaining input (`consumed == len(input)`).
- `Part_Data` data borrows the caller input slice. `Part_Start` meta strings
  borrow parser scratch storage valid until the next `Part_Start`,
  `parser_reset`, or `parser_destroy`.
- Parser errors are fatal for that parser instance (`Malformed`,
  `Invalid_Header`, `Invalid_Boundary`, `Limit_Exceeded`, `Out_Of_Memory`,
  `Eof`).
- `parser_reset(p, boundary)` keeps the allocator, limits and capacities.
- Body scanning uses 32/16-byte SIMD LF anchors (covering both CRLF and LF
  delimiters, plus `-` anchors for the preamble), filters candidates by the
  following `--`, and verifies the full `\r\n--boundary` only on candidate
  hits. CRLF and LF line endings, optional transport padding, preamble and
  epilogue are handled. Boundaries split across arbitrary chunks, including
  1-byte chunks, are detected.
- `parse_content_type_boundary(value)` extracts quoted or unquoted
  `boundary=...` case-insensitively from a `multipart/*` Content-Type.

## One-shot DOM

```odin
form, err := multipart.parse_all(body, boundary, limits) or_return
defer multipart.form_destroy(&form)

value, ok := multipart.form_value(&form, "field")
file, has_file := multipart.form_file(&form, "upload")
```

`parse_all` leaves part bodies (and unescaped header/meta strings) as views
into `body`. Escaped quoted values and RFC 5987 `filename*` values are decoded
into `Form`-owned storage and freed by `form_destroy`. A `Form` zero value is
safe to destroy. `Part_Meta.filename*` takes precedence over `filename`, and
quoted-string backslash escapes are decoded.

## Writer

`Writer` appends canonical CRLF multipart framing to a caller-owned
`[dynamic]u8`:

```odin
buf: [dynamic]u8
defer delete(buf)
w: multipart.Writer
multipart.writer_init(&w, &buf, "boundary") or_return

multipart.writer_write_field(&w, "field", value) or_return
multipart.writer_write_file(&w, "upload", "a.bin", "application/octet-stream", data) or_return
multipart.writer_write_part(&w, headers, data) or_return
multipart.writer_close(&w) or_return

content_type, err := multipart.writer_content_type(&w, context.allocator) or_return
defer delete(content_type, context.allocator)
```

- `writer_init(w, buf, boundary := DEFAULT_BOUNDARY)` validates the boundary
  (1..70 RFC bchars) and copies it into the writer.
- `writer_content_type` allocates the formatted header value with the caller
  allocator.
- `name` and `filename` are written as quoted strings: `"` and `\` are
  backslash-escaped, control bytes (including CR/LF) are percent-encoded, and
  the parser decodes quoted escapes. Part headers passed to `writer_write_part`
  and `Content-Type` values passed to `writer_write_file` are validated and
  return `Invalid_Header` on CR/LF/NUL injection attempts.
- `writer_close` is idempotent and writes `--boundary--\r\n`.

## Limits

Zero fields in `Limits` use defaults:
`max_parts = 1024`, `max_header_bytes = 16384`,
`max_headers_per_part = 64`, `max_part_bytes = 64 MiB` (negative disables
the part byte ceiling). Exceeding a limit returns `Limit_Exceeded`.
