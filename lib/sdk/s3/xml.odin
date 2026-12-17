// Small streaming XML tag scanner and S3 response parsers (no DOM).
package s3

import "base:runtime"
import "core:strings"

Xml_Token_Kind :: enum u8 {
	Text,
	Start,
	End,
}

Xml_Token :: struct {
	kind:         Xml_Token_Kind,
	name:         string,
	text:         string,
	cdata:        bool,
	self_closing: bool,
}

xml_has_prefix_at :: proc (src: string, pos: int, prefix: string) -> bool {
	if len(src) - pos < len(prefix) { return false }
	for i in 0 ..< len(prefix) {
		if src[pos + i] != prefix[i] { return false }
	}
	return true
}

xml_is_space :: #force_inline proc "contextless" (b: u8) -> bool {
	return b == ' ' || b == '\t' || b == '\n' || b == '\r'
}

@(require_results)
xml_next_token :: proc (src: string, pos: ^int) -> (tok: Xml_Token, ok: bool, err: Error) {
	for {
		if pos^ >= len(src) { return {}, false, .None }
		if src[pos^] != '<' {
			start := pos^
			for pos^ < len(src) && src[pos^] != '<' {
				pos^ += 1
			}
			return Xml_Token{kind = .Text, text = src[start:pos^]}, true, .None
		}
		if xml_has_prefix_at(src, pos^, "<![CDATA[") {
			start := pos^ + 9
			rel := strings.index(src[start:], "]]>")
			if rel < 0 { return {}, false, .Invalid_Xml }
			end := start + rel
			pos^ = end + 3
			return Xml_Token{kind = .Text, text = src[start:end], cdata = true}, true, .None
		}
		if xml_has_prefix_at(src, pos^, "<!--") {
			rel := strings.index(src[pos^ + 4:], "-->")
			if rel < 0 { return {}, false, .Invalid_Xml }
			pos^ = pos^ + 4 + rel + 3
			continue
		}
		if xml_has_prefix_at(src, pos^, "<?") {
			rel := strings.index(src[pos^ + 2:], "?>")
			if rel < 0 { return {}, false, .Invalid_Xml }
			pos^ = pos^ + 2 + rel + 2
			continue
		}
		if xml_has_prefix_at(src, pos^, "<!") {
			rel := strings.index_byte(src[pos^ + 2:], '>')
			if rel < 0 { return {}, false, .Invalid_Xml }
			pos^ = pos^ + 2 + rel + 1
			continue
		}
		break
	}

	closing := false
	p := pos^ + 1
	if p < len(src) && src[p] == '/' {
		closing = true
		p += 1
	}
	name_start := p
	for p < len(src) && src[p] != '>' && src[p] != '/' && !xml_is_space(src[p]) {
		if src[p] == '<' { return {}, false, .Invalid_Xml }
		p += 1
	}
	if p == name_start { return {}, false, .Invalid_Xml }
	name := src[name_start:p]
	quote := u8(0)
	for p < len(src) {
		b := src[p]
		if quote != 0 {
			if b == quote { quote = 0 }
			p += 1
			continue
		}
		if b == '"' || b == '\'' {
			quote = b
			p += 1
			continue
		}
		if b == '>' {
			self_closing := !closing && p > pos^ + 1 && src[p - 1] == '/'
			pos^ = p + 1
			if closing { return Xml_Token{kind = .End, name = name}, true, .None }
			return Xml_Token{kind = .Start, name = name, self_closing = self_closing}, true, .None
		}
		p += 1
	}
	return {}, false, .Invalid_Xml
}

