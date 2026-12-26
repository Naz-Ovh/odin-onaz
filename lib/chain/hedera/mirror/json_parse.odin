// Strict njson document helpers shared by the mirror response decoders.
package mirror

import "base:runtime"
import "core:strings"
import njson "onaz:encoding/njson"
import core "onaz:chain/hedera/core"

@(private)
JSON_MAX_DEPTH :: 128

@(private)
JSON_MAX_BYTES :: 64 * 1024 * 1024

@(private)
Json_Doc :: njson.Document

@(private)
Json_Val :: struct {
	doc: ^njson.Document,
	id:  njson.Node_Id,
}

@(private)
JSON_OPTS :: njson.Parse_Opts{
	max_depth = JSON_MAX_DEPTH,
	max_size  = JSON_MAX_BYTES,
}

// parse_json_text parses strict JSON into doc and returns the root node.
@(private, require_results)
parse_json_text :: proc(text: string, doc: ^njson.Document, allocator: runtime.Allocator) -> (Json_Val, Error) {
	parsed, jerr := njson.parse(text, JSON_OPTS, allocator)
	if jerr.code != .None {
		return {}, Decode_Error.Invalid_Json
	}
	doc^ = parsed
	dup, derr := njson.document_has_duplicate_key(doc, allocator)
	if dup || derr.code != .None {
		njson.document_destroy(doc)
		return {}, Decode_Error.Invalid_Json
	}
	return Json_Val{doc = doc, id = doc.root}, nil
}

@(private)
destroy_json_doc :: proc(doc: ^njson.Document) {
	njson.document_destroy(doc)
}

@(private, require_results)
json_as_object :: proc(v: Json_Val) -> (Json_Val, bool) {
	if njson.node_kind(v.doc, v.id) != .Object {
		return {}, false
	}
	return v, true
}

@(private, require_results)
json_as_array :: proc(v: Json_Val) -> (Json_Val, bool) {
	if njson.node_kind(v.doc, v.id) != .Array {
		return {}, false
	}
	return v, true
}

@(private, require_results)
json_is_null :: proc(v: Json_Val) -> bool {
	return njson.node_kind(v.doc, v.id) == .Null
}

@(private, require_results)
json_as_string :: proc(v: Json_Val) -> (string, bool) {
	if njson.node_kind(v.doc, v.id) != .String {
		return "", false
	}
	return njson.node_as_string(v.doc, v.id)
}

@(private, require_results)
json_field :: proc(v: Json_Val, key: string) -> (Json_Val, bool) {
	id, ok := njson.object_get(v.doc, v.id, key)
	if !ok {
		return {}, false
	}
	return Json_Val{doc = v.doc, id = id}, true
}

@(private, require_results)
json_array_len :: proc(v: Json_Val) -> int {
	return njson.node_len(v.doc, v.id)
}

@(private, require_results)
json_array_iter :: proc(v: Json_Val) -> njson.Array_Iter {
	return njson.array_iter(v.doc, v.id)
}

@(private, require_results)
json_array_next :: proc(it: ^njson.Array_Iter) -> (Json_Val, bool) {
	id, ok := njson.array_iter_next(it)
	if !ok {
		return {}, false
	}
	return Json_Val{doc = it.doc, id = id}, true
}

