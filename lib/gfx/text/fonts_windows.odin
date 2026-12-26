#+build windows
// DirectWrite engine: lazy factory/collection creation,
// system font slots with per-rune fallback, metrics, and
// pixel-size state. Mirrors fonts_linux.odin: the zero
// Engine is valid, nothing COM is created until the first
// proc that needs text (load only records state), and
// slots are DirectWrite font faces kept until unload.
package text

import "base:runtime"

import "core:mem"
import "core:unicode"
import "core:unicode/utf8"

import win "core:sys/windows"

// Font_Kind says where a Font slot came from.
Font_Kind :: enum u8 {
	System,
	Registered_File,
	Registered_Memory,
}

// Font is one DirectWrite face plus its resolved style.
// family is an owned copy (engine allocator); weight is
// the face weight in CSS units (100-900, 0 = 400); data
// is the caller-owned memory source of a registered
// memory font (never copied or freed here, as on Linux);
// path is an owned copy of a registered file path.
Font :: struct {
	kind:   Font_Kind,
	family: string,
	weight: i16,
	italic: bool,
	color:  bool,
	face:   ^Dw_Font_Face,
	file:   ^Dw_Font_File,
	data:   []u8,
	path:   string,
	index:  i32,
	failed: bool,
}

// Engine owns the DirectWrite objects, font slots and the
// glyph cache. All COM fields start nil and are created
// lazily on first text use.
Engine :: struct {
	factory:          ^Dw_Factory,
	factory2:         ^Dw_Factory2,
	fallback:         ^Dw_Font_Fallback,
	analyzer:         ^Dw_Text_Analyzer,
	system_collection: ^Dw_Font_Collection,
	mem_loader:       ^Dw_In_Memory_Font_File_Loader,
	fonts:            [dynamic]Font,
	allocator:        mem.Allocator,
	px:               i32,
	loaded:           bool,
	bold:             bool,
	dw_failed:        bool,
	default_slot:     int,
	cache:            map[Glyph_Key]Glyph,
	gray:             [dynamic]u8,
	color_pixels:     [dynamic]u32,
	shape_cache:      Shape_Cache,
	shape_fonts:      int,
	shape_line:       [dynamic]u8,
	shape_out:        [SHAPE_SCRATCH_SLOTS][dynamic]Shaped_Glyph,
	shape_out_busy:   [SHAPE_SCRATCH_SLOTS]bool,
	shape_abs:        [dynamic]Abs_Glyph,
	dw_units:         [dynamic]u16,
	dw_byte_of_unit:  [dynamic]i32,
	dw_glyph_indices: [dynamic]u16,
	dw_cluster_map:   [dynamic]u16,
	dw_text_props:    [dynamic]u16,
	dw_glyph_props:   [dynamic]u16,
	dw_advances:      [dynamic]f32,
	dw_offsets:       [dynamic]Dw_Glyph_Offset,
	dw_glyph_text:    [dynamic]i32,
	pshaped:          [PARA_SHAPE_CACHE_MAX]Para_Shape_Cache_Entry,
	pshape_tick:      u32,
	caps: [CAP_SLOTS]Cap_Slot, // capital heights of the default font by size
}

// dw_release calls Release on a COM object of any of this
// package's interface types and nils nothing (callers own
// the pointer variable).
dw_release :: proc(obj: ^$T) {
	if obj != nil {
		obj.vtbl.release(obj)
	}
}

// dw_as_factory2 releases a factory2 view through the
// factory vtable (the first slots are identical).
dw_release_factory2 :: proc(f: ^Dw_Factory2) {
	if f != nil {
		dw_release(cast(^Dw_Factory)rawptr(f))
	}
}

// dw_qi queries obj for iid; on success out holds the new
// reference (a raw pointer the caller casts and releases).
@(private, require_results)
dw_qi :: proc(obj: ^$T, iid: ^win.GUID, out: ^rawptr) -> bool {
	out^ = nil
	if obj == nil {
		return false
	}
	hr := obj.vtbl.query_interface(obj, iid, out)
	return dw_hr_ok(hr) && out^ != nil
}

