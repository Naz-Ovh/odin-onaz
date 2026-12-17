// Build-time generator for onaz:text/unicode_norm tables.
//
// Reads UnicodeData.txt, CompositionExclusions.txt and
// DerivedNormalizationProps.txt from a UCD directory and writes
// text/unicode_norm/tables_generated.odin. Pass --download to fetch the
// pinned Unicode release first (uses the system curl executable).
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

UCD_VERSION :: "17.0.0"
UCD_BASE_URL :: "https://www.unicode.org/Public/17.0.0/ucd/"

CODE_POINT_LIMIT :: 0x110000
PAGE_SIZE :: 256
PAGE_COUNT :: (CODE_POINT_LIMIT + PAGE_SIZE - 1) / PAGE_SIZE

UCD_FILES :: [?]string{
	"UnicodeData.txt",
	"CompositionExclusions.txt",
	"DerivedNormalizationProps.txt",
	"NormalizationTest.txt",
}

QC_NFD_NO :: u8(1 << 0)
QC_NFKD_NO :: u8(1 << 1)
QC_NFC_N :: u8(1 << 2)
QC_NFC_M :: u8(1 << 3)
QC_NFKC_N :: u8(1 << 4)
QC_NFKC_M :: u8(1 << 5)

Pair :: struct {
	first:     u32,
	second:    u32,
	composite: u32,
}

UCD_Data :: struct {
	ccc:       []u8, // canonical combining class, one byte per code point
	dec_flags: []u8, // 0 none, 1 canonical, 2 compatibility
	dec_off:   []u16,
	dec_len:   []u8,
	pool:      [dynamic]u32,
	qc:        []u8,
	excl:      []bool,
}

fail :: proc(format: string, args: ..any) -> ! {
	fmt.eprintf(format, ..args)
	fmt.eprintln()
	os.exit(1)
}

parse_hex :: proc(s: string) -> (u32, bool) {
	text := strings.trim_space(s)
	if len(text) == 0 {
		return 0, false
	}
	v, ok := strconv.parse_u64_of_base(text, 16)
	if !ok || v > CODE_POINT_LIMIT - 1 {
		return 0, false
	}
	return u32(v), true
}

parse_range :: proc(s: string) -> (lo, hi: u32, ok: bool) {
	text := strings.trim_space(s)
	head, sep, tail := strings.partition(text, "..")
	if len(sep) == 0 {
		cp, cp_ok := parse_hex(head)
		if !cp_ok {
			return 0, 0, false
		}
		return cp, cp, true
	}
	a, a_ok := parse_hex(head)
	b, b_ok := parse_hex(tail)
	if !a_ok || !b_ok || a > b {
		return 0, 0, false
	}
	return a, b, true
}

strip_comment :: proc(line: string) -> string {
	head, _, _ := strings.partition(line, "#")
	return strings.trim_space(head)
}

download_file :: proc(ucd_dir, name: string) -> bool {
	dest_part, _ := strings.concatenate({ucd_dir, "/", name}, context.allocator)
	defer delete(dest_part)
	url, _ := strings.concatenate({UCD_BASE_URL, name}, context.allocator)
	defer delete(url)
	state, stdout, stderr, err := os.process_exec(
		os.Process_Desc{command = []string{"curl", "-fsSL", "-o", dest_part, url}},
		context.allocator,
	)
	delete(stdout)
	delete(stderr)
	if err != nil {
		fmt.eprintfln("download %s failed: %v", url, err)
		return false
	}
	if !state.exited || !state.success || state.exit_code != 0 {
		fmt.eprintfln("download %s failed (exit %d)", url, state.exit_code)
		return false
	}
	return true
}

parse_unicode_data :: proc(data: string, d: ^UCD_Data) {
	text := data
	line_no := 0
	for raw_line in strings.split_lines_iterator(&text) {
		line_no += 1
		line := strings.trim_space(raw_line)
		if len(line) == 0 {
			continue
		}
		field_index := 0
		cp: u32
		ccc_value := 0
		decomp_text: string
		rest := line
		for field in strings.split_iterator(&rest, ";") {
			trimmed := strings.trim_space(field)
			switch field_index {
			case 0:
				value, ok := parse_hex(trimmed)
				if !ok {
					fail("UnicodeData.txt:%d: bad code point %q", line_no, trimmed)
				}
				cp = value
			case 3:
				if len(trimmed) > 0 {
					value, ok := strconv.parse_int(trimmed, 10)
					if !ok || value < 0 || value > 255 {
						fail("UnicodeData.txt:%d: bad combining class %q", line_no, trimmed)
					}
					ccc_value = value
				}
			case 5:
				decomp_text = trimmed
			case:
			}
			field_index += 1
		}
		d.ccc[cp] = u8(ccc_value)
		if len(decomp_text) == 0 {
			continue
		}
		compat := false
		mapping := decomp_text
		if mapping[0] == '<' {
			compat = true
			close_at := strings.index_byte(mapping, '>')
			if close_at < 0 {
				fail("UnicodeData.txt:%d: unterminated decomposition tag", line_no)
			}
			mapping = strings.trim_space(mapping[close_at + 1:])
		}
		offset := len(d.pool)
		count := 0
		mapping_text := mapping
		for token in strings.fields_iterator(&mapping_text) {
			value, ok := parse_hex(token)
			if !ok {
				fail("UnicodeData.txt:%d: bad decomposition code point %q", line_no, token)
			}
			append(&d.pool, value)
			count += 1
		}
		if count == 0 || count > 255 {
			fail("UnicodeData.txt:%d: bad decomposition length %d", line_no, count)
		}
		if offset > 0xFFFF {
			fail("UnicodeData.txt:%d: decomposition pool exceeds 16-bit offset", line_no)
		}
		d.dec_flags[cp] = compat ? 2 : 1
		d.dec_off[cp] = u16(offset)
		d.dec_len[cp] = u8(count)
	}
}

