// Warnings returned instead of logged: where the Rust code warned and
// dropped or truncated data, readers count the loss here by kind so a
// caller can surface it (a remux must never silently lose frames).
// The list is a fixed-size aggregate per code, so it is bounded no
// matter how often a condition occurs.

package mux

// Warning_Code identifies one kind of dropped or truncated data.
Warning_Code :: enum {
	// Samples dropped because their bytes lie past the end of a
	// truncated file. Count is samples dropped.
	Samples_Past_End,
	// A sample table covering fewer samples than declared. Count is
	// samples missing from the table coverage.
	Table_Truncated,
	// A cut-off last box kept the samples already read. Count is boxes.
	Truncated_Box,
	// Anchored tracks whose clocks differ by more than the shared-clock
	// limit, started together instead. Count is align calls.
	Unrelated_Clocks,
	// A saved TS conversion that could not be resumed and was started
	// over (torn or damaged checkpoint/journal). Count is restarts.
	Converter_Restarted,
}

// Mux_Warnings aggregates warning counts by code. The zero value is
// no warnings. Keep the array length in sync with Warning_Code.
Mux_Warnings :: struct {
	counts: [5]u64,
}

// warnings_add records count more occurrences of a warning kind.
warnings_add :: proc(warnings: ^Mux_Warnings, code: Warning_Code, count: u64) {
	// Saturating is fine for warning tallies: only the report is affected.
	warnings.counts[int(code)] = saturating_add_u64(warnings.counts[int(code)], count)
}

// warnings_count returns how many occurrences of code were recorded.
warnings_count :: proc(warnings: ^Mux_Warnings, code: Warning_Code) -> u64 {
	return warnings.counts[int(code)]
}

// warnings_any reports whether any warning was recorded.
warnings_any :: proc(warnings: ^Mux_Warnings) -> bool {
	for value in warnings.counts {
		if value > 0 {
			return true
		}
	}
	return false
}

// warnings_total sums all recorded counts.
warnings_total :: proc(warnings: ^Mux_Warnings) -> u64 {
	total: u64 = 0
	for value in warnings.counts {
		total = saturating_add_u64(total, value)
	}
	return total
}

// warnings_clear resets every count to zero.
warnings_clear :: proc(warnings: ^Mux_Warnings) {
	warnings.counts = {}
}