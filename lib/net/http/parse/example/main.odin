package main

// Standalone example for onaz:net/http/parse: no network, no allocator.
// Run from the repository root:
//   odin run lib/net/http/parse/example -collection:onaz=lib

import "core:fmt"
import "onaz:net/http/parse"

main :: proc() {
	raw_request := "GET /index.html?x=1 HTTP/1.1\r\n" + \
		"Host: example.com\r\n" + \
		"User-Agent: onaz-example/1.0\r\n" + \
		"Accept: */*\r\n" + \
		"\r\n"
	req_headers: [16]parse.Header
	req: parse.Request_Line
	consumed, st := parse.parse_request(transmute([]byte)raw_request, &req, req_headers[:])
	fmt.printfln("request: status=%v consumed=%d method=%s target=%s HTTP/1.%d headers=%d",
		st, consumed, req.method, req.target, req.minor_version, req.header_count)
	for i in 0 ..< req.header_count {
		fmt.printfln("  %s: %s", req_headers[i].name, req_headers[i].value)
	}

	raw_response := "HTTP/1.1 206 Partial Content\r\n" + \
		"Content-Length: 4\r\n" + \
		"Content-Range: bytes 2-5/10\r\n" + \
		"\r\n"
	resp_headers: [16]parse.Header
	resp: parse.Response_Line
	rconsumed, rst := parse.parse_response(transmute([]byte)raw_response, &resp, resp_headers[:])
	fmt.printfln("response: status=%v consumed=%d status_code=%d reason=%q headers=%d",
		rst, rconsumed, resp.status, resp.reason, resp.header_count)
	if value, ok := parse.header_get(resp_headers[:resp.header_count], "content-length"); ok {
		fmt.printfln("  Content-Length header = %s", value)
	}

	chunked_text := "5\r\nhello\r\n0\r\n\r\n"
	chunked_buf: [64]byte
	copy(chunked_buf[:], chunked_text)
	chunked := chunked_buf[:len(chunked_text)]
	decoder: parse.Chunked_Decoder
	declen, leftover, dstatus := parse.decode_chunked(&decoder, chunked)
	fmt.printfln("chunked: status=%v decoded=%q leftover=%d", dstatus, string(chunked[:declen]), leftover)
}
