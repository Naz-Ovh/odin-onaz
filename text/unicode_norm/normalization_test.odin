// Tests for onaz:text/unicode_norm: low-level tables, streaming normaliser,
// embedded NormalizationTest subset, optional full NormalizationTest.txt,
// and deterministic idempotence checks.
package unicode_norm

import "core:log"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

UNICODE_NORM_TEST_FILE :: #config(UNICODE_NORM_TEST_FILE, "")

@(private)
EMBEDDED_TEST_DATA := #load("normalization_test_subset.txt", string)

@(private)
Test_Row :: struct {
	columns: [5]string,
}

@(private, require_results)
parse_codepoints :: proc(text: string, allocator := context.temp_allocator) -> (string, bool) {
	b: strings.Builder
	if _, berr := strings.builder_init(&b, allocator); berr != nil {
		return "", false
	}
	rest := text
	for token in strings.fields_iterator(&rest) {
		value, ok := strconv.parse_u64_of_base(token, 16)
		if !ok || value > 0x10FFFF {
			strings.builder_destroy(&b)
			return "", false
		}
		if _, aerr := strings.write_rune(&b, rune(value)); aerr != nil {
			strings.builder_destroy(&b)
			return "", false
		}
	}
	return strings.to_string(b), true
}

@(private, require_results)
parse_test_row :: proc(line: string, allocator := context.temp_allocator) -> (row: Test_Row, ok: bool) {
	head, _, _ := strings.partition(line, "#")
	text := strings.trim_space(head)
	if len(text) == 0 {
		return row, false
	}
	part_count := 0
	rest := text
	for field in strings.split_iterator(&rest, ";") {
		if part_count >= len(row.columns) {
			break
		}
		column, column_ok := parse_codepoints(strings.trim_space(field), allocator)
		if !column_ok {
			return row, false
		}
		row.columns[part_count] = column
		part_count += 1
	}
	return row, part_count == len(row.columns)
}

@(private, require_results)
normalize_by_form :: proc(form: Form, s: string, allocator := context.allocator) -> (string, Error) {
	switch form {
	case .NFD:
		return nfd(s, allocator)
	case .NFC:
		return nfc(s, allocator)
	case .NFKD:
		return nfkd(s, allocator)
	case .NFKC:
		return nfkc(s, allocator)
	}
	return "", .Invalid_State
}

@(private, require_results)
expect_form :: proc(
	t: ^testing.T,
	row_index: int,
	form: Form,
	input: string,
	want: string,
	allocator := context.temp_allocator,
) -> bool {
	got, err := normalize_by_form(form, input, allocator)
	if err != .None {
		testing.expectf(t, false, "row %d: %v returned %v", row_index, form, err)
		return false
	}
	if got != want {
		testing.expectf(t, false, "row %d: %v mismatch: got %q want %q", row_index, form, got, want)
		return false
	}
	return true
}

@(private)
check_test_row :: proc(t: ^testing.T, row_index: int, row: Test_Row, allocator := context.temp_allocator) {
	c1 := row.columns[0]
	c2 := row.columns[1]
	c3 := row.columns[2]
	c4 := row.columns[3]
	c5 := row.columns[4]

	// NFC: c2 == NFC(c1) == NFC(c2) == NFC(c3); c4 == NFC(c4) == NFC(c5)
	_ = expect_form(t, row_index, .NFC, c1, c2, allocator)
	_ = expect_form(t, row_index, .NFC, c2, c2, allocator)
	_ = expect_form(t, row_index, .NFC, c3, c2, allocator)
	_ = expect_form(t, row_index, .NFC, c4, c4, allocator)
	_ = expect_form(t, row_index, .NFC, c5, c4, allocator)
	// NFD: c3 == NFD(c1) == NFD(c2) == NFD(c3); c5 == NFD(c4) == NFD(c5)
	_ = expect_form(t, row_index, .NFD, c1, c3, allocator)
	_ = expect_form(t, row_index, .NFD, c2, c3, allocator)
	_ = expect_form(t, row_index, .NFD, c3, c3, allocator)
	_ = expect_form(t, row_index, .NFD, c4, c5, allocator)
	_ = expect_form(t, row_index, .NFD, c5, c5, allocator)
	// NFKC: c4 == NFKC(c1..c5)
	_ = expect_form(t, row_index, .NFKC, c1, c4, allocator)
	_ = expect_form(t, row_index, .NFKC, c2, c4, allocator)
	_ = expect_form(t, row_index, .NFKC, c3, c4, allocator)
	_ = expect_form(t, row_index, .NFKC, c4, c4, allocator)
	_ = expect_form(t, row_index, .NFKC, c5, c4, allocator)
	// NFKD: c5 == NFKD(c1..c5)
	_ = expect_form(t, row_index, .NFKD, c1, c5, allocator)
	_ = expect_form(t, row_index, .NFKD, c2, c5, allocator)
	_ = expect_form(t, row_index, .NFKD, c3, c5, allocator)
	_ = expect_form(t, row_index, .NFKD, c4, c5, allocator)
	_ = expect_form(t, row_index, .NFKD, c5, c5, allocator)
}

