package evm_rpc

import "base:runtime"
import njson "onaz:encoding/njson"
import "onaz:net/jsonrpc"

// Client_Stream carries one opened reply, its reader cursor and body ownership.
@(private)
Client_Stream :: struct {
	body:          []u8,
	reader:        jsonrpc.Response_Reader,
	decode_cursor: njson.Cursor,
	allocator:     runtime.Allocator,
	preclosed:     bool,
}

// client_stream_open sends the request, opens the envelope reader and handles
// the cold oversized-result path before any result decoding starts.
@(private, require_results)
client_stream_open :: proc(
	stream: ^Client_Stream,
	c: ^Client,
	id: u64,
	rb: ^jsonrpc.Request_Builder,
	direct_request: string,
	allocator: runtime.Allocator,
	max_result_bytes: int,
) -> (err: Error) {
	request := direct_request
	built: string
	if rb != nil {
		text, ferr := jsonrpc.request_builder_finish(rb)
		if ferr != nil {
			return generic_error(ferr)
		}
		built = text
		request = built
	}
	defer if len(built) > 0 {
		delete(built, allocator)
	}
	body, terr := client_send_bytes(c, transmute([]u8)request, allocator)
	if terr != nil {
		return terr
	}
	defer if err != nil && len(body) > 0 {
		delete(body, allocator)
	}
	if oerr := jsonrpc.response_open_into(&stream.reader, string(body), id, allocator); oerr != nil {
		return generic_error(oerr)
	}
	stream.body = body
	stream.allocator = allocator
	stream.preclosed = false
	if len(body) > max_result_bytes {
		stream.decode_cursor = stream.reader.cursor
		if cerr := jsonrpc.response_close(&stream.reader); cerr != nil {
			return generic_error(cerr)
		}
		if jsonrpc.response_result_length(&stream.reader) > max_result_bytes {
			return Decode_Error.Overflow
		}
		stream.preclosed = true
	}
	return nil
}

// client_stream_free releases the reply buffer held by the stream.
@(private)
client_stream_free :: proc(stream: ^Client_Stream) {
	if len(stream.body) > 0 {
		delete(stream.body, stream.allocator)
	}
	stream.body = nil
}

// client_stream_finish closes the envelope after the decode and frees the reply.
@(private, require_results)
client_stream_finish :: #force_no_inline proc(
	stream: ^Client_Stream,
	cursor: njson.Cursor,
	decoded: bool,
) -> Error {
	if decoded {
		jsonrpc.response_result_done(&stream.reader, cursor)
	}
	cerr := jsonrpc.response_close(&stream.reader)
	client_stream_free(stream)
	if cerr != nil {
		return generic_error(cerr)
	}
	return nil
}

// client_perform_decoded sends one request and decodes the result from the
// reply cursor in one pass. Envelope errors win over decoder errors; a decoded
// value is destroyed when close fails.
@(private, require_results)
client_perform_decoded :: proc(
	c: ^Client,
	id: u64,
	rb: ^jsonrpc.Request_Builder,
	direct_request: string,
	allocator: runtime.Allocator,
	ctx: ^Decode_Ctx,
	max_result_bytes: int,
	$decode: proc(p: ^Decode_Parser, ctx: ^Decode_Ctx) -> ($T, Decode_Error),
	$destroy: proc(v: ^T, allocator: runtime.Allocator),
) -> (out: T, err: Error) {
	stream: Client_Stream = ---
	if oerr := client_stream_open(&stream, c, id, rb, direct_request, allocator, max_result_bytes); oerr != nil {
		return out, oerr
	}
	p: Decode_Parser
	p.cursor = stream.decode_cursor if stream.preclosed else stream.reader.cursor
	p.allocator = allocator
	p.scratch.allocator = allocator
	value, derr := decode(&p, ctx)
	delete(p.scratch)
	if stream.preclosed {
		client_stream_free(&stream)
		if derr != .None {
			return out, decode_to_error(derr)
		}
		return value, nil
	}
	if derr != .None {
		if cerr := client_stream_finish(&stream, {}, false); cerr != nil {
			return out, cerr
		}
		return out, decode_to_error(derr)
	}
	if cerr := client_stream_finish(&stream, p.cursor, true); cerr != nil {
		destroy(&value, allocator)
		return out, cerr
	}
	return value, nil
}
