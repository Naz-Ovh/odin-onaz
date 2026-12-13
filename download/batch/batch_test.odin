package batch

import "core:testing"

// Ported from crates/fdm-batch/src/pattern_tests.rs and links_tests.rs,
// plus Odin-side cases for range_count overflow and URL validation.

numbers :: proc(address: string, from, to: i64, width: int) -> Batch {
	return Batch{address = address, range = Numbers{from = from, to = to, width = width}}
}

letters :: proc(address: string, from, to: rune) -> Batch {
	return Batch{address = address, range = Letters{from = from, to = to}}
}

expect_normalized :: proc(t: ^testing.T, input, want: string) {
	got, err := normalize(input)
	if !testing.expect(t, err == .None, "normalize failed") {
		return
	}
	defer free_string(got)
	testing.expect_value(t, got, want)
}

expect_name_pattern :: proc(t: ^testing.T, input, want: string) {
	got, err := name_pattern(input)
	if !testing.expect(t, err == .None, "name_pattern failed") {
		return
	}
	defer free_string(got)
	testing.expect_value(t, got, want)
}

@(test)
test_idm_example_with_padding :: proc(t: ^testing.T) {
	batch := numbers("http://www.site.com/pictures/img*.jpg", 1, 100, 3)
	list, err := items(batch)
	if !testing.expect(t, err == .None, "items failed") {
		return
	}
	defer destroy_items(list)
	testing.expect_value(t, len(list), 100)
	testing.expect_value(t, list[0].url, "http://www.site.com/pictures/img001.jpg")
	testing.expect_value(t, list[0].token, "001")
	testing.expect_value(t, list[99].url, "http://www.site.com/pictures/img100.jpg")
}

@(test)
test_counts_down_and_replaces_every_asterisk :: proc(t: ^testing.T) {
	batch := numbers("http://h/*/f*.png", 3, 1, 1)
	list, err := items(batch)
	if !testing.expect(t, err == .None, "items failed") {
		return
	}
	defer destroy_items(list)
	testing.expect_value(t, len(list), 3)
	testing.expect_value(t, list[0].url, "http://h/3/f3.png")
	testing.expect_value(t, list[1].url, "http://h/2/f2.png")
	testing.expect_value(t, list[2].url, "http://h/1/f1.png")
}

@(test)
test_letters :: proc(t: ^testing.T) {
	batch := letters("http://h/part*.rar", 'a', 'd')
	list, err := items(batch)
	if !testing.expect(t, err == .None, "items failed") {
		return
	}
	defer destroy_items(list)
	testing.expect_value(t, len(list), 4)
	testing.expect_value(t, list[0].token, "a")
	testing.expect_value(t, list[3].token, "d")
}

@(test)
test_http_is_added_like_idm :: proc(t: ^testing.T) {
	expect_normalized(t, "www.site.com/a*.jpg", "http://www.site.com/a*.jpg")
	expect_normalized(t, "ftp://h/a*", "ftp://h/a*")
	expect_normalized(t, "a*.jpg", "a*.jpg")
}

@(test)
test_idm_checks_in_order :: proc(t: ^testing.T) {
	testing.expect_value(t, check(numbers("not a url *", 1, 2, 1)), Batch_Error.Invalid_Url)
	testing.expect_value(t, check(numbers("http://h/a.jpg", 1, 2, 1)), Batch_Error.No_Asterisk)
	testing.expect_value(t, check(numbers("http://h/a*.jpg", 0, 1002, 1)), Batch_Error.Too_Many)
	// IDM's own limit lets |to - from| = 1001 through (1002 files).
	list, err := items(numbers("http://h/a*.jpg", 0, 1001, 1))
	if !testing.expect(t, err == .None, "items at the limit failed") {
		return
	}
	defer destroy_items(list)
	testing.expect_value(t, len(list), 1002)
	// A letter range is never too long for IDM.
	testing.expect_value(t, check(letters("http://h/*", '!', '~')), Batch_Error.None)
}

@(test)
test_preview_lines :: proc(t: ^testing.T) {
	p, err := preview(numbers("http://h/i*.jpg", 7, 9, 2))
	if !testing.expect(t, err == .None, "preview failed") {
		return
	}
	defer destroy_preview(p)
	testing.expect_value(t, p.first, "http://h/i07.jpg")
	testing.expect_value(t, p.second, "http://h/i08.jpg")
	testing.expect_value(t, p.last, "http://h/i09.jpg")
	one, err2 := preview(numbers("http://h/i*.jpg", 5, 5, 1))
	if !testing.expect(t, err2 == .None, "single preview failed") {
		return
	}
	defer destroy_preview(one)
	testing.expect_value(t, one.first, "http://h/i5.jpg")
	testing.expect_value(t, one.second, "http://h/i5.jpg")
	testing.expect_value(t, one.last, "http://h/i5.jpg")
	none_p, nerr := preview(numbers("http://h/i.jpg", 1, 3, 1))
	testing.expect_value(t, nerr, Batch_Error.No_Asterisk)
	destroy_preview(none_p)
}

