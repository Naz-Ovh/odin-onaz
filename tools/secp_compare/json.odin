package main

import "core:strings"

// Small strict JSON parser so the comparison tool builds quickly.

Json_Kind :: enum {
	Null,
	Bool,
	Number,
	String,
	Array,
	Object,
}

Json_Node :: struct {
	kind:          Json_Kind,
	boolean:       bool,
	number:        i64,
	is_integer:    bool,
	text:          string,
	array:         [dynamic]^Json_Node,
	object_keys:   [dynamic]string,
	object_values: [dynamic]^Json_Node,
}

Json_Parser :: struct {
	data: []u8,
	pos:  int,
}

@(private)
json_skip_ws :: proc(p: ^Json_Parser) {
	for p.pos < len(p.data) {
		switch p.data[p.pos] {
		case ' ', '\t', '\n', '\r':
			p.pos += 1
		case:
			return
		}
	}
}

@(private)
json_new_node :: proc(kind: Json_Kind) -> ^Json_Node {
	node := new(Json_Node)
	node^ = Json_Node{kind = kind}
	return node
}

@(private)
json_parse_hex4 :: proc(p: ^Json_Parser) -> (value: u32, ok: bool) {
	if p.pos + 4 > len(p.data) {
		return 0, false
	}
	v: u32 = 0
	for i in 0 ..< 4 {
		d, digit_ok := hex_digit(p.data[p.pos + i])
		if !digit_ok {
			return 0, false
		}
		v = (v << 4) | u32(d)
	}
	p.pos += 4
	return v, true
}

@(private)
json_parse_string :: proc(p: ^Json_Parser) -> (text: string, ok: bool) {
	if p.pos >= len(p.data) || p.data[p.pos] != '"' {
		return "", false
	}
	p.pos += 1
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	for p.pos < len(p.data) {
		c := p.data[p.pos]
		p.pos += 1
		if c == '"' {
			return strings.clone(strings.to_string(b)), true
		}
		if c < 0x20 {
			return "", false
		}
		if c != '\\' {
			strings.write_byte(&b, c)
			continue
		}
		if p.pos >= len(p.data) {
			return "", false
		}
		escape := p.data[p.pos]
		p.pos += 1
		switch escape {
		case '"', '\\', '/':
			strings.write_byte(&b, escape)
		case 'b':
			strings.write_byte(&b, 0x08)
		case 'f':
			strings.write_byte(&b, 0x0c)
		case 'n':
			strings.write_byte(&b, '\n')
		case 'r':
			strings.write_byte(&b, '\r')
		case 't':
			strings.write_byte(&b, '\t')
		case 'u':
			cp, cp_ok := json_parse_hex4(p)
			if !cp_ok {
				return "", false
			}
			_, _ = strings.write_rune(&b, rune(cp))
		case:
			return "", false
		}
	}
	return "", false
}

@(private)
json_consume_literal :: proc(p: ^Json_Parser, text: string) -> bool {
	if p.pos + len(text) > len(p.data) {
		return false
	}
	for b, i in transmute([]u8)text {
		if p.data[p.pos + i] != b {
			return false
		}
	}
	p.pos += len(text)
	return true
}

@(private)
json_parse_number :: proc(p: ^Json_Parser) -> (^Json_Node, bool) {
	negative := false
	if p.pos < len(p.data) && p.data[p.pos] == '-' {
		negative = true
		p.pos += 1
	}
	digits_start := p.pos
	for p.pos < len(p.data) && p.data[p.pos] >= '0' && p.data[p.pos] <= '9' {
		p.pos += 1
	}
	if p.pos == digits_start {
		return nil, false
	}
	is_float := false
	if p.pos < len(p.data) && p.data[p.pos] == '.' {
		is_float = true
		p.pos += 1
		fraction_start := p.pos
		for p.pos < len(p.data) && p.data[p.pos] >= '0' && p.data[p.pos] <= '9' {
			p.pos += 1
		}
		if p.pos == fraction_start {
			return nil, false
		}
	}
	if p.pos < len(p.data) && (p.data[p.pos] == 'e' || p.data[p.pos] == 'E') {
		is_float = true
		p.pos += 1
		if p.pos < len(p.data) && (p.data[p.pos] == '+' || p.data[p.pos] == '-') {
			p.pos += 1
		}
		exponent_start := p.pos
		for p.pos < len(p.data) && p.data[p.pos] >= '0' && p.data[p.pos] <= '9' {
			p.pos += 1
		}
		if p.pos == exponent_start {
			return nil, false
		}
	}
	node := json_new_node(.Number)
	node.is_integer = !is_float
	if !is_float {
		value: i64 = 0
		for i in digits_start ..< p.pos {
			value = value * 10 + i64(p.data[i] - '0')
		}
		node.number = -value if negative else value
	}
	return node, true
}

