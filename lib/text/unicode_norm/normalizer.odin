// Streaming Unicode normaliser over a caller-provided strings.Builder.
//
// Each input rune is decomposed into pending, combining marks are kept in
// canonical order, and pending is flushed when the next starter arrives (or
// on finish). Composing forms compose at flush time; Hangul Jamo chains are
// composed across starter boundaries before flushing.
package unicode_norm

import "core:strings"
import "core:unicode/utf8"

// Form selects one of the four Unicode normalisation forms.
Form :: enum u8 {
	NFD,
	NFC,
	NFKD,
	NFKC,
}

// Error is the result code of normalisation operations. None is the zero
// value and means success.
Error :: enum {
	None,
	Out_Of_Memory,
	Invalid_UTF8,
	Invalid_State,
}

@(private, require_results)
form_is_compat :: proc(form: Form) -> bool {
	return form == .NFKD || form == .NFKC
}

@(private, require_results)
form_composes :: proc(form: Form) -> bool {
	return form == .NFC || form == .NFKC
}

// Normalizer is an incremental normaliser. Its zero value is inert: call
// normalizer_init before writing, and normalizer_destroy when done. All
// writes go to out; pending holds the current unflushed combining sequence.
Normalizer :: struct {
	form:    Form,
	out:     ^strings.Builder,
	pending: [dynamic]rune,
}

// normalizer_init prepares n to stream normalised text into out using form
// and allocator. It discards any previous pending state owned by n.
@(require_results)
normalizer_init :: proc(
	n: ^Normalizer,
	out: ^strings.Builder,
	form: Form,
	allocator := context.allocator,
) -> Error {
	if n == nil || out == nil {
		return .Invalid_State
	}
	if raw_data(n.pending) != nil {
		delete(n.pending)
	}
	n^ = Normalizer{
		form = form,
		out  = out,
	}
	pending, aerr := make([dynamic]rune, 0, allocator)
	if aerr != nil {
		n.out = nil
		return .Out_Of_Memory
	}
	n.pending = pending
	return .None
}

// normalizer_destroy releases pending state and returns n to its zero value.
// It is safe on a zero-valued or already-destroyed Normalizer.
normalizer_destroy :: proc(n: ^Normalizer) {
	if n == nil {
		return
	}
	if raw_data(n.pending) != nil {
		delete(n.pending)
	}
	n^ = Normalizer{}
}

// normalizer_finish flushes the pending sequence into out. Additional writes
// after finish start a new sequence; finish may be called repeatedly.
@(require_results)
normalizer_finish :: proc(n: ^Normalizer) -> Error {
	if n == nil || n.out == nil {
		return .Invalid_State
	}
	return flush_pending(n)
}

// normalizer_write_string decomposes and buffers UTF-8 text, flushing
// completed clusters into out. Invalid UTF-8 yields Invalid_UTF8.
@(require_results)
normalizer_write_string :: proc(n: ^Normalizer, s: string) -> Error {
	if n == nil || n.out == nil {
		return .Invalid_State
	}
	rest := s
	for len(rest) > 0 {
		r, width := utf8.decode_rune_in_string(rest)
		if width <= 0 || (r == utf8.RUNE_ERROR && width == 1) {
			return .Invalid_UTF8
		}
		rest = rest[width:]
		if err := normalizer_write_rune(n, r); err != .None {
			return err
		}
	}
	return .None
}

// normalizer_write_rune decomposes one scalar value and buffers it. Invalid
// scalar values (negative, surrogate, or above U+10FFFF) yield Invalid_UTF8.
@(require_results)
normalizer_write_rune :: proc(n: ^Normalizer, r: rune) -> Error {
	if n == nil || n.out == nil {
		return .Invalid_State
	}
	if !utf8.valid_rune(r) {
		return .Invalid_UTF8
	}
	buf: [MAX_DECOMPOSITION_RUNES]rune
	count := decompose_rune(r, form_is_compat(n.form), buf[:])
	for i in 0 ..< count {
		if err := push_decomposed(n, buf[i]); err != .None {
			return err
		}
	}
	return .None
}

// push_decomposed places one decomposed rune into the pending cluster.
@(private, require_results)
push_decomposed :: proc(n: ^Normalizer, r: rune) -> Error {
	ccc := combining_class(r)
	if ccc == 0 {
		if len(n.pending) == 1 && form_composes(n.form) &&
		   combining_class(n.pending[0]) == 0 {
			if composite, ok := compose_pair(n.pending[0], r); ok {
				n.pending[0] = composite
				return .None
			}
		}
		if len(n.pending) > 0 {
			if err := flush_pending(n); err != .None {
				return err
			}
		}
		_, aerr := append(&n.pending, r)
		if aerr != nil {
			return .Out_Of_Memory
		}
		return .None
	}

	_, aerr := append(&n.pending, r)
	if aerr != nil {
		return .Out_Of_Memory
	}
	// Stable insertion into canonical order: equal classes keep input order.
	i := len(n.pending) - 1
	for i > 0 && combining_class(n.pending[i - 1]) > ccc {
		n.pending[i] = n.pending[i - 1]
		i -= 1
	}
	n.pending[i] = r
	return .None
}

// flush_pending composes (if needed) and emits the current cluster, then
// clears pending. On an allocation error pending is still cleared.
@(private, require_results)
flush_pending :: proc(n: ^Normalizer) -> Error {
	if len(n.pending) == 0 {
		return .None
	}
	count := len(n.pending)
	if form_composes(n.form) {
		count = compose_pending(n.pending[:])
	}
	err := Error.None
	for i in 0 ..< count {
		_, aerr := strings.write_rune(n.out, n.pending[i])
		if aerr != nil {
			err = .Out_Of_Memory
			break
		}
	}
	clear(&n.pending)
	return err
}

// compose_pending performs canonical composition in place on a canonically
// ordered rune slice and returns the surviving prefix length.
@(private, require_results)
compose_pending :: proc(buf: []rune) -> int {
	starter := -1
	last_ccc: u8 = 0
	out := 0
	for i in 0 ..< len(buf) {
		c := buf[i]
		ccc := combining_class(c)
		if starter >= 0 {
			composite, ok := compose_pair(buf[starter], c)
			if ok && (last_ccc == 0 || last_ccc < ccc) {
				buf[starter] = composite
				continue
			}
		}
		if ccc == 0 {
			starter = out
		}
		last_ccc = ccc
		buf[out] = c
		out += 1
	}
	return out
}

@(private, require_results)
is_ascii :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] >= 0x80 {
			return false
		}
	}
	return true
}

@(private, require_results)
normalize_form :: proc(s: string, form: Form, allocator := context.allocator) -> (string, Error) {
	if is_ascii(s) {
		out, aerr := make([]u8, len(s), allocator)
		if aerr != nil {
			return "", .Out_Of_Memory
		}
		copy(out, transmute([]u8)s)
		return string(out), .None
	}
	out_builder: strings.Builder
	if _, berr := strings.builder_init(&out_builder, allocator); berr != nil {
		return "", .Out_Of_Memory
	}
	n: Normalizer
	if err := normalizer_init(&n, &out_builder, form, allocator); err != .None {
		strings.builder_destroy(&out_builder)
		return "", err
	}
	err := normalizer_write_string(&n, s)
	if err == .None {
		err = normalizer_finish(&n)
	}
	normalizer_destroy(&n)
	if err != .None {
		strings.builder_destroy(&out_builder)
		return "", err
	}
	return strings.to_string(out_builder), .None
}
