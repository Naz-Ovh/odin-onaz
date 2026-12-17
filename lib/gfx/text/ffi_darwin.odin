package text

import cffi "core:c"

import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"

// FFI declarations the shipped bindings lack. Odin's
// core:sys/darwin/CoreText + CoreGraphics already bind
// CTFontCreateWithName/CTFontCreateWithFontDescriptor/
// CTFontCreateForString, CTLineCreateWithAttributedString,
// CTRunGetGlyphs/GetPositions/GetAdvances/GetStringIndices,
// CTFontGetGlyphsForCharacters, CTFontManagerRegister*
// (URLs and graphics fonts), CGBitmapContextCreate and
// CTFontDrawGlyphs; the backend calls those by their
// generated names. Missing there (declared here, each
// citing its Apple header):
//   <CoreText/CTFont.h>      CTFontCopyPostScriptName is
//                            bound; CTFontGetSymbolicTraits
//                            is bound. What is missing is a
//                            CGFont (graphics font) bridge
//                            for memory registration:
//                            CGFontCreateWithDataProvider
//                            is bound in CoreGraphics.
//   <CoreGraphics/CGContext.h> CGContextSetRGBFillColor is
//                            bound; the colour-emoji probe
//                            (CTFontHasTable 'COLR'/'sbix')
//                            is bound in CoreText.
// So this file carries only the small glue the engine
// needs repeatedly: CF string/URL creation from Odin
// strings, attributed-string construction with one font
// attribute, and CF release helpers. Header names are
// cited inline.

// cf_string_from_utf8 copies s into a new CFString
// (<CoreFoundation/CFString.h>: CFStringCreateWithBytes).
// Caller releases.
@(private, require_results)
cf_string_from_utf8 :: proc(s: string) -> CF.StringRef {
	if len(s) == 0 {
		return CF.StringCreateWithBytes(nil, nil, 0, CF.StringEncoding(4), false)
	}
	return CF.StringCreateWithBytes(nil, raw_data(transmute([]byte)s), CF.Index(len(s)), CF.StringEncoding(4), false)
}

// cf_string_from_cstring_path makes a CFString for a file URL
// path (<CoreFoundation/CFURL.h> callers then use
// CFURLCreateWithFileSystemPath).
@(private, require_results)
cf_url_from_path :: proc(path: string) -> CF.URLRef {
	s := cf_string_from_utf8(path)
	if s == nil {
		return nil
	}
	defer CF.Release(cast(CF.TypeRef)s)
	return CF.URLCreateWithFileSystemPath(nil, s, .POSIXPathStyle, false)
}

// attributed_string_with_font builds a mutable attributed
// string over text (UTF-8) carrying one font attribute
// (<CoreFoundation/CFAttributedString.h>:
// CFAttributedStringCreateMutable +
// CFAttributedStringSetAttribute with kCTFontAttributeName
// from <CoreText/CTFont.h>). Caller releases both the
// string and the attributes dict values stay retained by
// the string.
@(private, require_results)
attributed_string_with_font :: proc(text: string, font: CT.FontRef) -> CF.MutableAttributedStringRef {
	s := cf_string_from_utf8(text)
	if s == nil {
		return nil
	}
	defer CF.Release(cast(CF.TypeRef)s)
	out := CF.AttributedStringCreateMutable(nil, CF.Index(utf16_units_for_text(text)))
	if out == nil {
		return nil
	}
	CF.AttributedStringReplaceString(out, CF.Range{0, 0}, s)
	if font != nil {
		length := CF.AttributedStringGetLength(out)
		if length > 0 {
			CF.AttributedStringSetAttribute(out, CF.Range{0, length}, CT.kFontAttributeName, cast(CF.TypeRef)font)
		}
	}
	return out
}

// cf_release releases any CF type (thin alias so call
// sites read like the headers).
@(private)
cf_release :: proc(v: rawptr) {
	if v != nil {
		CF.Release(v)
	}
}

// ct_font_release releases a CTFontRef.
@(private)
ct_font_release :: proc(font: CT.FontRef) {
	if font != nil {
		CF.Release(cast(CF.TypeRef)font)
	}
}

