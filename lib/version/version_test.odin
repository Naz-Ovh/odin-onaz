package onaz_version

import "core:strings"
import "core:testing"

@(test)
test_current_is_trimmed_global_version :: proc(t: ^testing.T) {
	v := current()
	testing.expect_value(t, v, strings.trim_space(RAW_VERSION_FILE))
	testing.expect_value(t, v, strings.trim_space(v))
	testing.expect(t, len(v) > 0)
}