@(private)
run_test_data :: proc(t: ^testing.T, data: string) -> int {
	rows := 0
	remaining := data
	line_no := 0
	for raw_line in strings.split_lines_iterator(&remaining) {
		line_no += 1
		line := strings.trim_space(raw_line)
		if len(line) == 0 || line[0] == '#' || line[0] == '@' {
			continue
		}
		row, ok := parse_test_row(raw_line, context.temp_allocator)
		if !ok {
			testing.expectf(t, false, "NormalizationTest line %d could not be parsed: %q", line_no, raw_line)
			free_all(context.temp_allocator)
			continue
		}
		check_test_row(t, rows + 1, row, context.temp_allocator)
		free_all(context.temp_allocator)
		rows += 1
	}
	return rows
}

@(test)
test_normalization_embedded_subset :: proc(t: ^testing.T) {
	rows := run_test_data(t, EMBEDDED_TEST_DATA)
	testing.expectf(t, rows == 200, "expected 200 embedded NormalizationTest rows, got %d", rows)
}

@(test)
test_normalization_full_file :: proc(t: ^testing.T) {
	if len(UNICODE_NORM_TEST_FILE) == 0 {
		log.warn("NormalizationTest.txt skipped: pass -define:UNICODE_NORM_TEST_FILE=<path> to run the full official suite")
		return
	}
	data, err := os.read_entire_file(UNICODE_NORM_TEST_FILE, context.allocator)
	if err != nil {
		testing.expectf(t, false, "cannot read UNICODE_NORM_TEST_FILE %q: %v", UNICODE_NORM_TEST_FILE, err)
		return
	}
	defer delete(data)
	rows := run_test_data(t, string(data))
	testing.expectf(t, rows > 20000, "expected the full NormalizationTest suite, got %d rows", rows)
	log.infof("NormalizationTest.txt: %d rows passed", rows)
}

@(test)
test_high_level_forms :: proc(t: ^testing.T) {
	cases := [?]struct {
		form:  Form,
		input: string,
		want:  string,
	}{
		{.NFD, "\u00E9", "e\u0301"},
		{.NFC, "e\u0301", "\u00E9"},
		{.NFKD, "\uFB01", "fi"},
		{.NFKC, "\u00B2", "2"},
		{.NFD, "\uD55C", "\u1112\u1161\u11AB"},
		{.NFC, "\u1112\u1161\u11AB", "\uD55C"},
		{.NFKD, "\u212B", "A\u030A"},
		{.NFKC, "\u212B", "\u00C5"},
		{.NFKD, "\u3000", " "},
		{.NFC, "\u1100\u1161", "\uAC00"},
	}
	allocator := context.temp_allocator
	defer free_all(allocator)
	for c in cases {
		got, err := normalize_by_form(c.form, c.input, allocator)
		testing.expectf(t, err == .None, "%v(%q) error: %v", c.form, c.input, err)
		testing.expectf(t, got == c.want, "%v(%q) = %q, want %q", c.form, c.input, got, c.want)
	}

	empty, err := nfkd("", allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, empty, "")
	invalid, invalid_err := nfkd("\xFF", allocator)
	testing.expect_value(t, invalid_err, Error.Invalid_UTF8)
	testing.expect_value(t, invalid, "")
}