@(test)
test_file_name_patterns :: proc(t: ^testing.T) {
	expect_name_pattern(t, "img*.jpg", "img*.jpg")
	expect_name_pattern(t, "file.jpg", "file*.jpg")
	expect_name_pattern(t, "a.tar.gz", "a*.tar.gz")
	expect_name_pattern(t, "index", "index*")
}

@(test)
test_preview_of_a_huge_range_takes_only_its_ends :: proc(t: ^testing.T) {
	// Used to build every value (2^63 strings) before showing three.
	batch := numbers("http://h/f*.jpg", min(i64), max(i64), 1)
	p, err := preview(batch)
	if !testing.expect(t, err == .None, "huge preview failed") {
		return
	}
	defer destroy_preview(p)
	testing.expect_value(t, p.first, "http://h/f-9223372036854775808.jpg")
	testing.expect_value(t, p.second, "http://h/f-9223372036854775807.jpg")
	testing.expect_value(t, p.last, "http://h/f9223372036854775807.jpg")
	list, ierr := items(batch)
	testing.expect_value(t, ierr, Batch_Error.Too_Many)
	destroy_items(list)
	down, derr := preview(numbers("http://h/f*.jpg", 2, 1, 1))
	if !testing.expect(t, derr == .None, "down preview failed") {
		return
	}
	defer destroy_preview(down)
	testing.expect_value(t, down.first, "http://h/f2.jpg")
	testing.expect_value(t, down.second, "http://h/f1.jpg")
	testing.expect_value(t, down.last, "http://h/f1.jpg")
}

@(test)
test_range_count_checked :: proc(t: ^testing.T) {
	count, ok := range_count(Numbers{from = 0, to = 1001, width = 1})
	testing.expect(t, ok && count == 1002, "count at the IDM limit")
	count2, ok2 := range_count(Letters{from = 'z', to = 'a'})
	testing.expect(t, ok2 && count2 == 26, "letter count downwards")
	_, ok3 := range_count(Numbers{from = min(i64), to = max(i64), width = 1})
	testing.expect(t, !ok3, "full i64 range overflows the count")
	testing.expect_value(t, range_span(Numbers{from = min(i64), to = max(i64), width = 1}), max(u64))
}

@(test)
test_negative_numbers_and_width_zero :: proc(t: ^testing.T) {
	list, err := items(numbers("http://h/n*.jpg", -2, 0, 3))
	if !testing.expect(t, err == .None, "negative items failed") {
		return
	}
	defer destroy_items(list)
	testing.expect_value(t, list[0].token, "-02")
	testing.expect_value(t, list[2].token, "000")
	list2, err2 := items(numbers("http://h/n*.jpg", 7, 8, 0))
	if !testing.expect(t, err2 == .None, "width zero items failed") {
		return
	}
	defer destroy_items(list2)
	testing.expect_value(t, list2[0].token, "7")
}

@(test)
test_letters_count_down :: proc(t: ^testing.T) {
	list, err := items(letters("http://h/p*", 'c', 'a'))
	if !testing.expect(t, err == .None, "letter items failed") {
		return
	}
	defer destroy_items(list)
	testing.expect_value(t, len(list), 3)
	testing.expect_value(t, list[0].token, "c")
	testing.expect_value(t, list[2].token, "a")
}

@(test)
test_url_validation_edges :: proc(t: ^testing.T) {
	testing.expect_value(t, check(numbers("HTTP://H/a*", 1, 2, 1)), Batch_Error.None)
	testing.expect_value(t, check(numbers("http://h:8080/a*", 1, 2, 1)), Batch_Error.None)
	testing.expect_value(t, check(numbers("http://h:99999/a*", 1, 2, 1)), Batch_Error.Invalid_Url)
	testing.expect_value(t, check(numbers("http:///a*", 1, 2, 1)), Batch_Error.Invalid_Url)
	testing.expect_value(t, check(numbers("gopher://h/a*", 1, 2, 1)), Batch_Error.Invalid_Url)
	testing.expect_value(t, check(numbers("http://[::1]/a*", 1, 2, 1)), Batch_Error.None)
}

@(test)
test_items_error_allocates_nothing :: proc(t: ^testing.T) {
	list, err := items(numbers("http://h/a*.jpg", 0, 1002, 1))
	testing.expect_value(t, err, Batch_Error.Too_Many)
	testing.expect_value(t, len(list), 0)
}

link :: proc(url: string) -> Link {
	return Link{url = url}
}

@(test)
test_repeats_ignore_the_fragment :: proc(t: ^testing.T) {
	list := []Link{link("http://h/a.zip"), link("http://h/b.zip"), link("http://h/a.zip#x")}
	got, repeats, err := rows(list, .Links)
	if !testing.expect(t, err == .None, "rows failed") {
		return
	}
	defer destroy_rows(got)
	testing.expect(t, repeats, "repeats exist")
	testing.expect(t, got[0].has_repeats, "first row has repeats")
	testing.expect(t, got[2].has_repeat_of && got[2].repeat_of == 0, "third repeats the first")
	testing.expect(t, !shown_at_start(got[2]), "repeat hidden at start")
	testing.expect(t, shown_at_start(got[1]), "plain row shown at start")
}

