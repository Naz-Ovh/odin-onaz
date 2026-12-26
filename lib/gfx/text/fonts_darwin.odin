package text

import "core:mem"
import "core:unicode"
import "core:unicode/utf8"

import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"

import CT "core:sys/darwin/CoreText"

// CoreText engine: lazy system-font slots with per-rune
// fallback through CTFontCreateForString (the platform
// cascade list does the covering-font search CoreText was
// built for), metrics, and pixel-size state. Mirrors
// fonts_windows.odin: the zero Engine is valid, nothing is
// created until the first proc that needs text (load only
// records state), and slots are retained CTFontRefs kept
// until unload.

// Font_Kind says where a Font slot came from.
Font_Kind :: enum u8 {
	System,
	Registered_File,
	Registered_Memory,
}

// Font is one CoreText face plus its resolved style.
// family is an owned copy (engine allocator); weight is
// the face weight in CSS units (100-900, 0 = 400); data
// is the caller-owned memory source of a registered
// memory font (never copied or freed here, as on the
// other backends); path is an owned copy of a registered
// file path; url is the retained CFURL of a file
// registration (released at unload).
Font :: struct {
	kind:   Font_Kind,
	family: string,
	weight: i16,
	italic: bool,
	color:  bool,
	face:   CT.FontRef,
	url:    rawptr,
	data:   []u8,
	path:   string,
	index:  i32,
	failed: bool,
}

// Engine owns the font slots and glyph caches. All CF
// fields start nil and are created lazily on first text
// use.
Engine :: struct {
	fonts:         [dynamic]Font,
	allocator:     mem.Allocator,
	px:            i32,
	loaded:        bool,
	bold:          bool,
	default_slot:  int,
	cache:         map[Glyph_Key]Glyph,
	gray:          [dynamic]u8,
	color_pixels:  [dynamic]u32,
	shape_cache:      Shape_Cache,
	shape_fonts:      int,
	shape_line:       [dynamic]u8,
	shape_out:        [SHAPE_SCRATCH_SLOTS][dynamic]Shaped_Glyph,
	shape_out_busy:   [SHAPE_SCRATCH_SLOTS]bool,
	ct_byte_of_unit:  [dynamic]i32,
	ct_units:         [dynamic]u16,
	ct_glyphs:        [dynamic]CG.Glyph,
	ct_positions:     [dynamic]CG.Point,
	ct_advances:      [dynamic]CG.Size,
	ct_indices:       [dynamic]CF.Index,
	pshaped:          [PARA_SHAPE_CACHE_MAX]Para_Shape_Cache_Entry,
	pshape_tick:      u32,
	caps: [CAP_SLOTS]Cap_Slot, // capital heights of the default font by size
}

// load records engine state only; the default face is
// created lazily on first text use, so loading an engine
// for a hidden window costs nothing.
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
	e.ct_byte_of_unit = make([dynamic]i32, allocator)
	e.ct_units = make([dynamic]u16, allocator)
	e.ct_glyphs = make([dynamic]CG.Glyph, allocator)
	e.ct_positions = make([dynamic]CG.Point, allocator)
	e.ct_advances = make([dynamic]CG.Size, allocator)
	e.ct_indices = make([dynamic]CF.Index, allocator)
	e.loaded = true
	return nil
}

// load_bold loads like load but defaults system fonts to
// the bold weight, as on the other backends.
@(require_results)
load_bold :: proc(e: ^Engine, allocator := context.allocator) -> Error {
	e.bold = true
	return load(e, allocator)
}

// release_slot releases one slot's CF objects and owned
// strings.
release_slot :: proc(e: ^Engine, font: ^Font) {
	ct_font_release(font.face)
	if font.url != nil {
		cf_release(font.url)
	}
	if len(font.family) > 0 {
		delete(font.family, e.allocator)
	}
	if len(font.path) > 0 {
		delete(font.path, e.allocator)
	}
	font.family = ""
	font.path = ""
	font.face = nil
	font.url = nil
}

