package mux

import "core:testing"

@(test)
test_warnings_aggregate_counts :: proc(t: ^testing.T) {
	warnings: Mux_Warnings
	testing.expect(t, !warnings_any(&warnings), "empty warnings reported")
	testing.expect_value(t, warnings_total(&warnings), u64(0))
	warnings_add(&warnings, Warning_Code.Samples_Past_End, 3)
	warnings_add(&warnings, Warning_Code.Samples_Past_End, 2)
	warnings_add(&warnings, Warning_Code.Truncated_Box, 1)
	testing.expect_value(t, warnings_count(&warnings, Warning_Code.Samples_Past_End), u64(5))
	testing.expect_value(t, warnings_count(&warnings, Warning_Code.Table_Truncated), u64(0))
	testing.expect_value(t, warnings_total(&warnings), u64(6))
	testing.expect(t, warnings_any(&warnings), "warnings not reported")
	warnings_clear(&warnings)
	testing.expect(t, !warnings_any(&warnings), "cleared warnings reported")
	testing.expect_value(t, warnings_count(&warnings, Warning_Code.Samples_Past_End), u64(0))
}