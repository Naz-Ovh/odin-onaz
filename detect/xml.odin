package detect

import "core:strconv"
import "core:strings"

// A small XML reader for DASH manifests: elements, attributes and text.
// Handles the XML declaration, processing instructions, comments,
// DOCTYPE with an internal subset, CDATA, the five predefined entities
// and numeric character references. Names lose their namespace prefix.

Xml_Element :: struct {
	name:       string,
	attributes: [dynamic]Name_Value,
	children:   [dynamic]Xml_Element,
	text:       string,
}

xml_element_destroy :: proc(el: Xml_Element, allocator := context.allocator) {
	free_string(el.name, allocator)
	name_value_destroy_list(el.attributes, allocator)
	for child in el.children {
		xml_element_destroy(child, allocator)
	}
	delete(el.children)
	free_string(el.text, allocator)
}

xml_attr :: proc(el: ^Xml_Element, name: string) -> Maybe(string) {
	if el == nil {
		return nil
	}
	return name_value_find(el.attributes[:], name)
}

xml_first :: proc(el: ^Xml_Element, name: string) -> ^Xml_Element {
	if el == nil {
		return nil
	}
	for &child in el.children {
		if child.name == name {
			return &child
		}
	}
	return nil
}

xml_local_name :: proc(name: string) -> string {
	if colon := strings.last_index_byte(name, ':'); colon >= 0 {
		return name[colon + 1:]
	}
	return name
}

xml_append_text :: proc(el: ^Xml_Element, data: string, allocator := context.allocator) {
	if len(data) == 0 {
		return
	}
	joined := strings.concatenate([]string{el.text, data}, allocator)
	free_string(el.text, allocator)
	el.text = joined
}

decode_entity :: proc(entity: string) -> (rune, bool) {
	switch entity {
	case "amp":
		return '&', true
	case "lt":
		return '<', true
	case "gt":
		return '>', true
	case "quot":
		return '"', true
	case "apos":
		return '\'', true
	}
	code: u64 = 0
	ok := false
	if has_prefix_ignore_case(entity, "#x") {
		v, vok := strconv.parse_u64(entity[2:], 16)
		code, ok = v, vok
	} else if strings.has_prefix(entity, "#") {
		v, vok := parse_u64_strict(entity[1:])
		code, ok = v, vok
	}
	if !ok || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF) {
		return 0, false
	}
	return rune(code), true
}

xml_unescape :: proc(text: string, allocator := context.allocator) -> string {
	if !strings.contains(text, "&") {
		return clone_string(text, allocator)
	}
	b := strings.builder_make(allocator)
	rest := text
	for {
		amp := strings.index_byte(rest, '&')
		if amp < 0 {
			strings.write_string(&b, rest)
			break
		}
		strings.write_string(&b, rest[:amp])
		after := rest[amp + 1:]
		semi := strings.index_byte(after, ';')
		decoded := rune(0)
		dok := false
		if semi >= 0 && semi <= 12 {
			decoded, dok = decode_entity(after[:semi])
		}
		if dok {
			strings.write_rune(&b, decoded)
			rest = after[semi + 1:]
		} else {
			strings.write_byte(&b, '&')
			rest = after
		}
	}
	return strings.to_string(b)
}

Xml_Reader :: struct {
	text: string,
	pos:  int,
}

reader_rest :: proc(r: ^Xml_Reader) -> string {
	return r.text[r.pos:]
}

reader_skip_until :: proc(r: ^Xml_Reader, end: string) -> (string, bool) {
	rest := reader_rest(r)
	idx := strings.index(rest, end)
	if idx < 0 {
		return "", false
	}
	r.pos += idx + len(end)
	return rest[:idx], true
}

reader_skip_space :: proc(r: ^Xml_Reader) {
	rest := reader_rest(r)
	n := 0
	for n < len(rest) && (rest[n] == ' ' || rest[n] == '\t' || rest[n] == '\n' || rest[n] == '\r') {
		n += 1
	}
	r.pos += n
}

reader_name :: proc(r: ^Xml_Reader) -> string {
	rest := reader_rest(r)
	end := 0
	for end < len(rest) {
		c := rest[end]
		if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '/' || c == '>' || c == '=' {
			break
		}
		end += 1
	}
	r.pos += end
	return rest[:end]
}

reader_skip_doctype :: proc(r: ^Xml_Reader) -> bool {
	depth := 0
	rest := reader_rest(r)
	for i in 0 ..< len(rest) {
		switch rest[i] {
		case '[':
			depth += 1
		case ']':
			if depth > 0 {
				depth -= 1
			}
		case '>':
			if depth == 0 {
				r.pos += i + 1
				return true
			}
		}
	}
	return false
}