// unload releases every font and resets the engine to the
// valid zero value. Safe on a zero engine.
unload :: proc(e: ^Engine) {
	for &font in e.fonts {
		release_slot(e, &font)
	}
	shape_cache_clear(e)
	para_shape_cache_clear(e)
	delete(e.shape_line)
	for i in 0..<SHAPE_SCRATCH_SLOTS {
		delete(e.shape_out[i])
	}
	delete(e.ct_byte_of_unit)
	delete(e.ct_units)
	delete(e.ct_glyphs)
	delete(e.ct_positions)
	delete(e.ct_advances)
	delete(e.ct_indices)
	delete(e.cache)
	delete(e.gray)
	delete(e.color_pixels)
	delete(e.fonts)
	e^ = {}
}

// set_pixel_size records the device pixel size; CoreText
// faces are copied at the em size per shaping call, so no
// face is resized here.
@(require_results)
set_pixel_size :: proc(e: ^Engine, px: i32) -> Error {
	if !e.loaded || px <= 0 {
		return Text_Error.Face_Failed
	}
	e.px = px
	return nil
}

// ct_face_metrics_at reads one face's ascent/descent/line
// height at px (CTFontGetAscent/Descent/Leading scaled by
// px/size, ceiling like the other backends).
@(private)
ct_face_metrics_at :: proc(face: CT.FontRef, px: i32) -> (ascent, descent, line_height: i32) {
	if face == nil || px <= 0 {
		return 0, 0, 0
	}
	size := f64(CT.FontGetSize(face))
	if !(size > 0) {
		size = f64(px)
	}
	scale := f64(px) / size
	ceil_i := proc(v: f64) -> i32 {
		if v <= 0 {
			return 0
		}
		i := i32(v)
		if f64(i) < v {
			i += 1
		}
		return i
	}
	a := ceil_i(f64(CT.FontGetAscent(face)) * scale)
	d := ceil_i(f64(CT.FontGetDescent(face)) * scale)
	lead := ceil_i(f64(CT.FontGetLeading(face)) * scale)
	return a, d, a + d + lead
}

// metrics returns the default face's ascent, positive
// descent and line height at the engine pixel size.
metrics :: proc(e: ^Engine) -> (ascent, descent, line_height: i32) {
	if !e.loaded {
		return 0, 0, 0
	}
	slot := ct_ensure_default_slot(e)
	if slot < 0 {
		return 0, 0, 0
	}
	return ct_face_metrics_at(e.fonts[slot].face, e.px)
}

// cap_height returns the default face's capital height in the unit and
// scale of metrics: CTFontGetCapHeight, else the height of "H". It is
// kept per size.
cap_height :: proc(e: ^Engine) -> i32 {
	if !e.loaded || e.px <= 0 {
		return 0
	}
	slot_of := &e.caps[e.px & (CAP_SLOTS - 1)]
	if slot_of.px == e.px {
		return slot_of.height
	}
	slot := ct_ensure_default_slot(e)
	if slot < 0 {
		return 0
	}
	face := e.fonts[slot].face
	if face == nil {
		return 0
	}
	size := f64(CT.FontGetSize(face))
	if !(size > 0) {
		size = f64(e.px)
	}
	height := f64(CT.FontGetCapHeight(face))
	if !(height > 0) {
		letter := CF.UniChar('H')
		glyph: CG.Glyph
		if CT.FontGetGlyphsForCharacters(face, &letter, &glyph, 1) {
			box := CT.FontGetBoundingRectsForGlyphs(face, .Default, &glyph, nil, 1)
			height = f64(box.origin.y + box.size.height)
		}
	}
	slot_of^ = {e.px, i32(max(0, height) * f64(e.px) / size + 0.5)}
	return slot_of.height
}

// font_home_weight is the weight a slot shapes at when no
// styled weight applies (its face weight, else 400).
@(private)
font_home_weight :: proc(font: Font) -> i16 {
	return font.weight if font.weight > 0 else 400
}

// ct_engine_weight is the system-matching weight for the
// one-line path (700 for a bold engine, else 400).
@(private)
ct_engine_weight :: proc(e: ^Engine) -> i16 {
	return 700 if e.bold else 400
}

