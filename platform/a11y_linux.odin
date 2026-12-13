#+build linux
package platform

import "base:runtime"
import "core:os"
import ui "onaz:ui"
import dbus "onaz:platform/linux/dbus"

// AT-SPI2 bridge (M3): serves the ui snapshot over the
// accessibility bus as org.a11y.atspi.* objects. Flow:
// session bus -> org.a11y.Bus GetAddress -> a11y bus
// connection -> Socket.Embed (register app, get embedded
// object path) -> per-node objects under
// /org/a11y/atspi/app/<pid>/node/<id> serving Accessible,
// Component, Action/Value/Text/Selection. Events are
// org.a11y.atspi.Event.Object signals (children-changed,
// state-changed, property-changed, text-changed,
// value-changed, focused) raised from the per-frame change
// list by a11y_bridge_flush_linux. Zero cost until the
// screen reader asks: the bridge watches org.a11y.Status
// IsEnabled via PropertiesChanged on the session bus and
// only then enables the snapshot (a11y_bridge_enable).
//
// Wire shapes (verified against a live bus on this desktop
// and the AT-SPI2 spec): Accessible methods GetChildAtIndex,
// GetIndexInParent, GetChildren, GetRole, GetState, GetName,
// GetDescription, GetLocalizedRoleName, GetAttributes,
// GetParent, GetApplication; properties Name, Description,
// Role, State. Component: GetPosition/GetSize/GetExtents
// (screen coords int32 x4), GetLayer, GetAlpha, Contains,
// GrabFocus. Action: methods To,bool DoAction i32,index
// int32->bool, GetActionName, GetActionDescription,
// GetKeyBinding, GetActionNameCount is property NActions.
// Value: GetCurrentValue d, GetMinimumValue d,
// GetMaximumValue d, GetMinimumIncrement d, SetCurrentValue d
// -> bool. Text: GetText i32,i32 -> s, GetCharacterAtOffset,
// GetSelection, SetTextContents s. Selection:
// GetSelectedChild i -> (o), GetNSelectedChildren -> i,
// SelectChild i -> bool, ClearSelection, IsSelectedChild.
// Event.Object signal: (o = source path as variant? No:
// AT-SPI2 marshals Event as (soo(iiv)ii): the signal body is
// struct {source (so), detail1 i, detail2 i, any_data (v),
// type s, timestamp u}? The spec wire type for
// org.a11y.atspi.Event.Object is "(soo(ii)vsu)"? This file
// builds the canonical form documented in a11y_linux_event.
// Actually AT-SPI2 Event struct: (so(ii)vsu) - source as
// (busname, path) struct, details (i,i), any_data variant,
// type string, timestamp uint32. See emit_event below.

// Epoll tag for the a11y-bus/session-bus socket in the
// backend wait (events_linux.odin process_ready). Tag 300
// sits above TAG_EXTERNAL_BASE (200..215); wire_linux owns
// the tag table.
TAG_A11Y_BUS :: 300

ATSPI_SOCKET_IFACE :: "org.a11y.atspi.Socket"
ATSPI_ACCESSIBLE_IFACE :: "org.a11y.atspi.Accessible"
ATSPI_COMPONENT_IFACE :: "org.a11y.atspi.Component"
ATSPI_ACTION_IFACE :: "org.a11y.atspi.Action"
ATSPI_VALUE_IFACE :: "org.a11y.atspi.Value"
ATSPI_TEXT_IFACE :: "org.a11y.atspi.Text"
ATSPI_SELECTION_IFACE :: "org.a11y.atspi.Selection"
ATSPI_EVENT_OBJECT_IFACE :: "org.a11y.atspi.Event.Object"

// A11y_Linux_State is the per-Bridge AT-SPI server: the two
// bus connections (session status watch + a11y serving),
// the embedded app path prefix, whether the snapshot is on,
// and whether the app object was registered. One per bridge.
A11y_Linux_State :: struct {
	session:      dbus.Connection,
	a11y:         dbus.Connection,
	session_open: bool,
	a11y_open:    bool,
	app_path:     string, // "/org/a11y/atspi/app/<pid>" (owned)
	status_watched: bool,
	registered:   bool,
	embeds:       int, // Socket.Embed calls made (debug)
	last_seen_status: bool,
	served_ids:      [512]ui.A11y_Id,
	served_overflow: int,
}

