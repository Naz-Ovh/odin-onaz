// Caller-registered fonts (file path or memory), styled font
// selection, per-run pixel-size/variable-weight application, and
// on-demand fontconfig queries for styled spans. Linux backend
// only; the portable API is declared here and stubbed elsewhere.
//
// Ownership: a registered file path is copied by the engine. A
// registered memory font is NOT copied: the caller's byte slice
// is handed to FreeType (FT_New_Memory_Face) and must outlive the
// engine registration (until unload). The engine never frees it.
package text

import "base:runtime"

import "core:c"
import "core:unicode"

FT_STYLE_FLAG_ITALIC :: 1
FT_STYLE_FLAG_BOLD :: 2
FT_TAG_WGHT :: u32(0x77676874) // 'wght'

// fold_eq compares two strings with ASCII case folding.
@(private)
fold_eq :: proc(a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i := 0; i < len(a); i += 1 {
		ca, cb := a[i], b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 32
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 32
		}
		if ca != cb {
			return false
		}
	}
	return true
}

// contains_fold reports whether haystack contains needle (needle
// given lowercase) under ASCII case folding.
@(private)
contains_fold :: proc(haystack, needle: string) -> bool {
	if len(needle) == 0 {
		return true
	}
	if len(needle) > len(haystack) {
		return false
	}
	for i := 0; i + len(needle) <= len(haystack); i += 1 {
		match := true
		for j := 0; j < len(needle); j += 1 {
			c := haystack[i + j]
			if c >= 'A' && c <= 'Z' {
				c += 32
			}
			if c != needle[j] {
				match = false
				break
			}
		}
		if match {
			return true
		}
	}
	return false
}

// dup_str copies s with allocator (the engine allocator for
// registration-owned strings).
@(private, require_results)
dup_str :: proc(s: string, allocator := context.allocator) -> (string, Error) {
	if len(s) == 0 {
		return "", nil
	}
	buf, merr := make([]u8, len(s), allocator)
	if merr != nil {
		return "", merr
	}
	copy(buf, transmute([]u8)s)
	return string(buf), nil
}

// font_home_weight is the weight a slot shapes at when no styled
// weight applies (its registered/queried weight, else 400).
@(private)
font_home_weight :: proc(font: Font) -> i16 {
	return font.weight if font.weight > 0 else 400
}

// detect_face_weight infers a CSS-scale weight from a face's
// style name (checked longest-first) and style flags.
@(private)
detect_face_weight :: proc(face: ^FT_Face) -> i16 {
	name := ""
	if face.style_name != nil {
		name = string(face.style_name)
	}
	switch {
	case contains_fold(name, "black"):
		return 900
	case contains_fold(name, "extrabold") || contains_fold(name, "extra bold"):
		return 800
	case contains_fold(name, "semibold") || contains_fold(name, "semi bold") || contains_fold(name, "demibold"):
		return 600
	case contains_fold(name, "bold"):
		return 700
	case contains_fold(name, "medium"):
		return 500
	case contains_fold(name, "extralight") || contains_fold(name, "extra light"):
		return 200
	case contains_fold(name, "light"):
		return 300
	case contains_fold(name, "thin"):
		return 100
	}
	if face.style_flags & FT_STYLE_FLAG_BOLD != 0 {
		return 700
	}
	return 400
}

// face_is_italic reads the italic style flag and style name.
@(private)
face_is_italic :: proc(face: ^FT_Face) -> bool {
	if face.style_flags & FT_STYLE_FLAG_ITALIC != 0 {
		return true
	}
	if face.style_name == nil {
		return false
	}
	name := string(face.style_name)
	return contains_fold(name, "italic") || contains_fold(name, "oblique")
}

// done_mmvar releases a face's multi-master table (the C
// FT_Done_MMVar macro is FT_Get_Multi_Master with a nil out).
@(private)
done_mmvar :: proc(e: ^Engine, face: ^FT_Face) {
	if face != nil && e.ft.FT_Get_Multi_Master != nil {
		_ = e.ft.FT_Get_Multi_Master(face, nil)
	}
}