// ct_append_slot appends font and returns its index, or -1
// on allocation failure (the caller keeps ownership of
// the CF references in font on failure).
@(private, require_results)
ct_append_slot :: proc(e: ^Engine, font: Font) -> int {
	slot := len(e.fonts)
	if appended := append(&e.fonts, font); appended == 0 {
		return -1
	}
	return slot
}

// dup_str copies s with allocator (same helper as the
// Windows backend).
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

// fold_eq compares two strings with ASCII case folding
// (same helper as the Windows backend).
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

// ct_slot_from_font turns an owned CTFontRef (consuming
// the reference) into a slot: reads weight/italic/family,
// probes colour. Returns -1 on failure after releasing.
@(private, require_results)
ct_slot_from_font :: proc(e: ^Engine, kind: Font_Kind, font: CT.FontRef) -> int {
	if font == nil {
		return -1
	}
	weight, italic := font_traits_weight_italic(font)
	family := ""
	if fam, ferr := font_family_name(font, e.allocator); ferr == nil {
		family = fam
	}
	slot_font := Font{
		kind = kind, family = family, weight = weight, italic = italic,
		color = font_is_color(font), face = font,
	}
	slot := ct_append_slot(e, slot_font)
	if slot < 0 {
		ct_font_release(font)
		if len(family) > 0 {
			delete(family, e.allocator)
		}
	}
	return slot
}

// ct_find_slot_covering reuses an existing slot whose face
// covers r at the wanted weight/italic, or -1.
@(private, require_results)
ct_find_slot_covering :: proc(e: ^Engine, r: rune, weight: i16, italic: bool, prefer_color: bool) -> int {
	best := -1
	best_score := 1 << 30
	for &font, i in e.fonts {
		_ = font
		if !font_covers_rune(e.fonts[i].face, r) {
			continue
		}
		if prefer_color && !e.fonts[i].color {
			continue
		}
		score := style_score_darwin(weight, italic, font_home_weight(e.fonts[i]), e.fonts[i].italic)
		if score < best_score {
			best_score = score
			best = i
		}
	}
	return best
}

// ct_cascade_slot resolves r through the CoreText cascade
// (CTFontCreateForString over the default face, the
// platform fallback the header documents for exactly
// this), then styled to weight/italic, as a slot.
@(private, require_results)
ct_cascade_slot :: proc(e: ^Engine, r: rune, weight: i16, italic: bool, prefer_color: bool) -> int {
	base_slot := ct_ensure_default_slot(e)
	if base_slot < 0 {
		return -1
	}
	base := e.fonts[base_slot].face
	if base == nil {
		return -1
	}
	// One-rune CFString for the cascade query.
	units: [2]u16
	n := 0
	if r >= 0x10000 {
		hi := u32(0xD800 + ((u32(r) - 0x10000) >> 10))
		lo := u32(0xDC00 + ((u32(r) - 0x10000) & 0x3FF))
		units[0] = u16(hi)
		units[1] = u16(lo)
		n = 2
	} else {
		units[0] = u16(r)
		n = 1
	}
	cf_str := CF_StringCreateWithCharacters(nil, raw_data(units[:]), CF.Index(n))
	if cf_str == nil {
		return -1
	}
	defer cf_release(cf_str)
	found := CT.FontCreateForString(base, cf_str, CF.Range{0, CF.Index(n)})
	if found == nil {
		return -1
	}
	styled := make_font_with_traits(found, e.px, weight, italic, "")
	ct_font_release(found)
	if styled == nil {
		return -1
	}
	if prefer_color && !font_is_color(styled) && !font_covers_rune(styled, r) {
		ct_font_release(styled)
		return -1
	}
	// Deduplicate by PostScript name + weight/italic.
	if existing := ct_find_named_slot(e, styled); existing >= 0 {
		ct_font_release(styled)
		return existing
	}
	return ct_slot_from_font(e, .System, styled)
}