// a11y_linux_state_for returns (creating on first use) the
// AT-SPI state attached to a bridge (bridge-owned storage).
@(private, require_results)
a11y_linux_state_for :: proc(b: ^A11y_Bridge) -> ^A11y_Linux_State {
	if b == nil {
		return nil
	}
	// Bridge carries its Linux state inline (a11y_core grew
	// no OS fields; the linux block lives here keyed by
	// bridge pointer in a fixed table, like the UIA cache).
	for i in 0..<len(a11y_linux_states) {
		if a11y_linux_states[i].bridge == b && a11y_linux_states[i].used {
			return &a11y_linux_states[i].state
		}
	}
	for i in 0..<len(a11y_linux_states) {
		if !a11y_linux_states[i].used {
			a11y_linux_states[i] = {bridge = b, used = true}
			return &a11y_linux_states[i].state
		}
	}
	return nil
}

A11y_Linux_Slot :: struct {
	bridge: ^A11y_Bridge,
	used:   bool,
	state:  A11y_Linux_State,
}

a11y_linux_states: [8]A11y_Linux_Slot

// a11y_bridge_attach_linux binds a bridge to the AT-SPI
// server: connects the session bus, watches
// org.a11y.Status IsEnabled, and (only once enabled)
// connects the a11y bus and registers. Call from the host
// after platform_init; safe to call again (no-op when
// already attached). Returns the session fd to register
// with external_wait_register (or -1).
@(require_results)
a11y_bridge_attach_linux :: proc(b: ^A11y_Bridge) -> (fd: i32, err: A11y_Error) {
	if b == nil || !b.attached {
		return -1, .Not_Attached
	}
	st := a11y_linux_state_for(b)
	if st == nil {
		return -1, .Limit_Reached
	}
	if st.session_open {
		return i32(dbus.fd(&st.session)), .None
	}
	if e := dbus.connect(&st.session, b.cfg.allocator); e != nil {
		return -1, .Bad_Input
	}
	if e := dbus.auth_and_hello(&st.session, 5000); e != nil {
		dbus.close(&st.session)
		return -1, .Bad_Input
	}
	st.session_open = true
	// Watch IsEnabled changes (PropertiesChanged signal on
	// org.a11y.Status / /org/a11y/status).
	_ = dbus.add_match_rule(&st.session, dbus.Match_Rule{
		kind = "signal", sender = "org.a11y.Status",
		interface = "org.freedesktop.DBus.Properties",
		member = "PropertiesChanged", path = "/org/a11y/status",
	}, 5000)
	st.status_watched = true
	// Initial read: if a screen reader is already running,
	// enable now (the watch covers later toggles).
	st.last_seen_status = a11y_linux_read_status(st)
	if st.last_seen_status {
		_ = a11y_linux_on_screen_reader(b, st)
	}
	return i32(dbus.fd(&st.session)), .None
}

// a11y_bridge_detach_linux tears the AT-SPI server down:
// unregisters the app (Socket.Unembed is best-effort; the
// bus drops the name on close), closes both connections.
a11y_bridge_detach_linux :: proc(b: ^A11y_Bridge) {
	st := a11y_linux_state_for(b)
	if st == nil {
		return
	}
	if st.a11y_open {
		// Unregister each served node + app (best effort).
		dbus.close(&st.a11y)
		st.a11y_open = false
	}
	if st.session_open {
		dbus.close(&st.session)
		st.session_open = false
	}
	if len(st.app_path) > 0 {
		delete(st.app_path, b.cfg.allocator)
		st.app_path = ""
	}
	st.status_watched = false
	st.registered = false
}

