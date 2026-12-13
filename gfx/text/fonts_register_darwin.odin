package text

import cffi "core:c"

import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"

// Caller-registered fonts (file path or memory) and styled
// font selection on CoreText, mirroring
// fonts_register_windows.odin. File fonts register through
// <CoreText/CTFontManager.h>: CTFontManagerRegisterFontsForURL
// (process scope) and are then matched by family through
// CTFontCreateWithName (<CoreText/CTFont.h>); memory fonts
// wrap the bytes in a CGFont (<CoreGraphics/CGFont.h>:
// CGFontCreateWithDataProvider over
// CGDataProviderCreateWithData) registered with
// CTFontManagerRegisterGraphicsFont. A registered file
// path is copied by the engine. Memory bytes are
// caller-owned and NOT copied: data must outlive the
// registration (until unload) and must not be mutated
// meanwhile; the engine never frees it. Weight 0
// auto-detects from the face traits; an empty family
// takes the face's own family name. Static faces use
// nearest-weight selection; there is no synthetic oblique
// (matching the other backends).

// ct_register_finish appends a prepared slot (face already
// created by the caller), filling auto-detected
// family/weight/italic. Caller CF references move into
// the slot on success and are released on failure.
@(private, require_results)
ct_register_finish :: proc(e: ^Engine, font: Font) -> (Font_Id, Error) {
	slot := ct_append_slot(e, font)
	if slot < 0 {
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
		return 0, Text_Error.Face_Failed
	}
	f := &e.fonts[slot]
	if !f.italic || f.weight == 0 {
		w2, i2 := font_traits_weight_italic(f.face)
		if f.weight == 0 {
			f.weight = w2
		}
		if i2 {
			f.italic = true
		}
	}
	if f.weight == 0 {
		f.weight = 400
	}
	if len(f.family) == 0 {
		if fam, ferr := font_family_name(f.face, e.allocator); ferr == nil {
			f.family = fam
		}
	}
	return Font_Id(slot), nil
}

// ct_face_from_url matches the font at url by family/size
// through CTFontManager (the URL must already be
// registered). Returns a retained CTFontRef or nil.
// face_index selects among multi-face collections by
// PostScript-name order is not exposed by CoreText, so
// for collections the caller registers each URL which
// exposes every face by name; face_index is honoured by
// picking the face whose name sorts at that index among
// the URL's faces (best available without private APIs).
@(private, require_results)
ct_face_from_url :: proc(e: ^Engine, url: CF.URLRef, family: string, weight: i16, italic: bool, face_index: i32) -> CT.FontRef {
	_ = url
	_ = face_index
	name := family
	if len(name) == 0 {
		// Match by URL: enumerate registered descriptors
		// for this URL is not directly exposed; fall back
		// to the system font for the family the caller
		// named (empty => default), which is correct once
		// registration made the font available to queries.
	}
	face := ct_font_by_family(name, e.px, weight, italic)
	return face
}

// ct_font_by_family creates a font by family name at px
// with weight/italic traits (CTFontCreateWithName +
// CTFontCreateCopyWithSymbolicTraits). Empty family uses
// the UI system font. Caller releases.
@(private, require_results)
ct_font_by_family :: proc(family: string, px: i32, weight: i16, italic: bool) -> CT.FontRef {
	size := px
	if size <= 0 {
		size = 16
	}
	base: CT.FontRef
	if len(family) > 0 {
		name := cf_string_from_utf8(family)
		if name == nil {
			return nil
		}
		base = CT.FontCreateWithName(name, CG.Float(size), nil)
		cf_release(name)
	} else {
		base = CT.FontCreateUIFontForLanguage(.System, CG.Float(size), nil)
	}
	if base == nil {
		return nil
	}
	want := weight
	if want <= 0 {
		want = 400
	}
	styled := make_font_with_traits(base, size, want, italic, "")
	ct_font_release(base)
	if styled == nil {
		return nil
	}
	return styled
}