// decode_i64_value is the strict tinybar reader: a JSON integer, or
// a decimal string (the mirror sends some amounts, like max_fee, as
// strings). Floats and integers above i64 are rejected.
@(private, require_results)
decode_i64_value :: proc(v: Json_Val) -> (i64, Error) {
	switch njson.node_kind(v.doc, v.id) {
	case .Int:
		n, ok := njson.node_as_i64(v.doc, v.id)
		if !ok {
			return 0, Decode_Error.Wrong_Type
		}
		return n, nil
	case .Uint:
		return 0, Decode_Error.Overflow
	case .String:
		s, ok := njson.node_as_string(v.doc, v.id)
		if !ok {
			return 0, Decode_Error.Invalid_Amount
		}
		n, nok := parse_i64_strict(s)
		if !nok {
			return 0, Decode_Error.Invalid_Amount
		}
		return n, nil
	case .Float, .Null, .Bool, .Array, .Object:
		return 0, Decode_Error.Wrong_Type
	}
	return 0, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_bool_value :: proc(v: Json_Val) -> (bool, Error) {
	if njson.node_kind(v.doc, v.id) != .Bool {
		return false, Decode_Error.Wrong_Type
	}
	b, ok := njson.node_as_bool(v.doc, v.id)
	if !ok {
		return false, Decode_Error.Wrong_Type
	}
	return b, nil
}

@(private, require_results)
decode_timestamp_value :: proc(v: Json_Val) -> (core.Timestamp, Error) {
	s, ok := json_as_string(v)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	return timestamp_parse(s)
}

@(private, require_results)
decode_entity_value :: proc(v: Json_Val) -> (core.Account_Id, Error) {
	switch njson.node_kind(v.doc, v.id) {
	case .Int:
		n, ok := njson.node_as_i64(v.doc, v.id)
		if !ok || n < 0 {
			return {}, Decode_Error.Invalid_Account_Id
		}
		return core.Account_Id{num = u64(n)}, nil
	case .Uint:
		return {}, Decode_Error.Invalid_Account_Id
	case .String:
		s, ok := njson.node_as_string(v.doc, v.id)
		if !ok {
			return {}, Decode_Error.Invalid_Account_Id
		}
		return parse_entity_id(s)
	case .Null, .Float, .Bool, .Array, .Object:
		return {}, Decode_Error.Wrong_Type
	}
	return {}, Decode_Error.Wrong_Type
}

@(private, require_results)
clone_json_string :: proc(s: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(s) == 0 {
		return "", nil
	}
	cloned, cerr := strings.clone(s, allocator)
	if cerr != nil {
		return "", Decode_Error.Allocation_Failed
	}
	return cloned, nil
}

@(private, require_results)
req_field :: proc(obj: Json_Val, key: string) -> (Json_Val, Error) {
	v, has := json_field(obj, key)
	if !has {
		return {}, Decode_Error.Missing_Field
	}
	return v, nil
}

@(private, require_results)
opt_i64_field :: proc(obj: Json_Val, key: string) -> (Maybe(i64), Error) {
	v, has := json_field(obj, key)
	if !has || json_is_null(v) {
		return nil, nil
	}
	n, err := decode_i64_value(v)
	if err != nil {
		return nil, err
	}
	return n, nil
}

@(private, require_results)
opt_bool_field :: proc(obj: Json_Val, key: string) -> (Maybe(bool), Error) {
	v, has := json_field(obj, key)
	if !has || json_is_null(v) {
		return nil, nil
	}
	b, err := decode_bool_value(v)
	if err != nil {
		return nil, err
	}
	return b, nil
}

@(private, require_results)
opt_timestamp_field :: proc(obj: Json_Val, key: string) -> (Maybe(core.Timestamp), Error) {
	v, has := json_field(obj, key)
	if !has || json_is_null(v) {
		return nil, nil
	}
	ts, err := decode_timestamp_value(v)
	if err != nil {
		return nil, err
	}
	return ts, nil
}

@(private, require_results)
opt_string_owned :: proc(obj: Json_Val, key: string, allocator: runtime.Allocator) -> (string, Error) {
	v, has := json_field(obj, key)
	if !has || json_is_null(v) {
		return "", nil
	}
	s, ok := json_as_string(v)
	if !ok {
		return "", Decode_Error.Wrong_Type
	}
	return clone_json_string(s, allocator)
}

@(private, require_results)
opt_entity_field :: proc(obj: Json_Val, key: string) -> (Maybe(core.Account_Id), Error) {
	v, has := json_field(obj, key)
	if !has || json_is_null(v) {
		return nil, nil
	}
	id, err := decode_entity_value(v)
	if err != nil {
		return nil, err
	}
	return id, nil
}

// decode_links_next extracts the owned links.next path from a page
// object ("" when absent or null). A full URL is reduced to its
// path+query; a bare relative value gains a leading '/'.
@(private, require_results)
decode_links_next :: proc(obj: Json_Val, allocator: runtime.Allocator) -> (string, Error) {
	links_v, has_links := json_field(obj, "links")
	if !has_links || json_is_null(links_v) {
		return "", nil
	}
	links, ok := json_as_object(links_v)
	if !ok {
		return "", Decode_Error.Wrong_Type
	}
	next_v, has_next := json_field(links, "next")
	if !has_next || json_is_null(next_v) {
		return "", nil
	}
	next_s, sok := json_as_string(next_v)
	if !sok {
		return "", Decode_Error.Wrong_Type
	}
	return normalize_next_path(next_s, allocator)
}

@(private, require_results)
normalize_next_path :: proc(next: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(next) == 0 {
		return "", nil
	}
	path := next
	if strings.has_prefix(next, "http://") || strings.has_prefix(next, "https://") {
		for i in 0 ..< len(next) {
			if next[i] == '/' && i + 2 < len(next) && next[i + 1] == '/' {
				rest := next[i + 2:]
				slash := strings.index_byte(rest, '/')
				if slash < 0 {
					return "", nil
				}
				path = rest[slash:]
				break
			}
		}
	}
	if len(path) > 0 && path[0] != '/' {
		b := strings.builder_make(allocator)
		defer strings.builder_destroy(&b)
		strings.write_byte(&b, '/')
		strings.write_string(&b, path)
		return clone_json_string(strings.to_string(b), allocator)
	}
	return clone_json_string(path, allocator)
}
