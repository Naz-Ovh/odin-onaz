package ui

import "core:testing"

// A font with ascent 12, line height 18 and capitals 9 tall.
@(private = "file")
place_metrics :: proc(ctx: rawptr, style: Text_Style) -> (ascent, descent, line_h: i32) {
	return 12, 4, 18
}

@(private = "file")
place_cap :: proc(ctx: rawptr, style: Text_Style) -> i32 {
	return 9
}

@(test)
test_text_baseline_centres_capitals :: proc(t: ^testing.T) {
	text := Text_Iface{metrics = place_metrics}
	// Without a capital height the line box is centred.
	testing.expect_value(t, text_baseline(text, 10, 24, {}), 25)
	text.cap_height = place_cap
	// 24 high: 8 above and 7 below; tabs keep the spare pixel below.
	testing.expect_value(t, text_baseline(text, 10, 24, {}), 27)
	testing.expect_value(t, text_baseline(text, 10, 24, {}, true), 26)
	// An even remainder is split in half either way.
	testing.expect_value(t, text_baseline(text, 0, 29, {}), 19)
	testing.expect_value(t, text_baseline(text, 0, 29, {}, true), 19)
}

@(test)
test_text_is_rtl_follows_the_first_letter :: proc(t: ^testing.T) {
	testing.expect(t, text_is_rtl("حفظ الملف"))
	testing.expect(t, text_is_rtl("12. שלום John"))
	testing.expect(t, !text_is_rtl("Open حفظ"))
	testing.expect(t, !text_is_rtl("বাংলা"))
	testing.expect(t, !text_is_rtl("42 %"))
	testing.expect(t, !text_is_rtl(""))
}
