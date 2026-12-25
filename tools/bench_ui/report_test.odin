#+build !js
// Unit coverage for the comparison flags used by -against and -versus.
package main

import "core:testing"

@(test)
test_compare_row_marks_more_and_changed :: proc(t: ^testing.T) {
	old := result_from_name("case/x")
	old.min_us = 100
	old.median_us = 120
	old.checksum = 0xabc
	old.allocs = 2
	old.bytes = 100
	new := result_from_name("case/x")
	new.min_us = 110
	new.median_us = 130
	new.checksum = 0xabc
	new.allocs = 2
	new.bytes = 100

	c := compare_row(&old, &new)
	checksum, memory := comparison_status(c)
	testing.expect(t, checksum == "ok" && memory == "ok", "equal memory and checksum pass despite slower time")
	testing.expect(t, !comparison_failed(c), "slower time alone does not fail")

	new.bytes = 101
	c = compare_row(&old, &new)
	checksum, memory = comparison_status(c)
	testing.expect(t, memory == "MORE" && checksum == "ok", "byte growth marks MORE")
	testing.expect(t, comparison_failed(c), "MORE fails")

	new.bytes = 100
	new.allocs = 3
	c = compare_row(&old, &new)
	checksum, memory = comparison_status(c)
	testing.expect(t, memory == "MORE" && checksum == "ok", "allocation growth marks MORE")
	testing.expect(t, comparison_failed(c), "allocation growth fails")

	new.allocs = 1
	new.bytes = 50
	new.checksum = 0xdef
	c = compare_row(&old, &new)
	checksum, memory = comparison_status(c)
	testing.expect(t, checksum == "CHANGED" && memory == "ok", "checksum change marks CHANGED")
	testing.expect(t, comparison_failed(c), "CHANGED fails")

	new.allocs = 3
	new.bytes = 200
	c = compare_row(&old, &new)
	checksum, memory = comparison_status(c)
	testing.expect(t, checksum == "CHANGED" && memory == "MORE", "both flags coexist")
	testing.expect(t, comparison_failed(c), "both flags fail")
}
