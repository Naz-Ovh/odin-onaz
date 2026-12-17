package http

import "core:strings"
import "core:testing"
import "onaz:net/http/parse"

@(test)
test_parse_u64_checked :: proc(t: ^testing.T) {
	v, ok := parse_u64_decimal("0")
	testing.expect(t, ok && v == 0, "zero failed")
	v, ok = parse_u64_decimal("18446744073709551615")
	testing.expect(t, ok && v == max(u64), "max u64 failed")
	_, ok = parse_u64_decimal("18446744073709551616")
	testing.expect(t, !ok, "overflow must fail")
	_, ok = parse_u64_decimal("")
	testing.expect(t, !ok, "empty must fail")
	_, ok = parse_u64_decimal("12x")
	testing.expect(t, !ok, "junk digit must fail")
	_, ok = parse_u64_decimal("-1")
	testing.expect(t, !ok, "sign must fail")
	_, ok = parse_u64_decimal(" 12")
	testing.expect(t, !ok, "leading space must fail")
	hv, hok := parse_u64_hex("ff")
	testing.expect(t, hok && hv == 255, "hex ff failed")
	_, hok = parse_u64_hex("fffffffffffffffff")
	testing.expect(t, !hok, "hex overflow must fail")
	_, hok = parse_u64_hex("g")
	testing.expect(t, !hok, "hex junk must fail")
}

@(test)
test_parse_content_range_values :: proc(t: ^testing.T) {
	r, ok := parse_content_range_value("bytes 0-99/200")
	testing.expect(t, ok, "basic range failed")
	testing.expect_value(t, r.start, Maybe(u64)(0))
	testing.expect_value(t, r.end, Maybe(u64)(99))
	testing.expect_value(t, r.total, Maybe(u64)(200))
	r, ok = parse_content_range_value("bytes 2-5/*")
	testing.expect(t, ok, "star total failed")
	testing.expect(t, r.total == nil, "expected nil total")
	r, ok = parse_content_range_value("bytes */12345")
	testing.expect(t, ok, "unsatisfied range failed")
	testing.expect(t, r.start == nil && r.end == nil, "expected nil span")
	testing.expect_value(t, r.total, Maybe(u64)(12345))
	r, ok = parse_content_range_value("bytes=10-19/20")
	testing.expect(t, ok, "equals form failed")
	testing.expect_value(t, r.start, Maybe(u64)(10))
	bad_values := []string{
		"bytes 9-5/10",
		"bytes 0-9/9",
		"bytes 0-9/0",
		"items 0-1/2",
		"bytes 0-18446744073709551615/18446744073709551615",
		"bytes 0-99999999999999999999/10",
		"bytes /10",
		"bytes 1-2",
		"garbage",
		"",
	}
	for bad in bad_values {
		_, bad_ok := parse_content_range_value(bad)
		testing.expect(t, !bad_ok, "expected bad Content-Range to fail")
	}
}

@(test)
test_parse_status_line_values :: proc(t: ^testing.T) {
	line: parse.Response_Line
	headers: [4]Header
	_, st := parse.parse_response(transmute([]byte)string("HTTP/1.1 206 Partial Content\r\n\r\n"), &line, headers[:])
	testing.expect_value(t, st, parse.Status.Complete)
	testing.expect_value(t, int(line.status), 206)
	testing.expect_value(t, line.reason, "Partial Content")
	testing.expect(t, line.minor_version == 1, "unexpected version")
	_, st = parse.parse_response(transmute([]byte)string("HTTP/1.0 404\r\n\r\n"), &line, headers[:])
	testing.expect_value(t, st, parse.Status.Complete)
	testing.expect_value(t, int(line.status), 404)
	testing.expect_value(t, line.reason, "")
	testing.expect(t, line.minor_version == 0, "expected 1.0")
	_, st = parse.parse_response(transmute([]byte)string("GARBAGE\r\n\r\n"), &line, headers[:])
	testing.expect(t, st == parse.Status.Invalid, "garbage must fail")
	_, st = parse.parse_response(transmute([]byte)string("HTTP/1.1 abc Nope\r\n\r\n"), &line, headers[:])
	testing.expect(t, st == parse.Status.Invalid, "alpha status must fail")
	_, st = parse.parse_response(transmute([]byte)string("HTTP/1.1 99 Short\r\n\r\n"), &line, headers[:])
	testing.expect(t, st == parse.Status.Invalid, "two-digit status must fail")
}

@(test)
test_value_has_token :: proc(t: ^testing.T) {
	testing.expect(t, value_has_token("keep-alive, chunked", "chunked"), "chunked token missed")
	testing.expect(t, value_has_token("Chunked", "chunked"), "case-insensitive token missed")
	testing.expect(t, !value_has_token("xchunked", "chunked"), "substring must not match")
	testing.expect(t, value_has_token("gzip; q=0", "gzip"), "parameter token missed")
}

@(test)
test_derive_content_length_duplicates :: proc(t: ^testing.T) {
	same := []Header{{name = "Content-Length", value = "5"}, {name = "content-length", value = "5"}}
	length, ok := derive_content_length(same)
	testing.expect(t, ok, "same duplicates failed")
	testing.expect_value(t, length, Maybe(u64)(5))
	conflicting := []Header{{name = "Content-Length", value = "5"}, {name = "Content-Length", value = "6"}}
	_, ok = derive_content_length(conflicting)
	testing.expect(t, !ok, "conflicting duplicates must fail")
	malformed := []Header{{name = "Content-Length", value = "99999999999999999999999"}}
	_, ok = derive_content_length(malformed)
	testing.expect(t, !ok, "overflow length must fail")
}

@(test)
test_header_obs_folds_rejected :: proc(t: ^testing.T) {
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "X-Test: a")
	for _ in 0 ..< 2 {
		strings.write_string(&b, "\r\n folded")
	}
	strings.write_string(&b, "\r\n\r\n")
	raw := transmute([]byte)strings.to_string(b)
	hdrs: [4]Header
	_, st := parse.parse_headers(raw, hdrs[:])
	testing.expect(t, st == parse.Status.Invalid, "obs-fold must be rejected")
}

@(test)
test_parse_header_cap :: proc(t: ^testing.T) {
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	for _ in 0 ..< 10 {
		strings.write_string(&b, "X-A: b\r\n")
	}
	strings.write_string(&b, "\r\n")
	raw := transmute([]byte)strings.to_string(b)
	hdrs: [4]Header
	_, st := parse.parse_headers(raw, hdrs[:])
	testing.expect(t, st == parse.Status.Too_Many_Headers, "header cap must trip")
}