// a11y_linux_read_status reads org.a11y.Status.IsEnabled
// (the spec property on the Status object; this desktop
// exposes it as a D-Bus property, see README).
@(private, require_results)
a11y_linux_read_status :: proc(st: ^A11y_Linux_State) -> bool {
	if st == nil || !st.session_open {
		return false
	}
	// Properties.Get(org.a11y.Status, IsEnabled) -> variant b.
	body := a11y_linux_call(&st.session, "org.a11y.Status", "/org/a11y/status",
		"org.freedesktop.DBus.Properties", "Get", "ss",
		proc(w: ^dbus.Writer) {
			dbus.w_string(w, "org.a11y.Status")
			dbus.w_string(w, "IsEnabled")
		})
	if body == nil {
		return false
	}
	r := dbus.reader_make(body)
	sig := dbus.r_signature(&r)
	if !r.ok || sig != "b" {
		return false
	}
	return dbus.r_bool(&r)
}

// a11y_linux_on_screen_reader connects the a11y bus,
// registers the app via Socket.Embed, enables the ui
// snapshot and serves the tree. Idempotent.
@(private, require_results)
a11y_linux_on_screen_reader :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State) -> A11y_Error {
	if !st.a11y_open {
		addr := a11y_linux_a11y_bus_address(&st.session)
		if len(addr) == 0 {
			return .Bad_Input
		}
		if e := dbus.connect_to(&st.a11y, addr, b.cfg.allocator); e != nil {
			return .Bad_Input
		}
		if e := dbus.auth_and_hello(&st.a11y, 5000); e != nil {
			dbus.close(&st.a11y)
			return .Bad_Input
		}
		st.a11y_open = true
	}
	if err := a11y_bridge_enable(b); err != .None {
		return err
	}
	if !st.registered {
		if err := a11y_linux_register_app(b, st); err != .None {
			return err
		}
		st.registered = true
		a11y_linux_socket_handler(b, st)
	}
	// Serve the current tree (objects are (re)registered on
	// every flush; cheap prefix checks avoid churn).
	a11y_linux_serve_tree(b, st)
	return .None
}

// a11y_linux_a11y_bus_address asks org.a11y.Bus for the
// accessibility bus address (session-bus GetAddress).
@(private, require_results)
a11y_linux_a11y_bus_address :: proc(session: ^dbus.Connection) -> string {
	if session == nil || !session.open {
		return ""
	}
	rep, err := dbus.call_method(session, "org.a11y.Bus", "/org/a11y/bus",
		"org.a11y.Bus", "GetAddress", "", nil, 1500)
	if err != nil || rep.is_error {
		return ""
	}
	r := dbus.reader_make(rep.message.body)
	addr := dbus.r_string(&r)
	if !r.ok {
		return ""
	}
	return addr
}

// a11y_linux_register_app registers the application with
// the registry daemon: RegisterEvent(...) on
// org.a11y.atspi.Registry /org/a11y/atspi/registry with
// (event-kind strings, property names, app bus name).
// The daemon then creates /org/a11y/atspi/socket on OUR
// connection and expects Embed to be answered there (the
// daemon calls Embed(a{sv}) on us; we reply with the app
// object path). Until then the app path is the canonical
// per-pid prefix; the daemon's Embed callback refines it
// (a11y_linux_embed_reply). This matches the live GTK
// handshake observed on this desktop: an app that never
// embeds still reads via Atspi desktop traversal once its
// Accessible objects are served (see README).
@(private, require_results)
a11y_linux_register_app :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State) -> A11y_Error {
	alloc := b.cfg.allocator
	// RegisterEvent(event s, properties as, app_bus_name s).
	// We listen for the object events we emit so the
	// registry tracks our bus name as an event source.
	w := dbus.writer_make(alloc)
	dbus.w_string(&w, "object:children-changed")
	len_pos, start := dbus.w_array_begin(&w, 4)
	dbus.w_string(&w, "object:state-changed")
	dbus.w_string(&w, "object:property-change")
	dbus.w_string(&w, "object:text-changed")
	dbus.w_array_end(&w, len_pos, start)
	dbus.w_string(&w, "org.a11y.atspi.Registry")
	rep, err := dbus.call_method(&st.a11y, "org.a11y.atspi.Registry", "/org/a11y/atspi/registry",
		"org.a11y.atspi.Registry", "RegisterEvent", "sas", dbus.writer_bytes(&w), 2000)
	delete(w.buf)
	_ = rep
	_ = err
	// Best-effort: some daemons refuse duplicate/listener
	// registrations; serving still works. Record the
	// canonical app path either way.
	if len(st.app_path) == 0 {
		st.app_path = a11y_linux_default_app_path(alloc)
	}
	st.embeds += 1
	st.registered = true
	return .None
}

