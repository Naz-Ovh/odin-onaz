// Portable Odin generator for the checked-in bidi/script/bracket
// tables in the parent package. Not Python, no network access: feed
// it four Unicode 16 data files and an output directory, e.g.
//
//	odin run tools/gen_bidi -- DerivedBidiClass.txt Scripts.txt \
//	    BidiBrackets.txt BidiMirroring.txt .
//
// (run from gfx/text; "." is the package directory). Inputs are the
// Unicode 16.0.0 UCD files DerivedBidiClass.txt (extracted/),
// Scripts.txt, BidiBrackets.txt and BidiMirroring.txt. Outputs are
// bidi_table.odin, script_table.odin and bracket_table.odin, which
// are committed; regenerate only to move Unicode versions.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

// Bidi class long names in enum order (see Bidi_Class in ../bidi.odin).
bidi_longs := [23]string{
	"Left_To_Right",
	"Right_To_Left",
	"Arabic_Letter",
	"European_Number",
	"European_Separator",
	"European_Terminator",
	"Arabic_Number",
	"Common_Separator",
	"Nonspacing_Mark",
	"Boundary_Neutral",
	"Paragraph_Separator",
	"Segment_Separator",
	"White_Space",
	"Other_Neutral",
	"Left_To_Right_Embedding",
	"Left_To_Right_Override",
	"Right_To_Left_Embedding",
	"Right_To_Left_Override",
	"Pop_Directional_Format",
	"Left_To_Right_Isolate",
	"Right_To_Left_Isolate",
	"First_Strong_Isolate",
	"Pop_Directional_Isolate",
}

bidi_shorts := [23]string{
	"L", "R", "AL", "EN", "ES", "ET", "AN", "CS", "NSM", "BN", "B", "S",
	"WS", "ON", "LRE", "LRO", "RLE", "RLO", "PDF", "LRI", "RLI", "FSI",
	"PDI",
}

// Script whitelist: Scripts.txt long names, in Text_Script enum order
// in ../script.odin (Unknown = 0 comes first and is never emitted).
// Scripts not listed here resolve to Unknown and callers fall back
// to their engine's guessing (HarfBuzz on Linux).
script_longs := [35]string{
	"Latin",
	"Arabic",
	"Hebrew",
	"Bengali",
	"Devanagari",
	"Cyrillic",
	"Greek",
	"Armenian",
	"Georgian",
	"Han",
	"Hiragana",
	"Katakana",
	"Hangul",
	"Thai",
	"Ethiopic",
	"Khmer",
	"Lao",
	"Myanmar",
	"Sinhala",
	"Malayalam",
	"Telugu",
	"Kannada",
	"Gujarati",
	"Gurmukhi",
	"Oriya",
	"Tamil",
	"Syriac",
	"Thaana",
	"Nko",
	"Adlam",
	"Mongolian",
	"Tibetan",
	"Cherokee",
	"Common",
	"Inherited",
}

script_enums := [35]string{
	"Latin",
	"Arabic",
	"Hebrew",
	"Bengali",
	"Devanagari",
	"Cyrillic",
	"Greek",
	"Armenian",
	"Georgian",
	"Han",
	"Hiragana",
	"Katakana",
	"Hangul",
	"Thai",
	"Ethiopic",
	"Khmer",
	"Lao",
	"Myanmar",
	"Sinhala",
	"Malayalam",
	"Telugu",
	"Kannada",
	"Gujarati",
	"Gurmukhi",
	"Oriya",
	"Tamil",
	"Syriac",
	"Thaana",
	"Nko",
	"Adlam",
	"Mongolian",
	"Tibetan",
	"Cherokee",
	"Common",
	"Inherited",
}

MAX_CP :: 0x110000

fail :: proc(msg: string) {
	fmt.eprintln(msg)
	os.exit(1)
}

read_file :: proc(path: string) -> string {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintfln("gen_bidi: cannot read %s: %v", path, err)
		os.exit(1)
	}
	defer delete(data)
	return string(clone_bytes(data))
}

// clone_bytes copies because read_file frees its buffer.
clone_bytes :: proc(data: []byte) -> []byte {
	out := make([]byte, len(data))
	copy(out, data)
	return out
}