reader_attributes :: proc(r: ^Xml_Reader, el: ^Xml_Element, allocator := context.allocator) -> (self_closed: bool, ok: bool) {
	for {
		reader_skip_space(r)
		rest := reader_rest(r)
		if strings.has_prefix(rest, "/>") {
			r.pos += 2
			return true, true
		}
		if strings.has_prefix(rest, ">") {
			r.pos += 1
			return false, true
		}
		if len(rest) == 0 {
			return false, false
		}
		raw_name := reader_name(r)
		if len(raw_name) == 0 {
			return false, false
		}
		name := clone_string(xml_local_name(raw_name), allocator)
		reader_skip_space(r)
		if !strings.has_prefix(reader_rest(r), "=") {
			append(&el.attributes, Name_Value{name = name, value = ""})
			continue
		}
		r.pos += 1
		reader_skip_space(r)
		value := ""
		rest2 := reader_rest(r)
		if len(rest2) > 0 && (rest2[0] == '"' || rest2[0] == '\'') {
			quote := rest2[0]
			r.pos += 1
			raw, found := reader_skip_until(r, quote == '"' ? "\"" : "'")
			if !found {
				free_string(name, allocator)
				return false, false
			}
			value = xml_unescape(raw, allocator)
		} else {
			end := 0
			for end < len(rest2) && rest2[end] != ' ' && rest2[end] != '\t' && rest2[end] != '\n' && rest2[end] != '\r' && rest2[end] != '>' && rest2[end] != '/' {
				end += 1
			}
			value = xml_unescape(rest2[:end], allocator)
			r.pos += end
		}
		append(&el.attributes, Name_Value{name = name, value = value})
	}
}

xml_stack_destroy :: proc(stack: [dynamic]Xml_Element, allocator := context.allocator) {
	for el in stack {
		xml_element_destroy(el, allocator)
	}
	delete(stack)
}

@(require_results)
xml_parse_document :: proc(text: string, allocator := context.allocator) -> (root: Xml_Element, err: Error) {
	body := text
	if strings.has_prefix(body, "\xef\xbb\xbf") {
		body = body[3:]
	}
	r := Xml_Reader{text = body}
	stack := make([dynamic]Xml_Element, allocator)
	append(&stack, Xml_Element{})
	failed := false
	for !failed {
		rest := reader_rest(&r)
		lt := strings.index_byte(rest, '<')
		if lt < 0 {
			break
		}
		if lt > 0 {
			data := xml_unescape(rest[:lt], allocator)
			xml_append_text(&stack[len(stack) - 1], data, allocator)
			free_string(data, allocator)
		}
		r.pos += lt
		rest = reader_rest(&r)
		if strings.has_prefix(rest, "<!--") {
			r.pos += 4
			_, ok := reader_skip_until(&r, "-->")
			failed = !ok
		} else if strings.has_prefix(rest, "<![CDATA[") {
			r.pos += 9
			data, ok := reader_skip_until(&r, "]]>")
			if !ok {
				failed = true
			} else {
				xml_append_text(&stack[len(stack) - 1], data, allocator)
			}
		} else if strings.has_prefix(rest, "<?") {
			r.pos += 2
			_, ok := reader_skip_until(&r, "?>")
			failed = !ok
		} else if strings.has_prefix(rest, "<!") {
			failed = !reader_skip_doctype(&r)
		} else if strings.has_prefix(rest, "</") {
			r.pos += 2
			close_name := clone_string(xml_local_name(reader_name(&r)), allocator)
			_, ok := reader_skip_until(&r, ">")
			if !ok || len(stack) < 2 {
				free_string(close_name, allocator)
				failed = true
				break
			}
			element := stack[len(stack) - 1]
			pop(&stack)
			if element.name != close_name {
				free_string(close_name, allocator)
				xml_element_destroy(element, allocator)
				failed = true
				break
			}
			free_string(close_name, allocator)
			append(&stack[len(stack) - 1].children, element)
		} else {
			r.pos += 1
			element: Xml_Element
			element.name = clone_string(xml_local_name(reader_name(&r)), allocator)
			if len(element.name) == 0 {
				xml_element_destroy(element, allocator)
				failed = true
				break
			}
			self_closed, ok := reader_attributes(&r, &element, allocator)
			if !ok {
				xml_element_destroy(element, allocator)
				failed = true
				break
			}
			if self_closed {
				append(&stack[len(stack) - 1].children, element)
			} else {
				append(&stack, element)
			}
		}
		if len(stack) == 1 && len(stack[0].children) > 0 {
			break
		}
	}
	if failed || len(stack) > 1 || len(stack) == 0 || len(stack[0].children) == 0 {
		xml_stack_destroy(stack, allocator)
		return {}, Detect_Error.Bad_Xml
	}
	root = stack[0].children[0]
	stack[0].children[0] = {}
	xml_stack_destroy(stack, allocator)
	return root, nil
}