@(test)
test_repeats_compare_exactly :: proc(t: ^testing.T) {
	list := []Link{link("http://h/A.zip"), link("http://h/a.zip")}
	got, repeats, err := rows(list, .Clipboard)
	if !testing.expect(t, err == .None, "rows failed") {
		return
	}
	defer destroy_rows(got)
	testing.expect(t, !repeats, "no repeats")
	testing.expect(t, !got[1].has_repeat_of, "second row is no repeat")
}

@(test)
test_a_batch_keeps_every_row :: proc(t: ^testing.T) {
	list := []Link{link("http://h/a"), link("http://h/a")}
	got, repeats, err := rows(list, .Batch)
	if !testing.expect(t, err == .None, "rows failed") {
		return
	}
	defer destroy_rows(got)
	testing.expect(t, !repeats, "batch folds nothing")
	all_shown := true
	for row in got {
		if !shown_at_start(row) {
			all_shown = false
		}
	}
	testing.expect(t, all_shown, "every batch row shown")
	testing.expect(t, mode_starts_checked(.Batch) && !mode_starts_checked(.Links), "batch starts checked")
}

@(test)
test_idm_extension_prefixes :: proc(t: ^testing.T) {
	list := []Link{
		{url = "http://h/logo.png", text = "<<<=IDMTRANSMITIMGPREFIX=>>>logo", has_text = true},
		{url = "http://h/v", text = "<<<=IDMTRANSMITFLVPREFIX=>>>My clip.flv", has_text = true},
		{url = "http://h/p.jpg", image = true},
	}
	got, _, err := rows(list, .Links)
	if !testing.expect(t, err == .None, "rows failed") {
		return
	}
	defer destroy_rows(got)
	testing.expect(t, got[0].image && got[0].has_text && got[0].text == "logo", "image alt stripped")
	testing.expect(t, !shown_at_start(got[0]), "image hidden at start")
	testing.expect(t, got[1].flv && got[1].has_text && got[1].text == "My clip", "flv title stripped")
	testing.expect(t, got[2].image, "plain image flag kept")
}

@(test)
test_letters_span_capped :: proc(t: ^testing.T) {
	// A letters range is capped like a numbers range: without the cap
	// it could expand to over a million URLs in items.
	batch := letters("http://h/*", 'a', 0x2fff)
	testing.expect(t, check(batch) == .Too_Many, "huge letters range not refused")
	list, err := items(batch)
	testing.expect(t, err == .Too_Many, "huge letters items not refused")
	testing.expect_value(t, len(list), 0)
}

@(test)
test_huge_token_width_refused :: proc(t: ^testing.T) {
	got, ok := format_number(5, max(int), context.allocator)
	testing.expect(t, !ok, "huge width accepted")
	testing.expect_value(t, got, "")
	list, err := items(numbers("http://h/*", 1, 2, max(int)))
	testing.expect(t, err == .Out_Of_Memory, "huge width items not refused")
	testing.expect_value(t, len(list), 0)
}

@(test)
test_preview_skips_invalid_scalars :: proc(t: ^testing.T) {
	// Surrogate code points are skipped: the range d800..e001 previews
	// e000 first and e001 last, in both directions.
	up := letters("http://h/*", 0xd800, 0xe001)
	p, perr := preview(up)
	testing.expect(t, perr == .None, "surrogate-up preview failed")
	if perr == .None {
		defer destroy_preview(p)
		testing.expect_value(t, len(p.first), len("http://h/") + 3)
		if len(p.first) == len("http://h/") + 3 {
			testing.expect_value(t, p.first[9], u8(0xee))
		}
		testing.expect_value(t, p.second, p.last)
	}
	down := letters("http://h/*", 0xe001, 0xd800)
	p2, perr2 := preview(down)
	testing.expect(t, perr2 == .None, "surrogate-down preview failed")
	if perr2 == .None {
		defer destroy_preview(p2)
		testing.expect_value(t, p2.second, p2.last)
	}
}

@(test)
test_preview_all_invalid_range :: proc(t: ^testing.T) {
	// A range entirely past U+10FFFF has no valid token; preview must
	// report that instead of stepping through billions of values.
	batch := letters("http://h/*", 0x110000, 0x7fffffff)
	p, perr := preview(batch)
	testing.expect(t, perr == .Invalid_Range, "all-invalid preview not refused")
	testing.expect_value(t, p.first, "")
	batch_down := letters("http://h/*", 0x7fffffff, 0x110000)
	p2, perr2 := preview(batch_down)
	testing.expect(t, perr2 == .Invalid_Range, "all-invalid down preview not refused")
	testing.expect_value(t, p2.first, "")
}