@(test)
test_low_level_helpers :: proc(t: ^testing.T) {
	testing.expect_value(t, combining_class('a'), u8(0))
	testing.expect_value(t, combining_class('\u0301'), u8(230))
	testing.expect_value(t, combining_class('\u0323'), u8(220))
	testing.expect_value(t, combining_class(rune(-1)), u8(0))
	testing.expect_value(t, combining_class(rune(0x110000)), u8(0))

	buf: [MAX_DECOMPOSITION_RUNES]rune
	n := decompose_rune('\u00E9', false, buf[:])
	testing.expect_value(t, n, 2)
	testing.expect_value(t, buf[0], 'e')
	testing.expect_value(t, buf[1], '\u0301')

	n = decompose_rune('\uFB01', false, buf[:])
	testing.expect_value(t, n, 1)
	testing.expect_value(t, buf[0], '\uFB01')
	n = decompose_rune('\uFB01', true, buf[:])
	testing.expect_value(t, n, 2)
	testing.expect_value(t, buf[0], 'f')
	testing.expect_value(t, buf[1], 'i')

	n = decompose_rune('\uD55C', false, buf[:])
	testing.expect_value(t, n, 3)
	testing.expect_value(t, buf[0], '\u1112')
	testing.expect_value(t, buf[1], '\u1161')
	testing.expect_value(t, buf[2], '\u11AB')

	small: [1]rune
	testing.expect_value(t, decompose_rune('\u00E9', false, small[:]), 1)
	testing.expect_value(t, decompose_rune('\u00E9', false, nil), 0)

	composite, ok := compose_pair('A', '\u0300')
	testing.expect(t, ok)
	testing.expect_value(t, composite, '\u00C0')
	_, excluded_ok := compose_pair('\u09A1', '\u09BC')
	testing.expect(t, !excluded_ok)
	lv, lv_ok := compose_pair('\u1100', '\u1161')
	testing.expect(t, lv_ok)
	testing.expect_value(t, lv, '\uAC00')
	lvt, lvt_ok := compose_pair('\uAC00', '\u11A8')
	testing.expect(t, lvt_ok)
	testing.expect_value(t, lvt, '\uAC01')
	_, no_pair := compose_pair('A', 'B')
	testing.expect(t, !no_pair)
}

@(test)
test_is_nfkd_quick_check :: proc(t: ^testing.T) {
	testing.expect(t, is_nfkd(""))
	testing.expect(t, is_nfkd("plain ASCII"))
	testing.expect(t, is_nfkd("e\u0301"))
	testing.expect(t, !is_nfkd("\u00E9"))
	testing.expect(t, !is_nfkd("\uFB01"))
	testing.expect(t, !is_nfkd("a\u0301\u0323"))
	testing.expect(t, !is_nfkd("\uD55C"))
	testing.expect(t, is_nfkd("\u1112\u1161\u11AB"))
	testing.expect(t, !is_nfkd("\xFF"))
	testing.expect(t, is_valid_utf8("caf\u00E9"))
	testing.expect(t, !is_valid_utf8("\xFF"))
}