trim :: proc(s: string) -> string {
	lo, hi := 0, len(s)
	for lo < hi && (s[lo] == ' ' || s[lo] == '\t' || s[lo] == '\r') {
		lo += 1
	}
	for hi > lo && (s[hi - 1] == ' ' || s[hi - 1] == '\t' || s[hi - 1] == '\r') {
		hi -= 1
	}
	return s[lo:hi]
}

strip_comment :: proc(s: string) -> string {
	for i in 0 ..< len(s) {
		if s[i] == '#' {
			return s[:i]
		}
	}
	return s
}

// fields splits s on sep into at most max parts (last keeps rest).
fields :: proc(s: string, sep: u8, max: int, out: []string) -> int {
	n := 0
	start := 0
	for i in 0 ..< len(s) {
		if s[i] == sep && n < max - 1 {
			out[n] = s[start:i]
			n += 1
			start = i + 1
		}
	}
	if n < max {
		out[n] = s[start:]
		n += 1
	}
	return n
}

parse_hex :: proc(s: string) -> (int, bool) {
	v, ok := strconv.parse_i64_of_base(trim(s), 16)
	if !ok || v < 0 || v >= MAX_CP {
		return 0, false
	}
	return int(v), true
}

parse_range :: proc(s: string) -> (lo, hi: int, ok: bool) {
	t := trim(s)
	for i in 0 ..< len(t) - 1 {
		if t[i] == '.' && t[i + 1] == '.' {
			lo2, lok := parse_hex(t[:i])
			hi2, hok := parse_hex(t[i + 2:])
			return lo2, hi2, lok && hok && lo2 <= hi2
		}
	}
	v, vok := parse_hex(t)
	return v, v, vok
}

class_index :: proc(name: string) -> int {
	t := trim(name)
	for n, i in bidi_longs {
		if n == t {
			return i
		}
	}
	for s, i in bidi_shorts {
		if s == t {
			return i
		}
	}
	return -1
}

// build_bidi fills classes[cp] from DerivedBidiClass.txt: @missing
// defaults first (all lines, wherever they appear), then explicit
// entries overriding them. Unlisted code points stay L.
build_bidi :: proc(text: string, classes: []u8, missing: bool) {
	f: [4]string
	rest := text
	for len(rest) > 0 {
		line, tail := next_line(rest)
		rest = tail
		t := trim(line)
		is_missing := strings.has_prefix(t, "# @missing:")
		if missing != is_missing {
			continue
		}
		body := t
		if is_missing {
			body = trim(t[len("# @missing:"):])
		} else {
			body = trim(strip_comment(t))
			if len(body) == 0 {
				continue
			}
		}
		if fields(body, ';', 2, f[:]) != 2 {
			continue
		}
		ci := class_index(f[1])
		lo, hi, ok := parse_range(f[0])
		if ci < 0 || !ok {
			continue
		}
		for cp in lo ..= hi {
			classes[cp] = u8(ci)
		}
	}
}

next_line :: proc(s: string) -> (line, rest: string) {
	for i in 0 ..< len(s) {
		if s[i] == '\n' {
			return s[:i], s[i + 1:]
		}
	}
	return s, ""
}

script_index :: proc(name: string) -> int {
	t := trim(strip_comment(name))
	for n, i in script_longs {
		if n == t {
			return i + 1 // 0 is Unknown
		}
	}
	return 0
}

build_scripts :: proc(text: string, scripts: []i16) {
	f: [3]string
	rest := text
	for len(rest) > 0 {
		line, tail := next_line(rest)
		rest = tail
		body := trim(strip_comment(line))
		if len(body) == 0 || fields(body, ';', 2, f[:]) != 2 {
			continue
		}
		si := script_index(f[1])
		if si == 0 {
			continue
		}
		lo, hi, ok := parse_range(f[0])
		if !ok {
			continue
		}
		for cp in lo ..= hi {
			scripts[cp] = i16(si)
		}
	}
}

Bracket_Entry_Gen :: struct {
	r:       int,
	pair:    int,
	is_open: bool,
}

Mirror_Entry_Gen :: struct {
	r, mirror: int,
}

