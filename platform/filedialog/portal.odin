package filedialog

// xdg-desktop-portal FileChooser encoding/decoding, pure and
// portable: the wire work goes through onaz:platform/linux/dbus
// (wire codec builds on every OS), so these procs are unit
// tested headlessly and reused by the Linux backend. The live
// portal round-trip lives in portal_linux.odin.
//
// OpenFile/SaveFile signature (portal spec): in parent s, in
// title s, in options a{sv}; out handle o (the
// org.freedesktop.portal.Request object path). Answer:
// signal Response(u, a{sv}) on that path. Response codes:
// 0 success, 1 cancelled by the user, 2 ended abnormally.
// Results: "uris" as (file URIs), SaveFile also returns the
// chosen uri there. Option "filters" is a(sas): (name,
// glob patterns). "current_folder" is ay (the folder URI as
// bytes), "current_name" is s (save dialog only), "multiple"
// and "directory" are b.

import "core:strings"

import dbus "onaz:platform/linux/dbus"

// PORTAL_DEST / PORTAL_PATH / PORTAL_IFACE are the well-known
// FileChooser names on the session bus.
PORTAL_DEST :: "org.freedesktop.portal.Desktop"
PORTAL_PATH :: "/org/freedesktop/portal/desktop"
PORTAL_IFACE :: "org.freedesktop.portal.FileChooser"
PORTAL_REQUEST_IFACE :: "org.freedesktop.portal.Request"

// portal_method names the FileChooser member for req.kind.
portal_method :: proc "contextless" (kind: Kind) -> string {
	switch kind {
	case .Save_File:
		return "SaveFile"
	case .Open_File, .Open_Folder:
		return "OpenFile"
	}
	return "OpenFile"
}

// portal_status maps a Response code to a Status.
portal_status :: proc "contextless" (code: u32) -> Status {
	switch code {
	case 0:
		return .Picked
	case 1, 2:
		return .Cancelled
	case:
		return .Failed
	}
}

// portal_call_body encodes the (parent, title, options)
// argument tuple for OpenFile/SaveFile (no handle_token:
// the portal generates the request object path itself).
@(require_results)
portal_call_body :: proc(req: Request, allocator := context.allocator) -> []u8 {
	w := dbus.writer_make(allocator)
	defer dbus_writer_destroy(&w)
	dbus.w_string(&w, req.parent_portal)
	dbus.w_string(&w, req.title)
	portal_write_options(&w, req)
	out := make([]u8, len(w.buf), allocator)
	copy(out, w.buf[:])
	return out
}

dbus_writer_destroy :: proc(w: ^dbus.Writer) {
	delete(w.buf)
}

// portal_write_options writes the a{sv} options dict.
portal_write_options :: proc(w: ^dbus.Writer, req: Request) {
	len_pos, start := dbus.w_array_begin(w, 8)
	if req.kind == .Open_Folder {
		portal_opt_bool(w, "directory", true)
	}
	if req.allow_multiple && req.kind != .Save_File {
		portal_opt_bool(w, "multiple", true)
	}
	if len(req.suggested_name) > 0 {
		portal_opt_string(w, "current_name", req.suggested_name)
	}
	if len(req.start_folder) > 0 {
		uri := path_to_file_uri(req.start_folder, context.temp_allocator)
		portal_opt_bytes(w, "current_folder", transmute([]u8)uri)
	}
	if len(req.filters) > 0 {
		portal_opt_filters(w, req.filters)
	}
	dbus.w_array_end(w, len_pos, start)
}

portal_opt_bool :: proc(w: ^dbus.Writer, key: string, v: bool) {
	dbus.w_align(w, 8)
	dbus.w_string(w, key)
	dbus.w_variant(w, "b")
	dbus.w_bool(w, v)
}