@(test)
test_streaming_normalizer :: proc(t: ^testing.T) {
	inputs := [?]string{
		"caf\u00E9",
		"a\u0301\u0323 b",
		"\uD55C\uAE00 \u1100\u1161\u11A8",
		"\uFB01\u00B2\u212B",
	}
	forms := [?]Form{.NFD, .NFC, .NFKD, .NFKC}
	allocator := context.temp_allocator
	defer free_all(allocator)
	for input in inputs {
		for form in forms {
			want, werr := normalize_by_form(form, input, allocator)
			testing.expect_value(t, werr, Error.None)
			out: strings.Builder
			_, berr := strings.builder_init(&out, allocator)
			testing.expect(t, berr == nil)
			n: Normalizer
			testing.expect_value(t, normalizer_init(&n, &out, form, allocator), Error.None)
			// Write one or two runes per chunk to exercise cluster boundaries.
			pos := 0
			chunk_no := 0
			for pos < len(input) {
				_, width := utf8.decode_rune_in_string(input[pos:])
				end := min(pos + width, len(input))
				if chunk_no % 2 == 1 && end < len(input) {
					_, width2 := utf8.decode_rune_in_string(input[end:])
					end = min(end + width2, len(input))
				}
				testing.expect_value(t, normalizer_write_string(&n, input[pos:end]), Error.None)
				pos = end
				chunk_no += 1
			}
			testing.expect_value(t, normalizer_finish(&n), Error.None)
			testing.expect_value(t, strings.to_string(out), want)
			normalizer_destroy(&n)
		}
	}

	out: strings.Builder
	_, berr := strings.builder_init(&out, allocator)
	testing.expect(t, berr == nil)
	n: Normalizer
	testing.expect_value(t, normalizer_write_string(&n, "x"), Error.Invalid_State)
	testing.expect_value(t, normalizer_init(&n, &out, .NFKD, allocator), Error.None)
	testing.expect_value(t, normalizer_write_string(&n, "\xFF"), Error.Invalid_UTF8)
	testing.expect_value(t, normalizer_write_rune(&n, rune(-1)), Error.Invalid_UTF8)
	normalizer_destroy(&n)
}

@(private, require_results)
next_random :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

@(private, require_results)
random_rune :: proc(state: ^u64) -> rune {
	pool := next_random(state) % 13
	v := next_random(state)
	switch pool {
	case 0:
		return rune('a' + v % 26)
	case 1:
		return rune(0x0300 + v % 0x70)
	case 2:
		return rune(0x00C0 + v % 64)
	case 3:
		return rune(0x1E00 + v % 0x200)
	case 4:
		return rune(0x1100 + v % 19)
	case 5:
		return rune(0x1161 + v % 21)
	case 6:
		return rune(0x11A8 + v % 27)
	case 7:
		return rune(0xAC00 + v % 11172)
	case 8:
		return rune(0xFB00 + v % 7)
	case 9:
		return rune(0x2160 + v % 32)
	case 10:
		return rune(0xFF21 + v % 26)
	case 11:
		return rune(0x3041 + v % 0x60)
	case:
		return rune(0x2000 + v % 0x70)
	}
}

@(test)
test_fuzz_nfkd_idempotence :: proc(t: ^testing.T) {
	state: u64 = 0x9E3779B97F4A7C15
	allocator := context.temp_allocator
	defer free_all(allocator)
	failures := 0
	for iteration in 0 ..< 1024 {
		length := int(next_random(&state) % 24) + 1
		b: strings.Builder
		_, berr := strings.builder_init(&b, allocator)
		testing.expect(t, berr == nil)
		for _ in 0 ..< length {
			_, aerr := strings.write_rune(&b, random_rune(&state))
			testing.expect(t, aerr == nil)
		}
		input := strings.to_string(b)
		once, err1 := nfkd(input, allocator)
		twice, err2 := nfkd(once, allocator)
		if err1 != .None || err2 != .None || once != twice {
			failures += 1
			if failures <= 5 {
				testing.expectf(t, false, "iteration %d: NFKD not idempotent (err %v/%v): %q -> %q -> %q", iteration, err1, err2, input, once, twice)
			}
		}
		// is_nfkd is a quick-check fast path and must agree with the result.
		want_nfkd := once == input
		got_nfkd := is_nfkd(input)
		if want_nfkd != got_nfkd && failures <= 5 {
			failures += 1
			testing.expectf(t, false, "iteration %d: is_nfkd(%q) = %v, want %v", iteration, input, got_nfkd, want_nfkd)
		}
		// Also check NFC/NFD/NFKC idempotence over the same generated strings.
		forms := [?]Form{.NFD, .NFC, .NFKC}
		for form in forms {
			first, ferr1 := normalize_by_form(form, input, allocator)
			second, ferr2 := normalize_by_form(form, first, allocator)
			if ferr1 != .None || ferr2 != .None || first != second {
				failures += 1
				if failures <= 5 {
					testing.expectf(t, false, "iteration %d: %v not idempotent: %q", iteration, form, input)
				}
			}
		}
		free_all(allocator)
	}
	testing.expectf(t, failures == 0, "fuzz idempotence failed %d times", failures)
}
