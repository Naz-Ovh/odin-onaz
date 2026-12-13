package main

import "core:testing"

@(test)
test_parse_a11y_flag :: proc(t: ^testing.T) {
	opts, err, _ := parse_args([]string{"--snapshot", "/tmp/a.ppm", "--a11y"})
	testing.expect(t, err == .None)
	testing.expect(t, opts.a11y && opts.want_snapshot)
	plain, perr, _ := parse_args([]string{"button"})
	testing.expect(t, perr == .None && !plain.a11y)
}
