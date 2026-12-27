package ono

import ono_request "onaz:ono/request"
import "core:strconv"
import njson "onaz:encoding/njson"
import pb "onaz:encoding/protobuf"
hex_nibble :: ono_request.hex_nibble

// url_decode decodes percent escapes and, when plus_as_space is true, '+'.
// Inputs with nothing to decode are returned as a zero-allocation slice view.
url_decode :: ono_request.url_decode

query_raw :: ono_request.query_raw

// param returns the decoded value of a named route parameter.
param :: proc(c: ^Ctx($S), name: string) -> (string, Res) {
	if c == nil {
		return "", Http_Error{status = 400, message = "missing param"}
	}
	for i in 0 ..< c.param_count {
		if i >= MAX_PARAMS {
			break
		}
		if c.params[i].key == name {
			value, ok := url_decode(c, c.params[i].value, false)
			if !ok {
				return "", Http_Error{status = 400, message = "invalid param encoding"}
			}
			return value, nil
		}
	}
	return "", Http_Error{status = 400, message = "missing param"}
}

param_i64 :: proc(c: ^Ctx($S), name: string) -> (i64, Res) {
	s, rerr := param(c, name)
	if rerr != nil {
		return 0, rerr
	}
	value, ok := strconv.parse_i64_of_base(s, 10)
	if !ok {
		return 0, Http_Error{status = 400, message = "invalid integer param"}
	}
	return value, nil
}

param_u64 :: proc(c: ^Ctx($S), name: string) -> (u64, Res) {
	s, rerr := param(c, name)
	if rerr != nil {
		return 0, rerr
	}
	value, ok := strconv.parse_u64_of_base(s, 10)
	if !ok {
		return 0, Http_Error{status = 400, message = "invalid unsigned param"}
	}
	return value, nil
}

// query returns a decoded query value or an empty string. Unescaped values
// are returned as a zero-allocation slice view.
query :: proc(c: ^Ctx($S), name: string) -> string {
	if c == nil {
		return ""
	}
	raw, found := query_raw(c, name)
	if !found {
		return ""
	}
	value, ok := url_decode(c, raw, true)
	if !ok {
		return raw
	}
	return value
}

// query_req returns the decoded query value or an Http_Error when absent.
query_req :: proc(c: ^Ctx($S), name: string) -> (string, Res) {
	if c == nil {
		return "", Http_Error{status = 400, message = "missing query"}
	}
	raw, found := query_raw(c, name)
	if !found {
		return "", Http_Error{status = 400, message = "missing query"}
	}
	value, ok := url_decode(c, raw, true)
	if !ok {
		return "", Http_Error{status = 400, message = "invalid query encoding"}
	}
	return value, nil
}

query_i64 :: proc(c: ^Ctx($S), name: string) -> (i64, Res) {
	s, rerr := query_req(c, name)
	if rerr != nil {
		return 0, rerr
	}
	value, ok := strconv.parse_i64_of_base(s, 10)
	if !ok {
		return 0, Http_Error{status = 400, message = "invalid integer query"}
	}
	return value, nil
}

// query_or parses an integer query value or returns fallback.
query_or :: proc(c: ^Ctx($S), name: string, fallback: i64) -> i64 {
	raw, found := query_raw(c, name)
	if !found {
		return fallback
	}
	value, ok := strconv.parse_i64_of_base(raw, 10)
	if !ok {
		return fallback
	}
	return value
}

// query_segment returns the next non-empty pair of a query string and advances pos past its '&'.
query_segment :: ono_request.query_segment

// split_query_pair splits a pair at its first '='; a pair without one has an empty value.
split_query_pair :: ono_request.split_query_pair

// query_all returns every decoded value of a repeated query name, in order.
// Bad percent escapes keep the raw text, as query does. Strings point into the arena or query.
query_all :: proc(c: ^Ctx($S), name: string) -> []string {
	if c == nil || len(name) > MAX_FIELD_NAME {
		return nil
	}
	q := c.query
	out: [dynamic]string
	out.allocator = c.arena
	pos := 0
	count := 0
	for {
		if count >= MAX_QUERY_PAIRS {
			break
		}
		seg, found := query_segment(q, &pos)
		if !found {
			break
		}
		count += 1
		raw_name, raw_value := split_query_pair(seg)
		if len(raw_name) > MAX_FIELD_NAME {
			continue
		}
		matched := raw_name == name
		if !matched {
			encoded := false
			for ch in transmute([]u8)raw_name {
				if ch == '%' || ch == '+' {
					encoded = true
					break
				}
			}
			if encoded {
				if decoded, ok := url_decode(c, raw_name, true); ok && decoded == name {
					matched = true
				}
			}
		}
		if !matched {
			continue
		}
		value := raw_value
		if decoded, ok := url_decode(c, raw_value, true); ok {
			value = decoded
		}
		if _, aerr := append(&out, value); aerr != nil {
			return nil
		}
	}
	if len(out) == 0 {
		return nil
	}
	return out[:]
}

// Query_Pairs walks the pairs of a query string. Make one with query_pairs.
Query_Pairs :: ono_request.Query_Pairs

// query_pairs returns a walk over every name and value of the query, decoded and in order:
//
//	pairs := ono.query_pairs(c)
//	for name, value in ono.query_next(&pairs) { ... }
query_pairs :: ono_request.query_pairs

// query_next returns the next pair. A bad percent escape keeps the raw text, as query does. The walk
// ends after MAX_QUERY_PAIRS pairs and at a name longer than MAX_FIELD_NAME.
query_next :: ono_request.query_next

// req_header returns a request header value case-insensitively.
req_header :: ono_request.req_header

// cookie returns a named request cookie value or an empty string.
cookie :: ono_request.cookie

// bind_json unmarshals the request body into T using the request arena.
bind_json :: proc(c: ^Ctx($S), $T: typeid) -> (T, Res) {
	value: T
	if c == nil || len(c.body) == 0 {
		return value, Http_Error{status = 400, message = "empty json body"}
	}
	uerr := njson.unmarshal(c.body, &value, njson.UNMARSHAL_DEFAULT, c.arena)
	if uerr.kind != .None {
		return value, Http_Error{status = 400, message = "invalid json"}
	}
	return value, nil
}

// bind_proto unmarshals the request body into T as protobuf3 using the request arena.
// An empty body is valid and yields a zero-initialized T.
bind_proto :: proc(c: ^Ctx($S), $T: typeid) -> (T, Res) {
	value: T
	if c == nil {
		return value, Http_Error{status = 400, message = "invalid protobuf"}
	}
	uerr := pb.unmarshal(c.body, &value, c.arena)
	if uerr != .None {
		return value, Http_Error{status = 400, message = "invalid protobuf"}
	}
	return value, nil
}

// guard converts a condition into a nil-or-Http_Error Res.
guard :: proc(ok: bool, status: u16, msg: string) -> Res {
	if ok {
		return nil
	}
	return Http_Error{status = status, message = msg}
}

body :: proc(c: ^Ctx($S)) -> []u8 {
	if c == nil {
		return nil
	}
	return c.body
}

path :: proc(c: ^Ctx($S)) -> string {
	if c == nil {
		return ""
	}
	return c.path
}

method :: proc(c: ^Ctx($S)) -> string {
	if c == nil {
		return ""
	}
	return c.method
}
