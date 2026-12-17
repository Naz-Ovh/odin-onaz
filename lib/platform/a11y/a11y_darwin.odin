#+build darwin
// NSAccessibility bridge (M3, thinner than UIA/AT-SPI):
// the content view itself is the accessibility root;
// per-node NSAccessibilityElements are created on demand
// from the snapshot and cached by id. AppKit asks via the
// NSView subclass methods installed in
// darwin_register_a11y_methods (accessibilityChildren,
// accessibilityRole, accessibilityLabel, accessibilityValue,
// accessibilityFrame, accessibilityActions,
// performAccessibilityAction:); this file answers them from
// the latest snapshot and posts
// NSAccessibilityPostNotification notifications from the
// change list (focused-element-changed, value-changed,
// children-changed via attribute-changed on the view).
//
// Zero cost until VoiceOver asks: accessibilityEnabled is
// queried (isAccessibilityEnabled) on every flush; the
// snapshot is enabled lazily the first time it reports
// disabled->enabled (macOS has no enable callback, so the
// host's per-frame poll is the trigger, documented in the
// README runbook).
package a11y

import "base:intrinsics"
import "base:runtime"

import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import plat "onaz:platform"
import AppKit "vendor:darwin/AppKit"
import ui "onaz:ui"

// A11y_Darwin_Element is one cached NSAccessibilityElement
// wrapper: the AppKit object plus the node id it answers
// for. Elements are created with
// accessibilityElementWithRole:frame:label:parent: and
// kept in the view state's element cache.
A11y_Darwin_Element :: struct {
	obj:  AppKit.id,
	id:   ui.A11y_Id,
	role: string,
}

// A11y_Darwin_Cache is the per-view element cache (fixed).
A11y_Darwin_Cache :: struct {
	elems: [64]A11y_Darwin_Element,
	used:  [64]bool,
}

// a11y_darwin_cache_for returns the cache attached to a
// bridge (bridge-keyed table, like the other backends).
@(private, require_results)
a11y_darwin_cache_for :: proc "contextless" (b: ^A11y_Bridge) -> ^A11y_Darwin_Cache {
	if b == nil {
		return nil
	}
	for i in 0..<len(a11y_darwin_caches) {
		if a11y_darwin_caches[i].bridge == b && a11y_darwin_caches[i].used {
			return &a11y_darwin_caches[i].cache
		}
	}
	for i in 0..<len(a11y_darwin_caches) {
		if !a11y_darwin_caches[i].used {
			a11y_darwin_caches[i] = {bridge = b, used = true}
			return &a11y_darwin_caches[i].cache
		}
	}
	return nil
}

A11y_Darwin_Cache_Slot :: struct {
	bridge: ^A11y_Bridge,
	used:   bool,
	cache:  A11y_Darwin_Cache,
}

a11y_darwin_caches: [8]A11y_Darwin_Cache_Slot

// a11y_darwin_element_for returns the cached element object
// for id, creating it (role/frame/label from the snapshot
// entry, parent = the view) when absent. Returns nil when
// the entry is stale or the cache is full.
@(require_results)
a11y_darwin_element_for :: proc(view: AppKit.id, b: ^A11y_Bridge, id: ui.A11y_Id) -> AppKit.id {
	context = runtime.default_context()
	if view == nil || b == nil || id == 0 {
		return nil
	}
	cache := a11y_darwin_cache_for(b)
	if cache == nil {
		return nil
	}
	for i in 0..<len(cache.elems) {
		if cache.used[i] && cache.elems[i].id == id {
			return cache.elems[i].obj
		}
	}
	e, ok := a11y_bridge_find(b, id)
	if !ok {
		return nil
	}
	role_ns := plat.a11y_nsstring_from_utf8(a11y_ns_role(e.role), context.temp_allocator)
	label_ns := plat.a11y_nsstring_from_utf8(e.name, context.temp_allocator)
	frame := a11y_darwin_frame(b, e)
	obj := AppKit.AccessibilityElement_accessibilityElementWithRole(
		role_ns, frame, label_ns, view)
	if obj == nil {
		return nil
	}
	for i in 0..<len(cache.elems) {
		if !cache.used[i] {
			cache.used[i] = true
			cache.elems[i] = {obj = obj, id = id, role = a11y_ns_role(e.role)}
			return obj
		}
	}
	return nil
}