build_brackets :: proc(text: string, out: ^[dynamic]Bracket_Entry_Gen) {
	f: [4]string
	rest := text
	for len(rest) > 0 {
		line, tail := next_line(rest)
		rest = tail
		body := trim(strip_comment(line))
		if len(body) == 0 || fields(body, ';', 3, f[:]) != 3 {
			continue
		}
		cp, ok1 := parse_hex(f[0])
		pair, ok2 := parse_hex(f[1])
		t := trim(f[2])
		if !ok1 || !ok2 || (t != "o" && t != "c") {
			continue
		}
		append(out, Bracket_Entry_Gen{cp, pair, t == "o"})
	}
}

build_mirrors :: proc(text: string, out: ^[dynamic]Mirror_Entry_Gen) {
	f: [3]string
	rest := text
	for len(rest) > 0 {
		line, tail := next_line(rest)
		rest = tail
		body := trim(strip_comment(line))
		if len(body) == 0 || fields(body, ';', 2, f[:]) != 2 {
			continue
		}
		cp, ok1 := parse_hex(f[0])
		mir, ok2 := parse_hex(f[1])
		if !ok1 || !ok2 {
			continue
		}
		append(out, Mirror_Entry_Gen{cp, mir})
	}
}

sort_brackets :: proc(a: []Bracket_Entry_Gen) {
	for i in 0 ..< len(a) {
		for j := i + 1; j < len(a); j += 1 {
			if a[j].r < a[i].r {
				a[i], a[j] = a[j], a[i]
			}
		}
	}
}

sort_mirrors :: proc(a: []Mirror_Entry_Gen) {
	for i in 0 ..< len(a) {
		for j := i + 1; j < len(a); j += 1 {
			if a[j].r < a[i].r {
				a[i], a[j] = a[j], a[i]
			}
		}
	}
}

join_path :: proc(dir, name: string) -> string {
	if len(dir) > 0 && dir[len(dir) - 1] == '/' {
		return strings.concatenate({dir, name})
	}
	return strings.concatenate({dir, "/", name})
}

write_out :: proc(dir, name: string, b: strings.Builder) {
	path := join_path(dir, name)
	if err := os.write_entire_file(path, strings.to_string(b)); err != nil {
		fmt.eprintfln("gen_bidi: cannot write %s: %v", path, err)
		os.exit(1)
	}
	fmt.printfln("gen_bidi: wrote %s (%d bytes)", path, strings.builder_len(b))
}

emit_bidi :: proc(dir: string, classes: []u8) {
	b, _ := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "// Generated by tools/gen_bidi from Unicode 16.0.0 DerivedBidiClass.txt.\n")
	strings.write_string(&b, "// DO NOT EDIT. Regenerate; see tools/README.md.\n\n")
	strings.write_string(&b, "package text\n\n")
	strings.write_string(&b, "// Bidi_Range is one maximal run of code points sharing a\n")
	strings.write_string(&b, "// non-L bidi class. L is the default and is not listed.\n")
	strings.write_string(&b, "Bidi_Range :: struct {\n\tlo, hi: rune,\n\tclass:  Bidi_Class,\n}\n\n")
	cp := 0
	count := 0
	for cp < MAX_CP {
		c := classes[cp]
		if c == 0 {
			cp += 1
			continue
		}
		lo := cp
		for cp < MAX_CP && classes[cp] == c {
			cp += 1
		}
		if count == 0 {
			fmt.sbprintf(&b, "@(private)\nbidi_ranges := [?]Bidi_Range{{\n")
		}
		fmt.sbprintf(&b, "\t{{0x%04X, 0x%04X, .%s},", lo, cp - 1, bidi_shorts[c])
		count += 1
		if count % 4 == 0 {
			strings.write_string(&b, "\n")
		} else {
			strings.write_string(&b, " ")
		}
	}
	strings.write_string(&b, "\n}\n")
	write_out(dir, "bidi_table.odin", b)
	fmt.printfln("gen_bidi: %d bidi ranges", count)
}

