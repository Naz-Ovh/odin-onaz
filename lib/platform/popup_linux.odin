package platform

import "onaz:platform/linux/wayland"

// xdg_popup support (A4) for the Linux backend. A popup is
// a normal Linux_Window slot whose role is an xdg_popup
// instead of an xdg_toplevel: it gets the same surface,
// viewport, fractional scale, shm pools, frame pacing and
// input routing, so window_present / window_info /
// window_close and Configure/Frame/pointer/key events all
// work unchanged. The differences are creation (an
// xdg_positioner sized/anchored by Popup_Options, then
// xdg_surface.get_popup) and lifetime (the compositor owns
// dismissal: popup_done arrives as Close_Request). With
// grab=true the popup grabs the seat with the opening
// press serial, which is how menus dismiss on an outside
// press. Popups and toplevels share the MAX_WINDOWS slots.

@(private, require_results)
popup_anchor_value :: proc(a: Popup_Anchor) -> u32 {
	switch a {
	case .None:
		return wayland.POSITIONER_ANCHOR_NONE
	case .Top:
		return wayland.POSITIONER_ANCHOR_TOP
	case .Bottom:
		return wayland.POSITIONER_ANCHOR_BOTTOM
	case .Left:
		return wayland.POSITIONER_ANCHOR_LEFT
	case .Right:
		return wayland.POSITIONER_ANCHOR_RIGHT
	case .Top_Left:
		return wayland.POSITIONER_ANCHOR_TOP_LEFT
	case .Bottom_Left:
		return wayland.POSITIONER_ANCHOR_BOTTOM_LEFT
	case .Top_Right:
		return wayland.POSITIONER_ANCHOR_TOP_RIGHT
	case .Bottom_Right:
		return wayland.POSITIONER_ANCHOR_BOTTOM_RIGHT
	}
	return wayland.POSITIONER_ANCHOR_NONE
}

@(private, require_results)
popup_gravity_value :: proc(g: Popup_Gravity) -> u32 {
	switch g {
	case .None:
		return wayland.POSITIONER_GRAVITY_NONE
	case .North:
		return wayland.POSITIONER_GRAVITY_TOP
	case .North_East:
		return wayland.POSITIONER_GRAVITY_TOP_RIGHT
	case .East:
		return wayland.POSITIONER_GRAVITY_RIGHT
	case .South_East:
		return wayland.POSITIONER_GRAVITY_BOTTOM_RIGHT
	case .South:
		return wayland.POSITIONER_GRAVITY_BOTTOM
	case .South_West:
		return wayland.POSITIONER_GRAVITY_BOTTOM_LEFT
	case .West:
		return wayland.POSITIONER_GRAVITY_LEFT
	case .North_West:
		return wayland.POSITIONER_GRAVITY_TOP_LEFT
	}
	return wayland.POSITIONER_GRAVITY_NONE
}

@(private, require_results)
popup_constraint_mask :: proc(c: Popup_Constraints) -> u32 {
	mask: u32 = 0
	if .Flip_X in c {
		mask |= wayland.POSITIONER_CONSTRAINT_FLIP_X
	}
	if .Flip_Y in c {
		mask |= wayland.POSITIONER_CONSTRAINT_FLIP_Y
	}
	if .Slide_X in c {
		mask |= wayland.POSITIONER_CONSTRAINT_SLIDE_X
	}
	if .Slide_Y in c {
		mask |= wayland.POSITIONER_CONSTRAINT_SLIDE_Y
	}
	return mask
}

// popup_anchor_point is the anchor point on the rect for
// one anchor kind (surface-local logical pixels).
@(private, require_results)
popup_anchor_point :: proc(r: Rect, a: Popup_Anchor) -> (i32, i32) {
	switch a {
	case .Top:
		return r.x + r.w / 2, r.y
	case .Bottom:
		return r.x + r.w / 2, r.y + r.h
	case .Left:
		return r.x, r.y + r.h / 2
	case .Right:
		return r.x + r.w, r.y + r.h / 2
	case .Bottom_Left:
		return r.x, r.y + r.h
	case .Top_Right:
		return r.x + r.w, r.y
	case .Bottom_Right:
		return r.x + r.w, r.y + r.h
	case .None, .Top_Left:
		return r.x, r.y
	}
	return r.x, r.y
}