// ct_line_release releases a CTLineRef.
@(private)
ct_line_release :: proc(line: CT.LineRef) {
	if line != nil {
		CF.Release(cast(CF.TypeRef)line)
	}
}

// cg_context_release releases a CGContextRef.
@(private)
cg_context_release :: proc(ctx: CG.ContextRef) {
	if ctx != nil {
		CF.Release(cast(CF.TypeRef)ctx)
	}
}

// glyph_count helpers over CTRun arrays.
@(private, require_results)
run_glyph_count :: proc(run: CT.RunRef) -> int {
	if run == nil {
		return 0
	}
	return int(CT.RunGetGlyphCount(run))
}

@(private, require_results)
run_string_range :: proc(run: CT.RunRef) -> CF.Range {
	if run == nil {
		return {}
	}
	return CT.RunGetStringRange(run)
}

// font_postscript_name copies a font's PostScript name as
// an Odin string (temp allocator; "" on failure).
@(private, require_results)
font_postscript_name :: proc(font: CT.FontRef, allocator := context.temp_allocator) -> (string, Error) {
	if font == nil {
		return "", Text_Error.Face_Failed
	}
	name := CT.FontCopyPostScriptName(font)
	if name == nil {
		return "", Text_Error.Face_Failed
	}
	defer cf_release(name)
	length := int(CF.StringGetLength(name))
	if length <= 0 {
		return "", nil
	}
	buf, merr := make([]u16, length, allocator)
	if merr != nil {
		return "", merr
	}
	defer delete(buf, allocator)
	CF.StringGetCharacters(name, CF.Range{0, CF.Index(length)}, raw_data(buf))
	dst, derr := make([]u8, length*3 + 1, allocator)
	if derr != nil {
		return "", derr
	}
	n := utf16_to_utf8_darwin(dst, buf)
	out := make([]u8, n, allocator)
	if out == nil && n > 0 {
		delete(dst, allocator)
		return "", Text_Error.Face_Failed
	}
	copy(out, dst[:n])
	delete(dst, allocator)
	return string(out), nil
}

// font_family_name is font_postscript_name for the family.
@(private, require_results)
font_family_name :: proc(font: CT.FontRef, allocator := context.temp_allocator) -> (string, Error) {
	if font == nil {
		return "", Text_Error.Face_Failed
	}
	name := CT.FontCopyFamilyName(font)
	if name == nil {
		return "", Text_Error.Face_Failed
	}
	defer cf_release(name)
	length := int(CF.StringGetLength(name))
	if length <= 0 {
		return "", nil
	}
	buf, merr := make([]u16, length, allocator)
	if merr != nil {
		return "", merr
	}
	defer delete(buf, allocator)
	CF.StringGetCharacters(name, CF.Range{0, CF.Index(length)}, raw_data(buf))
	dst, derr := make([]u8, length*3 + 1, allocator)
	if derr != nil {
		return "", derr
	}
	n := utf16_to_utf8_darwin(dst, buf)
	out := make([]u8, n, allocator)
	if out == nil && n > 0 {
		delete(dst, allocator)
		return "", Text_Error.Face_Failed
	}
	copy(out, dst[:n])
	delete(dst, allocator)
	return string(out), nil
}

// font_is_color reports whether a face carries colour
// glyph tables (COLR/CPAL or sbix/CBDT), which is how the
// engine prefers colour emoji faces (mirrors the Windows
// IDWriteFontFace2::IsColorFont probe). Table tags are
// OSTypes from <CoreText/CTFont.h> (CTFontCopyTable).
@(private, require_results)
font_is_color :: proc "contextless" (font: CT.FontRef) -> bool {
	if font == nil {
		return false
	}
	// 'COLR' = 0x434F4C52, 'CPAL' = 0x4350414C,
	// 'sbix' = 0x73626978, 'CBDT' = 0x43424454.
	tags := [4]u32{0x434F4C52, 0x4350414C, 0x73626978, 0x43424454}
	for t in tags {
		if CT.FontHasTable(font, CT.FontTableTag(t)) {
			return true
		}
	}
	return false
}