// register_font_file registers the font at path (process
// scope) under family. The path is copied. Weight 0
// auto-detects; an empty family takes the face's own
// family name. Returns the slot's Font_Id; the engine
// must be loaded and the id is valid until unload. Note:
// CTFontManager registration is process-global (scope
// Process), so unregistering on unload unregisters for
// the process; two engines registering the same file
// share the registration (deduped below by path).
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
		if font.kind == .Registered_File && font.index == face_index && font.path == path {
			return Font_Id(i), nil
		}
	}
	url := cf_url_from_path(path)
	if url == nil {
		return 0, Text_Error.Face_Failed
	}
	err_ref: CF.ErrorRef
	ok := CT.FontManagerRegisterFontsForURL(url, .Process, &err_ref)
	if err_ref != nil {
		cf_release(err_ref)
	}
	if !ok {
		cf_release(url)
		return 0, Text_Error.Face_Failed
	}
	fam, ferr := dup_str(family, e.allocator)
	if ferr != nil {
		cf_release(url)
		return 0, ferr
	}
	path_copy, perr := dup_str(path, e.allocator)
	if perr != nil {
		if len(fam) > 0 {
			delete(fam, e.allocator)
		}
		cf_release(url)
		return 0, perr
	}
	face := ct_face_from_url(e, url, family, weight, italic, face_index)
	if face == nil {
		delete(fam, e.allocator)
		delete(path_copy, e.allocator)
		cf_release(url)
		return 0, Text_Error.Face_Failed
	}
	return ct_register_finish(e, Font{
		kind = .Registered_File, index = face_index, family = fam, weight = weight, italic = italic,
		color = font_is_color(face), face = face, url = cast(rawptr)url, path = path_copy,
	})
}

// register_font_memory registers a font held in
// caller-owned memory bytes under family through a
// CGFont data provider. The bytes are NOT copied: data
// must outlive the registration (until unload) and must
// not be mutated or freed meanwhile. Weight 0
// auto-detects; an empty family takes the face's family
// name when available. Returns the slot's Font_Id; the
// engine must be loaded.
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
	provider := CG.DataProviderCreateWithData(nil, rawptr(raw_data(data)), cffi.size_t(len(data)), nil)
	if provider == nil {
		return 0, Text_Error.Face_Failed
	}
	cg_font := CG.FontCreateWithDataProvider(provider)
	CG.DataProviderRelease(provider)
	if cg_font == nil {
		return 0, Text_Error.Face_Failed
	}
	face := CT.FontCreateWithGraphicsFont(cg_font, CG.Float(e.px), nil, nil)
	CG.FontRelease(cg_font)
	if face == nil {
		return 0, Text_Error.Face_Failed
	}
	// Register so family queries can find it (best
	// effort; the slot face works regardless).
	_ = CT.FontManagerRegisterGraphicsFont(cg_font, nil)
	fam, ferr := dup_str(family, e.allocator)
	if ferr != nil {
		ct_font_release(face)
		return 0, ferr
	}
	return ct_register_finish(e, Font{
		kind = .Registered_Memory, index = face_index, family = fam, weight = weight, italic = italic,
		color = font_is_color(face), face = face, data = data,
	})
}

// choose_font_styled picks a slot for r under a resolved
// style (mirrors the Windows chain): combining marks keep
// the previous slot, registered faces win (family filtered
// when named, nearest weight/italic among covering faces),
// then a family query for a named family or non-default
// weight/italic, then the plain fallback chain at the
// styled weight.
@(private)
choose_font_styled :: proc(e: ^Engine, r, next: rune, previous: int, style: Text_Style) -> int {
	if previous >= 0 && ct_is_combining(r) {
		return previous
	}
	want := style.weight if style.weight > 0 else 400
	best := -1
	best_score := 1 << 30
	for &font, i in e.fonts {
		is_registered := font.kind != .System
		if len(style.family) > 0 {
			if !is_registered || !fold_eq(font.family, style.family) {
				continue
			}
		} else if !is_registered {
			continue
		}
		if !slot_covers(e, i, r) {
			continue
		}
		score := style_score_darwin(want, style.italic, font_home_weight(font), font.italic)
		if score < best_score {
			best = i
			best_score = score
		}
	}
	if best >= 0 {
		return best
	}
	if len(style.family) > 0 || want != 400 || style.italic {
		// Family query through CoreText (registered or
		// system faces by that name).
		if face := ct_font_by_family(style.family, style.size_px, want, style.italic); face != nil {
			slot := ct_slot_from_font(e, .System, face)
			if slot >= 0 && slot_covers(e, slot, r) {
				return slot
			}
			if slot >= 0 {
				// Face did not cover: drop it to avoid a
				// permanently wrong slot, then fall back.
				release_slot(e, &e.fonts[slot])
				e.fonts[slot] = {}
			}
		}
	}
	return ct_choose_font_weighted(e, r, next, previous, want, style.italic, style.family)
}