// probe_var_font records a face's wght axis (if any) right after
// the face opens: axis defaults and range, for later coordinate
// sets. Failure leaves the slot non-variable.
@(private)
probe_var_font :: proc(e: ^Engine, index: int) {
	font := &e.fonts[index]
	if font.face == nil || e.ft.FT_Get_Multi_Master == nil {
		return
	}
	mmv: ^FT_Multi_Master
	if e.ft.FT_Get_Multi_Master(font.face, &mmv) != 0 || mmv == nil {
		return
	}
	axes := int(mmv.num_axes)
	done := false
	defer if !done {
		done_mmvar(e, font.face)
	}
	if axes <= 0 || axes > 64 {
		return
	}
	defaults, derr := make([]c.long, axes, e.allocator)
	if derr != nil {
		return
	}
	found := -1
	minw, maxw: i32
	for i in 0 ..< axes {
		ax := &mmv.axis[i]
		defaults[i] = ax.def
		if ax.tag == FT_TAG_WGHT {
			found = i
			minw = i32(ax.minimum >> 16)
			maxw = i32(ax.maximum >> 16)
		}
	}
	if found < 0 {
		delete(defaults, e.allocator)
		return
	}
	font.mmvar = cast(rawptr)mmv
	font.var_defaults = defaults
	font.wght_axis = found
	font.wght_min = minw
	font.wght_max = maxw
	font.has_wght = true
	done = true
}

// ensure_font_px sets a slot's face to px device pixels when it
// is not already there (color strikes keep their fixed size).
@(private, require_results)
ensure_font_px :: proc(e: ^Engine, index, px: int) -> bool {
	if index < 0 || index >= len(e.fonts) {
		return false
	}
	font := &e.fonts[index]
	if !font.opened && !open_font(e, index) {
		return false
	}
	if font.color {
		return true
	}
	want := px
	if want <= 0 {
		want = int(e.px)
	}
	if font.cur_px == i32(want) {
		return true
	}
	if e.ft.FT_Set_Pixel_Sizes(font.face, 0, u32(want)) != 0 {
		return false
	}
	font.cur_px = i32(want)
	e.hb.hb_ft_font_changed(font.hb)
	return true
}

// ensure_var_weight sets a variable face's wght design coordinate
// to want clamped to the axis range. Non-variable slots pass.
@(private, require_results)
ensure_var_weight :: proc(e: ^Engine, index: int, want: i16) -> bool {
	if index < 0 || index >= len(e.fonts) {
		return false
	}
	font := &e.fonts[index]
	if !font.has_wght {
		return true
	}
	if !font.opened && !open_font(e, index) {
		return false
	}
	desired := clamp(i32(want), font.wght_min, font.wght_max)
	if font.cur_wght == desired {
		return true
	}
	coords, cerr := make([]c.long, len(font.var_defaults), context.temp_allocator)
	if cerr != nil {
		return false
	}
	defer delete(coords, context.temp_allocator)
	copy(coords, font.var_defaults)
	coords[font.wght_axis] = c.long(desired) << 16
	if e.ft.FT_Set_Var_Design_Coordinates(font.face, u32(len(coords)), raw_data(coords)) != 0 {
		return false
	}
	font.cur_wght = desired
	e.hb.hb_ft_font_changed(font.hb)
	return true
}

// font_covers reports whether a slot's face has a glyph for r.
// Registered faces answer through FreeType; fontconfig slots
// through their charset.
@(private, require_results)
font_covers :: proc(e: ^Engine, index: int, r: rune) -> bool {
	if index < 0 || index >= len(e.fonts) {
		return false
	}
	font := &e.fonts[index]
	if font.failed {
		return false
	}
	if font.kind != .Fontconfig_File {
		if !font.opened && !open_font(e, index) {
			return false
		}
		return e.ft.FT_Get_Char_Index(font.face, u32(r)) != 0
	}
	if font.charset == nil {
		return false
	}
	return e.fc.FcCharSetHasChar(font.charset, u32(r)) != 0
}

// free_font_owned releases engine-owned strings of one slot (not
// the caller-owned memory data of a memory font).
@(private)
free_font_owned :: proc(e: ^Engine, font: ^Font) {
	if len(font.family) > 0 {
		delete(font.family, e.allocator)
	}
	if len(font.file_copy) > 0 {
		delete(font.file_copy, e.allocator)
	}
	font.family = ""
	font.file_copy = nil
}

// remove_last_font tears down and pops the last slot; used when
// registration fails after appending.
@(private)
remove_last_font :: proc(e: ^Engine) {
	font := &e.fonts[len(e.fonts) - 1]
	if font.hb != nil {
		e.hb.hb_font_destroy(font.hb)
	}
	if font.mmvar != nil {
		done_mmvar(e, font.face)
	}
	if font.face != nil {
		_ = e.ft.FT_Done_Face(font.face)
	}
	if len(font.var_defaults) > 0 {
		delete(font.var_defaults, e.allocator)
	}
	free_font_owned(e, font)
	pop(&e.fonts)
}