// popup_origin_for_gravity is the popup top-left for one
// gravity around anchor point (px, py): the popup extends
// in the gravity direction from the point (South_East puts
// its top-left corner on the point, North_West its
// bottom-right corner, None centres it).
@(private, require_results)
popup_origin_for_gravity :: proc(px: i32, py: i32, w: i32, h: i32, g: Popup_Gravity) -> (i32, i32) {
	switch g {
	case .North:
		return px - w / 2, py - h
	case .North_East:
		return px, py - h
	case .East:
		return px, py - h / 2
	case .South_East:
		return px, py
	case .South:
		return px - w / 2, py
	case .South_West:
		return px - w, py
	case .West:
		return px - w, py - h / 2
	case .North_West:
		return px - w, py - h
	case .None:
		return px - w / 2, py - h / 2
	}
	return px - w / 2, py - h / 2
}

@(private, require_results)
mirror_gravity_x :: proc(g: Popup_Gravity) -> Popup_Gravity {
	switch g {
	case .North_East:
		return .North_West
	case .North_West:
		return .North_East
	case .East:
		return .West
	case .West:
		return .East
	case .South_East:
		return .South_West
	case .South_West:
		return .South_East
	case .None, .North, .South:
		return g
	}
	return g
}

@(private, require_results)
mirror_gravity_y :: proc(g: Popup_Gravity) -> Popup_Gravity {
	switch g {
	case .North:
		return .South
	case .South:
		return .North
	case .North_East:
		return .South_East
	case .South_East:
		return .North_East
	case .North_West:
		return .South_West
	case .South_West:
		return .North_West
	case .None, .East, .West:
		return g
	}
	return g
}

// popup_origin computes the client-side expected popup
// top-left (parent surface-local logical pixels) for one
// anchor rect, popup size, anchor, gravity and constraint
// set. The compositor does the real placement from the
// positioner; this mirrors its xdg semantics (flip mirrors
// the gravity when the popup crosses the parent edge, slide
// then clamps inside the parent) so tests and embedders
// can reason about the result without a compositor. A
// non-positive parent axis disables that axis's flip/slide.
@(private, require_results)
popup_origin :: proc(anchor_rect: Rect, popup_w: i32, popup_h: i32, anchor: Popup_Anchor, gravity: Popup_Gravity, constraints: Popup_Constraints, parent_w: i32, parent_h: i32) -> (i32, i32) {
	px, py := popup_anchor_point(anchor_rect, anchor)
	g := gravity
	x, y := popup_origin_for_gravity(px, py, popup_w, popup_h, g)
	if .Flip_X in constraints && parent_w > 0 && (x < 0 || x + popup_w > parent_w) {
		g = mirror_gravity_x(g)
		x, y = popup_origin_for_gravity(px, py, popup_w, popup_h, g)
	}
	if .Flip_Y in constraints && parent_h > 0 && (y < 0 || y + popup_h > parent_h) {
		g = mirror_gravity_y(g)
		x, y = popup_origin_for_gravity(px, py, popup_w, popup_h, g)
	}
	if .Slide_X in constraints && parent_w > 0 {
		x = min(max(x, 0), max(0, parent_w - popup_w))
	}
	if .Slide_Y in constraints && parent_h > 0 {
		y = min(max(y, 0), max(0, parent_h - popup_h))
	}
	return x, y
}

@(private)
build_get_popup_message :: proc(m: ^wayland.Message, role: u32, popup_id: u32, positioner: u32, parent_role: u32) {
	wayland.message_begin(m, role, wayland.XDG_SURFACE_REQUEST_GET_POPUP)
	wayland.put_new_id(m, popup_id)
	wayland.put_object(m, parent_role)
	wayland.put_object(m, positioner)
}

@(private)
build_popup_grab_message :: proc(m: ^wayland.Message, popup: u32, seat: u32, serial: u32) {
	wayland.message_begin(m, popup, wayland.XDG_POPUP_REQUEST_GRAB)
	wayland.put_object(m, seat)
	wayland.put_uint(m, serial)
}

