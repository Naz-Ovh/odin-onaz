package text

import "core:testing"

// Fake backend: stands in for a shaping engine's cluster output. It
// resolves each piece of the line into clusters tagged with the
// script, bidi level and font it chose, in logical order.
@(private)
fake_backend_line :: proc(buf: []u8, clusters: []Cluster) -> (text: string, resolved: []Cluster) {
	syllable_a := "বাং"
	syllable_b := "লা"
	latin := " abc "
	hebrew := "אבג"
	used := 0
	end_a := used + copy(buf[used:], syllable_a)
	used = end_a
	end_b := used + copy(buf[used:], syllable_b)
	used = end_b
	end_latin := used + copy(buf[used:], latin)
	used = end_latin
	end_hebrew := used + copy(buf[used:], hebrew)
	clusters[0] = Cluster{0, end_a, Script_Id(1), 0, Font_Id(1)}
	clusters[1] = Cluster{end_a, end_b, Script_Id(1), 0, Font_Id(1)}
	clusters[2] = Cluster{end_b, end_latin, Script_Id(2), 0, Font_Id(1)}
	clusters[3] = Cluster{end_latin, end_hebrew, Script_Id(3), 1, Font_Id(1)}
	return string(buf[:end_hebrew]), clusters[:4]
}

// Runnable example: count with a nil out, then build into caller-owned
// storage. Every fallible call is checked.
@(test)
example_fake_backend_runs :: proc(t: ^testing.T) {
	buf: [64]u8
	cluster_store: [8]Cluster
	text, clusters := fake_backend_line(buf[:], cluster_store[:])

	needed, count_err := build_runs(clusters, text, nil)
	testing.expect_value(t, count_err, Text_Error.Buffer_Too_Small)
	testing.expect_value(t, needed, 3)
	if count_err == nil {
		return
	}

	run_store: [3]Run
	count, err := build_runs(clusters, text, run_store[:needed])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, count, needed)
	if err != nil {
		return
	}
	testing.expect_value(t, text[run_store[0].start:run_store[0].end], "বাংলা")
	testing.expect_value(t, text[run_store[1].start:run_store[1].end], " abc ")
	testing.expect_value(t, text[run_store[2].start:run_store[2].end], "אבג")
	testing.expect_value(t, run_store[0].cluster_count, 2)
	testing.expect_value(t, run_store[1].bidi_level, u8(0))
	testing.expect_value(t, run_store[2].bidi_level, u8(1))
}