// load records engine state only; the DirectWrite factory
// is created lazily on first text use, so loading an
// engine for a hidden window costs nothing.
@(require_results)
load :: proc(e: ^Engine, allocator := context.allocator) -> Error {
	if e.loaded {
		return nil
	}
	was_bold := e.bold
	e^ = {}
	e.bold = was_bold
	e.allocator = allocator
	e.px = 16
	e.default_slot = -1
	e.shape_line = make([dynamic]u8, allocator)
	for i in 0..<SHAPE_SCRATCH_SLOTS {
		e.shape_out[i] = make([dynamic]Shaped_Glyph, allocator)
	}
	e.shape_abs = make([dynamic]Abs_Glyph, allocator)
	e.dw_units = make([dynamic]u16, allocator)
	e.dw_byte_of_unit = make([dynamic]i32, allocator)
	e.dw_glyph_indices = make([dynamic]u16, allocator)
	e.dw_cluster_map = make([dynamic]u16, allocator)
	e.dw_text_props = make([dynamic]u16, allocator)
	e.dw_glyph_props = make([dynamic]u16, allocator)
	e.dw_advances = make([dynamic]f32, allocator)
	e.dw_offsets = make([dynamic]Dw_Glyph_Offset, allocator)
	e.dw_glyph_text = make([dynamic]i32, allocator)
	e.loaded = true
	return nil
}

// load_bold loads like load but defaults system fonts to
// the bold weight, as the Linux fontconfig match does.
@(require_results)
load_bold :: proc(e: ^Engine, allocator := context.allocator) -> Error {
	e.bold = true
	return load(e, allocator)
}

// dw_ensure_factory creates the shared (DWRITE_FACTORY_TYPE_SHARED)
// factory on first use. Creation failure is sticky until
// unload so a missing DirectWrite does not retry per glyph.
@(private, require_results)
dw_ensure_factory :: proc(e: ^Engine) -> Error {
	if e.factory != nil {
		return nil
	}
	if e.dw_failed {
		return Text_Error.Library_Missing
	}
	raw: rawptr
	hr := DWriteCreateFactory(DW_FACTORY_TYPE_SHARED, &Dw_IID_Factory, &raw)
	if !dw_hr_ok(hr) || raw == nil {
		e.dw_failed = true
		return Text_Error.Library_Missing
	}
	e.factory = cast(^Dw_Factory)raw
	return nil
}

// dw_ensure_factory2 queries the factory for
// IDWriteFactory2 (Windows 8+). Reports false (without
// failing the engine) when unavailable: color runs and
// system fallback then degrade, shaping still works.
@(private, require_results)
dw_ensure_factory2 :: proc(e: ^Engine) -> bool {
	if e.factory2 != nil {
		return true
	}
	if dw_ensure_factory(e) != nil {
		return false
	}
	raw: rawptr
	if !dw_qi(e.factory, &Dw_IID_Factory2, &raw) {
		return false
	}
	e.factory2 = cast(^Dw_Factory2)raw
	_ = dw_ensure_fallback(e) // best-effort; callers check e.fallback
	return true
}

// dw_ensure_fallback caches the system font fallback.
@(private, require_results)
dw_ensure_fallback :: proc(e: ^Engine) -> bool {
	if e.fallback != nil {
		return true
	}
	if e.factory2 == nil {
		return false
	}
	fb: ^Dw_Font_Fallback
	hr := e.factory2.vtbl.get_system_font_fallback(e.factory2, &fb)
	if !dw_hr_ok(hr) || fb == nil {
		return false
	}
	e.fallback = fb
	return true
}

