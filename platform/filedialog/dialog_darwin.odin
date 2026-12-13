package filedialog

// macOS backend: NSOpenPanel / NSSavePanel from the vendor
// AppKit bindings (vendor:darwin/AppKit binds the panels;
// the objc runtime supplies UTType lookup). Panels are
// modal, so backend_start runs the panel to completion on
// the caller's (main) thread and the handle is already done
// when dialogs_start returns; dialogs_poll / dialogs_wait
// then take the result without waiting. A future sheet
// variant (beginSheetModalForWindow:) can go async behind
// the same slot contract once onaz:platform grows a
// native-window accessor for Request.parent_native.
// Compile-checked only here; owner-runbook in README.md.

import "base:intrinsics"
import "base:runtime"
import "core:strings"

import NS "core:sys/darwin/Foundation"
import AppKit "vendor:darwin/AppKit"

// msg_send mirrors vendor AppKit's intrinsics.objc_send:
// the nil first argument selects the untyped form.
msg_send :: intrinsics.objc_send

backend_init :: proc(d: ^Dialogs) -> Error {
	_ = d
	return Dialog_Error.None
}

backend_destroy :: proc(d: ^Dialogs) {
	_ = d
}

backend_poll :: proc(d: ^Dialogs) {
	_ = d
}

backend_cancel :: proc(d: ^Dialogs, slot: int) -> bool {
	_ = d
	_ = slot
	return false
}

backend_wait :: proc(d: ^Dialogs, h: Handle, timeout_ms: i32) -> bool {
	_ = timeout_ms
	s, found := dialogs_status(d, h)
	return found && s != .Pending
}

// darwin_nsstring copies s into a new NSString (temp bytes;
// NSString copies). Returns nil on allocation failure.
@(private, require_results)
darwin_nsstring :: proc(s: string, allocator := context.allocator) -> ^NS.String {
	cls := cast(^NS.Object)intrinsics.objc_find_class("NSString")
	if cls == nil {
		return nil
	}
	out := cast(^NS.String)msg_send(^NS.Object, cls, "alloc")
	if out == nil {
		return nil
	}
	if len(s) == 0 {
		return cast(^NS.String)msg_send(^NS.Object, cast(^NS.Object)out, "init")
	}
	bytes := make([]byte, len(s) + 1, allocator)
	if bytes == nil {
		return nil
	}
	copy(bytes, transmute([]byte)s)
	bytes[len(s)] = 0
	return cast(^NS.String)NS.String_initWithCString(out, cstring(raw_data(bytes)))
}

@(private, require_results)
darwin_url_for_path :: proc(path: string) -> ^NS.URL {
	ns := darwin_nsstring(path, context.temp_allocator)
	if ns == nil {
		return nil
	}
	return NS.URL_fileURLWithPath_(ns)
}

@(private, require_results)
darwin_path_of_url :: proc(url: ^NS.URL, allocator: runtime.Allocator) -> (string, bool) {
	if url == nil {
		return "", false
	}
	p := NS.URL_path(url)
	if p == nil {
		return "", false
	}
	cstr := NS.String_UTF8String(p)
	if cstr == nil {
		return "", false
	}
	cloned, err := strings.clone(string(cstr), allocator)
	return cloned, err == nil
}

// darwin_types_array builds an NSArray of UTType for every
// normalized non-wildcard extension, or nil when none apply
// (empty / all-wildcard filters leave the panel unrestricted).
@(private, require_results)
darwin_types_array :: proc(filters: []Filter) -> ^NS.Array {
	items := make([dynamic]NS.id, context.temp_allocator)
	ut_cls := cast(^NS.Object)intrinsics.objc_find_class("UTType")
	if ut_cls == nil {
		return nil
	}
	for f in filters {
		for ext in f.extensions {
			n, ok := normalize_extension(ext, context.temp_allocator)
			if !ok || n == "*" {
				continue
			}
			ext_str := darwin_nsstring(n, context.temp_allocator)
			if ext_str == nil {
				continue
			}
			id_obj := msg_send(^NS.Object, ut_cls, "typeIdentifierForFilenameExtension:", ext_str)
			if id_obj != nil {
				append(&items, cast(NS.id)id_obj)
			}
		}
	}
	if len(items) == 0 {
		return nil
	}
	return NS.Array_arrayWithObjects_count(raw_data(items[:]), NS.UInteger(len(items)))
}

