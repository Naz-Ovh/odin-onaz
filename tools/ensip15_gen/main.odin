// Build-time generator for the ENSIP-15 tables in chain/evm/ens.
//
// Reads the official spec.json (and nf.json metadata) from the
// adraffy/ens-normalize.js repository at a pinned commit and writes
// chain/evm/ens/ensip15_tables_generated.odin. Pass --download to fetch
// the pinned files first (uses the system curl executable).
package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import unicode_norm "onaz:text/unicode_norm"

PINNED_COMMIT :: "0ac72cfcf5a08f3b2b32bd380eccff455cb65a69"
SPEC_BASE_URL :: "https://raw.githubusercontent.com/adraffy/ens-normalize.js/" + PINNED_COMMIT + "/derive/output/"

CODE_POINT_LIMIT :: 0x110000
FE0F :: rune(0xFE0F)

SPEC_FILES :: [?]string{"spec.json", "nf.json"}

Mapped_Entry :: struct {
	src:     rune,
	targets: []rune,
}

Whole_Spec :: struct {
	valid:    []u32,
	confused: []u32,
}

Group_Spec :: struct {
	name:       string,
	primary:    []u32,
	secondary:  []u32,
	check_nsm:  bool,
	restricted: bool,
}

Spec_Data :: struct {
	created:  string,
	unicode:  string,
	cldr:     string,
	emoji:    [][]rune,
	ignored:  []u32,
	mapped:   []Mapped_Entry,
	fenced:   []u32,
	wholes:   []Whole_Spec,
	cm:       []u32,
	nsm:      []u32,
	nsm_max:  int,
	groups:   []Group_Spec,
	valid:    []bool,
}

Confused_Entry :: struct {
	cp:    rune,
	whole: int,
}

fail :: proc(format: string, args: ..any) -> ! {
	fmt.eprintf(format, ..args)
	fmt.eprintln()
	os.exit(1)
}

mapped_less :: proc(a, b: Mapped_Entry) -> bool {
	return a.src < b.src
}

confused_less :: proc(a, b: Confused_Entry) -> bool {
	return a.cp < b.cp
}