parse_composition_exclusions :: proc(data: string, d: ^UCD_Data) {
	text := data
	line_no := 0
	for raw_line in strings.split_lines_iterator(&text) {
		line_no += 1
		line := strip_comment(raw_line)
		if len(line) == 0 {
			continue
		}
		body := line
		token := line
		for field in strings.split_iterator(&body, ";") {
			token = strings.trim_space(field)
			break
		}
		lo, hi, ok := parse_range(token)
		if !ok {
			fail("CompositionExclusions.txt:%d: bad entry %q", line_no, line)
		}
		for cp in lo ..= hi {
			d.excl[cp] = true
		}
	}
}

parse_derived_normalization_props :: proc(data: string, d: ^UCD_Data) {
	text := data
	line_no := 0
	for raw_line in strings.split_lines_iterator(&text) {
		line_no += 1
		line := strip_comment(raw_line)
		if len(line) == 0 || line[0] == '@' {
			continue
		}
		parts: [4]string
		part_count := 0
		rest := line
		for field in strings.split_iterator(&rest, ";") {
			if part_count < len(parts) {
				parts[part_count] = strings.trim_space(field)
			}
			part_count += 1
		}
		if part_count < 2 {
			continue
		}
		lo, hi, ok := parse_range(parts[0])
		if !ok {
			fail("DerivedNormalizationProps.txt:%d: bad range %q", line_no, parts[0])
		}
		prop := parts[1]
		value := ""
		if part_count >= 3 {
			value = parts[2]
		}
		if prop == "Full_Composition_Exclusion" {
			for cp in lo ..= hi {
				d.excl[cp] = true
			}
			continue
		}
		bit: u8
		switch prop {
		case "NFD_QC":
			if value == "N" {
				bit = QC_NFD_NO
			}
		case "NFKD_QC":
			if value == "N" {
				bit = QC_NFKD_NO
			}
		case "NFC_QC":
			switch value {
			case "N":
				bit = QC_NFC_N
			case "M":
				bit = QC_NFC_M
			case:
			}
		case "NFKC_QC":
			switch value {
			case "N":
				bit = QC_NFKC_N
			case "M":
				bit = QC_NFKC_M
			case:
			}
		}
		if bit == 0 {
			continue
		}
		for cp in lo ..= hi {
			d.qc[cp] |= bit
		}
	}
}

full_decomposition_len :: proc(d: ^UCD_Data, cp: u32, compat: bool) -> int {
	// Hangul syllables are algorithmically decomposed to at most 3 runes.
	if cp >= 0xAC00 && cp <= 0xD7A3 {
		index := cp - 0xAC00
		return (index % 28 == 0) ? 2 : 3
	}
	flags := d.dec_flags[cp]
	if flags == 0 || (flags == 2 && !compat) {
		return 1
	}
	offset := int(d.dec_off[cp])
	length := int(d.dec_len[cp])
	total := 0
	for i in 0 ..< length {
		total += full_decomposition_len(d, d.pool[offset + i], compat)
	}
	return total
}

max_decomposition_len :: proc(d: ^UCD_Data) -> int {
	maximum := 1
	for cp in 0 ..< CODE_POINT_LIMIT {
		if d.dec_flags[cp] == 0 {
			continue
		}
		canonical := full_decomposition_len(d, u32(cp), false)
		if canonical > maximum {
			maximum = canonical
		}
		compatibility := full_decomposition_len(d, u32(cp), true)
		if compatibility > maximum {
			maximum = compatibility
		}
	}
	return maximum
}