decode_xml_entity :: proc (raw: string, amp: int) -> (cp: u32, consumed: int, ok: bool) {
	semi_rel := strings.index_byte(raw[amp + 1:], ';')
	if semi_rel < 0 || semi_rel > 12 { return 0, 0, false }
	semi := amp + 1 + semi_rel
	ent := raw[amp + 1:semi]
	if ent == "amp" { return 38, semi - amp + 1, true }
	if ent == "lt" { return 60, semi - amp + 1, true }
	if ent == "gt" { return 62, semi - amp + 1, true }
	if ent == "quot" { return 34, semi - amp + 1, true }
	if ent == "apos" { return 39, semi - amp + 1, true }
	if len(ent) >= 2 && ent[0] == '#' {
		value: u32
		digits := 0
		if ent[1] == 'x' || ent[1] == 'X' {
			for i in 2 ..< len(ent) {
				b := ent[i]
				d: u32
				switch {
				case b >= '0' && b <= '9':
					d = u32(b - '0')
				case b >= 'a' && b <= 'f':
					d = u32(b - 'a' + 10)
				case b >= 'A' && b <= 'F':
					d = u32(b - 'A' + 10)
				case:
					return 0, 0, false
				}
				if value > 0x10FFFF / 16 { return 0, 0, false }
				value = value * 16 + d
				digits += 1
			}
		} else {
			for i in 1 ..< len(ent) {
				b := ent[i]
				if b < '0' || b > '9' { return 0, 0, false }
				if value > 0x10FFFF / 10 { return 0, 0, false }
				value = value * 10 + u32(b - '0')
				digits += 1
			}
		}
		if digits == 0 || value > 0x10FFFF { return 0, 0, false }
		return value, semi - amp + 1, true
	}
	return 0, 0, false
}

utf8_codepoint_len :: proc (cp: u32) -> int {
	if cp <= 0x7F { return 1 }
	if cp <= 0x7FF { return 2 }
	if cp <= 0xFFFF { return 3 }
	return 4
}

utf8_encode_codepoint :: proc (out: []u8, cp: u32) -> int {
	if cp <= 0x7F {
		out[0] = u8(cp)
		return 1
	}
	if cp <= 0x7FF {
		out[0] = u8(0xC0 | (cp >> 6))
		out[1] = u8(0x80 | (cp & 0x3F))
		return 2
	}
	if cp <= 0xFFFF {
		out[0] = u8(0xE0 | (cp >> 12))
		out[1] = u8(0x80 | ((cp >> 6) & 0x3F))
		out[2] = u8(0x80 | (cp & 0x3F))
		return 3
	}
	out[0] = u8(0xF0 | (cp >> 18))
	out[1] = u8(0x80 | ((cp >> 12) & 0x3F))
	out[2] = u8(0x80 | ((cp >> 6) & 0x3F))
	out[3] = u8(0x80 | (cp & 0x3F))
	return 4
}

@(require_results)
xml_decode_text :: proc (raw: string, cdata: bool, allocator: runtime.Allocator) -> (string, Error) {
	if len(raw) == 0 { return "", .None }
	if cdata || strings.index_byte(raw, '&') < 0 { return clone_owned_string(raw, allocator) }
	decoded_len := 0
	i := 0
	for i < len(raw) {
		if raw[i] != '&' {
			decoded_len += 1
			i += 1
			continue
		}
		cp, consumed, ok := decode_xml_entity(raw, i)
		if !ok { return "", .Invalid_Xml }
		decoded_len += utf8_codepoint_len(cp)
		i += consumed
	}
	out, cerr := make([]u8, decoded_len, allocator)
	if cerr != nil { return "", .Out_Of_Memory }
	pos := 0
	i = 0
	for i < len(raw) {
		if raw[i] != '&' {
			out[pos] = raw[i]
			pos += 1
			i += 1
			continue
		}
		cp, consumed, _ := decode_xml_entity(raw, i)
		pos += utf8_encode_codepoint(out[pos:], cp)
		i += consumed
	}
	return string(out), .None
}

parse_u64_decimal_text :: proc (text: string) -> (value: u64, ok: bool) {
	s := strings.trim_space(text)
	if len(s) == 0 { return 0, false }
	for i in 0 ..< len(s) {
		b := s[i]
		if b < '0' || b > '9' { return 0, false }
		d := u64(b - '0')
		if value > (max(u64) - d) / 10 { return 0, false }
		value = value * 10 + d
	}
	return value, true
}

List_Builder :: struct {
	objects:     [dynamic]Object_Summary,
	prefixes:    [dynamic]string,
	cur:         Object_Summary,
	cur_prefix:  string,
	next_token:  string,
	allocator:   runtime.Allocator,
	transferred: bool,
}

