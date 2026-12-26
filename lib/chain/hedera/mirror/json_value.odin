// Core json.Value bridge for the public decode_transaction_value proc.
package mirror

import "base:runtime"
import json "core:encoding/json"

// decode_transaction_value marshals a core json.Value and reads it through the njson decoder.
@(require_results)
decode_transaction_value :: proc(v: json.Value, allocator := context.allocator) -> (Transaction, Error) {
	text, merr := json.marshal(v, allocator = allocator)
	if merr != nil {
		if _, ok := merr.(runtime.Allocator_Error); ok {
			return {}, Decode_Error.Allocation_Failed
		}
		return {}, Decode_Error.Invalid_Json
	}
	defer delete(text, allocator)
	doc: Json_Doc
	root, perr := parse_json_text(string(text), &doc, allocator)
	if perr != nil {
		return {}, perr
	}
	defer destroy_json_doc(&doc)
	obj, ok := json_as_object(root)
	if !ok {
		return {}, Decode_Error.Wrong_Type
	}
	return decode_transaction_node(obj, allocator)
}