portal_opt_string :: proc(w: ^dbus.Writer, key, v: string) {
	dbus.w_align(w, 8)
	dbus.w_string(w, key)
	dbus.w_variant(w, "s")
	dbus.w_string(w, v)
}

portal_opt_bytes :: proc(w: ^dbus.Writer, key: string, v: []u8) {
	dbus.w_align(w, 8)
	dbus.w_string(w, key)
	dbus.w_variant(w, "ay")
	dbus.w_bytes_array(w, v)
}

// portal_opt_filters writes filters as variant a(sas).
portal_opt_filters :: proc(w: ^dbus.Writer, filters: []Filter) {
	dbus.w_align(w, 8)
	dbus.w_string(w, "filters")
	dbus.w_variant(w, "a(sas)")
	len_pos, start := dbus.w_array_begin(w, 8)
	for f in filters {
		patterns := filter_patterns(f, context.temp_allocator)
		label := f.label
		if len(label) == 0 {
			label = strings.join(patterns, " ", context.temp_allocator)
		}
		dbus.w_align(w, 8)
		dbus.w_string(w, label)
		inner_pos, inner_start := dbus.w_array_begin(w, 4)
		for p in patterns {
			dbus.w_string(w, p)
		}
		dbus.w_array_end(w, inner_pos, inner_start)
		// Patterns were temp-owned; the writer copied them.
	}
	dbus.w_array_end(w, len_pos, start)
}

// portal_decode_call_reply reads the object-path handle out
// of an OpenFile/SaveFile method reply body ("o").
@(require_results)
portal_decode_call_reply :: proc(body: []u8) -> (string, bool) {
	r := dbus.reader_make(body)
	p := dbus.r_object_path(&r)
	if !r.ok || len(p) == 0 {
		return "", false
	}
	return p, true
}

// portal_decode_response decodes a Request.Response body
// ("ua{sv}") into a Status and the decoded file paths from
// the "uris" result (each file:// URI becomes a path). Paths
// are owned under allocator. ok is false on malformed wire
// data; status is then Failed.
@(require_results)
portal_decode_response :: proc(body: []u8, allocator := context.allocator) -> (status: Status, paths: []string, ok: bool) {
	r := dbus.reader_make(body)
	code := dbus.r_u32(&r)
	if !r.ok {
		return .Failed, nil, false
	}
	status = portal_status(code)
	if status != .Picked {
		return status, nil, true
	}
	v, vok := dbus.read_value(&r, "a{sv}", allocator)
	if !vok || !r.ok {
		return .Failed, nil, false
	}
	defer dbus.value_free(v, allocator)
	uris, found := portal_uris_of(v)
	if !found {
		return .Failed, nil, false
	}
	defer delete(uris, context.temp_allocator)
	out := make([dynamic]string, allocator)
	for uri in uris {
		p, pok := file_uri_to_path(uri, allocator)
		if !pok {
			continue
		}
		append(&out, p)
	}
	if len(out) == 0 {
		return .Failed, nil, false
	}
	return status, out[:], true
}

// portal_uris_of extracts the "uris" (as) entry from a
// decoded a{sv} value. The strings stay owned by the value
// tree; the caller decodes them before freeing it.
portal_uris_of :: proc(v: dbus.Value) -> ([]string, bool) {
	entries, is_dict := v.([]dbus.Dict_Entry)
	if !is_dict {
		return nil, false
	}
	for e in entries {
		key, is_str := e.key.(string)
		if !is_str || key != "uris" {
			continue
		}
		vv, is_variant := e.val.(dbus.Variant_Value)
		if !is_variant || vv.sig != "as" || vv.val == nil {
			return nil, false
		}
		items, is_array := vv.val^.([]dbus.Value)
		if !is_array {
			return nil, false
		}
		out := make([]string, len(items), context.temp_allocator)
		for item, i in items {
			s, is_s := item.(string)
			if !is_s {
				return nil, false
			}
			out[i] = s
		}
		return out, true
	}
	return nil, false
}