// font_covers_rune reports whether a face has a glyph for
// r (glyph 0 is .notdef and does not count) via
// <CoreText/CTFont.h>: CTFontGetGlyphsForCharacters.
@(private, require_results)
font_covers_rune :: proc "contextless" (font: CT.FontRef, r: rune) -> bool {
	if font == nil {
		return false
	}
	if r < 0x10000 {
		units := [1]CF.UniChar{CF.UniChar(u16(r))}
		glyph: CG.Glyph
		return CT.FontGetGlyphsForCharacters(font, &units[0], &glyph, 1) && glyph != 0
	}
	hi := u16(0xD800 + ((u32(r) - 0x10000) >> 10))
	lo := u16(0xDC00 + ((u32(r) - 0x10000) & 0x3FF))
	units := [2]CF.UniChar{CF.UniChar(hi), CF.UniChar(lo)}
	glyphs: [2]CG.Glyph
	ok := CT.FontGetGlyphsForCharacters(font, &units[0], &glyphs[0], 2)
	return ok && glyphs[0] != 0
}

// font_traits_weight_italic reads symbolic traits
// (<CoreText/CTFont.h>: CTFontGetSymbolicTraits +
// traits dict via CTFontCopyTraits kCTFontWeightTrait /
// kCTFontSlantTrait). Weight comes from the traits dict
// (CSS-style number, default 400); italic from the slant
// trait being nonzero or the symbolic Italic/Oblique bit.
@(private, require_results)
font_traits_weight_italic :: proc (font: CT.FontRef) -> (weight: i16, italic: bool) {
	if font == nil {
		return 400, false
	}
	traits := CT.FontCopyTraits(font)
	weight_val: f64 = 400
	if traits != nil {
		defer cf_release(traits)
		if v := CF.DictionaryGetValue(traits, cast(rawptr)CT.kFontWeightTrait); v != nil {
			_ = CF.NumberGetValue(cast(CF.NumberRef)v, .Float64Type, &weight_val)
		}
		slant: f64 = 0
		if v := CF.DictionaryGetValue(traits, cast(rawptr)CT.kFontSlantTrait); v != nil {
			_ = CF.NumberGetValue(cast(CF.NumberRef)v, .Float64Type, &slant)
			if slant != 0 {
				italic = true
			}
		}
	}
	sym := CT.FontGetSymbolicTraits(font)
	if (.Italic in sym) {
		italic = true
	}
	w := i16(weight_val + 0.5)
	// CTFont traits weight is in CSS-like units already
	// (e.g. 0.3 for bold in some SDKs is normalised by the
	// system to -1..1 in older headers; clamp sanely).
	if w < 100 {
		if weight_val > 0 && weight_val <= 1.0 {
			w = i16(400.0 + weight_val*300.0)
		} else if w == 0 {
			w = 400
		}
	}
	if w < 100 {
		w = 100
	}
	if w > 900 {
		w = 900
	}
	return w, italic
}

// make_font_with_traits creates a font from base with the
// given size/weight/italic via symbolic traits
// (<CoreText/CTFont.h>: CTFontCreateCopyWithSymbolicTraits
// with kCTFontSymbolicTraitBold/Italic masks) after a
// descriptor family copy when family is named. Caller
// releases. Weight selection beyond bold/regular goes
// through the traits dict copy (CTFontDescriptorCreateCopyWithAttributes
// with kCTFontWeightTrait) - nearest face is then matched
// by CoreText itself.
@(private, require_results)
make_font_with_traits :: proc(base: CT.FontRef, size_px: i32, weight: i16, italic: bool, family: string) -> CT.FontRef {
	if base == nil {
		return nil
	}
	f := base
	CF.Retain(cast(CF.TypeRef)f)
	if len(family) > 0 {
		fam := cf_string_from_utf8(family)
		if fam != nil {
			next := CT.FontCreateCopyWithFamily(f, CG.Float(size_px), nil, fam)
			cf_release(fam)
			if next != nil {
				ct_font_release(f)
				f = next
			}
		}
	}
	// Size copy (also normalises the em size).
	sized := CT.FontCreateCopyWithSymbolicTraits(f, CG.Float(size_px), nil, {}, {})
	if sized != nil {
		ct_font_release(f)
		f = sized
	}
	want_bold := weight >= 600
	if want_bold || italic {
		mask: CT.FontSymbolicTraits = {}
		value: CT.FontSymbolicTraits = {}
		if want_bold {
			mask += {.Bold}
			value += {.Bold}
		}
		if italic {
			mask += {.Italic}
			value += {.Italic}
		}
		next := CT.FontCreateCopyWithSymbolicTraits(f, CG.Float(size_px), nil, value, mask)
		if next != nil {
			ct_font_release(f)
			f = next
		}
	}
	// Exact weight via traits dict when a non-bold weight
	// is wanted (variable fonts honour it; static faces
	// nearest-match inside CoreText).
	if weight > 0 && weight != 400 && weight < 600 {
		if with_w := font_with_weight_trait(f, size_px, weight); with_w != nil {
			ct_font_release(f)
			f = with_w
		}
	}
	return f
}

