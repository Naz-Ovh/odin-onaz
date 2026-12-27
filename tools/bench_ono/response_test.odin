package main

import "core:testing"

@(test)
test_response_framing_and_check :: proc(t: ^testing.T) {
	d := Case_Data{content_type = TEXT_CONTENT_TYPE}
	wire := "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: 3\r\n\r\nok\nHTTP/1.1"
	res: Response
	used, status := parse_response(wire, &res)
	testing.expect_value(t, status, Read_Status.Ok)
	testing.expect_value(t, used, len(wire) - len("HTTP/1.1"))
	testing.expect(t, response_matches(&res, &d, "ok\n"))
	testing.expect(t, !response_matches(&res, &d, "oK\n"))

	used, status = parse_response(wire[:used - 1], &res)
	testing.expect(t, used == 0 && status == .Ok)
	_, status = parse_response("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n", &res)
	testing.expect_value(t, status, Read_Status.Bad_Frame)
}

@(test)
test_histogram_precision :: proc(t: ^testing.T) {
	values := [?]u64{1, 63, 64, 1_000, 123_456, 7_000_000_000}
	for value in values {
		h := new(Histogram)
		defer free(h)
		hist_record(h, value)
		got := hist_percentile(h, 99)
		testing.expectf(t, abs(got - f64(value)) <= f64(value) * 0.008 + 0.5, "%d reported as %f", value, got)
	}
}
