// Writer state: output buffer, gap path, depth guard, and the JSON text helpers.
package schema_export

import "base:runtime"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

// MAX_DEPTH is the deepest nesting of objects and `array_of` items.
MAX_DEPTH :: 32

// ITEM_FIELDS is the field buffer size given to an `array_of` bind proc, as in `valo`.
ITEM_FIELDS :: 32

// State holds everything one export needs. The first error stops all later output.
State :: struct {
	dst:   ^[dynamic]u8,
	gaps:  ^[dynamic]Gap,
	opts:  Options,
	err:   Error,
	depth: int,
	path:  [dynamic]u8,
	alloc: runtime.Allocator,
}

state_init :: proc(dst: ^[dynamic]u8, opts: Options, gaps: ^[dynamic]Gap) -> State {
	alloc := dst.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	s := State{dst = dst, gaps = gaps, opts = opts, alloc = alloc}
	s.path.allocator = alloc
	if gaps != nil && gaps.allocator.procedure == nil {
		gaps.allocator = context.allocator
	}
	return s
}

state_destroy :: proc(s: ^State) {
	delete(s.path)
}

// fail records the first error.
fail :: proc(s: ^State, err: Error) {
	if s.err == .None {
		s.err = err
	}
}

// put appends raw text.
put :: proc(s: ^State, text: string) {
	if s.err != .None {
		return
	}
	if _, err := append_string(s.dst, text); err != nil {
		fail(s, .Out_Of_Memory)
	}
}

// put_byte appends one raw byte.
put_byte :: proc(s: ^State, c: u8) {
	if s.err != .None {
		return
	}
	if _, err := append_elem(s.dst, c); err != nil {
		fail(s, .Out_Of_Memory)
	}
}

// put_key appends `,"name":` (without the comma for the first key) and clears `first`.
put_key :: proc(s: ^State, first: ^bool, name: string) {
	if !first^ {
		put_byte(s, ',')
	}
	first^ = false
	put_byte(s, '"')
	put(s, name)
	put(s, `":`)
}

@(private = "file", rodata)
HEX_DIGITS := [16]u8{'0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f'}

// put_json_chars appends text escaped for the inside of a JSON string.
// A byte that is not valid UTF-8 becomes U+FFFD, because JSON text must be valid UTF-8.
put_json_chars :: proc(s: ^State, text: string) {
	i := 0
	for i < len(text) {
		c := text[i]
		switch {
		case c == '"':
			put(s, `\"`)
			i += 1
		case c == '\\':
			put(s, `\\`)
			i += 1
		case c == '\n':
			put(s, `\n`)
			i += 1
		case c == '\r':
			put(s, `\r`)
			i += 1
		case c == '\t':
			put(s, `\t`)
			i += 1
		case c < 0x20:
			put(s, `\u00`)
			put_byte(s, HEX_DIGITS[c >> 4])
			put_byte(s, HEX_DIGITS[c & 15])
			i += 1
		case c < 0x80:
			put_byte(s, c)
			i += 1
		case:
			r, width := utf8.decode_rune_in_string(text[i:])
			if r == utf8.RUNE_ERROR && width == 1 {
				put(s, `\ufffd`)
			} else {
				put(s, text[i:i + width])
			}
			i += width
		}
	}
}

// put_json_string appends a quoted, escaped JSON string.
put_json_string :: proc(s: ^State, text: string) {
	put_byte(s, '"')
	put_json_chars(s, text)
	put_byte(s, '"')
}

// put_i128 appends an exact decimal integer.
put_i128 :: proc(s: ^State, v: i128) {
	buf: [40]u8
	mag := u128(v)
	if v < 0 {
		put_byte(s, '-')
		mag = u128(-(v + 1)) + 1
	}
	n := len(buf)
	for {
		n -= 1
		buf[n] = u8('0' + mag % 10)
		mag /= 10
		if mag == 0 {
			break
		}
	}
	put(s, string(buf[n:]))
}

// is_finite reports whether v is neither NaN nor infinite.
is_finite :: proc "contextless" (v: f64) -> bool {
	return v - v == 0
}

// put_f64 appends the shortest text that reads back as the same float. v must be finite.
put_f64 :: proc(s: ^State, v: f64) {
	assert(is_finite(v), "schema_export: not-finite number in a schema")
	buf: [32]u8
	text, ok := strconv.write_float(buf[:], v, 'g', -1, 64, {})
	if !ok {
		fail(s, .Out_Of_Memory)
		return
	}
	put(s, text)
}

// put_type_kw appends `"type":"name"`, or `"type":["name","null"]` when nullable.
put_type_kw :: proc(s: ^State, first: ^bool, name: string, nullable: bool) {
	put_key(s, first, "type")
	if nullable {
		put(s, `["`)
		put(s, name)
		put(s, `","null"]`)
		return
	}
	put_byte(s, '"')
	put(s, name)
	put_byte(s, '"')
}

// path_name adds a field name to the gap path and returns the old length.
path_name :: proc(s: ^State, name: string) -> int {
	old := len(s.path)
	if s.gaps == nil {
		return old
	}
	if old > 0 {
		if _, err := append_elem(&s.path, '.'); err != nil {
			fail(s, .Out_Of_Memory)
		}
	}
	if _, err := append_string(&s.path, name); err != nil {
		fail(s, .Out_Of_Memory)
	}
	return old
}

// path_items adds `[]` (an array element) to the gap path and returns the old length.
path_items :: proc(s: ^State) -> int {
	old := len(s.path)
	if s.gaps == nil {
		return old
	}
	if _, err := append_string(&s.path, "[]"); err != nil {
		fail(s, .Out_Of_Memory)
	}
	return old
}

// path_pop cuts the gap path back to a length from `path_name` or `path_items`.
path_pop :: proc(s: ^State, old: int) {
	if s.gaps == nil {
		return
	}
	if err := resize(&s.path, old); err != nil {
		fail(s, .Out_Of_Memory)
	}
}

// add_gap reports that a rule at the current path cannot be said in JSON Schema.
add_gap :: proc(s: ^State, reason: string) {
	if s.gaps == nil || s.err != .None {
		return
	}
	path, err := strings.clone(string(s.path[:]), s.gaps.allocator)
	if err != nil {
		fail(s, .Out_Of_Memory)
		return
	}
	if _, aerr := append(s.gaps, Gap{path = path, reason = reason}); aerr != nil {
		delete(path, s.gaps.allocator)
		fail(s, .Out_Of_Memory)
	}
}