build_composition_pairs :: proc(d: ^UCD_Data) -> [dynamic]Pair {
	pairs := make([dynamic]Pair, 0, 1024)
	for cp in 0 ..< CODE_POINT_LIMIT {
		if d.dec_flags[cp] != 1 || d.dec_len[cp] != 2 || d.excl[cp] {
			continue
		}
		offset := int(d.dec_off[cp])
		pair := Pair{
			first     = d.pool[offset],
			second    = d.pool[offset + 1],
			composite = u32(cp),
		}
		// Insertion sort keeps the pair table ordered by (first, second).
		insert_at := len(pairs)
		for i := len(pairs) - 1; i >= 0; i -= 1 {
			prev := pairs[i]
			if prev.first < pair.first || (prev.first == pair.first && prev.second < pair.second) {
				break
			}
			if prev.first == pair.first && prev.second == pair.second {
				fail("duplicate composition pair %04X %04X", pair.first, pair.second)
			}
			insert_at = i
		}
		if insert_at == len(pairs) {
			append(&pairs, pair)
		} else {
			append(&pairs, pair)
			copy(pairs[insert_at + 1:], pairs[insert_at:len(pairs) - 1])
			pairs[insert_at] = pair
		}
	}
	return pairs
}

build_decomp_index :: proc(d: ^UCD_Data, allocator := context.allocator) -> (entries: []u32, index: []u16) {
	entry_buf := make([dynamic]u32, 0, 8192, allocator)
	index = make([]u16, CODE_POINT_LIMIT, allocator)
	for cp in 0 ..< CODE_POINT_LIMIT {
		flags := d.dec_flags[cp]
		if flags == 0 {
			continue
		}
		if len(entry_buf) >= 0xFFFF {
			fail("decomposition entry table exceeds 16-bit index")
		}
		index[cp] = u16(len(entry_buf) + 1)
		raw := u32(d.dec_off[cp]) | (u32(d.dec_len[cp]) << 16)
		if flags == 2 {
			raw |= u32(1) << 24
		}
		append(&entry_buf, raw)
	}
	return entry_buf[:], index
}

read_ucd_file :: proc(ucd_dir, name: string, allocator := context.allocator) -> string {
	path, _ := strings.concatenate({ucd_dir, "/", name}, allocator)
	defer delete(path, allocator)
	data, err := os.read_entire_file(path, allocator)
	if err != nil {
		fail("cannot read %s: %v", path, err)
	}
	return string(data)
}

main :: proc() {
	args := os.args[1:]
	ucd_dir := "lib/text/unicode_norm/ucd"
	out_path := "lib/text/unicode_norm/tables_generated.odin"
	do_download := false
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--download":
			do_download = true
		case "--ucd":
			i += 1
			if i >= len(args) {
				fail("--ucd needs a directory argument")
			}
			ucd_dir = args[i]
		case "--out":
			i += 1
			if i >= len(args) {
				fail("--out needs a file argument")
			}
			out_path = args[i]
		case:
			fail("unknown argument %q (use --download, --ucd DIR, --out FILE)", args[i])
		}
	}

	if do_download {
		if !os.exists(ucd_dir) {
			if err := os.make_directory_all(ucd_dir); err != nil {
				fail("cannot create %s: %v", ucd_dir, err)
			}
		}
		for name in UCD_FILES {
			if !download_file(ucd_dir, name) {
				os.exit(1)
			}
		}
	}

	unicode_data := read_ucd_file(ucd_dir, "UnicodeData.txt")
	defer delete(unicode_data)
	exclusions_data := read_ucd_file(ucd_dir, "CompositionExclusions.txt")
	defer delete(exclusions_data)
	derived_data := read_ucd_file(ucd_dir, "DerivedNormalizationProps.txt")
	defer delete(derived_data)

	d: UCD_Data
	d.ccc = make([]u8, CODE_POINT_LIMIT)
	defer delete(d.ccc)
	d.dec_flags = make([]u8, CODE_POINT_LIMIT)
	defer delete(d.dec_flags)
	d.dec_off = make([]u16, CODE_POINT_LIMIT)
	defer delete(d.dec_off)
	d.dec_len = make([]u8, CODE_POINT_LIMIT)
	defer delete(d.dec_len)
	d.qc = make([]u8, CODE_POINT_LIMIT)
	defer delete(d.qc)
	d.excl = make([]bool, CODE_POINT_LIMIT)
	defer delete(d.excl)
	defer delete(d.pool)

	parse_unicode_data(unicode_data, &d)
	parse_composition_exclusions(exclusions_data, &d)
	parse_derived_normalization_props(derived_data, &d)

	entries, decomp_index := build_decomp_index(&d)
	defer delete(entries)
	defer delete(decomp_index)
	pairs := build_composition_pairs(&d)
	defer delete(pairs)
	max_len := max_decomposition_len(&d)

	out := emit_generated(
		version = UCD_VERSION,
		max_decomp = max_len,
		ccc = d.ccc,
		qc = d.qc,
		decomp_index = decomp_index,
		decomp_entries = entries,
		decomp_pool = d.pool[:],
		pairs = pairs[:],
	)
	defer delete(out)

	if err := os.write_entire_file(out_path, out); err != nil {
		fail("cannot write %s: %v", out_path, err)
	}
	fmt.printfln(
		"wrote %s (Unicode %s): %d decomposition entries, %d pool runes, %d composition pairs, max decomposition %d",
		out_path, UCD_VERSION, len(entries), len(d.pool), len(pairs), max_len,
	)
}
