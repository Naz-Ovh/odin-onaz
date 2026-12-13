#+build windows
// Caller-registered fonts (file path or memory) and
// styled font selection on DirectWrite, mirroring
// fonts_register_linux.odin. File fonts use
// CreateFontFileReference; memory fonts use the
// IDWriteInMemoryFontFileLoader from IDWriteFactory5
// (registered with the factory once per engine). A
// registered file path is copied by the engine. Memory
// bytes are caller-owned and NOT copied: data must
// outlive the registration (until unload) and must not
// be mutated meanwhile; the engine never frees it.
// Weight 0 auto-detects from the face (IDWriteFontFace3
// or the system collection); an empty family takes the
// face family name when DirectWrite can report it.
// Static faces use nearest-weight selection through the
// system matching font; there is no synthetic oblique.
package text

import "base:runtime"

import win "core:sys/windows"

// fold_eq compares two strings with ASCII case folding
// (same helper as the Linux backend).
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

// dup_str copies s with allocator.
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

// dw_face3_info reads weight/style/family from a face
// through IDWriteFontFace3 when available, filling only
// fields the caller left unspecified (weight 0, empty
// family) and OR-ing italic detection. Falls back to
// the system collection font wrapping the face.
@(private)
dw_face3_info :: proc(e: ^Engine, face: ^Dw_Font_Face, font: ^Font) {
	raw: rawptr
	if dw_qi(face, &Dw_IID_FontFace3, &raw) {
		f3 := cast(^Dw_Font_Face3)raw
		if font.weight == 0 {
			w := f3.vtbl.get_weight(f3)
			if w >= 100 && w <= 1000 {
				font.weight = i16(w)
			}
		}
		style := f3.vtbl.get_style(f3)
		if style == DW_FONT_STYLE_ITALIC || style == DW_FONT_STYLE_OBLIQUE {
			font.italic = true
		}
		if len(font.family) == 0 {
			names: ^Dw_Localized_Strings
			if dw_hr_ok(f3.vtbl.get_family_names(f3, &names)) {
				font.family = dw_localized_first(names, e.allocator)
			}
		}
		dw_release(cast(^Dw_Font_Face)rawptr(f3))
		return
	}
	if dw_ensure_collection(e) == nil && e.system_collection != nil {
		sys_font: ^Dw_Font
		if dw_hr_ok(e.system_collection.vtbl.get_font_from_font_face(e.system_collection, face, &sys_font)) && sys_font != nil {
			if font.weight == 0 {
				w := sys_font.vtbl.get_weight(sys_font)
				if w >= 100 && w <= 1000 {
					font.weight = i16(w)
				}
			}
			style := sys_font.vtbl.get_style(sys_font)
			if style == DW_FONT_STYLE_ITALIC || style == DW_FONT_STYLE_OBLIQUE {
				font.italic = true
			}
			if len(font.family) == 0 {
				fam: ^Dw_Font_Family
				if dw_hr_ok(sys_font.vtbl.get_font_family(sys_font, &fam)) && fam != nil {
					names: ^Dw_Localized_Strings
					if dw_hr_ok(fam.vtbl.get_family_names(fam, &names)) {
						font.family = dw_localized_first(names, e.allocator)
					}
					dw_release(fam)
				}
			}
			dw_release(sys_font)
		}
	}
}

// dw_finish_register appends a prepared slot (face/file
// already created by the caller), filling auto-detected
// family/weight/italic. Caller COM references move into
// the slot on success and are released on failure.
@(private, require_results)
dw_finish_register :: proc(e: ^Engine, font: Font) -> (Font_Id, Error) {
	slot := dw_append_slot(e, font)
	if slot < 0 {
		dw_release(font.face)
		dw_release(font.file)
		if len(font.family) > 0 {
			delete(font.family, e.allocator)
		}
		if len(font.path) > 0 {
			delete(font.path, e.allocator)
		}
		return 0, runtime.Allocator_Error.Out_Of_Memory
	}
	f := &e.fonts[slot]
	dw_face3_info(e, f.face, f)
	if f.weight == 0 {
		f.weight = 400
	}
	return Font_Id(slot), nil
}

// dw_create_face_from_file analyzes a font file and
// creates the face at face_index. On success the file
// reference stays the caller's (the slot stores it); on
// failure the file is released here and nil returns.
@(private, require_results)
dw_create_face_from_file :: proc(e: ^Engine, file: ^Dw_Font_File, face_index: i32) -> ^Dw_Font_Face {
	supported: win.BOOL
	file_type: u32
	face_type: u32
	faces_num: u32
	hr := file.vtbl.analyze(file, &supported, &file_type, &face_type, &faces_num)
	if !dw_hr_ok(hr) || supported == win.BOOL(false) || face_index < 0 || u32(face_index) >= faces_num {
		dw_release(file)
		return nil
	}
	files := [1]^Dw_Font_File{file}
	face: ^Dw_Font_Face
	fhr := e.factory.vtbl.create_font_face(
		e.factory, face_type, 1, raw_data(files[:]), u32(face_index),
		DW_FONT_SIMULATIONS_NONE, &face,
	)
	if !dw_hr_ok(fhr) || face == nil {
		dw_release(file)
		return nil
	}
	return face
}

