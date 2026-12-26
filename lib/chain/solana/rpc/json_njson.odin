// Strict njson document helpers for Solana RPC result decoding.
package sol_rpc

import "base:runtime"
import njson "onaz:encoding/njson"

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
JSON_PARSE_OPTS :: njson.Parse_Opts{
	max_depth = JSON_MAX_DEPTH,
	max_size  = JSON_MAX_BYTES,
}

// parse_result_json parses raw into doc and rejects duplicate object keys.
@(private, require_results)
parse_result_json :: proc(raw: string, allocator: runtime.Allocator, doc: ^Json_Doc) -> (Json_Val, Error) {
	parsed, jerr := njson.parse(raw, JSON_PARSE_OPTS, allocator)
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
destroy_json_doc :: proc(doc: ^Json_Doc) {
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

@(private, require_results)
json_array_at :: proc(v: Json_Val, index: int) -> (Json_Val, bool) {
	id, ok := njson.array_at(v.doc, v.id, index)
	if !ok {
		return {}, false
	}
	return Json_Val{doc = v.doc, id = id}, true
}

// json_value_to_raw_string serializes one subtree with the njson DOM emitter.
@(private, require_results)
json_value_to_raw_string :: proc(v: Json_Val, allocator: runtime.Allocator) -> (string, Error) {
	sub := v.doc^
	sub.root = v.id
	buf: [dynamic]u8
	buf.allocator = allocator
	if err := njson.emit_to_buffer(&sub, &buf); err != .None {
		delete(buf)
		return "", Decode_Error.Allocation_Failed
	}
	return string(buf[:]), nil
}