// dw_ensure_collection caches the system font collection.
@(private, require_results)
dw_ensure_collection :: proc(e: ^Engine) -> Error {
	if err := dw_ensure_factory(e); err != nil {
		return err
	}
	if e.system_collection != nil {
		return nil
	}
	coll: ^Dw_Font_Collection
	hr := e.factory.vtbl.get_system_font_collection(e.factory, &coll, dw_bool(false))
	if !dw_hr_ok(hr) || coll == nil {
		return Text_Error.Face_Failed
	}
	e.system_collection = coll
	return nil
}

// dw_ensure_analyzer caches the text analyzer.
@(private, require_results)
dw_ensure_analyzer :: proc(e: ^Engine) -> Error {
	if err := dw_ensure_factory(e); err != nil {
		return err
	}
	if e.analyzer != nil {
		return nil
	}
	an: ^Dw_Text_Analyzer
	hr := e.factory.vtbl.create_text_analyzer(e.factory, &an)
	if !dw_hr_ok(hr) || an == nil {
		return Text_Error.Shape_Failed
	}
	e.analyzer = an
	return nil
}

// dw_release_slot releases one slot's COM references and
// owned strings.
dw_release_slot :: proc(e: ^Engine, font: ^Font) {
	dw_release(font.face)
	dw_release(font.file)
	if len(font.family) > 0 {
		delete(font.family, e.allocator)
	}
	if len(font.path) > 0 {
		delete(font.path, e.allocator)
	}
	font.family = ""
	font.path = ""
	font.face = nil
	font.file = nil
}

// unload releases every COM object and resets the engine
// to the valid zero value. Safe on a zero engine.
unload :: proc(e: ^Engine) {
	for &font in e.fonts {
		dw_release_slot(e, &font)
	}
	if e.mem_loader != nil {
		if e.factory != nil {
			e.factory.vtbl.unregister_font_file_loader(e.factory, cast(^Dw_Font_File_Loader)rawptr(e.mem_loader))
		}
		dw_release(e.mem_loader)
		e.mem_loader = nil
	}
	dw_release(e.analyzer)
	dw_release(e.fallback)
	dw_release(e.system_collection)
	dw_release_factory2(e.factory2)
	dw_release(e.factory)
	shape_cache_clear(e)
	para_shape_cache_clear(e)
	delete(e.shape_line)
	for i in 0..<SHAPE_SCRATCH_SLOTS {
		delete(e.shape_out[i])
	}
	delete(e.shape_abs)
	delete(e.dw_units)
	delete(e.dw_byte_of_unit)
	delete(e.dw_glyph_indices)
	delete(e.dw_cluster_map)
	delete(e.dw_text_props)
	delete(e.dw_glyph_props)
	delete(e.dw_advances)
	delete(e.dw_offsets)
	delete(e.dw_glyph_text)
	delete(e.cache)
	delete(e.gray)
	delete(e.color_pixels)
	delete(e.fonts)
	e^ = {}
}

// set_pixel_size records the device pixel size; DirectWrite
// faces take the em size per shaping call, so no face is
// resized here.
@(require_results)
set_pixel_size :: proc(e: ^Engine, px: i32) -> Error {
	if !e.loaded || px <= 0 {
		return Text_Error.Face_Failed
	}
	e.px = px
	return nil
}

// dw_face_metrics_at scales one face's design metrics to
// px device pixels with ceiling (ascent/descent/line
// height), matching the Linux metrics rounding.
@(private)
dw_face_metrics_at :: proc(face: ^Dw_Font_Face, px: i32) -> (ascent, descent, line_height: i32) {
	if face == nil || px <= 0 {
		return 0, 0, 0
	}
	m: Dw_Font_Metrics
	face.vtbl.get_metrics(face, &m)
	upem := i64(m.design_units_per_em)
	if upem <= 0 {
		return 0, 0, 0
	}
	scale := proc(v: i64, px_i: i64, up: i64) -> i32 {
		if v <= 0 {
			return 0
		}
		return i32((v * px_i + up - 1) / up)
	}
	a := scale(i64(m.ascent), i64(px), upem)
	d := scale(i64(m.descent), i64(px), upem)
	total := i64(m.ascent) + i64(m.descent)
	if m.line_gap > 0 {
		total += i64(m.line_gap)
	}
	h := scale(total, i64(px), upem)
	return a, d, h
}