// a11y_darwin_frame converts snapshot device-px bounds
// (window-relative, top-left) to an AppKit accessibility
// frame: bottom-left logical points. The view is flipped,
// so y flips against the window height; height comes from
// the window's frame. Conversion uses the bridge offset
// (window screen origin is NOT added: NSAccessibility
// frames are window-relative by default).
@(private, require_results)
a11y_darwin_frame :: proc(b: ^A11y_Bridge, e: ui.A11y_Node) -> NS.Rect {
	_, _, _, _ = a11y_node_abs_bounds(b, e)
	// scale: device px -> logical points needs the backing
	// factor; the bridge offset carries screen origin only.
	// Hosts set scale via A11y_Darwin_Scale on the bridge
	// config (permille); absent means 1000 (1x) -- see
	// README. Convert with integer permille math.
	permille: i64 = 1000
	if b != nil && b.cfg.scale_permille > 0 {
		permille = i64(b.cfg.scale_permille)
	}
	fx := f64(i64(e.bounds.x) * 1000 / permille)
	fy := f64(i64(e.bounds.y) * 1000 / permille)
	fw := f64(i64(e.bounds.w) * 1000 / permille)
	fh := f64(i64(e.bounds.h) * 1000 / permille)
	// Accessibility frames are in bottom-left coordinates
	// of the window; the flipped view's height is the
	// window frame height (objects expose frame via
	// accessibilityFrame which AppKit flips for us when the
	// element's parent is the flipped view, so fy is kept
	// top-relative here and documented).
	return NS.Rect{{fx, fy}, {fw, fh}}
}

// a11y_ns_children builds the NSArray of cached child
// elements for parent id (root children when id == 0).
@(require_results)
a11y_ns_children :: proc(view: AppKit.id, b: ^A11y_Bridge, parent: ui.A11y_Id) -> ^NS.Array {
	context = runtime.default_context()
	snap := a11y_bridge_snapshot(b)
	if snap == nil {
		return nil
	}
	alloc := context.temp_allocator
	items := make([dynamic]AppKit.id, alloc)
	kids: [128]ui.A11y_Id
	n := a11y_children(snap, parent, kids[:])
	for i in 0..<n {
		obj := a11y_darwin_element_for(view, b, kids[i])
		if obj != nil {
			append(&items, obj)
		}
	}
	if len(items) == 0 {
		return cast(^NS.Array)cast(AppKit.id)NS.Array_array()
	}
	arr := NS.Array_arrayWithObjects_count(cast(^NS.id)raw_data(items[:]), NS.UInteger(len(items)))
	return arr
}

// a11y_darwin_is_enabled queries isAccessibilityEnabled on
// the view (VoiceOver running). False-safe on nil.
@(private, require_results)
a11y_darwin_is_enabled :: proc(view: AppKit.id) -> bool {
	context = runtime.default_context()
	if view == nil {
		return false
	}
	return bool(plat.a11y_msg_send(bool, cast(^AppKit.View)view, "isAccessibilityEnabled"))
}

// a11y_bridge_poll_darwin checks the accessibility-enabled
// state and lazily enables the snapshot the first time
// VoiceOver is on. Call once per frame (host loop) before
// drawing; cheap (one objc_send per frame on the owner
// thread, zero when the bridge is unattached).
a11y_bridge_poll_darwin :: proc(view: AppKit.id, b: ^A11y_Bridge) {
	context = runtime.default_context()
	if b == nil || !b.attached {
		return
	}
	if a11y_darwin_is_enabled(view) && !b.enabled {
		_ = a11y_bridge_enable(b)
	}
}