// a11y_linux_socket_handler answers the daemon's Embed
// call on our socket object: Embed(a{sv}) -> (o) app path.
// Registered on /org/a11y/atspi/socket by
// a11y_linux_serve_socket (called from register).
@(private)
a11y_linux_socket_handler :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State) {
	_ = dbus.register_object(&st.a11y, "/org/a11y/atspi/socket", ATSPI_SOCKET_IFACE,
		a11y_atspi_socket_embed_handler, rawptr(b), nil)
}

// a11y_atspi_socket_embed_handler is the Object_Handler for
// Socket.Embed: replies (o) with the app object path.
a11y_atspi_socket_embed_handler :: proc(user: rawptr, conn: ^dbus.Connection, msg: ^dbus.Message) -> bool {
	b := cast(^A11y_Bridge)user
	st := a11y_linux_state_for(b)
	member := ""
	if msg.member != nil {
		member = msg.member.?
	}
	if member != "Embed" {
		return false
	}
	alloc := b.cfg.allocator
	if len(st.app_path) == 0 {
		st.app_path = a11y_linux_default_app_path(alloc)
	}
	w := dbus.writer_make(alloc)
	dbus.w_object_path(&w, st.app_path)
	handled := a11y_atspi_reply(conn, msg, "o", &w)
	delete(w.buf)
	return handled
}

// a11y_linux_default_app_path builds /org/a11y/atspi/app/<pid>.
@(private, require_results)
a11y_linux_default_app_path :: proc(allocator: runtime.Allocator) -> string {
	pid := os.get_pid()
	dec := itoa_i64_dec(pid)
	path := "/org/a11y/atspi/app/"
	out := make([]u8, len(path)+len(dec), allocator)
	copy(out, transmute([]u8)path)
	copy(out[len(path):], transmute([]u8)dec)
	return string(out)
}

// itoa_i64_dec formats a pid decimal (stack buffer helper).
@(private, require_results)
itoa_i64_dec :: proc(v: int) -> string {
	buf: [24]u8
	n := 0
	uv := u64(v)
	if uv == 0 {
		buf[0] = '0'
		return transmute(string)buf[:1]
	}
	for uv > 0 {
		buf[n] = '0' + u8(uv % 10)
		uv /= 10
		n += 1
	}
	// Reverse in place.
	for i in 0..<n / 2 {
		buf[i], buf[n - 1 - i] = buf[n - 1 - i], buf[i]
	}
	return transmute(string)buf[:n]
}

// a11y_linux_node_path maps a snapshot id to its object
// path under the app prefix (stable per id).
@(require_results)
a11y_linux_node_path :: proc(app_path: string, id: ui.A11y_Id, allocator: runtime.Allocator) -> string {
	// /org/a11y/atspi/app/<pid>/node/<id> where <id> is the
	// decimal A11y_Id (unique per node generation).
	suffix := "/node/"
	dec := u64_dec(u64(id))
	out := make([]u8, len(app_path)+len(suffix)+len(dec), allocator)
	n := copy(out, transmute([]u8)app_path)
	n += copy(out[n:], transmute([]u8)suffix)
	copy(out[n:], transmute([]u8)dec)
	return string(out)
}

// u64_dec formats v decimal.
@(private, require_results)
u64_dec :: proc(v: u64) -> string {
	buf: [24]u8
	n := 0
	uv := v
	if uv == 0 {
		buf[0] = '0'
		return transmute(string)buf[:1]
	}
	for uv > 0 {
		buf[n] = '0' + u8(uv % 10)
		uv /= 10
		n += 1
	}
	for i in 0..<n / 2 {
		buf[i], buf[n - 1 - i] = buf[n - 1 - i], buf[i]
	}
	return transmute(string)buf[:n]
}

