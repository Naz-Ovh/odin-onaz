package text

import "core:testing"

// test_styled_line_heights verifies the portable styled core:
// per-line height/ascent are the maxima over the line's
// clusters, baselines accumulate, runs split at style changes,
// and each run carries its resolved style.
@(test)
test_styled_line_heights :: proc(t: ^testing.T) {
	text := "ab\ncd\nef"
	cs: [8]Cluster
	ad: [8]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	styles := [8]Text_Style {
		{size_px = 20, weight = 700},
		{size_px = 20, weight = 700},
		{size_px = 20, weight = 700},
		{size_px = 10},
		{size_px = 10},
		{size_px = 10},
		{size_px = 32, italic = true},
		{size_px = 32, italic = true},
	}
	cms := [8]Paragraph_Metrics {
		{ascent = 20, descent = 5, line_height = 25},
		{ascent = 20, descent = 5, line_height = 25},
		{ascent = 20, descent = 5, line_height = 25},
		{ascent = 8, descent = 2, line_height = 10},
		{ascent = 8, descent = 2, line_height = 10},
		{ascent = 8, descent = 2, line_height = 10},
		{ascent = 32, descent = 8, line_height = 40},
		{ascent = 32, descent = 8, line_height = 40},
	}
	lines: [4]Line
	runs: [4]Positioned_Run
	lc, rc, err := layout_into_styled(text, clusters, advances, fake_metrics(), styles[:], cms[:], {}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 3)
	testing.expect_value(t, rc, 3)
	if err != nil || lc != 3 {
		return
	}
	testing.expect_value(t, lines[0].height, i32(25))
	testing.expect_value(t, lines[0].ascent, i32(20))
	testing.expect_value(t, lines[0].baseline_y, i32(20))
	testing.expect_value(t, lines[1].height, i32(10))
	testing.expect_value(t, lines[1].baseline_y, i32(33))
	testing.expect_value(t, lines[2].height, i32(40))
	testing.expect_value(t, lines[2].baseline_y, i32(67))
	if rc == 3 {
		testing.expect_value(t, runs[0].style.size_px, i32(20))
		testing.expect_value(t, runs[0].style.weight, i16(700))
		testing.expect_value(t, runs[1].style.size_px, i32(10))
		testing.expect_value(t, runs[2].style.size_px, i32(32))
		testing.expect(t, runs[2].style.italic)
	}

	// Same font/script/level but different styles: runs split.
	cs2: [2]Cluster
	ad2: [2]i32
	cl2, av2 := fake_data("ab", cs2[:], ad2[:], 10)
	st2 := [2]Text_Style{{size_px = 10}, {size_px = 20}}
	cm2 := [2]Paragraph_Metrics{fake_metrics(), fake_metrics()}
	lc, rc, err = layout_into_styled("ab", cl2, av2, fake_metrics(), st2[:], cm2[:], {}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.None)
	testing.expect_value(t, lc, 1)
	testing.expect_value(t, rc, 2)
}

// test_styled_validation covers span-list validation, style
// resolution in gaps, and length/value errors of the styled core.
@(test)
test_styled_validation :: proc(t: ^testing.T) {
	text := "abcd"
	good := [2]Styled_Span{{0, 2, {size_px = 12}}, {3, 4, {weight = 700}}}
	testing.expect_value(t, validate_spans(text, good[:]), Text_Error.None)
	overlap := [2]Styled_Span{{0, 3, {}}, {2, 4, {}}}
	testing.expect_value(t, validate_spans(text, overlap[:]), Text_Error.Bad_Span)
	out_of_bounds := [1]Styled_Span{{0, 5, {}}}
	testing.expect_value(t, validate_spans(text, out_of_bounds[:]), Text_Error.Bad_Span)
	empty_span := [1]Styled_Span{{2, 2, {}}}
	testing.expect_value(t, validate_spans(text, empty_span[:]), Text_Error.Bad_Span)
	bad_weight := [1]Styled_Span{{0, 1, {weight = 99}}}
	testing.expect_value(t, validate_spans(text, bad_weight[:]), Text_Error.Bad_Style)
	bad_weight2 := [1]Styled_Span{{0, 1, {weight = 950}}}
	testing.expect_value(t, validate_spans(text, bad_weight2[:]), Text_Error.Bad_Style)
	bad_size := [1]Styled_Span{{0, 1, {size_px = -1}}}
	testing.expect_value(t, validate_spans(text, bad_size[:]), Text_Error.Bad_Style)
	bad_family := [1]Styled_Span{{0, 1, {family = "a:b"}}}
	testing.expect_value(t, validate_spans(text, bad_family[:]), Text_Error.Bad_Style)

	// Gaps resolve to the default (zero) style; spans win inside.
	spans := [1]Styled_Span{{1, 3, {size_px = 22}}}
	testing.expect_value(t, style_at_offset(spans[:], 0).size_px, i32(0))
	testing.expect_value(t, style_at_offset(spans[:], 2).size_px, i32(22))
	testing.expect_value(t, style_at_offset(spans[:], 3).size_px, i32(0))

	// Styled-core length and value validation.
	cs: [4]Cluster
	ad: [4]i32
	clusters, advances := fake_data(text, cs[:], ad[:], 10)
	styles := [4]Text_Style{}
	cms := [4]Paragraph_Metrics{fake_metrics(), fake_metrics(), fake_metrics(), fake_metrics()}
	lines: [2]Line
	runs: [2]Positioned_Run
	_, _, err := layout_into_styled(text, clusters, advances, fake_metrics(), styles[:2], cms[:], {}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.Bad_Advance)
	_, _, err = layout_into_styled(text, clusters, advances, fake_metrics(), styles[:], cms[:2], {}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.Bad_Options)
	styles[1] = {weight = 50}
	_, _, err = layout_into_styled(text, clusters, advances, fake_metrics(), styles[:], cms[:], {}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.Bad_Style)
	styles[1] = {}
	cms[0].ascent = -1
	_, _, err = layout_into_styled(text, clusters, advances, fake_metrics(), styles[:], cms[:], {}, lines[:], runs[:])
	testing.expect_value(t, err, Text_Error.Bad_Options)
}

// test_styled_wrapper_validates_first: bad spans are rejected
// portably before any backend runs (works on every platform,
// including the unsupported stub).
@(test)
test_styled_wrapper_validates_first :: proc(t: ^testing.T) {
	e: Engine
	spans := [1]Styled_Span{{0, 2, {weight = 60}}}
	_, err := layout_paragraph_styled(&e, "hi", spans[:], {})
	testing.expect(t, err == Error(Text_Error.Bad_Style))
}