list_builder_destroy :: proc (b: ^List_Builder) {
	if b.transferred { return }
	free_owned_string(b.cur.key, b.allocator)
	free_owned_string(b.cur.etag, b.allocator)
	free_owned_string(b.cur.last_modified, b.allocator)
	free_owned_string(b.cur_prefix, b.allocator)
	free_owned_string(b.next_token, b.allocator)
	for obj in b.objects {
		free_owned_string(obj.key, b.allocator)
		free_owned_string(obj.etag, b.allocator)
		free_owned_string(obj.last_modified, b.allocator)
	}
	if b.objects != nil { delete(b.objects) }
	for prefix in b.prefixes {
		free_owned_string(prefix, b.allocator)
	}
	if b.prefixes != nil { delete(b.prefixes) }
}

@(require_results)
xml_parse_list_objects_v2 :: proc (
	body: string,
	allocator := runtime.Allocator{},
) -> (
	result: List_Result,
	err: Error,
) {
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	result.allocator = alloc
	b := List_Builder{allocator = alloc}
	b.objects = make([dynamic]Object_Summary, 0, 8, alloc)
	b.prefixes = make([dynamic]string, 0, 4, alloc)
	defer list_builder_destroy(&b)

	pos := 0
	stack: [32]string
	depth := 0
	saw_root := false
	saw_root_end := false
	in_contents := false
	in_common := false
	field := ""
	is_truncated := false
	have_next := false
	have_prefix := false

	for {
		tok, ok, terr := xml_next_token(body, &pos)
		if terr != .None { return result, terr }
		if !ok { break }
		switch tok.kind {
		case .Start:
			if !tok.self_closing {
				if depth >= len(stack) { return result, .Invalid_Xml }
				stack[depth] = tok.name
				depth += 1
			}
			if tok.name == "ListBucketResult" {
				saw_root = true
				field = ""
			} else if tok.name == "Contents" {
				in_contents = true
				field = ""
				b.cur = {}
			} else if tok.name == "CommonPrefixes" {
				in_common = true
				field = ""
				b.cur_prefix = ""
				have_prefix = false
			} else {
				field = tok.name
				if tok.self_closing { field = "" }
			}
		case .End:
			if depth == 0 || stack[depth - 1] != tok.name { return result, .Invalid_Xml }
			depth -= 1
			if tok.name == "Contents" {
				if _, aerr := append(&b.objects, b.cur); aerr != nil { return result, .Out_Of_Memory }
				b.cur = {}
				in_contents = false
				field = ""
			} else if tok.name == "CommonPrefixes" {
				if _, aerr := append(&b.prefixes, b.cur_prefix); aerr != nil { return result, .Out_Of_Memory }
				b.cur_prefix = ""
				in_common = false
				field = ""
			} else if tok.name == "ListBucketResult" {
				saw_root_end = true
				field = ""
			} else if tok.name == field {
				field = ""
			}
		case .Text:
			if field == "" { continue }
			if in_contents {
				switch field {
				case "Key":
					if len(b.cur.key) == 0 {
						key, derr := xml_decode_text(tok.text, tok.cdata, alloc)
						if derr != .None { return result, derr }
						b.cur.key = key
					}
				case "ETag":
					if len(b.cur.etag) == 0 {
						etag, derr := xml_decode_text(tok.text, tok.cdata, alloc)
						if derr != .None { return result, derr }
						b.cur.etag = etag
					}
				case "LastModified":
					if len(b.cur.last_modified) == 0 {
						lm, derr := xml_decode_text(tok.text, tok.cdata, alloc)
						if derr != .None { return result, derr }
						b.cur.last_modified = lm
					}
				case "Size":
					value, size_ok := parse_u64_decimal_text(tok.text)
					if !size_ok { return result, .Invalid_Xml }
					b.cur.size = value
				}
			} else if in_common {
				if field == "Prefix" && !have_prefix {
					prefix, derr := xml_decode_text(tok.text, tok.cdata, alloc)
					if derr != .None { return result, derr }
					b.cur_prefix = prefix
					have_prefix = true
				}
			} else {
				switch field {
				case "IsTruncated":
					value := strings.trim_space(tok.text)
					if value == "true" {
						is_truncated = true
					} else if value == "false" {
						is_truncated = false
					} else {
						return result, .Invalid_Xml
					}
				case "NextContinuationToken":
					if !have_next {
						token, derr := xml_decode_text(tok.text, tok.cdata, alloc)
						if derr != .None { return result, derr }
						b.next_token = token
						have_next = true
					}
				}
			}
		}
	}
	if !saw_root || !saw_root_end || in_contents || in_common || depth != 0 { return result, .Invalid_Xml }
	result.objects = b.objects[:]
	result.common_prefixes = b.prefixes[:]
	result.is_truncated = is_truncated
	result.next_continuation_token = b.next_token
	b.cur = {}
	b.cur_prefix = ""
	b.next_token = ""
	b.transferred = true
	return result, .None
}