@(private, require_results)
popup_idx_for_object :: proc(b: ^Linux_Backend, object: u32) -> int {
	if object == 0 {
		return -1
	}
	for i in 0 ..< MAX_WINDOWS {
		w := &b.windows[i]
		if w.occupied && w.is_popup && w.popup == object {
			return i
		}
	}
	return -1
}

// create_popup_role builds surface/viewport/fractional/role
// like create_toplevel_role, then the positioner (size,
// anchor rect/anchor, gravity, constraints from opts), the
// xdg_popup off the parent's role, an optional seat grab,
// destroys the transient positioner and commits.
@(private, require_results)
create_popup_role :: proc(b: ^Linux_Backend, w: ^Linux_Window, parent_role: u32, parent_logical_w: i32, parent_logical_h: i32, opts: Popup_Options) -> bool {
	surface, sok := create_child(b, b.compositor, WL_COMPOSITOR_REQUEST_CREATE_SURFACE, 0, false)
	if !sok {
		return false
	}
	w.surface = surface
	if b.viewporter != 0 {
		vp, vok := create_child(b, b.viewporter, WP_VIEWPORTER_REQUEST_GET_VIEWPORT, w.surface, true)
		if !vok {
			return false
		}
		w.viewport = vp
	}
	if b.scale_manager != 0 && w.viewport != 0 {
		fr, fok := create_child(b, b.scale_manager, WP_FRACTIONAL_SCALE_MANAGER_V1_REQUEST_GET_FRACTIONAL_SCALE, w.surface, true)
		if !fok {
			return false
		}
		w.fractional = fr
	}
	role, rok := create_child(b, b.wm_base, XDG_WM_BASE_REQUEST_GET_XDG_SURFACE, w.surface, true)
	if !rok {
		return false
	}
	w.role = role
	positioner, pok := create_child(b, b.wm_base, wayland.XDG_WM_BASE_REQUEST_CREATE_POSITIONER, 0, false)
	if !pok {
		return false
	}
	pos_ok := request_pair(b, positioner, wayland.XDG_POSITIONER_REQUEST_SET_SIZE, w.width, w.height) &&
		request_quad(b, positioner, wayland.XDG_POSITIONER_REQUEST_SET_ANCHOR_RECT, opts.anchor_rect.x, opts.anchor_rect.y, opts.anchor_rect.w, opts.anchor_rect.h) &&
		request_uint(b, positioner, wayland.XDG_POSITIONER_REQUEST_SET_ANCHOR, popup_anchor_value(opts.anchor)) &&
		request_uint(b, positioner, wayland.XDG_POSITIONER_REQUEST_SET_GRAVITY, popup_gravity_value(opts.gravity)) &&
		request_uint(b, positioner, wayland.XDG_POSITIONER_REQUEST_SET_CONSTRAINT_ADJUSTMENT, popup_constraint_mask(opts.constraints)) &&
		request_pair(b, positioner, wayland.XDG_POSITIONER_REQUEST_SET_PARENT_SIZE, parent_logical_w, parent_logical_h)
	if !pos_ok {
		_ = request_empty(b, positioner, wayland.XDG_POSITIONER_REQUEST_DESTROY)
		return false
	}
	popup_id, perr := wayland.new_id(&b.conn)
	if perr != nil {
		_ = request_empty(b, positioner, wayland.XDG_POSITIONER_REQUEST_DESTROY)
		return false
	}
	m: wayland.Message
	build_get_popup_message(&m, w.role, popup_id, positioner, parent_role)
	if wayland.send(&b.conn, &m) != nil {
		_ = request_empty(b, positioner, wayland.XDG_POSITIONER_REQUEST_DESTROY)
		return false
	}
	w.popup = popup_id
	_ = request_empty(b, positioner, wayland.XDG_POSITIONER_REQUEST_DESTROY)
	if opts.grab {
		gm: wayland.Message
		build_popup_grab_message(&gm, popup_id, b.seat, u32(opts.serial))
		if wayland.send(&b.conn, &gm) != nil {
			return false
		}
	}
	if !request_empty(b, w.surface, WL_SURFACE_REQUEST_COMMIT) {
		return false
	}
	return wayland.flush(&b.conn) == nil
}

