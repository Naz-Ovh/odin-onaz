package jsonrpc

import "base:runtime"
import "core:strings"

// Client owns its transport and assigns request ids. It is not concurrent-safe.
Client :: struct {
	transport: Transport,
	next_id: u64,
	max_response_bytes: u64,
	allocator: runtime.Allocator,
}

// client_init takes ownership of transport.
client_init :: proc(transport: Transport, allocator := context.allocator) -> Client {
	return Client{transport = transport, next_id = 1, max_response_bytes = DEFAULT_MAX_RESPONSE_BYTES, allocator = allocator}
}

// client_destroy releases the transport.
client_destroy :: proc(c: ^Client) {
	if c == nil {
		return
	}
	transport_destroy(&c.transport, c.allocator)
	c^ = {}
}

// client_next_id advances the request counter, skipping zero on wraparound.
client_next_id :: proc(c: ^Client) -> u64 {
	return next_id(&c.next_id)
}

// next_id advances an id counter and skips zero.
next_id :: proc(counter: ^u64) -> u64 {
	id := counter^
	if id == 0 {
		id = 1
	}
	counter^ = id + 1
	if counter^ == 0 {
		counter^ = 1
	}
	return id
}

// check_response_size frees an oversized body and returns an error.
@(require_results)
check_response_size :: proc(body: []u8, limit: u64, allocator := context.allocator) -> ([]u8, Error) {
	cap := limit
	if cap == 0 {
		cap = DEFAULT_MAX_RESPONSE_BYTES
	}
	if u64(len(body)) > cap {
		delete(body, allocator)
		return nil, Transport_Error.Response_Too_Large
	}
	return body, nil
}

// client_send_bytes sends a request and applies the response cap.
@(require_results)
client_send_bytes :: proc(c: ^Client, request: []u8, allocator := context.allocator) -> ([]u8, Error) {
	if c == nil {
		return nil, Transport_Error.Not_Configured
	}
	body, err := transport_send(c.transport, request, allocator)
	if err != nil {
		return nil, err
	}
	return check_response_size(body, c.max_response_bytes, allocator)
}

// parse_single_result validates the envelope and id and returns an owned result.
@(require_results)
parse_single_result :: proc(body: string, id: u64, allocator := context.allocator) -> (string, Error) {
	resp, err := parse_response(body, allocator)
	if err != nil {
		return "", err
	}
	if rid, ok := resp.id.?; !ok || rid != id {
		rpc_response_destroy(&resp, allocator)
		return "", Decode_Error.Invalid_Id
	}
	if rerr, ok := resp.error.?; ok {
		resp.error = nil
		return "", Error(rerr)
	}
	if len(resp.result) == 0 {
		rpc_response_destroy(&resp, allocator)
		return "", Decode_Error.Missing_Result
	}
	result := resp.result
	resp.result = ""
	rpc_response_destroy(&resp, allocator)
	return result, nil
}

// client_perform_single sends an encoded request and validates its result id.
@(require_results)
client_perform_single :: proc(c: ^Client, id: u64, request: string, allocator := context.allocator) -> (string, Error) {
	body, err := client_send_bytes(c, transmute([]u8)request, allocator)
	if err != nil {
		return "", err
	}
	defer delete(body, allocator)
	return parse_single_result(string(body), id, allocator)
}

// call sends a method with params encoded as a JSON array. The result is owned.
@(require_results)
call :: proc(c: ^Client, method, params_json_raw: string, allocator := context.allocator) -> (string, Error) {
	if c == nil {
		return "", Transport_Error.Not_Configured
	}
	if !validate_whole_json(params_json_raw) {
		return "", Decode_Error.Invalid_Json
	}
	start := skip_ws(params_json_raw, 0)
	end := len(params_json_raw)
	for end > start && (params_json_raw[end - 1] == ' ' || params_json_raw[end - 1] == '\n' || params_json_raw[end - 1] == '\r' || params_json_raw[end - 1] == '\t') {
		end -= 1
	}
	if start >= end || params_json_raw[start] != '[' {
		return "", Decode_Error.Wrong_Type
	}
	rb: Request_Builder
	request_builder_init(&rb, allocator)
	defer request_builder_destroy(&rb)
	id := client_next_id(c)
	b := request_builder_builder(&rb)
	request_begin(b, id, method)
	strings.write_string(b, params_json_raw[start + 1:end - 1])
	request_end(b)
	text, berr := request_builder_finish(&rb)
	if berr != nil {
		return "", berr
	}
	defer delete(text, allocator)
	return client_perform_single(c, id, text, allocator)
}

// call_batch sends a batch built with the low-level writers. Find responses by id.
@(require_results)
call_batch :: proc(c: ^Client, request: []u8, allocator := context.allocator) -> ([]Rpc_Response, Error) {
	ids, id_err := batch_request_ids(string(request), allocator)
	if id_err != nil {
		return nil, id_err
	}
	defer delete(ids, allocator)
	body, err := client_send_bytes(c, request, allocator)
	if err != nil {
		return nil, err
	}
	defer delete(body, allocator)
	responses, parse_err := parse_batch_responses(string(body), allocator)
	if parse_err != nil {
		return nil, parse_err
	}
	if !batch_ids_match(ids, responses) {
		batch_responses_destroy(&responses, allocator)
		return nil, Decode_Error.Invalid_Id
	}
	return responses, nil
}

// batch_request_ids extracts unique numeric ids from a nonempty batch.
@(require_results)
batch_request_ids :: proc(request: string, allocator := context.allocator) -> ([]u64, Error) {
	if !validate_whole_json(request) {
		return nil, Decode_Error.Invalid_Json
	}
	i := skip_ws(request, 0)
	if request[i] != '[' {
		return nil, Decode_Error.Invalid_Envelope
	}
	i = skip_ws(request, i + 1)
	if request[i] == ']' {
		return nil, Decode_Error.Invalid_Envelope
	}
	ids := make([dynamic]u64, 0, 0, allocator)
	for {
		end, ok := scan_value(request, i, 0)
		if !ok || request[i] != '{' {
			delete(ids)
			return nil, Decode_Error.Invalid_Envelope
		}
		span, found := find_field_span(request, i, "id")
		if !found {
			delete(ids)
			return nil, Decode_Error.Invalid_Id
		}
		id, valid := parse_u64_raw(request[span.start:span.end])
		if !valid {
			delete(ids)
			return nil, Decode_Error.Invalid_Id
		}
		for prior in ids {
			if prior == id {
				delete(ids)
				return nil, Decode_Error.Invalid_Id
			}
		}
		if _, append_err := append(&ids, id); append_err != nil {
			delete(ids)
			return nil, Decode_Error.Allocation_Failed
		}
		i = skip_ws(request, end)
		if request[i] == ']' {
			break
		}
		i = skip_ws(request, i + 1)
	}
	return ids[:], nil
}

// batch_ids_match checks that each request has exactly one matching response.
@(require_results)
batch_ids_match :: proc(ids: []u64, responses: []Rpc_Response) -> bool {
	if len(ids) != len(responses) {
		return false
	}
	for id in ids {
		count := 0
		for response in responses {
			if rid, ok := response.id.?; ok && rid == id {
				count += 1
			}
		}
		if count != 1 {
			return false
		}
	}
	return true
}
