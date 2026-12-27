// Test helper: a small JSON parser that builds values in the current allocator.
package schema_export

import "core:strconv"
import "core:unicode/utf8"

Null_Node :: struct {}

Num_Node :: struct {
	is_int: bool,
	i:      i128,
	f:      f64,
}

Arr_Node :: struct {
	items: []Node,
}

Obj_Node :: struct {
	keys: []string,
	vals: []Node,
}

Node :: union {
	Null_Node,
	bool,
	Num_Node,
	string,
	Arr_Node,
	Obj_Node,
}

Parser :: struct {
	src: string,
	pos: int,
	ok:  bool,
}

// parse_json parses a whole text; the result lives in context.allocator.
parse_json :: proc(src: string) -> (node: Node, ok: bool) {
	p := Parser{src = src, ok = true}
	node = parse_value(&p)
	skip_ws(&p)
	return node, p.ok && p.pos == len(src)
}

skip_ws :: proc(p: ^Parser) {
	for p.pos < len(p.src) {
		switch p.src[p.pos] {
		case ' ', '\t', '\n', '\r':
			p.pos += 1
		case:
			return
		}
	}
}

parse_value :: proc(p: ^Parser) -> Node {
	skip_ws(p)
	if p.pos >= len(p.src) {
		p.ok = false
		return Null_Node{}
	}
	switch c := p.src[p.pos]; c {
	case '{':
		return parse_object(p)
	case '[':
		return parse_array(p)
	case '"':
		return parse_string(p)
	case 't':
		return parse_word(p, "true", true)
	case 'f':
		return parse_word(p, "false", false)
	case 'n':
		return parse_word(p, "null", Null_Node{})
	}
	return parse_number(p)
}

parse_word :: proc(p: ^Parser, word: string, value: Node) -> Node {
	if len(p.src) - p.pos >= len(word) && p.src[p.pos:p.pos + len(word)] == word {
		p.pos += len(word)
		return value
	}
	p.ok = false
	return Null_Node{}
}

parse_number :: proc(p: ^Parser) -> Node {
	start := p.pos
	is_float := false
	for p.pos < len(p.src) {
		c := p.src[p.pos]
		if c == '.' || c == 'e' || c == 'E' {
			is_float = true
		} else if !(c == '-' || c == '+' || (c >= '0' && c <= '9')) {
			break
		}
		p.pos += 1
	}
	text := p.src[start:p.pos]
	if len(text) == 0 {
		p.ok = false
		return Null_Node{}
	}
	if is_float {
		f, ok := strconv.parse_f64(text)
		p.ok &&= ok
		return Num_Node{f = f}
	}
	neg := text[0] == '-'
	digits := text[1:] if neg else text
	v: i128
	for d in transmute([]u8)digits {
		if d < '0' || d > '9' {
			p.ok = false
			return Null_Node{}
		}
		v = v * 10 + i128(d - '0')
	}
	if neg {
		v = -v
	}
	return Num_Node{is_int = true, i = v, f = f64(v)}
}

parse_hex4 :: proc(p: ^Parser) -> rune {
	v: rune
	for _ in 0 ..< 4 {
		if p.pos >= len(p.src) {
			p.ok = false
			return 0
		}
		c := p.src[p.pos]
		p.pos += 1
		switch {
		case c >= '0' && c <= '9':
			v = v * 16 + rune(c - '0')
		case c >= 'a' && c <= 'f':
			v = v * 16 + rune(c - 'a' + 10)
		case c >= 'A' && c <= 'F':
			v = v * 16 + rune(c - 'A' + 10)
		case:
			p.ok = false
			return 0
		}
	}
	return v
}

parse_string :: proc(p: ^Parser) -> Node {
	p.pos += 1
	out: [dynamic]u8
	for p.pos < len(p.src) {
		c := p.src[p.pos]
		p.pos += 1
		switch {
		case c == '"':
			return string(out[:])
		case c == '\\':
			if p.pos >= len(p.src) {
				p.ok = false
				return Null_Node{}
			}
			esc := p.src[p.pos]
			p.pos += 1
			switch esc {
			case 'n':
				append(&out, '\n')
			case 't':
				append(&out, '\t')
			case 'r':
				append(&out, '\r')
			case 'b':
				append(&out, 8)
			case 'f':
				append(&out, 12)
			case 'u':
				r := parse_hex4(p)
				if r >= 0xD800 && r < 0xDC00 && p.pos + 1 < len(p.src) && p.src[p.pos] == '\\' && p.src[p.pos + 1] == 'u' {
					p.pos += 2
					low := parse_hex4(p)
					r = 0x10000 + ((r - 0xD800) << 10) + (low - 0xDC00)
				}
				enc, n := utf8.encode_rune(r)
				append(&out, ..enc[:n])
			case '"', '\\', '/':
				append(&out, esc)
			case:
				p.ok = false
			}
		case c < 0x20:
			p.ok = false
			return Null_Node{}
		case:
			append(&out, c)
		}
	}
	p.ok = false
	return Null_Node{}
}

parse_array :: proc(p: ^Parser) -> Node {
	p.pos += 1
	items: [dynamic]Node
	skip_ws(p)
	if p.pos < len(p.src) && p.src[p.pos] == ']' {
		p.pos += 1
		return Arr_Node{}
	}
	for p.ok {
		append(&items, parse_value(p))
		skip_ws(p)
		if p.pos >= len(p.src) {
			p.ok = false
			break
		}
		c := p.src[p.pos]
		p.pos += 1
		if c == ']' {
			return Arr_Node{items = items[:]}
		}
		if c != ',' {
			p.ok = false
		}
	}
	return Null_Node{}
}

parse_object :: proc(p: ^Parser) -> Node {
	p.pos += 1
	keys: [dynamic]string
	vals: [dynamic]Node
	skip_ws(p)
	if p.pos < len(p.src) && p.src[p.pos] == '}' {
		p.pos += 1
		return Obj_Node{}
	}
	for p.ok {
		skip_ws(p)
		if p.pos >= len(p.src) || p.src[p.pos] != '"' {
			p.ok = false
			break
		}
		key, is_str := parse_string(p).(string)
		p.ok &&= is_str
		skip_ws(p)
		if p.pos >= len(p.src) || p.src[p.pos] != ':' {
			p.ok = false
			break
		}
		p.pos += 1
		append(&keys, key)
		append(&vals, parse_value(p))
		skip_ws(p)
		if p.pos >= len(p.src) {
			p.ok = false
			break
		}
		c := p.src[p.pos]
		p.pos += 1
		if c == '}' {
			return Obj_Node{keys = keys[:], vals = vals[:]}
		}
		if c != ',' {
			p.ok = false
		}
	}
	return Null_Node{}
}

// obj_get returns the value of a key, or false when the key is missing.
obj_get :: proc(o: Obj_Node, key: string) -> (Node, bool) {
	for k, i in o.keys {
		if k == key {
			return o.vals[i], true
		}
	}
	return nil, false
}