// font_with_weight_trait copies font at size with the
// kCTFontWeightTrait attribute set (normalised -1..1).
@(private, require_results)
font_with_weight_trait :: proc(font: CT.FontRef, size_px: i32, weight: i16) -> CT.FontRef {
	desc := CT.FontCopyFontDescriptor(font)
	if desc == nil {
		return nil
	}
	defer cf_release(desc)
	attrs := CT.FontDescriptorCopyAttributes(desc)
	if attrs == nil {
		return nil
	}
	defer cf_release(attrs)
	// Build a new attributes dict: copy existing, then set
	// the weight trait. CFDictionary is immutable, so use
	// a mutable copy.
	mut_attrs := CF.DictionaryCreateMutableCopy(nil, 0, attrs)
	if mut_attrs == nil {
		return nil
	}
	defer cf_release(mut_attrs)
	norm := (f64(weight) - 400.0) / 500.0
	num := CF.NumberCreate(nil, .Float64Type, &norm)
	if num == nil {
		return nil
	}
	defer cf_release(num)
	CF.DictionarySetValue(mut_attrs, cast(rawptr)CT.kFontWeightTrait, cast(rawptr)num)
	new_desc := CT.FontDescriptorCreateWithAttributes(mut_attrs)
	if new_desc == nil {
		return nil
	}
	defer cf_release(new_desc)
	return CT.FontCreateWithFontDescriptor(new_desc, CG.Float(size_px), nil)
}

// default_slot_font creates the engine default face
// (system font at px, bold when wanted) via
// <CoreText/CTFont.h>: CTFontCreateUIFontForLanguage with
// kCTFontUIFontSystem, then symbolic-trait copies.
// Caller releases.
@(private, require_results)
default_slot_font :: proc(px_in: i32, bold: bool) -> CT.FontRef {
	px := px_in
	if px <= 0 {
		px = 16
	}
	base := CT.FontCreateUIFontForLanguage(.System, CG.Float(px), nil)
	if base == nil {
		name := cf_string_from_utf8(".AppleSystemUIFont")
		if name != nil {
			base = CT.FontCreateWithName(name, CG.Float(px), nil)
			cf_release(name)
		}
	}
	if base == nil {
		return nil
	}
	if bold {
		next := CT.FontCreateCopyWithSymbolicTraits(base, CG.Float(px), nil, {.Bold}, {.Bold})
		if next != nil {
			ct_font_release(base)
			return next
		}
	}
	return base
}

// rgba_to_cgcolor components: the backend rasterizes into
// a bitmap context and multiplies coverage by the canvas
// color exactly like DirectWrite (canvas.blend_mask), so
// no CGColor is needed on the mono path. This helper is
// kept for the colour path's context tint (white fill lets
// colour glyphs show their own colours).
@(private, require_results)
cg_rgba :: proc "contextless" (color: u32) -> (r, g, b, a: CG.Float) {
	return CG.Float(f32((color >> 16) & 0xFF) / 255.0), CG.Float(f32((color >> 8) & 0xFF) / 255.0), CG.Float(f32(color & 0xFF) / 255.0), CG.Float(f32((color >> 24) & 0xFF) / 255.0)
}

// silence unused-import style errors for cffi in
// configurations where only constants are referenced.
@(private)
ffi_cffi_anchor :: proc "contextless" () -> cffi.bool {
	return false
}