// finish_register appends a prepared slot, opens its face, and
// fills in auto-detected family/weight/italic when the caller
// left them unspecified (weight 0, empty family). The italic
// flag combines the caller's request with face detection.
@(private, require_results)
finish_register :: proc(e: ^Engine, font: Font) -> (Font_Id, Error) {
	slot := len(e.fonts)
	if appended := append(&e.fonts, font); appended == 0 {
		owned := font
		free_font_owned(e, &owned)
		return 0, runtime.Allocator_Error.Out_Of_Memory
	}
	f := &e.fonts[slot]
	if !open_font(e, slot) {
		free_font_owned(e, f)
		pop(&e.fonts)
		return 0, Text_Error.Face_Failed
	}
	face := f.face
	if len(f.family) == 0 && face.family_name != nil {
		fam, derr := dup_str(string(face.family_name), e.allocator)
		if derr != nil {
			remove_last_font(e)
			return 0, derr
		}
		f.family = fam
	}
	if f.weight == 0 {
		f.weight = detect_face_weight(face)
	}
	if face_is_italic(face) {
		f.italic = true
	}
	return Font_Id(slot), nil
}

// register_font_file registers the font at path (face_index for
// collections) under family, taking priority over fontconfig
// fallback for spans naming that family (and, for unnamed spans,
// whenever it is the nearest covering face). The path is copied.
// weight 0 auto-detects from the face style; an empty family
// takes the face's own family name. Returns the slot's Font_Id.
// The engine must be loaded; the face stays registered until
// unload and the returned id is valid until then.
@(require_results)
register_font_file :: proc(e: ^Engine, family, path: string, weight: i16 = 0, italic: bool = false, face_index: i32 = 0) -> (Font_Id, Error) {
	if !e.loaded {
		return 0, Text_Error.Face_Failed
	}
	if len(path) == 0 {
		return 0, Text_Error.Face_Failed
	}
	if verr := validate_style(Text_Style{family = family, weight = weight}); verr != nil {
		return 0, verr
	}
	for &font, i in e.fonts {
		if font.kind == .Registered_File && font.index == face_index && string(font.file) == path {
			return Font_Id(i), nil
		}
	}
	file_copy, fc_err := make([]u8, len(path) + 1, e.allocator)
	if fc_err != nil {
		return 0, fc_err
	}
	copy(file_copy, transmute([]u8)path)
	file_copy[len(path)] = 0
	fam, ferr := dup_str(family, e.allocator)
	if ferr != nil {
		delete(file_copy, e.allocator)
		return 0, ferr
	}
	font := Font {
		kind      = .Registered_File,
		file      = cast(cstring)raw_data(file_copy),
		index     = face_index,
		family    = fam,
		weight    = weight,
		italic    = italic,
		file_copy = file_copy,
	}
	return finish_register(e, font)
}

// register_font_memory registers a font held in caller-owned
// memory bytes under family (FT_New_Memory_Face). The bytes are
// NOT copied: data must outlive the registration (until unload)
// and must not be mutated or freed while registered. weight 0
// auto-detects; an empty family takes the face's family name.
// Returns the slot's Font_Id; the engine must be loaded.
@(require_results)
register_font_memory :: proc(e: ^Engine, family: string, data: []u8, weight: i16 = 0, italic: bool = false, face_index: i32 = 0) -> (Font_Id, Error) {
	if !e.loaded {
		return 0, Text_Error.Face_Failed
	}
	if len(data) == 0 {
		return 0, Text_Error.Face_Failed
	}
	if verr := validate_style(Text_Style{family = family, weight = weight}); verr != nil {
		return 0, verr
	}
	for &font, i in e.fonts {
		if font.kind == .Registered_Memory && font.index == face_index &&
		   len(font.data) == len(data) && raw_data(font.data) == raw_data(data) {
			return Font_Id(i), nil
		}
	}
	fam, ferr := dup_str(family, e.allocator)
	if ferr != nil {
		return 0, ferr
	}
	font := Font {
		kind   = .Registered_Memory,
		index  = face_index,
		family = fam,
		weight = weight,
		italic = italic,
		data   = data,
	}
	return finish_register(e, font)
}

// css_weight_token maps a CSS-scale weight to the nearest named
// fontconfig weight token (100 thin .. 900 black).
@(private)
css_weight_token :: proc(w: i16) -> string {
	n := (int(w) + 50) / 100
	switch clamp(n, 1, 9) {
	case 1:
		return "thin"
	case 2:
		return "extralight"
	case 3:
		return "light"
	case 4:
		return "regular"
	case 5:
		return "medium"
	case 6:
		return "demibold"
	case 7:
		return "bold"
	case 8:
		return "extrabold"
	case:
		return "black"
	}
}

