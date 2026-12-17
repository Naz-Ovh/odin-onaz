package portmap

// Small bounded XML reader for IGD descriptions and SOAP replies, ported
// from crates/fdm-portmap/src/xml.rs. No DTDs or external entities; element
// names keep their namespace prefix so closing tags must match exactly.
// Node names and text slice into the input string (not owned); children
// slices are allocated with the parse allocator and freed by xml_destroy.

import "core:mem"
import "core:strings"

XML_MAX_BYTES :: 1_048_576
XML_MAX_DEPTH :: 32
XML_MAX_NODES :: 4096

Xml_Node :: struct {
	name:     string,
	text:     string,
	children: []Xml_Node,
}

// xml_named reports whether node's local name (after any prefix) is name.
xml_named :: proc "contextless" (node: Xml_Node, name: string) -> bool {
	local := node.name
	if colon := strings.last_index_byte(local, ':'); colon >= 0 {
		local = local[colon + 1:]
	}
	return local == name
}

xml_child :: proc(node: ^Xml_Node, name: string) -> (^Xml_Node, bool) {
	if node == nil {
		return nil, false
	}
	for i in 0 ..< len(node.children) {
		if xml_named(node.children[i], name) {
			return &node.children[i], true
		}
	}
	return nil, false
}

xml_find :: proc(node: ^Xml_Node, name: string) -> (^Xml_Node, bool) {
	if node == nil {
		return nil, false
	}
	if xml_named(node^, name) {
		return node, true
	}
	for i in 0 ..< len(node.children) {
		if found, ok := xml_find(&node.children[i], name); ok {
			return found, true
		}
	}
	return nil, false
}

// xml_value returns node's scalar text, unescaped and trimmed. The result
// is allocated with allocator; the caller deletes it. A node with children
// is an error, matching the Rust reader.
xml_value :: proc(node: Xml_Node, allocator := context.allocator) -> (string, Portmap_Error) {
	if len(node.children) > 0 {
		return "", malformed_error("expected XML scalar")
	}
	return xml_unescape(strings.trim_space(node.text), allocator)
}

// xml_destroy frees every children slice in the tree. Names and text slice
// into the input fed to xml_parse and are not freed.
xml_destroy :: proc(node: Xml_Node, allocator := context.allocator) {
	for child in node.children {
		xml_destroy(child, allocator)
	}
	if len(node.children) > 0 {
		delete(node.children, allocator)
	}
}

xml_free_list :: proc(list: [dynamic]Xml_Node, allocator := context.allocator) {
	for node in list {
		xml_destroy(node, allocator)
	}
	delete(list)
}

// xml_parse parses one root element (with BOM, processing instructions and
// comments allowed around and inside it) under the Rust reader's limits.
xml_parse :: proc(input: string, allocator := context.allocator) -> (Xml_Node, Portmap_Error) {
	if len(input) > XML_MAX_BYTES {
		return {}, malformed_error("XML exceeds 1 MiB")
	}
	reader := Xml_Reader{allocator = allocator}
	reader.rest = input
	if strings.has_prefix(reader.rest, "\xef\xbb\xbf") {
		reader.rest = reader.rest[3:]
	}
	if err := xml_read_trivia(&reader); err.kind != .None {
		return {}, err
	}
	root, rerr := xml_read_node(&reader, 0)
	if rerr.kind != .None {
		return {}, rerr
	}
	if err := xml_read_trivia(&reader); err.kind != .None {
		xml_destroy(root, allocator)
		return {}, err
	}
	if len(reader.rest) > 0 {
		xml_destroy(root, allocator)
		return {}, malformed_error("trailing XML data")
	}
	return root, {}
}

Xml_Reader :: struct {
	rest:      string,
	count:     int,
	allocator: mem.Allocator,
}

trim_start_ws :: proc "contextless" (s: string) -> string {
	start := 0
	for start < len(s) {
		c := s[start]
		if c != ' ' && c != '\t' && c != '\n' && c != '\r' {
			break
		}
		start += 1
	}
	return s[start:]
}