// dw_ensure_mem_loader creates and registers the
// IDWriteInMemoryFontFileLoader (IDWriteFactory5,
// Windows 10+). Face_Failed when the platform has no
// Factory5 to offer it.
@(private, require_results)
dw_ensure_mem_loader :: proc(e: ^Engine) -> Error {
	if e.mem_loader != nil {
		return nil
	}
	if err := dw_ensure_factory(e); err != nil {
		return err
	}
	raw: rawptr
	if !dw_qi(e.factory, &Dw_IID_Factory5, &raw) {
		return Text_Error.Face_Failed
	}
	f5 := cast(^Dw_Factory5)raw
	loader: ^Dw_In_Memory_Font_File_Loader
	hr := f5.vtbl.create_in_memory_font_file_loader(f5, &loader)
	dw_release(cast(^Dw_Factory)rawptr(f5))
	if !dw_hr_ok(hr) || loader == nil {
		return Text_Error.Face_Failed
	}
	rhr := e.factory.vtbl.register_font_file_loader(
		e.factory, cast(^Dw_Font_File_Loader)rawptr(loader),
	)
	if !dw_hr_ok(rhr) {
		dw_release(loader)
		return Text_Error.Face_Failed
	}
	e.mem_loader = loader
	return nil
}

// register_font_file registers the font at path
// (face_index for collections) under family. The path
// is copied. Weight 0 auto-detects from the face; an
// empty family takes the face's own family name when
// available. Returns the slot's Font_Id; the engine
// must be loaded and the id is valid until unload.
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
	if err := dw_ensure_factory(e); err != nil {
		return 0, err
	}
	path16, perr := dw_utf8_to_utf16(path, context.temp_allocator)
	if perr != nil {
		return 0, perr
	}
	defer delete(path16, context.temp_allocator)
	file: ^Dw_Font_File
	hr := e.factory.vtbl.create_font_file_reference(e.factory, raw_data(path16), nil, &file)
	if !dw_hr_ok(hr) || file == nil {
		return 0, Text_Error.Face_Failed
	}
	face := dw_create_face_from_file(e, file, face_index)
	if face == nil {
		return 0, Text_Error.Face_Failed
	}
	fam, ferr := dup_str(family, e.allocator)
	if ferr != nil {
		dw_release(face)
		dw_release(file)
		return 0, ferr
	}
	path_copy, perr2 := dup_str(path, e.allocator)
	if perr2 != nil {
		if len(fam) > 0 {
			delete(fam, e.allocator)
		}
		dw_release(face)
		dw_release(file)
		return 0, perr2
	}
	return dw_finish_register(e, Font{
		kind = .Registered_File, index = face_index, family = fam, weight = weight, italic = italic,
		color = dw_probe_color(face), face = face, file = file, path = path_copy,
	})
}

// register_font_memory registers a font held in caller-
// owned memory bytes under family through the in-memory
// loader. The bytes are NOT copied: data must outlive
// the registration (until unload) and must not be
// mutated or freed meanwhile. Weight 0 auto-detects; an
// empty family takes the face's family name when
// available. Returns the slot's Font_Id; the engine
// must be loaded. Needs IDWriteFactory5 (Windows 10+);
// Face_Failed is returned where it is unavailable.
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
	if err := dw_ensure_mem_loader(e); err != nil {
		return 0, err
	}
	file: ^Dw_Font_File
	hr := e.mem_loader.vtbl.create_in_memory_font_file_reference(
		e.mem_loader, e.factory, raw_data(data), u32(len(data)), nil, &file,
	)
	if !dw_hr_ok(hr) || file == nil {
		return 0, Text_Error.Face_Failed
	}
	face := dw_create_face_from_file(e, file, face_index)
	if face == nil {
		return 0, Text_Error.Face_Failed
	}
	fam, ferr := dup_str(family, e.allocator)
	if ferr != nil {
		dw_release(face)
		dw_release(file)
		return 0, ferr
	}
	return dw_finish_register(e, Font{
		kind = .Registered_Memory, index = face_index, family = fam, weight = weight, italic = italic,
		color = dw_probe_color(face), face = face, file = file, data = data,
	})
}

// choose_font_styled picks a slot for r under a resolved
// style (mirrors the Linux chain): combining marks keep
// the previous slot, registered faces win (family
// filtered when named, nearest weight/italic among
// covering faces), then a system query for a named
// family or non-default weight/italic, then the plain
// fallback chain at the styled weight.
@(private)
choose_font_styled :: proc(e: ^Engine, r, next: rune, previous: int, style: Text_Style) -> int {
	if previous >= 0 && dw_is_combining(r) {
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
		slot := dw_query_system_slot(e, style.family, want, style.italic)
		if slot >= 0 && slot_covers(e, slot, r) {
			return slot
		}
	}
	return dw_choose_font_weighted(e, r, next, previous, want, style.italic)
}