// metrics returns the default face's ascent, positive
// descent and line height at the engine pixel size.
metrics :: proc(e: ^Engine) -> (ascent, descent, line_height: i32) {
	if !e.loaded {
		return 0, 0, 0
	}
	slot := dw_ensure_default_slot(e)
	if slot < 0 {
		return 0, 0, 0
	}
	return dw_face_metrics_at(e.fonts[slot].face, e.px)
}

// cap_height returns the default face's capital height in the unit and
// scale of metrics: DWRITE_FONT_METRICS capHeight, else the height of
// "H". It is kept per size.
cap_height :: proc(e: ^Engine) -> i32 {
	if !e.loaded || e.px <= 0 {
		return 0
	}
	slot_of := &e.caps[e.px & (CAP_SLOTS - 1)]
	if slot_of.px == e.px {
		return slot_of.height
	}
	slot := dw_ensure_default_slot(e)
	if slot < 0 {
		return 0
	}
	face := e.fonts[slot].face
	if face == nil {
		return 0
	}
	m: Dw_Font_Metrics
	face.vtbl.get_metrics(face, &m)
	units := i64(m.cap_height)
	if units == 0 {
		letter: u32 = 'H'
		glyph: u16
		g: Dw_Glyph_Metrics
		if dw_hr_ok(face.vtbl.get_glyph_indices(face, &letter, 1, &glyph)) && glyph != 0 &&
		   dw_hr_ok(face.vtbl.get_design_glyph_metrics(face, &glyph, 1, &g, dw_bool(false))) {
			units = max(0, i64(g.vertical_origin_y) - i64(g.top_side_bearing))
		}
	}
	upem := i64(m.design_units_per_em)
	if upem <= 0 {
		return 0
	}
	slot_of^ = {e.px, i32((units * i64(e.px) + upem / 2) / upem)}
	return slot_of.height
}

// font_home_weight is the weight a slot shapes at when no
// styled weight applies (its face weight, else 400).
@(private)
font_home_weight :: proc(font: Font) -> i16 {
	return font.weight if font.weight > 0 else 400
}

// dw_engine_weight is the system-matching weight for the
// one-line path (700 for a bold engine, else 400).
@(private)
dw_engine_weight :: proc(e: ^Engine) -> i16 {
	return 700 if e.bold else 400
}

// dw_probe_color reports whether a face is a color font
// through IDWriteFontFace2 when available.
@(private)
dw_probe_color :: proc(face: ^Dw_Font_Face) -> bool {
	if face == nil {
		return false
	}
	raw: rawptr
	if !dw_qi(face, &Dw_IID_FontFace2, &raw) {
		return false
	}
	f2 := cast(^Dw_Font_Face2)raw
	color := f2.vtbl.is_color_font(f2) != win.BOOL(false)
	dw_release(cast(^Dw_Font_Face)rawptr(f2))
	return color
}

// dw_localized_first reads localized string 0 of names as
// an owned UTF-8 copy with allocator ("" on failure).
@(private, require_results)
dw_localized_first :: proc(names: ^Dw_Localized_Strings, allocator: runtime.Allocator) -> string {
	if names == nil || names.vtbl.get_count(names) == 0 {
		dw_release(names)
		return ""
	}
	length: u32
	out := ""
	defer dw_release(names)
	if !dw_hr_ok(names.vtbl.get_string_length(names, 0, &length)) {
		return ""
	}
	buf, merr := make([]u16, int(length) + 1, allocator)
	if merr != nil {
		return ""
	}
	defer delete(buf, allocator)
	if !dw_hr_ok(names.vtbl.get_string(names, 0, raw_data(buf), u32(len(buf)))) {
		return ""
	}
	s, cerr := dw_utf16_to_utf8(buf[:int(length)], allocator)
	if cerr != nil {
		return ""
	}
	out = s
	return out
}