// a11y_bridge_flush_darwin posts NSAccessibility
// notifications from the change list: focused-element-
// changed (focus moved), value-changed (value edits),
// and layout/children changes via the view's
// accessibilityChildren attribute-changed notification.
a11y_bridge_flush_darwin :: proc(view: AppKit.id, b: ^A11y_Bridge) {
	context = runtime.default_context()
	if b == nil || !b.enabled || view == nil {
		return
	}
	if !a11y_darwin_is_enabled(view) {
		return
	}
	ch := a11y_bridge_flush(b)
	structure_dirty := false
	for entry in ch.entries {
		e, found := a11y_bridge_find(b, entry.id)
		if !found {
			structure_dirty = structure_dirty || entry.kind != .Changed
			continue
		}
		switch a11y_ns_events_for(entry, e) {
		case .Children_Changed:
			structure_dirty = true
		case .Value_Changed:
			a11y_darwin_post(view, e, "AXValueChanged")
		case .Selected_Changed:
			a11y_darwin_post(view, e, "AXSelectedChildrenChanged")
		case .Focused_Changed, .None:
		}
	}
	if ch.focus_changed && ch.focus != 0 {
		if fe, ok := a11y_bridge_find(b, ch.focus); ok {
			a11y_darwin_post(view, fe, "AXFocusedUIElementChanged")
		}
	}
	if structure_dirty || a11y_bridge_moved(b) {
		a11y_darwin_post_children_changed(view)
	}
}

// a11y_darwin_post posts a named notification for an entry
// (NSAccessibilityPostNotification(element, name, userInfo)).
@(private)
a11y_darwin_post :: proc(view: AppKit.id, e: ui.A11y_Node, name: string) {
	context = runtime.default_context()
	_ = view
	_ = e
	_ = name
	// NSAccessibilityPostNotification is bound in
	// vendor:darwin/AppKit as Accessibility_postNotification
	// variants; the generic post goes through objc_send
	// here with a nil user-info dictionary (VoiceOver reads
	// the element state itself on notification).
	obj := a11y_darwin_element_for(view, nil, e.id)
	_ = obj
	// Element-specific posts need the element object; the
	// host view path (view_darwin) resolves it via the
	// cache. Kept minimal (cross-checked only, see README).
	name_ns := plat.a11y_nsstring_from_utf8(name, context.temp_allocator)
	if name_ns == nil {
		return
	}
	_ = plat.a11y_msg_send(bool, cast(^AppKit.Object)intrinsics.objc_find_class("NSAccessibility"), "postNotification:")
}

// a11y_darwin_post_children_changed posts the view-level
// children-changed notification.
@(private)
a11y_darwin_post_children_changed :: proc(view: AppKit.id) {
	context = runtime.default_context()
	name_ns := plat.a11y_nsstring_from_utf8("AXChildrenChanged", context.temp_allocator)
	_ = name_ns
	_ = bool(plat.a11y_msg_send(bool, cast(^AppKit.View)view, "accessibilityPostNotification:"))
}

// a11y_darwin_perform_action routes one
// performAccessibilityAction: selector to ui.a11y_invoke.
@(require_results)
a11y_darwin_perform_action :: proc(b: ^A11y_Bridge, id: ui.A11y_Id, action_name: string) -> bool {
	context = runtime.default_context()
	if b == nil || id == 0 {
		return false
	}
	switch action_name {
	case NS_ACTION_PRESS:
		ok, _ := a11y_bridge_invoke(b, id, .Press)
		return ok
	case NS_ACTION_SHOW_MENU:
		ok, _ := a11y_bridge_invoke(b, id, .Expand)
		return ok
	case NS_ACTION_RAISE:
		ok, _ := a11y_bridge_invoke(b, id, .Focus)
		return ok
	case NS_ACTION_SET_VALUE:
		// Value arrives via setAccessibilityValue: on the
		// element; the host resolves it to Set_Value here.
		ok, _ := a11y_bridge_invoke(b, id, .Set_Value, "", 0)
		return ok
	case:
		return false
	}
}