download_file :: proc(dir, name: string) -> bool {
	dest, _ := strings.concatenate({dir, "/", name}, context.allocator)
	defer delete(dest)
	url, _ := strings.concatenate({SPEC_BASE_URL, name}, context.allocator)
	defer delete(url)
	state, stdout, stderr, err := os.process_exec(
		os.Process_Desc{command = []string{"curl", "-fsSL", "-o", dest, url}},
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

read_file :: proc(dir, name: string) -> string {
	path, _ := strings.concatenate({dir, "/", name}, context.allocator)
	defer delete(path)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fail("cannot read %s: %v", path, err)
	}
	return string(data)
}

object_value :: proc(v: json.Value) -> (json.Object, bool) {
	switch x in v {
	case json.Object:
		return x, true
	case json.Null, json.Integer, json.Float, json.Boolean, json.String, json.Array:
		return nil, false
	}
	return nil, false
}

array_value :: proc(v: json.Value) -> ([]json.Value, bool) {
	switch x in v {
	case json.Array:
		return x[:], true
	case json.Null, json.Integer, json.Float, json.Boolean, json.String, json.Object:
		return nil, false
	}
	return nil, false
}

field_string :: proc(obj: json.Object, name: string) -> (string, bool) {
	v, ok := obj[name]
	if !ok {
		return "", false
	}
	switch x in v {
	case json.String:
		return string(x), true
	case json.Null, json.Integer, json.Float, json.Boolean, json.Object, json.Array:
		return "", false
	}
	return "", false
}

field_bool :: proc(obj: json.Object, name: string) -> bool {
	v, ok := obj[name]
	if !ok {
		return false
	}
	switch x in v {
	case json.Boolean:
		return bool(x)
	case json.Null, json.Integer, json.Float, json.String, json.Object, json.Array:
		return false
	}
	return false
}

value_int :: proc(v: json.Value) -> (u32, bool) {
	switch x in v {
	case json.Integer:
		if x >= 0 && u64(x) < CODE_POINT_LIMIT {
			return u32(x), true
		}
	case json.Float:
		if x >= 0 && x < CODE_POINT_LIMIT && x == f64(i64(x)) {
			return u32(x), true
		}
	case json.Null, json.Boolean, json.String, json.Array, json.Object:
	}
	return 0, false
}

field_array :: proc(obj: json.Object, name: string) -> ([]json.Value, bool) {
	v, ok := obj[name]
	if !ok {
		return nil, false
	}
	return array_value(v)
}

parse_int_array :: proc(values: []json.Value, what: string) -> []u32 {
	out := make([]u32, len(values))
	for value, i in values {
		cp, ok := value_int(value)
		if !ok {
			fail("%s[%d]: not a code point in [0, 0x110000)", what, i)
		}
		out[i] = cp
	}
	return out
}

parse_rune_array :: proc(values: []json.Value, what: string) -> []rune {
	out := make([]rune, len(values))
	for value, i in values {
		cp, ok := value_int(value)
		if !ok {
			fail("%s[%d]: not a code point in [0, 0x110000)", what, i)
		}
		out[i] = rune(cp)
	}
	return out
}

check_strictly_increasing :: proc(values: []u32, what: string) {
	for i in 1 ..< len(values) {
		if values[i] <= values[i - 1] {
			fail("%s is not strictly increasing at index %d", what, i)
		}
	}
}

check_runes_increasing :: proc(values: []rune, what: string) {
	for i in 1 ..< len(values) {
		if values[i] <= values[i - 1] {
			fail("%s is not strictly increasing at index %d", what, i)
		}
	}
}

clone_field :: proc(obj: json.Object, name, what: string) -> string {
	s, ok := field_string(obj, name)
	if !ok {
		fail("spec.json: missing string field %q (%s)", name, what)
	}
	cloned, _ := strings.clone(s, context.allocator)
	return cloned
}

required_array :: proc(obj: json.Object, name: string) -> []json.Value {
	values, ok := field_array(obj, name)
	if !ok {
		fail("spec.json: missing array field %q", name)
	}
	return values
}

parse_spec :: proc(text: string) -> Spec_Data {
	root, jerr := json.parse_bytes(transmute([]u8)text, .JSON, true, context.allocator)
	if jerr != .None {
		fail("cannot parse spec.json: %v", jerr)
	}
	defer json.destroy_value(root, context.allocator)
	obj, ok := object_value(root)
	if !ok {
		fail("spec.json: root is not an object")
	}
	d: Spec_Data
	d.created = clone_field(obj, "created", "metadata")
	d.unicode = clone_field(obj, "unicode", "metadata")
	d.cldr = clone_field(obj, "cldr", "metadata")

	emoji_values := required_array(obj, "emoji")
	d.emoji = make([][]rune, len(emoji_values))
	for seq, i in emoji_values {
		cps, seq_ok := array_value(seq)
		if !seq_ok {
			fail("spec.json: emoji[%d] is not an array", i)
		}
		d.emoji[i] = parse_rune_array(cps, "emoji")
		if len(d.emoji[i]) == 0 {
			fail("spec.json: emoji[%d] is empty", i)
		}
	}

	d.ignored = parse_int_array(required_array(obj, "ignored"), "ignored")
	check_strictly_increasing(d.ignored, "ignored")
	d.cm = parse_int_array(required_array(obj, "cm"), "cm")
	check_strictly_increasing(d.cm, "cm")
	d.nsm = parse_int_array(required_array(obj, "nsm"), "nsm")
	check_strictly_increasing(d.nsm, "nsm")

	mapped_values := required_array(obj, "mapped")
	d.mapped = make([]Mapped_Entry, len(mapped_values))
	for entry, i in mapped_values {
		pair, pair_ok := array_value(entry)
		if !pair_ok || len(pair) != 2 {
			fail("spec.json: mapped[%d] is not a [cp, targets] pair", i)
		}
		src, src_ok := value_int(pair[0])
		target_values, targets_ok := array_value(pair[1])
		if !src_ok || !targets_ok {
			fail("spec.json: mapped[%d] has a bad source or targets", i)
		}
		d.mapped[i] = Mapped_Entry{
			src     = rune(src),
			targets = parse_rune_array(target_values, "mapped targets"),
		}
	}
	slice.sort_by(d.mapped, mapped_less)
	for i in 1 ..< len(d.mapped) {
		if d.mapped[i].src == d.mapped[i - 1].src {
			fail("spec.json: duplicate mapped source %d", d.mapped[i].src)
		}
	}

	fenced_values := required_array(obj, "fenced")
	d.fenced = make([]u32, len(fenced_values))
	for entry, i in fenced_values {
		pair, pair_ok := array_value(entry)
		if !pair_ok || len(pair) != 2 {
			fail("spec.json: fenced[%d] is not a [cp, name] pair", i)
		}
		cp, cp_ok := value_int(pair[0])
		if !cp_ok {
			fail("spec.json: fenced[%d] has a bad code point", i)
		}
		d.fenced[i] = cp
	}
	slice.sort(d.fenced)
	check_strictly_increasing(d.fenced, "fenced")

	whole_values := required_array(obj, "wholes")
	d.wholes = make([]Whole_Spec, len(whole_values))
	for entry, i in whole_values {
		wobj, obj_ok := object_value(entry)
		if !obj_ok {
			fail("spec.json: wholes[%d] is not an object", i)
		}
		valid := parse_int_array(required_array(wobj, "valid"), "whole valid")
		confused := parse_int_array(required_array(wobj, "confused"), "whole confused")
		d.wholes[i] = Whole_Spec{valid = valid, confused = confused}
	}

	parse_spec_groups(&d, obj)
	return d
}

parse_spec_groups :: proc(d: ^Spec_Data, obj: json.Object) {
	group_values := required_array(obj, "groups")
	d.groups = make([]Group_Spec, len(group_values))
	for entry, i in group_values {
		gobj, obj_ok := object_value(entry)
		if !obj_ok {
			fail("spec.json: groups[%d] is not an object", i)
		}
		name := clone_field(gobj, "name", "group")
		primary := parse_int_array(required_array(gobj, "primary"), "group primary")
		secondary := parse_int_array(required_array(gobj, "secondary"), "group secondary")
		check_strictly_increasing(primary, "group primary")
		check_strictly_increasing(secondary, "group secondary")
		_, has_cm := gobj["cm"]
		if has_cm {
			cm_values, cm_ok := field_array(gobj, "cm")
			if !cm_ok || len(cm_values) != 0 {
				fail("spec.json: group %q has a non-empty cm whitelist, which ENSIP-15 does not use", name)
			}
		}
		d.groups[i] = Group_Spec{
			name       = name,
			primary    = primary,
			secondary  = secondary,
			check_nsm  = !has_cm,
			restricted = field_bool(gobj, "restricted"),
		}
	}

	nsm_max_value, has_nsm_max := obj["nsm_max"]
	nsm_max, nsm_ok := value_int(nsm_max_value)
	if !has_nsm_max || !nsm_ok {
		fail("spec.json: missing or bad nsm_max")
	}
	d.nsm_max = int(nsm_max)

	d.valid = make([]bool, CODE_POINT_LIMIT)
	for group in d.groups {
		for cp in group.primary {
			d.valid[cp] = true
		}
		for cp in group.secondary {
			d.valid[cp] = true
		}
	}
	// VALID is closed under canonical decomposition in the reference
	// implementation. unicode_norm is Unicode 17.0.0, the same version
	// as nf.json (checked in main), so its decompositions match.
	buf: [64]rune
	for cp in 0 ..< CODE_POINT_LIMIT {
		if !d.valid[cp] {
			continue
		}
		count := unicode_norm.decompose_rune(rune(cp), false, buf[:])
		for i in 0 ..< count {
			part := buf[i]
			if part < 0 || part >= CODE_POINT_LIMIT {
				fail("decomposition of U+%04X produced invalid code point %d", cp, part)
			}
			d.valid[part] = true
		}
	}
}

check_unicode_versions :: proc(spec_unicode: string, nf_unicode: string) {
	if !strings.has_prefix(spec_unicode, unicode_norm.UNICODE_VERSION) ||
	   !strings.has_prefix(nf_unicode, unicode_norm.UNICODE_VERSION) {
		fail(
			"ENSIP-15 Unicode version mismatch: spec %q, nf.json %q, onaz:text/unicode_norm %q; " +
			"regenerate unicode_norm for the spec version before reusing it for NFC/NFD",
			spec_unicode, nf_unicode, unicode_norm.UNICODE_VERSION,
		)
	}
}

main :: proc() {
	args := os.args[1:]
	src_dir := "tools/ensip15_gen/data"
	out_path := "lib/chain/evm/ens/ensip15_tables_generated.odin"
	do_download := false
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--download":
			do_download = true
		case "--src":
			i += 1
			if i >= len(args) {
				fail("--src needs a directory argument")
			}
			src_dir = args[i]
		case "--out":
			i += 1
			if i >= len(args) {
				fail("--out needs a file argument")
			}
			out_path = args[i]
		case:
			fail("unknown argument %q (use --download, --src DIR, --out FILE)", args[i])
		}
	}

	if do_download {
		if !os.exists(src_dir) {
			if err := os.make_directory_all(src_dir); err != nil {
				fail("cannot create %s: %v", src_dir, err)
			}
		}
		for name in SPEC_FILES {
			if !download_file(src_dir, name) {
				os.exit(1)
			}
		}
	}

	spec_text := read_file(src_dir, "spec.json")
	defer delete(spec_text)
	nf_text := read_file(src_dir, "nf.json")
	defer delete(nf_text)

	nf_unicode := ""
	{
		root, jerr := json.parse_bytes(transmute([]u8)nf_text, .JSON, true, context.allocator)
		if jerr != .None {
			fail("cannot parse nf.json: %v", jerr)
		}
		defer json.destroy_value(root, context.allocator)
		nf_obj, obj_ok := object_value(root)
		if !obj_ok {
			fail("nf.json: root is not an object")
		}
		s, str_ok := field_string(nf_obj, "unicode")
		if !str_ok {
			fail("nf.json: missing unicode field")
		}
		cloned, _ := strings.clone(s, context.allocator)
		nf_unicode = cloned
	}
	defer delete(nf_unicode)

	spec := parse_spec(spec_text)
	check_unicode_versions(spec.unicode, nf_unicode)
	out := emit_generated(&spec)
	defer delete(out)
	if err := os.write_entire_file(out_path, out); err != nil {
		fail("cannot write %s: %v", out_path, err)
	}
	fmt.printfln(
		"wrote %s (ENSIP-15 spec %s, Unicode %s, commit %s): %d groups, %d mapped, %d emoji, %d bytes",
		out_path, spec.created, spec.unicode, PINNED_COMMIT, len(spec.groups), len(spec.mapped), len(spec.emoji), len(out),
	)
}