// dw_append_slot appends font and returns its index, or
// -1 on allocation failure (the caller keeps ownership of
// the COM references in font on failure).
@(private, require_results)
dw_append_slot :: proc(e: ^Engine, font: Font) -> int {
	slot := len(e.fonts)
	if appended := append(&e.fonts, font); appended == 0 {
		return -1
	}
	return slot
}

// dw_slot_from_font turns an owned IDWriteFont reference
// into a slot (consuming the reference): creates the face,
// reads weight/style/family, probes color. Returns -1 on
// failure after releasing the font.
@(private, require_results)
dw_slot_from_font :: proc(e: ^Engine, kind: Font_Kind, font: ^Dw_Font) -> int {
	if font == nil {
		return -1
	}
	weight := i16(font.vtbl.get_weight(font))
	italic := font.vtbl.get_style(font) == DW_FONT_STYLE_ITALIC || font.vtbl.get_style(font) == DW_FONT_STYLE_OBLIQUE
	family := ""
	fam: ^Dw_Font_Family
	if dw_hr_ok(font.vtbl.get_font_family(font, &fam)) && fam != nil {
		names: ^Dw_Localized_Strings
		if dw_hr_ok(fam.vtbl.get_family_names(fam, &names)) {
			family = dw_localized_first(names, e.allocator)
		}
		dw_release(fam)
	}
	face: ^Dw_Font_Face
	hr := font.vtbl.create_font_face(font, &face)
	dw_release(font)
	if !dw_hr_ok(hr) || face == nil {
		if len(family) > 0 {
			delete(family, e.allocator)
		}
		return -1
	}
	slot_font := Font {
		kind = kind, family = family, weight = weight, italic = italic,
		color = dw_probe_color(face), face = face,
	}
	slot := dw_append_slot(e, slot_font)
	if slot < 0 {
		dw_release(face)
		if len(family) > 0 {
			delete(family, e.allocator)
		}
	}
	return slot
}

// dw_query_system_slot resolves (family, weight, italic)
// in the system collection through FindFamilyName +
// GetFirstMatchingFont, reusing a slot with the same
// family/weight/italic when one exists. An empty family
// means the default ("Segoe UI", else family 0). Returns
// -1 when the collection cannot answer.
@(private, require_results)
dw_query_system_slot :: proc(e: ^Engine, family: string, weight: i16, italic: bool) -> int {
	if dw_ensure_collection(e) != nil {
		return -1
	}
	want := weight if weight > 0 else 400
	for &font, i in e.fonts {
		if font.kind != .System || font.failed {
			continue
		}
		name_match := len(family) == 0 || fold_eq(font.family, family)
		if name_match && font_home_weight(font) == want && font.italic == italic {
			return i
		}
	}
	fam := family
	if len(fam) == 0 {
		fam = "Segoe UI"
	}
	fam16, ferr := dw_utf8_to_utf16(fam, context.temp_allocator)
	if ferr != nil {
		return -1
	}
	defer delete(fam16, context.temp_allocator)
	dw_family: ^Dw_Font_Family
	index: u32
	exists: win.BOOL
	coll := e.system_collection
	found := dw_hr_ok(coll.vtbl.find_family_name(coll, raw_data(fam16), &index, &exists)) && exists != win.BOOL(false)
	if found {
		if !dw_hr_ok(coll.vtbl.get_font_family(coll, index, &dw_family)) {
			dw_family = nil
		}
	}
	if dw_family == nil {
		if len(family) > 0 {
			return -1
		}
		if !dw_hr_ok(coll.vtbl.get_font_family(coll, 0, &dw_family)) || dw_family == nil {
			return -1
		}
	}
	style := DW_FONT_STYLE_ITALIC if italic else DW_FONT_STYLE_NORMAL
	font: ^Dw_Font
	hr := dw_family.vtbl.get_first_matching_font(dw_family, u32(want), DW_FONT_STRETCH_NORMAL, style, &font)
	dw_release(dw_family)
	if !dw_hr_ok(hr) || font == nil {
		return -1
	}
	return dw_slot_from_font(e, .System, font)
}