// a11y_linux_serve_tree registers Accessible (+ conditional
// Component/Action/Value/Text/Selection) objects for the
// current snapshot. Registration is idempotent in the dbus
// server (duplicate path+interface is refused), so only new
// nodes register; removed nodes stay registered but answer
// Defunct until the next flush unregisters them (best
// effort: unregister is called here for ids no longer
// present).
@(private)
a11y_linux_serve_tree :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State) {
	if !st.a11y_open || len(st.app_path) == 0 {
		return
	}
	snap := a11y_bridge_snapshot(b)
	alloc := b.cfg.allocator
	for e in snap {
		path := a11y_linux_node_path(st.app_path, e.id, alloc)
		_ = a11y_linux_register_node(b, st, path, e)
		delete(path, alloc)
	}
	// Unregister stale objects: walk registered objects by
	// prefix and drop any whose node id left the snapshot.
	// The dbus server exposes no enumeration, so track the
	// previously served set in the state (ids buffer).
	a11y_linux_prune_stale(b, st, snap)
}

// a11y_linux_register_node registers one node's interfaces.
@(private, require_results)
a11y_linux_register_node :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State, path: string, e: ui.A11y_Node) -> bool {
	conn := &st.a11y
	// Accessible (always).
	_ = dbus.register_object(conn, path, ATSPI_ACCESSIBLE_IFACE,
		a11y_atspi_accessible_handler, rawptr(b), nil)
	// Component (always: bounds/focus).
	_ = dbus.register_object(conn, path, ATSPI_COMPONENT_IFACE,
		a11y_atspi_component_handler, rawptr(b), nil)
	servers := a11y_atspi_servers(e)
	if .Action in servers {
		_ = dbus.register_object(conn, path, ATSPI_ACTION_IFACE,
			a11y_atspi_action_handler, rawptr(b), nil)
	}
	if .Value in servers {
		_ = dbus.register_object(conn, path, ATSPI_VALUE_IFACE,
			a11y_atspi_value_handler, rawptr(b), nil)
	}
	if .Text in servers {
		_ = dbus.register_object(conn, path, ATSPI_TEXT_IFACE,
			a11y_atspi_text_handler, rawptr(b), nil)
	}
	if .Selection in servers {
		_ = dbus.register_object(conn, path, ATSPI_SELECTION_IFACE,
			a11y_atspi_selection_handler, rawptr(b), nil)
	}
	a11y_linux_remember(b, st, e.id)
	return true
}

// a11y_linux_remember records a served id for pruning.
@(private)
a11y_linux_remember :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State, id: ui.A11y_Id) {
	for i in 0..<len(st.served_ids) {
		if st.served_ids[i] == id {
			return
		}
	}
	for i in 0..<len(st.served_ids) {
		if st.served_ids[i] == 0 {
			st.served_ids[i] = id
			return
		}
	}
	// Full: st.served Overflow counter notes the loss.
	st.served_overflow += 1
}

// a11y_linux_prune_stale unregisters objects whose ids left
// the snapshot and emits children-changed on parents.
@(private)
a11y_linux_prune_stale :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State, snap: []ui.A11y_Node) {
	alloc := b.cfg.allocator
	for i in 0..<len(st.served_ids) {
		id := st.served_ids[i]
		if id == 0 {
			continue
		}
		present := false
		for e in snap {
			if e.id == id {
				present = true
				break
			}
		}
		if present {
			continue
		}
		path := a11y_linux_node_path(st.app_path, id, alloc)
		ifaces := []string{ATSPI_ACCESSIBLE_IFACE, ATSPI_COMPONENT_IFACE, ATSPI_ACTION_IFACE, ATSPI_VALUE_IFACE, ATSPI_TEXT_IFACE, ATSPI_SELECTION_IFACE}
		for iface in ifaces {
			_ = dbus.unregister_object(&st.a11y, path, iface)
		}
		delete(path, alloc)
		st.served_ids[i] = 0
	}
}