// window_open_popup opens an xdg_popup relative to parent
// and returns its normal Window_Handle. The first Configure
// arrives through wait_events like any window; present with
// window_present at the configured physical size. A
// compositor dismissal (outside press under grab, Escape,
// parent close) arrives as Close_Request for the popup.
@(require_results)
window_open_popup :: proc(p: ^Platform, parent: Window_Handle, logical_w, logical_h: i32, opts: Popup_Options, allocator := context.allocator) -> (Window_Handle, Error) {
	_ = allocator
	if err := check_window(p, parent); err != nil {
		return 0, err
	}
	if err := check_logical_size(logical_w, logical_h); err != nil {
		return 0, err
	}
	if err := check_popup_options(opts); err != nil {
		return 0, err
	}
	b, parent_idx, lerr := lookup_window(p, parent)
	if lerr != nil {
		return 0, lerr
	}
	parent_role := b.windows[parent_idx].role
	parent_logical_w := b.windows[parent_idx].width
	parent_logical_h := b.windows[parent_idx].height
	if parent_role == 0 {
		return 0, Platform_Error.Os_Failed
	}
	idx := -1
	for i in 0 ..< MAX_WINDOWS {
		if !b.windows[i].occupied {
			idx = i
			break
		}
	}
	if idx < 0 {
		return 0, Platform_Error.Os_Failed
	}
	w := &b.windows[idx]
	gen := w.generation
	w^ = {}
	if gen == 0 {
		gen = 1
	}
	w.generation = gen
	w.current_idx = -1
	w.parent_idx = -1
	w.handle = make_window_handle(gen, u32(idx))
	if w.handle == 0 {
		w^ = {}
		w.generation = gen
		w.current_idx = -1
		w.parent_idx = -1
		return 0, Platform_Error.Os_Failed
	}
	w.width, w.height = logical_w, logical_h
	w.pending_width, w.pending_height = logical_w, logical_h
	w.scale = PERMILLE_1X120
	w.pending_scale = PERMILLE_1X120
	w.titlebar_option = .Custom
	w.cursor_want = .Default
	w.is_popup = true
	w.parent_idx = parent_idx
	if init(&w.frames, w.slots[:], FRAME_BUFFERS_PER_POOL) != .None {
		w^ = {}
		w.generation = gen
		w.current_idx = -1
		w.parent_idx = -1
		return 0, Platform_Error.Os_Failed
	}
	w.occupied = true
	if !create_popup_role(b, w, parent_role, parent_logical_w, parent_logical_h, opts) {
		close_window_os(b, idx)
		return 0, Platform_Error.Os_Failed
	}
	return w.handle, nil
}

// popup_event handles xdg_popup configure (pending size),
// popup_done (compositor dismissal -> Close_Request, once)
// and repositioned (compositor moved the popup; the
// position is compositor-owned, so the args are consumed
// and otherwise ignored).
@(private, require_results)
popup_event :: proc(b: ^Linux_Backend, idx: int, ev: ^wayland.Event) -> bool {
	w := &b.windows[idx]
	switch ev.opcode {
	case wayland.XDG_POPUP_EVENT_CONFIGURE:
		_, ok1 := arg_int(ev)
		_, ok2 := arg_int(ev)
		cw, ok3 := arg_int(ev)
		ch, ok4 := arg_int(ev)
		if !ok1 || !ok2 || !ok3 || !ok4 {
			return false
		}
		if cw > 0 && ch > 0 {
			nw, nh := clamp_configure_size(cw, ch, w.pending_width, w.pending_height, 0, 0)
			if nw != w.pending_width || nh != w.pending_height {
				w.pending_width, w.pending_height = nw, nh
				w.size_pending = true
			}
		}
		w.frame_wanted = true
		return true
	case wayland.XDG_POPUP_EVENT_POPUP_DONE:
		if !w.close_delivered {
			w.closed = true
			w.ack_pending = false
			w.size_pending = false
			w.scale_pending = false
			w.frame_wanted = false
			w.close_delivered = true
			_ = queue_push(b, Event(Close_Request{window = w.handle}))
		}
		return true
	case wayland.XDG_POPUP_EVENT_REPOSITIONED:
		_, ok := arg_uint(ev)
		return ok
	case:
		return true
	}
}
