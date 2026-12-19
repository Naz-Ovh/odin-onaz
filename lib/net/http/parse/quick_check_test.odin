package parse

import "core:testing"

@(private)
HEAD_LITERAL :: "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nX-Long: abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghij\r\n\r\n"
@(private)
BAD_CR_LITERAL :: "HTTP/1.1 200 OK\r\nX-Long: abcdefghijklmnopqrstuvwxyz0123456789\rX\r\n\r\n"
@(private)
DANGLING_CR_LITERAL :: "HTTP/1.1 200 OK\r\nX-Long: abcdefghijklmnopqrstuvwxyz0123456789\r"
@(private)
LONG_REQ_LITERAL :: "GET /aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa HTTP/1.1\r\nHost: x\r\n\r\n"

@(test)
test_quick_check_long_head_all_prefixes :: proc(t: ^testing.T) {
	raw_buf: [len(HEAD_LITERAL)]byte
	copy(raw_buf[:], HEAD_LITERAL)
	raw := raw_buf[:]
	headers_a: [8]Header
	headers_b: [8]Header
	ref: Response_Line
	ref_consumed, ref_st := parse_response(raw, &ref, headers_a[:])
	testing.expect_value(t, ref_st, Status.Complete)
	for split in 1 ..< len(raw) {
		prefix := raw[:split]
		line: Response_Line
		_, pst := parse_response(prefix, &line, headers_b[:])
		testing.expect_value(t, pst, Status.Incomplete)
		line2: Response_Line
		consumed, st := parse_response(raw, &line2, headers_b[:], split)
		testing.expect_value(t, st, Status.Complete)
		testing.expect_value(t, consumed, ref_consumed)
		testing.expect_value(t, line2.reason, ref.reason)
		testing.expect_value(t, line2.header_count, ref.header_count)
		fuzz_expect_resp(t, ref, ref_consumed, headers_a[:], line2, consumed, headers_b[:])
	}
}

@(test)
test_quick_check_rejects_bare_cr_across_simd_lanes :: proc(t: ^testing.T) {
	headers: [8]Header
	line: Response_Line
	bad_buf: [len(BAD_CR_LITERAL)]byte
	copy(bad_buf[:], BAD_CR_LITERAL)
	_, st := parse_response(bad_buf[:], &line, headers[:], 1)
	testing.expect_value(t, st, Status.Invalid)
	dangling_buf: [len(DANGLING_CR_LITERAL)]byte
	copy(dangling_buf[:], DANGLING_CR_LITERAL)
	_, st = parse_response(dangling_buf[:], &line, headers[:], 1)
	testing.expect_value(t, st, Status.Incomplete)
	req_buf: [len(LONG_REQ_LITERAL)]byte
	copy(req_buf[:], LONG_REQ_LITERAL)
	req_headers: [4]Header
	req_line: Request_Line
	ref_consumed, ref_st := parse_request(req_buf[:], &req_line, req_headers[:])
	testing.expect_value(t, ref_st, Status.Complete)
	for split in 1 ..< len(req_buf) {
		got_line: Request_Line
		consumed, got_st := parse_request(req_buf[:], &got_line, req_headers[:], split)
		testing.expect_value(t, got_st, Status.Complete)
		testing.expect_value(t, consumed, ref_consumed)
		testing.expect_value(t, got_line.method, req_line.method)
		testing.expect_value(t, got_line.target, req_line.target)
	}
}