// dw_ensure_default_slot creates/reuses the default face.
@(private, require_results)
dw_ensure_default_slot :: proc(e: ^Engine) -> int {
	if e.default_slot >= 0 && e.default_slot < len(e.fonts) && e.fonts[e.default_slot].face != nil {
		return e.default_slot
	}
	slot := dw_query_system_slot(e, "", dw_engine_weight(e), false)
	if slot >= 0 {
		e.default_slot = slot
	}
	return slot
}

// slot_covers reports whether a slot's face has a glyph
// for r (glyph index 0 is .notdef and does not count).
@(private, require_results)
slot_covers :: proc(e: ^Engine, index: int, r: rune) -> bool {
	if index < 0 || index >= len(e.fonts) {
		return false
	}
	face := e.fonts[index].face
	if face == nil || e.fonts[index].failed {
		return false
	}
	codepoint: u32 = u32(r)
	glyph: u16
	hr := face.vtbl.get_glyph_indices(face, &codepoint, 1, &glyph)
	return dw_hr_ok(hr) && glyph != 0
}

// dw_is_combining reports runes that stay with the
// previous font slot (mirrors choose_font on Linux).
@(private)
dw_is_combining :: proc(r: rune) -> bool {
	return unicode.is_nonspacing_mark(r) ||
		unicode.is_spacing_mark(r) ||
		unicode.is_enclosing_mark(r) ||
		r == 0x200c ||
		r == 0x200d ||
		(r >= 0xfe00 && r <= 0xfe0f)
}

// choose_font picks a slot for r at the engine weight:
// combining marks keep the previous slot, color fonts
// win for emoji runs, then any covering slot, then a
// MapCharacters/system-scan fallback slot, then the
// default slot (whose .notdef glyph still draws).
@(private)
choose_font :: proc(e: ^Engine, r, next: rune, previous: int) -> int {
	return dw_choose_font_weighted(e, r, next, previous, dw_engine_weight(e), false)
}

// dw_choose_font_weighted is choose_font at a requested
// weight/italic (the styled fallback chain).
@(private)
dw_choose_font_weighted :: proc(e: ^Engine, r, next: rune, previous: int, weight: i16, italic: bool) -> int {
	if previous >= 0 && dw_is_combining(r) {
		return previous
	}
	emoji := (r >= 0x1f000 && r <= 0x1faff) || next == 0xfe0f
	if emoji {
		for &font, i in e.fonts {
			if font.color && slot_covers(e, i, r) {
				return i
			}
		}
	}
	for &font, i in e.fonts {
		_ = font
		if slot_covers(e, i, r) {
			return i
		}
	}
	slot := dw_find_system_covering(e, r, weight, italic, emoji)
	if slot >= 0 {
		return slot
	}
	return dw_ensure_default_slot(e)
}

// dw_find_system_covering finds a system face covering r:
// first IDWriteFontFallback.MapCharacters over the single
// rune (which knows the platform emoji and script fonts),
// then a family scan with HasCharacter. With prefer_color
// a color face wins when one exists; otherwise the first
// covering face is returned. New faces become slots.
@(private, require_results)
dw_find_system_covering :: proc(e: ^Engine, r: rune, weight: i16, italic: bool, prefer_color: bool) -> int {
	if dw_ensure_collection(e) != nil {
		return -1
	}
	want := weight if weight > 0 else 400
	candidate := -1
	if dw_ensure_factory2(e) && e.fallback != nil {
		slot := dw_map_characters_slot(e, r, want, italic)
		if slot >= 0 && slot_covers(e, slot, r) {
			if !prefer_color || e.fonts[slot].color {
				return slot
			}
			candidate = slot
		}
	}
	if candidate >= 0 && !prefer_color {
		return candidate
	}
	scan := dw_scan_system_covering(e, r, want, italic, prefer_color)
	if scan >= 0 {
		return scan
	}
	return candidate
}

