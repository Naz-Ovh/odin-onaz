package upstream

import "core:testing"

@(test)
test_validate_targets_reports_the_first_problem :: proc(t: ^testing.T) {
	testing.expect_value(t, validate_targets({}), Error.Invalid)
	testing.expect_value(t, validate_targets({"http://127.0.0.1:3000"}), Error.None)
	testing.expect_value(t, validate_targets({"http://[::1]:80", "unix:/tmp/app.sock"}), Error.None)
	testing.expect_value(t, validate_targets({"https://example.test"}), Error.Unsupported_Scheme)
	testing.expect_value(t, validate_targets({"ftp://example.test"}), Error.Bad_Target)
	testing.expect_value(t, validate_targets({"http://bad host:80"}), Error.Bad_Target)
	testing.expect_value(t, validate_targets({"unix:"}), Error.Bad_Target)
	testing.expect_value(t, validate_targets({"http://127.0.0.1:3000", "https://example.test"}), Error.Unsupported_Scheme)
}