backend_start :: proc(d: ^Dialogs, slot: int, req: Request) -> Error {
	switch req.kind {
	case .Save_File:
		return darwin_save(d, slot, req)
	case .Open_File, .Open_Folder:
		return darwin_open(d, slot, req)
	}
	return Dialog_Error.Bad_Input
}

@(private, require_results)
darwin_open :: proc(d: ^Dialogs, slot: int, req: Request) -> Error {
	panel := AppKit.OpenPanel_openPanel()
	if panel == nil {
		return Dialog_Error.Os_Failed
	}
	sp := cast(^AppKit.SavePanel)panel
	folder := req.kind == .Open_Folder
	AppKit.OpenPanel_setCanChooseDirectories(panel, folder)
	AppKit.OpenPanel_setCanChooseFiles(panel, !folder)
	AppKit.OpenPanel_setAllowsMultipleSelection(panel, !folder && req.allow_multiple)
	if len(req.start_folder) > 0 {
		if u := darwin_url_for_path(req.start_folder); u != nil {
			AppKit.SavePanel_setDirectoryURL(sp, u)
		}
	}
	if arr := darwin_types_array(req.filters); arr != nil {
		AppKit.SavePanel_setAllowedContentTypes(sp, arr)
	}
	if len(req.title) > 0 {
		if t := darwin_nsstring(req.title, context.temp_allocator); t != nil {
			msg_send(nil, panel, "setTitle:", t)
		}
	}
	resp := AppKit.SavePanel_runModal(sp)
	if int(resp) != 1 {
		complete_slot(d, slot, .Cancelled, nil, "")
		return Dialog_Error.None
	}
	urls := AppKit.OpenPanel_URLs(panel)
	paths := collect_darwin_urls(urls, d.allocator)
	if len(paths) == 0 {
		complete_slot(d, slot, .Failed, nil, "")
		return Dialog_Error.None
	}
	complete_slot(d, slot, .Picked, paths, "")
	return Dialog_Error.None
}

@(private, require_results)
collect_darwin_urls :: proc(urls: ^NS.Array, allocator: runtime.Allocator) -> []string {
	if urls == nil {
		return nil
	}
	n := int(NS.Array_count(urls))
	out := make([dynamic]string, allocator)
	for i in 0 ..< n {
		obj := NS.Array_objectAtIndex(urls, NS.UInteger(i))
		if obj == nil {
			continue
		}
		p, ok := darwin_path_of_url(cast(^NS.URL)obj, allocator)
		if ok && len(p) > 0 {
			append(&out, p)
		}
	}
	if len(out) == 0 {
		return nil
	}
	return out[:]
}

@(private, require_results)
darwin_save :: proc(d: ^Dialogs, slot: int, req: Request) -> Error {
	panel := AppKit.SavePanel_savePanel()
	if panel == nil {
		return Dialog_Error.Os_Failed
	}
	if len(req.start_folder) > 0 {
		if u := darwin_url_for_path(req.start_folder); u != nil {
			AppKit.SavePanel_setDirectoryURL(panel, u)
		}
	}
	if len(req.suggested_name) > 0 {
		if t := darwin_nsstring(req.suggested_name, context.temp_allocator); t != nil {
			msg_send(nil, panel, "setNameFieldStringValue:", t)
		}
	}
	if arr := darwin_types_array(req.filters); arr != nil {
		AppKit.SavePanel_setAllowedContentTypes(panel, arr)
	}
	if len(req.title) > 0 {
		if t := darwin_nsstring(req.title, context.temp_allocator); t != nil {
			msg_send(nil, panel, "setTitle:", t)
		}
	}
	resp := AppKit.SavePanel_runModal(panel)
	if int(resp) != 1 {
		complete_slot(d, slot, .Cancelled, nil, "")
		return Dialog_Error.None
	}
	p, ok := darwin_path_of_url(AppKit.SavePanel_URL(panel), d.allocator)
	if !ok || len(p) == 0 {
		complete_slot(d, slot, .Failed, nil, "")
		return Dialog_Error.None
	}
	paths := make([]string, 1, d.allocator)
	paths[0] = p
	complete_slot(d, slot, .Picked, paths, "")
	return Dialog_Error.None
}