// dw_map_characters_slot resolves one rune through
// MapCharacters against the default family and returns
// the mapped font as a slot (-1 when unavailable). The
// mapped font is deduplicated by (family, weight, italic)
// against existing system slots inside dw_slot_from_font
// callers: a duplicate slot is harmless but wasteful, so
// check here first by family name after creation is too
// late; instead reuse any covering system slot first.
@(private, require_results)
dw_map_characters_slot :: proc(e: ^Engine, r: rune, weight: i16, italic: bool) -> int {
	for &font, i in e.fonts {
		_ = font
		if font_home_weight(e.fonts[i]) == weight && e.fonts[i].italic == italic && slot_covers(e, i, r) {
			return i
		}
	}
	default_slot := dw_ensure_default_slot(e)
	base_family := "Segoe UI"
	if default_slot >= 0 && len(e.fonts[default_slot].family) > 0 {
		base_family = e.fonts[default_slot].family
	}
	rune16_buf: [2]u16
	n16 := dw_rune_to_utf16(r, rune16_buf[:])
	rune16 := rune16_buf[:n16]
	fam16, ferr := dw_utf8_to_utf16(base_family, context.temp_allocator)
	if ferr != nil {
		return -1
	}
	defer delete(fam16, context.temp_allocator)
	source, serr := dw_make_analysis_source(rune16, false, e.allocator)
	if serr != nil {
		return -1
	}
	defer dw_source_release(dw_source_iface(source))
	style := DW_FONT_STYLE_ITALIC if italic else DW_FONT_STYLE_NORMAL
	mapped_len: u32
	mapped: ^Dw_Font
	scale: f32
	hr := e.fallback.vtbl.map_characters(
		e.fallback, dw_source_iface(source), 0, u32(n16), e.system_collection,
		raw_data(fam16), u32(weight), style, DW_FONT_STRETCH_NORMAL,
		&mapped_len, &mapped, &scale,
	)
	if !dw_hr_ok(hr) || mapped == nil {
		return -1
	}
	return dw_slot_from_font(e, .System, mapped)
}

// dw_scan_system_covering walks system families in order
// and returns the first matching font covering r (a
// color font when prefer_color and one is found).
@(private, require_results)
dw_scan_system_covering :: proc(e: ^Engine, r: rune, weight: i16, italic: bool, prefer_color: bool) -> int {
	coll := e.system_collection
	if coll == nil {
		return -1
	}
	count := coll.vtbl.get_font_family_count(coll)
	style := DW_FONT_STYLE_ITALIC if italic else DW_FONT_STYLE_NORMAL
	candidate := -1
	for fi: u32 = 0; fi < count; fi += 1 {
		family: ^Dw_Font_Family
		if !dw_hr_ok(coll.vtbl.get_font_family(coll, fi, &family)) || family == nil {
			continue
		}
		font: ^Dw_Font
		hr := family.vtbl.get_first_matching_font(family, u32(weight), DW_FONT_STRETCH_NORMAL, style, &font)
		dw_release(family)
		if !dw_hr_ok(hr) || font == nil {
			continue
		}
		exists: win.BOOL
		hhr := font.vtbl.has_character(font, u32(r), &exists)
		if dw_hr_ok(hhr) && exists != win.BOOL(false) {
			slot := dw_slot_from_font(e, .System, font) // consumes font
			if slot >= 0 {
				if !prefer_color || e.fonts[slot].color {
					return slot
				}
				if candidate < 0 {
					candidate = slot
				}
				continue
			}
			continue
		}
		dw_release(font)
	}
	return candidate
}

// dw_slot_for_rune_text is a small helper kept for the
// shaping entry points: the first rune of s.
@(private)
dw_first_rune :: proc(s: string) -> rune {
	if len(s) == 0 {
		return 0
	}
	r, _ := utf8.decode_rune_in_string(s)
	return r
}