trim_end_ws :: proc "contextless" (s: string) -> string {
	end := len(s)
	for end > 0 {
		c := s[end - 1]
		if c != ' ' && c != '\t' && c != '\n' && c != '\r' {
			break
		}
		end -= 1
	}
	return s[:end]
}

xml_read_trivia :: proc(reader: ^Xml_Reader) -> Portmap_Error {
	for {
		reader.rest = trim_start_ws(reader.rest)
		end_mark: string
		if strings.has_prefix(reader.rest, "<?") {
			end_mark = "?>"
		} else if strings.has_prefix(reader.rest, "<!--") {
			end_mark = "-->"
		} else {
			return {}
		}
		idx := strings.index(reader.rest, end_mark)
		if idx < 0 {
			return malformed_error("unterminated XML comment/instruction")
		}
		reader.rest = reader.rest[idx + len(end_mark):]
	}
}

is_xml_name_byte :: proc "contextless" (c: byte) -> bool {
	if c >= '0' && c <= '9' || c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' {
		return true
	}
	return c == '_' || c == ':' || c == '.' || c == '-'
}

xml_read_node :: proc(reader: ^Xml_Reader, depth: int) -> (Xml_Node, Portmap_Error) {
	if depth >= XML_MAX_DEPTH || reader.count >= XML_MAX_NODES {
		return {}, malformed_error("XML nesting or node limit exceeded")
	}
	reader.count += 1
	if !strings.has_prefix(reader.rest, "<") {
		return {}, malformed_error("expected XML element")
	}
	reader.rest = reader.rest[1:]
	name_len := 0
	for name_len < len(reader.rest) && is_xml_name_byte(reader.rest[name_len]) {
		name_len += 1
	}
	if name_len == 0 {
		return {}, malformed_error("unsupported XML declaration or element")
	}
	name := reader.rest[:name_len]
	reader.rest = reader.rest[name_len:]
	quote: byte = 0
	tag_end := -1
	for i in 0 ..< len(reader.rest) {
		c := reader.rest[i]
		if quote != 0 {
			if c == quote {
				quote = 0
			}
		} else if c == '\'' || c == '"' {
			quote = c
		} else if c == '>' {
			tag_end = i
			break
		} else if c == '<' {
			return {}, malformed_error("invalid XML attribute")
		}
	}
	if tag_end < 0 {
		return {}, malformed_error("unterminated XML opening tag")
	}
	tag_inner := trim_end_ws(reader.rest[:tag_end])
	empty := len(tag_inner) > 0 && tag_inner[len(tag_inner) - 1] == '/'
	reader.rest = reader.rest[tag_end + 1:]
	node := Xml_Node{name = name}
	if empty {
		return node, {}
	}
	children := make([dynamic]Xml_Node, 0, 8, reader.allocator)
	for {
		if strings.has_prefix(reader.rest, "</") {
			gt := strings.index_byte(reader.rest, '>')
			if gt < 0 {
				xml_free_list(children, reader.allocator)
				return {}, malformed_error("unterminated XML closing tag")
			}
			if strings.trim_space(reader.rest[2:gt]) != name {
				xml_free_list(children, reader.allocator)
				return {}, malformed_error("mismatched XML closing tag")
			}
			reader.rest = reader.rest[gt + 1:]
			exact := make([]Xml_Node, len(children), reader.allocator)
			copy(exact, children[:])
			delete(children)
			node.children = exact
			return node, {}
		}
		if strings.has_prefix(reader.rest, "<!--") || strings.has_prefix(reader.rest, "<?") {
			if err := xml_read_trivia(reader); err.kind != .None {
				xml_free_list(children, reader.allocator)
				return {}, err
			}
			continue
		}
		if strings.has_prefix(reader.rest, "<") {
			child, cerr := xml_read_node(reader, depth + 1)
			if cerr.kind != .None {
				xml_free_list(children, reader.allocator)
				return {}, cerr
			}
			if _, aerr := append(&children, child); aerr != nil {
				xml_destroy(child, reader.allocator)
				xml_free_list(children, reader.allocator)
				return {}, out_of_memory_error()
			}
			continue
		}
		lt := strings.index_byte(reader.rest, '<')
		if lt < 0 {
			xml_free_list(children, reader.allocator)
			return {}, malformed_error("unclosed XML element")
		}
		text := reader.rest[:lt]
		if len(node.text) > 0 && len(strings.trim_space(text)) > 0 {
			xml_free_list(children, reader.allocator)
			return {}, malformed_error("mixed XML content is unsupported")
		}
		if len(strings.trim_space(text)) > 0 {
			node.text = text
		}
		reader.rest = reader.rest[lt:]
	}
}