emit_scripts :: proc(dir: string, scripts: []i16) {
	b, _ := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "// Generated by tools/gen_bidi from Unicode 16.0.0 Scripts.txt.\n")
	strings.write_string(&b, "// DO NOT EDIT. Regenerate; see tools/README.md.\n\n")
	strings.write_string(&b, "package text\n\n")
	strings.write_string(&b, "// Script_Range is one maximal run of code points sharing a\n")
	strings.write_string(&b, "// whitelisted Text_Script. Unlisted scripts are Unknown.\n")
	strings.write_string(&b, "Script_Range :: struct {\n\tlo, hi: rune,\n\tscript: Text_Script,\n}\n\n")
	cp := 0
	count := 0
	for cp < MAX_CP {
		s := scripts[cp]
		if s == 0 {
			cp += 1
			continue
		}
		lo := cp
		for cp < MAX_CP && scripts[cp] == s {
			cp += 1
		}
		if count == 0 {
			fmt.sbprintf(&b, "@(private)\nscript_ranges := [?]Script_Range{{\n")
		}
		fmt.sbprintf(&b, "\t{{0x%04X, 0x%04X, .%s},", lo, cp - 1, script_enums[int(s) - 1])
		count += 1
		if count % 4 == 0 {
			strings.write_string(&b, "\n")
		} else {
			strings.write_string(&b, " ")
		}
	}
	strings.write_string(&b, "\n}\n")
	write_out(dir, "script_table.odin", b)
	fmt.printfln("gen_bidi: %d script ranges", count)
}

emit_brackets :: proc(dir: string, brackets: []Bracket_Entry_Gen, mirrors: []Mirror_Entry_Gen) {
	b, _ := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "// Generated by tools/gen_bidi from Unicode 16.0.0 BidiBrackets.txt\n")
	strings.write_string(&b, "// and BidiMirroring.txt. DO NOT EDIT; see tools/README.md.\n\n")
	strings.write_string(&b, "package text\n\n")
	strings.write_string(&b, "// Bracket_Entry is one Bidi_Paired_Bracket_Type entry; pair is\n")
	strings.write_string(&b, "// the counterpart bracket code point.\n")
	strings.write_string(&b, "Bracket_Entry :: struct {\n\tr, pair: rune,\n\tis_open: bool,\n}\n\n")
	strings.write_string(&b, "// Mirror_Entry maps a code point to its mirrored glyph.\n")
	strings.write_string(&b, "Mirror_Entry :: struct {\n\tr, mirror: rune,\n}\n\n")
	strings.write_string(&b, "@(private)\nbracket_entries := [?]Bracket_Entry{\n")
	for e, i in brackets {
		mark := "false" if e.is_open == false else "true"
		fmt.sbprintf(&b, "\t{{0x%04X, 0x%04X, %s},", e.r, e.pair, mark)
		strings.write_string(&b, "\n" if (i + 1) % 4 == 0 else " ")
	}
	strings.write_string(&b, "\n}\n\n@(private)\nmirror_entries := [?]Mirror_Entry{\n")
	for e, i in mirrors {
		fmt.sbprintf(&b, "\t{{0x%04X, 0x%04X},", e.r, e.mirror)
		strings.write_string(&b, "\n" if (i + 1) % 4 == 0 else " ")
	}
	strings.write_string(&b, "\n}\n")
	write_out(dir, "bracket_table.odin", b)
	fmt.printfln("gen_bidi: %d brackets, %d mirrors", len(brackets), len(mirrors))
}

main :: proc() {
	args := os.args
	if len(args) != 6 {
		fmt.eprintln("usage: gen_bidi <DerivedBidiClass.txt> <Scripts.txt> <BidiBrackets.txt> <BidiMirroring.txt> <out-dir>")
		os.exit(2)
	}
	classes := make([]u8, MAX_CP)
	defer delete(classes)
	build_bidi(read_file(args[1]), classes, true)
	build_bidi(read_file(args[1]), classes, false)
	scripts := make([]i16, MAX_CP)
	defer delete(scripts)
	build_scripts(read_file(args[2]), scripts)
	brackets := make([dynamic]Bracket_Entry_Gen)
	defer delete(brackets)
	build_brackets(read_file(args[3]), &brackets)
	sort_brackets(brackets[:])
	mirrors := make([dynamic]Mirror_Entry_Gen)
	defer delete(mirrors)
	build_mirrors(read_file(args[4]), &mirrors)
	sort_mirrors(mirrors[:])
	emit_bidi(args[5], classes)
	emit_scripts(args[5], scripts)
	emit_brackets(args[5], brackets[:], mirrors[:])
}