// append_str copies s into buf at pos, returning the new length
// (len(buf) as a too-long sentinel).
@(private)
append_str :: proc(buf: []u8, pos: int, s: string) -> int {
	if pos + len(s) > len(buf) {
		return len(buf)
	}
	copy(buf[pos:], transmute([]u8)s)
	return pos + len(s)
}

// query_fontconfig resolves (family, weight, italic) through
// fontconfig and returns the slot for the match, appending a new
// fontconfig slot when the file/index is not already loaded.
// Returns -1 when fontconfig cannot answer. The matched pattern
// is kept alive on the slot to own its charset.
@(private, require_results)
query_fontconfig :: proc(e: ^Engine, family: string, weight: i16, italic: bool) -> int {
	if e.config == nil || e.fc.FcNameParse == nil {
		return -1
	}
	fam := family
	if len(fam) == 0 {
		fam = "sans-serif"
	}
	if validate_style(Text_Style{family = fam}) != nil {
		return -1
	}
	buf: [256]u8
	pos := append_str(buf[:], 0, fam)
	pos = append_str(buf[:], pos, ":weight=")
	pos = append_str(buf[:], pos, css_weight_token(weight))
	if italic {
		pos = append_str(buf[:], pos, ":italic")
	}
	if pos >= len(buf) {
		return -1
	}
	buf[pos] = 0
	pat := e.fc.FcNameParse(cast(cstring)raw_data(buf[:pos + 1]))
	if pat == nil {
		return -1
	}
	if e.fc.FcConfigSubstitute(e.config, pat, 0) == 0 {
		e.fc.FcPatternDestroy(pat)
		return -1
	}
	e.fc.FcDefaultSubstitute(pat)
	result: c.int
	match := e.fc.FcFontMatch(e.config, pat, &result)
	e.fc.FcPatternDestroy(pat)
	if match == nil {
		return -1
	}
	font: Font
	index: c.int
	if e.fc.FcPatternGetString(match, "file", 0, &font.file) != 0 ||
	   e.fc.FcPatternGetInteger(match, "index", 0, &index) != 0 ||
	   e.fc.FcPatternGetCharSet(match, "charset", 0, &font.charset) != 0 ||
	   font.file == nil || font.charset == nil {
		e.fc.FcPatternDestroy(match)
		return -1
	}
	font.index = i32(index)
	font.weight = weight
	font.italic = italic
	font.keep_pattern = match
	for &existing, i in e.fonts {
		if existing.kind == .Fontconfig_File && existing.index == font.index &&
		   string(existing.file) == string(font.file) {
			e.fc.FcPatternDestroy(match)
			return i
		}
	}
	if appended := append(&e.fonts, font); appended == 0 {
		e.fc.FcPatternDestroy(match)
		return -1
	}
	return len(e.fonts) - 1
}

// choose_font_styled picks a slot for r under a resolved style:
// combining marks keep the previous slot (as choose_font), then
// registered faces win (family-filtered when the style names a
// family, nearest weight/italic among covering faces), then a
// fontconfig query for a named family or non-default
// weight/italic, then the plain choose_font fallback chain.
@(private)
choose_font_styled :: proc(e: ^Engine, r, next: rune, previous: int, style: Text_Style) -> int {
	if previous >= 0 &&
	   (unicode.is_nonspacing_mark(r) ||
			   unicode.is_spacing_mark(r) ||
			   unicode.is_enclosing_mark(r) ||
			   r == 0x200c ||
			   r == 0x200d ||
			   (r >= 0xfe00 && r <= 0xfe0f)) {
		return previous
	}
	want := style.weight if style.weight > 0 else 400
	best := -1
	best_score := 1 << 30
	for &font, i in e.fonts {
		is_registered := font.kind != .Fontconfig_File
		if len(style.family) > 0 {
			if !is_registered || !fold_eq(font.family, style.family) {
				continue
			}
		} else if !is_registered {
			continue
		}
		if !font_covers(e, i, r) {
			continue
		}
		score := abs(int(want) - int(font_home_weight(font)))
		if style.italic != font.italic {
			score += 1000
		}
		if score < best_score {
			best = i
			best_score = score
		}
	}
	if best >= 0 {
		return best
	}
	if len(style.family) > 0 || want != 400 || style.italic {
		slot := query_fontconfig(e, style.family, want, style.italic)
		if slot >= 0 && font_covers(e, slot, r) && open_font(e, slot) {
			return slot
		}
	}
	return choose_font(e, r, next, previous)
}