hex_digit :: proc "contextless" (c: byte) -> (u32, bool) {
	switch {
	case c >= '0' && c <= '9':
		return u32(c - '0'), true
	case c >= 'a' && c <= 'f':
		return u32(c - 'a' + 10), true
	case c >= 'A' && c <= 'F':
		return u32(c - 'A' + 10), true
	case:
		return 0, false
	}
}

// xml_unescape resolves XML entities. Unknown entities, bad numeric
// references and control characters are errors, as in the Rust reader.
xml_unescape :: proc(text: string, allocator := context.allocator) -> (out: string, err: Portmap_Error) {
	b := strings.builder_make(allocator)
	defer if err.kind != .None {
		strings.builder_destroy(&b)
	}
	i := 0
	for i < len(text) {
		rel := strings.index_byte(text[i:], '&')
		if rel < 0 {
			strings.write_string(&b, text[i:])
			break
		}
		if rel > 0 {
			strings.write_string(&b, text[i:i + rel])
		}
		rest := text[i + rel + 1:]
		semi := strings.index_byte(rest, ';')
		if semi < 0 {
			err = malformed_error("unclosed XML entity")
			return "", err
		}
		entity := rest[:semi]
		r: rune
		switch entity {
		case "amp":
			r = '&'
		case "lt":
			r = '<'
		case "gt":
			r = '>'
		case "quot":
			r = '"'
		case "apos":
			r = '\''
		case:
			code, perr := xml_entity_code(entity)
			if perr.kind != .None {
				err = perr
				return "", err
			}
			r = rune(code)
		}
		if r != '\t' && r != '\n' && r != '\r' && r < ' ' {
			err = malformed_error("invalid XML control character")
			return "", err
		}
		strings.write_rune(&b, r)
		i = i + rel + 1 + semi + 1
	}
	return strings.to_string(b), {}
}

xml_entity_code :: proc(entity: string) -> (u32, Portmap_Error) {
	is_hex := false
	digits := entity
	if strings.has_prefix(entity, "#x") {
		is_hex = true
		digits = entity[2:]
	} else if strings.has_prefix(entity, "#") {
		digits = entity[1:]
	} else {
		return 0, malformed_error("unknown XML entity")
	}
	if len(digits) == 0 {
		return 0, malformed_error("invalid XML character")
	}
	base: u32 = is_hex ? 16 : 10
	value: u32
	for i in 0 ..< len(digits) {
		c := digits[i]
		digit: u32
		if is_hex {
			d, ok := hex_digit(c)
			if !ok {
				return 0, malformed_error("invalid XML character")
			}
			digit = d
		} else {
			if c < '0' || c > '9' {
				return 0, malformed_error("invalid XML character")
			}
			digit = u32(c - '0')
		}
		if value > (max(u32) - digit) / base {
			return 0, malformed_error("invalid XML character")
		}
		value = value * base + digit
	}
	if value > 0x10FFFF || (value >= 0xD800 && value <= 0xDFFF) {
		return 0, malformed_error("invalid XML character")
	}
	return value, {}
}