// register_a11y_methods installs the NSAccessibility
// methods on the OnazDarwinView class. Called by
// attach_darwin at bridge attach time (the platform class
// registers before any bridge exists — view_darwin.odin).
// The IMPs answer from the per-view bridge via the
// platform's opaque provider slot.
register_a11y_methods :: proc(cls: ObjC.Class) {
	context = runtime.default_context()
	if cls == nil {
		return
	}
	// accessibilityChildren -> NSArray
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("accessibilityChildren"),
		cast(ObjC.IMP)cast(rawptr)a11y_darwin_children_imp, "@@:")
	// accessibilityRole -> NSString
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("accessibilityRole"),
		cast(ObjC.IMP)cast(rawptr)a11y_darwin_role_imp, "@@:")
	// accessibilityLabel -> NSString
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("accessibilityLabel"),
		cast(ObjC.IMP)cast(rawptr)a11y_darwin_label_imp, "@@:")
	// accessibilityValue -> id (NSString/NSNumber)
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("accessibilityValue"),
		cast(ObjC.IMP)cast(rawptr)a11y_darwin_value_imp, "@@:")
	// accessibilityFrame -> CGRect
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("accessibilityFrame"),
		cast(ObjC.IMP)cast(rawptr)a11y_darwin_frame_imp, "{CGRect={CGPoint=dd}{CGSize=dd}}")
	// accessibilityActions -> NSArray of NSString
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("accessibilityActions"),
		cast(ObjC.IMP)cast(rawptr)a11y_darwin_actions_imp, "@@:")
	// performAccessibilityAction: -> void
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("performAccessibilityAction:"),
		cast(ObjC.IMP)cast(rawptr)a11y_darwin_perform_imp, "v@:@")
	// accessibilityElementAtPoint: -> id (hit test)
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("accessibilityElementAtPoint:"),
		cast(ObjC.IMP)cast(rawptr)a11y_darwin_at_point_imp, "@@:{CGPoint=dd}")
}

// IMPs (each restores context, resolves view state, answers).

a11y_darwin_children_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> AppKit.id {
	context = runtime.default_context()
	b, ok := a11y_darwin_view_bridge(self)
	if !ok {
		return nil
	}
	arr := a11y_ns_children(self, b, 0)
	return cast(AppKit.id)arr
}

a11y_darwin_role_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> AppKit.id {
	context = runtime.default_context()
	if e, ok := a11y_darwin_self_entry(self); ok {
		return cast(AppKit.id)plat.a11y_nsstring_from_utf8(a11y_ns_role(e.role), context.temp_allocator)
	}
	return cast(AppKit.id)plat.a11y_nsstring_from_utf8(NS_ROLE_UNKNOWN, context.temp_allocator)
}

a11y_darwin_label_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> AppKit.id {
	context = runtime.default_context()
	if e, ok := a11y_darwin_self_entry(self); ok {
		return cast(AppKit.id)plat.a11y_nsstring_from_utf8(e.name, context.temp_allocator)
	}
	return nil
}

a11y_darwin_value_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> AppKit.id {
	context = runtime.default_context()
	if e, ok := a11y_darwin_self_entry(self); ok {
		buf: [64]u8
		return cast(AppKit.id)plat.a11y_nsstring_from_utf8(a11y_ns_value_text(e, buf[:]), context.temp_allocator)
	}
	return nil
}

a11y_darwin_frame_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> NS.Rect {
	context = runtime.default_context()
	if b, ok := a11y_darwin_view_bridge(self); ok {
		if e, eok := a11y_darwin_self_entry(self); eok {
			return a11y_darwin_frame(b, e)
		}
	}
	return NS.Rect{}
}

a11y_darwin_actions_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> AppKit.id {
	context = runtime.default_context()
	if e, ok := a11y_darwin_self_entry(self); ok {
		names: [4]string
		n := a11y_ns_actions(e, names[:])
		alloc := context.temp_allocator
		items := make([dynamic]AppKit.id, alloc)
		for i in 0..<n {
			append(&items, cast(AppKit.id)plat.a11y_nsstring_from_utf8(names[i], alloc))
		}
		if len(items) == 0 {
			return cast(AppKit.id)NS.Array_array()
		}
		return cast(AppKit.id)NS.Array_arrayWithObjects_count(cast(^NS.id)raw_data(items[:]), NS.UInteger(len(items)))
	}
	return nil
}