// ct_find_named_slot matches a face by PostScript name
// against existing system slots (created faces are
// indistinguishable otherwise).
@(private, require_results)
ct_find_named_slot :: proc(e: ^Engine, face: CT.FontRef) -> int {
	name, nerr := font_postscript_name(face, context.temp_allocator)
	if nerr != nil || len(name) == 0 {
		return -1
	}
	for &font, i in e.fonts {
		_ = font
		if font.kind != .System {
			continue
		}
		existing, eerr := font_postscript_name(e.fonts[i].face, context.temp_allocator)
		if eerr == nil && existing == name {
			return i
		}
	}
	return -1
}

// ct_ensure_default_slot creates/reuses the default face.
@(private, require_results)
ct_ensure_default_slot :: proc(e: ^Engine) -> int {
	if e.default_slot >= 0 && e.default_slot < len(e.fonts) && e.fonts[e.default_slot].face != nil {
		return e.default_slot
	}
	face := default_slot_font(e.px, e.bold)
	if face == nil {
		return -1
	}
	slot := ct_slot_from_font(e, .System, face)
	if slot >= 0 {
		e.default_slot = slot
	}
	return slot
}

// slot_covers reports whether a slot's face has a glyph
// for r.
@(private, require_results)
slot_covers :: proc(e: ^Engine, index: int, r: rune) -> bool {
	if index < 0 || index >= len(e.fonts) {
		return false
	}
	face := e.fonts[index].face
	if face == nil || e.fonts[index].failed {
		return false
	}
	return font_covers_rune(face, r)
}

// ct_is_combining reports runes that stay with the
// previous font slot (mirrors the other backends).
@(private)
ct_is_combining :: proc(r: rune) -> bool {
	return unicode.is_nonspacing_mark(r) ||
		unicode.is_spacing_mark(r) ||
		unicode.is_enclosing_mark(r) ||
		r == 0x200c ||
		r == 0x200d ||
		(r >= 0xfe00 && r <= 0xfe0f)
}

// choose_font picks a slot for r at the engine weight:
// combining marks keep the previous slot, colour fonts
// win for emoji runs, then any covering slot, then the
// CoreText cascade, then the default slot (whose .notdef
// glyph still draws).
@(private)
choose_font :: proc(e: ^Engine, r, next: rune, previous: int) -> int {
	return ct_choose_font_weighted(e, r, next, previous, ct_engine_weight(e), false, "")
}

// ct_choose_font_weighted is choose_font at a requested
// weight/italic/family (the styled fallback chain when
// family is empty).
@(private, require_results)
ct_choose_font_weighted :: proc(e: ^Engine, r, next: rune, previous: int, weight: i16, italic: bool, family: string) -> int {
	if previous >= 0 && ct_is_combining(r) {
		return previous
	}
	emoji := (r >= 0x1f000 && r <= 0x1faff) || next == 0xfe0f
	if emoji {
		if slot := ct_find_slot_covering(e, r, weight, italic, true); slot >= 0 {
			return slot
		}
	}
	_ = family
	if slot := ct_find_slot_covering(e, r, weight, italic, false); slot >= 0 {
		return slot
	}
	if slot := ct_cascade_slot(e, r, weight, italic, emoji); slot >= 0 && slot_covers(e, slot, r) {
		return slot
	}
	return ct_ensure_default_slot(e)
}

// dw_first_rune analogue: the first rune of s.
@(private)
ct_first_rune :: proc(s: string) -> rune {
	if len(s) == 0 {
		return 0
	}
	r, _ := utf8.decode_rune_in_string(s)
	return r
}

// CF_StringCreateWithCharacters is
// CFStringCreateWithCharacters (<CoreFoundation/CFString.h>);
// bound in core as StringCreateWithCharacters - aliased
// here so call sites read like the header used elsewhere
// in this backend.
@(private, require_results)
CF_StringCreateWithCharacters :: proc(alloc: CF.AllocatorRef, chars: ^CF.UniChar, numChars: CF.Index) -> CF.StringRef {
	return CF.StringCreateWithCharacters(alloc, chars, numChars)
}