Error_Builder :: struct {
	code:        string,
	message:     string,
	request_id:  string,
	allocator:   runtime.Allocator,
	transferred: bool,
}

error_builder_destroy :: proc (b: ^Error_Builder) {
	if b.transferred { return }
	free_owned_string(b.code, b.allocator)
	free_owned_string(b.message, b.allocator)
	free_owned_string(b.request_id, b.allocator)
}

@(require_results)
xml_parse_s3_error :: proc (
	body: string,
	status: u16,
	allocator := runtime.Allocator{},
) -> (
	info: S3_Error_Info,
	err: Error,
) {
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	info.allocator = alloc
	info.status = status
	b := Error_Builder{allocator = alloc}
	defer error_builder_destroy(&b)

	pos := 0
	stack: [32]string
	depth := 0
	saw_root := false
	field := ""
	for {
		tok, ok, terr := xml_next_token(body, &pos)
		if terr != .None { return info, terr }
		if !ok { break }
		switch tok.kind {
		case .Start:
			if !tok.self_closing {
				if depth >= len(stack) { return info, .Invalid_Xml }
				stack[depth] = tok.name
				depth += 1
			}
			if tok.name == "Error" {
				saw_root = true
				field = ""
			} else {
				field = tok.name
				if tok.self_closing { field = "" }
			}
		case .End:
			if depth == 0 || stack[depth - 1] != tok.name { return info, .Invalid_Xml }
			depth -= 1
			if tok.name == "Error" {
				field = ""
			} else if tok.name == field {
				field = ""
			}
		case .Text:
			if field == "" { continue }
			switch field {
			case "Code":
				if len(b.code) == 0 {
					value, derr := xml_decode_text(tok.text, tok.cdata, alloc)
					if derr != .None { return info, derr }
					b.code = value
				}
			case "Message":
				if len(b.message) == 0 {
					value, derr := xml_decode_text(tok.text, tok.cdata, alloc)
					if derr != .None { return info, derr }
					b.message = value
				}
			case "RequestId", "RequestID":
				if len(b.request_id) == 0 {
					value, derr := xml_decode_text(tok.text, tok.cdata, alloc)
					if derr != .None { return info, derr }
					b.request_id = value
				}
			}
		}
	}
	if !saw_root || depth != 0 { return info, .Invalid_Xml }
	info.code = b.code
	info.message = b.message
	info.request_id = b.request_id
	b.code = ""
	b.message = ""
	b.request_id = ""
	b.transferred = true
	return info, .None
}

@(require_results)
xml_extract_tag :: proc (
	body: string,
	tag: string,
	allocator := runtime.Allocator{},
) -> (
	value: string,
	found: bool,
	err: Error,
) {
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	pos := 0
	capturing := false
	raw_text := ""
	cdata := false
	have_text := false
	for {
		tok, ok, terr := xml_next_token(body, &pos)
		if terr != .None { return "", false, terr }
		if !ok { break }
		switch tok.kind {
		case .Start:
			if tok.name == tag && !capturing {
				if tok.self_closing { return "", true, .None }
				capturing = true
				have_text = false
			}
		case .Text:
			if capturing && !have_text {
				raw_text = tok.text
				cdata = tok.cdata
				have_text = true
			}
		case .End:
			if capturing && tok.name == tag {
				if !have_text { return "", true, .None }
				decoded, derr := xml_decode_text(raw_text, cdata, alloc)
				if derr != .None { return "", false, derr }
				return decoded, true, .None
			}
		}
	}
	return "", false, .None
}