@(private)
json_parse_array :: proc(p: ^Json_Parser) -> (^Json_Node, bool) {
	p.pos += 1
	node := json_new_node(.Array)
	json_skip_ws(p)
	if p.pos < len(p.data) && p.data[p.pos] == ']' {
		p.pos += 1
		return node, true
	}
	for {
		value, ok := json_parse_value(p)
		if !ok {
			return nil, false
		}
		append(&node.array, value)
		json_skip_ws(p)
		if p.pos >= len(p.data) {
			return nil, false
		}
		c := p.data[p.pos]
		p.pos += 1
		if c == ']' {
			return node, true
		}
		if c != ',' {
			return nil, false
		}
	}
}

@(private)
json_parse_object :: proc(p: ^Json_Parser) -> (^Json_Node, bool) {
	p.pos += 1
	node := json_new_node(.Object)
	json_skip_ws(p)
	if p.pos < len(p.data) && p.data[p.pos] == '}' {
		p.pos += 1
		return node, true
	}
	for {
		key, key_ok := json_parse_string(p)
		if !key_ok {
			return nil, false
		}
		json_skip_ws(p)
		if p.pos >= len(p.data) || p.data[p.pos] != ':' {
			return nil, false
		}
		p.pos += 1
		value, value_ok := json_parse_value(p)
		if !value_ok {
			return nil, false
		}
		append(&node.object_keys, key)
		append(&node.object_values, value)
		json_skip_ws(p)
		if p.pos >= len(p.data) {
			return nil, false
		}
		c := p.data[p.pos]
		p.pos += 1
		if c == '}' {
			return node, true
		}
		if c != ',' {
			return nil, false
		}
		json_skip_ws(p)
	}
}

@(private)
json_parse_value :: proc(p: ^Json_Parser) -> (^Json_Node, bool) {
	json_skip_ws(p)
	if p.pos >= len(p.data) {
		return nil, false
	}
	switch p.data[p.pos] {
	case '{':
		return json_parse_object(p)
	case '[':
		return json_parse_array(p)
	case '"':
		text, text_ok := json_parse_string(p)
		if !text_ok {
			return nil, false
		}
		node := json_new_node(.String)
		node.text = text
		return node, true
	case 't':
		if !json_consume_literal(p, "true") {
			return nil, false
		}
		node := json_new_node(.Bool)
		node.boolean = true
		return node, true
	case 'f':
		if !json_consume_literal(p, "false") {
			return nil, false
		}
		node := json_new_node(.Bool)
		return node, true
	case 'n':
		if !json_consume_literal(p, "null") {
			return nil, false
		}
		return json_new_node(.Null), true
	case '-', '0' ..= '9':
		return json_parse_number(p)
	}
	return nil, false
}

parse_json :: proc(data: []u8) -> (root: ^Json_Node, ok: bool) {
	p := Json_Parser{data = data}
	root, ok = json_parse_value(&p)
	if !ok {
		return nil, false
	}
	json_skip_ws(&p)
	if p.pos != len(p.data) {
		return nil, false
	}
	return root, true
}

json_destroy :: proc(node: ^Json_Node) {
	if node == nil {
		return
	}
	switch node.kind {
	case .String:
		delete(node.text)
	case .Array:
		for child in node.array {
			json_destroy(child)
		}
		delete(node.array)
	case .Object:
		for key in node.object_keys {
			delete(key)
		}
		delete(node.object_keys)
		for child in node.object_values {
			json_destroy(child)
		}
		delete(node.object_values)
	case .Null, .Bool, .Number:
	}
	free(node)
}

json_field :: proc(node: ^Json_Node, key: string) -> ^Json_Node {
	if node == nil || node.kind != .Object {
		return nil
	}
	for existing, i in node.object_keys {
		if existing == key {
			return node.object_values[i]
		}
	}
	return nil
}

json_string :: proc(node: ^Json_Node, key: string, fallback := "") -> string {
	field := json_field(node, key)
	if field == nil || field.kind != .String {
		return fallback
	}
	return field.text
}

json_int :: proc(node: ^Json_Node, key: string, fallback := 0) -> int {
	field := json_field(node, key)
	if field == nil || field.kind != .Number || !field.is_integer {
		return fallback
	}
	return int(field.number)
}