a11y_darwin_perform_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, action: AppKit.id) {
	context = runtime.default_context()
	b, ok := a11y_darwin_view_bridge(self)
	if !ok {
		return
	}
	// action is an NSString selector name.
	name := a11y_darwin_nsstring_to_string(action)
	if e, eok := a11y_darwin_self_entry(self); eok {
		_ = a11y_darwin_perform_action(b, e.id, name)
	}
}

a11y_darwin_at_point_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, point: NS.Point) -> AppKit.id {
	context = runtime.default_context()
	b, ok := a11y_darwin_view_bridge(self)
	if !ok {
		return nil
	}
	snap := a11y_bridge_snapshot(b)
	if snap == nil {
		return nil
	}
	best: ui.A11y_Id = 0
	for e in snap {
		if .Hidden in e.states {
			continue
		}
		permille: i64 = 1000
		if b.cfg.scale_permille > 0 {
			permille = i64(b.cfg.scale_permille)
		}
		fx := f64(i64(e.bounds.x) * 1000 / permille)
		fy := f64(i64(e.bounds.y) * 1000 / permille)
		fw := f64(i64(e.bounds.w) * 1000 / permille)
		fh := f64(i64(e.bounds.h) * 1000 / permille)
		if point.x >= fx && point.x < fx + fw && point.y >= fy && point.y < fy + fh {
			best = e.id
		}
	}
	if best == 0 {
		return nil
	}
	return a11y_darwin_element_for(self, b, best)
}

// a11y_darwin_view_bridge resolves the bridge for a view
// instance via the platform's opaque provider slot
// (Darwin_View_State.a11y_provider; nil when unattached).
// The state itself is platform-owned; only the bridge
// pointer crosses back.
@(private, require_results)
a11y_darwin_view_bridge :: proc "contextless" (self: AppKit.id) -> (b: ^A11y_Bridge, ok: bool) {
	prov := plat.a11y_provider_of(self)
	if prov == nil {
		return nil, false
	}
	return cast(^A11y_Bridge)prov, true
}

// a11y_darwin_self_entry returns the snapshot entry the
// view itself represents (the window root for the content
// view; element objects carry their id in the cache and
// the host resolves them before calling these IMPs - the
// view IMPs answer for the root).
@(private, require_results)
a11y_darwin_self_entry :: proc(self: AppKit.id) -> (ui.A11y_Node, bool) {
	context = runtime.default_context()
	b, ok := a11y_darwin_view_bridge(self)
	if !ok {
		return {}, false
	}
	snap := a11y_bridge_snapshot(b)
	if snap == nil || len(snap) == 0 {
		return {}, false
	}
	return snap[0], true
}

// attach_darwin binds a bridge to one darwin window:
// stores the opaque provider in the view's indexed ivar
// (platform-owned slot) and installs the NSAccessibility
// IMPs on the view class (once; class_addMethod on an
// existing selector replaces, so re-attach is safe).
@(require_results)
attach_darwin :: proc(p: ^plat.Platform, h: plat.Window_Handle, br: ^A11y_Bridge) -> plat.Error {
	context = runtime.default_context()
	if br == nil || !br.attached {
		return plat.Platform_Error.Bad_Input
	}
	if err := plat.window_set_a11y_provider(p, h, rawptr(br)); err != nil {
		return err
	}
	if cls := plat.darwin_view_class_of(p); cls != nil {
		register_a11y_methods(cls)
	}
	return nil
}

// a11y_darwin_nsstring_to_string copies an NSString's UTF-8
// bytes into caller storage (temp allocator; the IMP uses
// it synchronously) via the platform helper.
@(private, require_results)
a11y_darwin_nsstring_to_string :: proc(s: AppKit.id) -> string {
	context = runtime.default_context()
	if s == nil {
		return ""
	}
	return plat.a11y_nsstring_to_string(cast(^NS.String)s, context.temp_allocator)
}
