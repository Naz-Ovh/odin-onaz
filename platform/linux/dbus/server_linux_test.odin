#+build linux
package dbus

import "core:strings"
import "core:sys/linux"
import "core:testing"

DBUS_LIVE_TESTS :: #config(DBUS_LIVE_TESTS, false)

pair_connections :: proc(t: ^testing.T, client, server: ^Connection) {
	fds: [2]linux.Fd
	err := linux.socketpair(.UNIX, .STREAM, .HOPOPT, &fds)
	if !testing.expect(t, err == nil, "socketpair") {
		return
	}
	testing.expect(t, connection_from_fd(client, fds[0]) == nil, "client from fd")
	testing.expect(t, connection_from_fd(server, fds[1]) == nil, "server from fd")
}

Echo_Ctx :: struct {
	calls: int,
	last:  string,
}

echo_handler :: proc(user: rawptr, conn: ^Connection, msg: ^Message) -> bool {
	ctx := cast(^Echo_Ctx)user
	member := msg_str(msg.member)
	if member == "Fail" {
		_ = send_error_reply(conn, msg, ERR_FAILED, "boom")
		return true
	}
	if member != "Echo" {
		return false
	}
	r := reader_make(msg.body)
	s := r_string(&r)
	if !r.ok {
		return false
	}
	ctx.calls += 1
	ctx.last, _ = strings.clone(s, context.temp_allocator)
	w := writer_make(context.temp_allocator)
	w_string(&w, s)
	_ = reply_to(conn, msg, "s", writer_bytes(&w))
	return true
}

socket_call :: proc(t: ^testing.T, client, server: ^Connection, path, iface, member, sig: string, body: []u8) -> Reply {
	serial, serr := send_call(client, "", path, iface, member, sig, body, 1000)
	if !testing.expect(t, serr == nil, "send_call") {
		return {}
	}
	_, derr := poll_dispatch(server)
	if !testing.expect(t, derr == nil, "server dispatch") {
		return {}
	}
	rep, werr := wait_reply(client, serial, 1000)
	testing.expect(t, werr == nil, "wait_reply")
	return rep
}

setup_echo_server :: proc(t: ^testing.T, server: ^Connection, ctx: ^Echo_Ctx) {
	methods := make([]Method_Sig, 2, context.temp_allocator)
	methods[0] = Method_Sig{name = "Echo", in_sig = "s", out_sig = "s"}
	methods[1] = Method_Sig{name = "Fail"}
	err := register_object(server, "/test/Obj", "com.example.Test", echo_handler, ctx, methods)
	testing.expect(t, err == nil, "register object")
}

@(test)
test_server_echo_and_errors :: proc(t: ^testing.T) {
	client, server: Connection
	pair_connections(t, &client, &server)
	defer close(&client)
	defer close(&server)
	ctx: Echo_Ctx
	setup_echo_server(t, &server, &ctx)
	body_w := writer_make(context.temp_allocator)
	w_string(&body_w, "hello")
	rep := socket_call(t, &client, &server, "/test/Obj", "com.example.Test", "Echo", "s", writer_bytes(&body_w))
	testing.expect(t, !rep.is_error, "echo reply ok")
	r := reader_make(rep.message.body)
	testing.expect_value(t, r_string(&r), "hello")
	testing.expect_value(t, ctx.calls, 1)
	testing.expect_value(t, ctx.last, "hello")
	rep = socket_call(t, &client, &server, "/test/Obj", "com.example.Test", "Fail", "", nil)
	testing.expect(t, rep.is_error, "fail is error")
	testing.expect_value(t, rep.error_name, ERR_FAILED)
	testing.expect_value(t, rep.error_text, "boom")
	rep = socket_call(t, &client, &server, "/test/Obj", "com.example.Test", "Nope", "", nil)
	testing.expect(t, rep.is_error, "unknown method is error")
	testing.expect_value(t, rep.error_name, ERR_UNKNOWN_METHOD)
	rep = socket_call(t, &client, &server, "/nope", "com.example.Test", "Echo", "s", writer_bytes(&body_w))
	testing.expect_value(t, rep.error_name, ERR_UNKNOWN_OBJECT)
}

@(test)
test_server_properties :: proc(t: ^testing.T) {
	client, server: Connection
	pair_connections(t, &client, &server)
	defer close(&client)
	defer close(&server)
	ctx: Echo_Ctx
	setup_echo_server(t, &server, &ctx)
	testing.expect(t, register_property(&server, "/test/Obj", "com.example.Test", "Count", "u", Value(u32(7))) == nil)
	testing.expect(t, register_property(&server, "/test/Obj", "com.example.Test", "Title", "s", Value("hi")) == nil)
	// Get Count -> variant u 7.
	w := writer_make(context.temp_allocator)
	w_string(&w, "com.example.Test")
	w_string(&w, "Count")
	rep := socket_call(t, &client, &server, "/test/Obj", "org.freedesktop.DBus.Properties", "Get", "ss", writer_bytes(&w))
	testing.expect(t, !rep.is_error, "get ok")
	r := reader_make(rep.message.body)
	got, ok := read_value(&r, "v")
	testing.expect(t, ok, "get variant reads")
	if v, is_v := got.(Variant_Value); is_v {
		testing.expect_value(t, v.sig, "u")
		testing.expect_value(t, v.val^.(u32), u32(7))
	}
	// GetAll -> both properties.
	w2 := writer_make(context.temp_allocator)
	w_string(&w2, "com.example.Test")
	rep = socket_call(t, &client, &server, "/test/Obj", "org.freedesktop.DBus.Properties", "GetAll", "s", writer_bytes(&w2))
	testing.expect(t, !rep.is_error, "getall ok")
	r2 := reader_make(rep.message.body)
	all, ok2 := read_value(&r2, "a{sv}")
	testing.expect(t, ok2, "getall reads")
	if entries, is_dict := all.([]Dict_Entry); is_dict {
		testing.expect_value(t, len(entries), 2)
	}
	// Set Count=9 -> empty reply, then PropertiesChanged is stashed.
	w3 := writer_make(context.temp_allocator)
	w_string(&w3, "com.example.Test")
	w_string(&w3, "Count")
	w_variant(&w3, "u")
	w_u32(&w3, 9)
	rep = socket_call(t, &client, &server, "/test/Obj", "org.freedesktop.DBus.Properties", "Set", "ssv", writer_bytes(&w3))
	testing.expect(t, !rep.is_error, "set ok")
	sig_msg, has_sig := next_message(&client)
	testing.expect(t, has_sig, "propertieschanged stashed")
	if has_sig {
		testing.expect_value(t, sig_msg.msg_type, u8(MSG_SIGNAL))
		testing.expect_value(t, msg_str(sig_msg.member), "PropertiesChanged")
		sr := reader_make(sig_msg.body)
		testing.expect_value(t, r_string(&sr), "com.example.Test")
		changed, cok := read_value(&sr, "a{sv}")
		testing.expect(t, cok, "changed dict reads")
		if entries, is_dict := changed.([]Dict_Entry); is_dict && len(entries) == 1 {
			testing.expect_value(t, entries[0].key.(string), "Count")
			if v, is_v := entries[0].val.(Variant_Value); is_v {
				testing.expect_value(t, v.val^.(u32), u32(9))
			}
		}
		inv, iok := read_value(&sr, "as")
		testing.expect(t, iok, "invalidated array reads")
		if items, is_arr := inv.([]Value); is_arr {
			testing.expect_value(t, len(items), 0)
		}
	}
	// Unknown property and wrong Set signature are InvalidArgs.
	w4 := writer_make(context.temp_allocator)
	w_string(&w4, "com.example.Test")
	w_string(&w4, "Nope")
	rep = socket_call(t, &client, &server, "/test/Obj", "org.freedesktop.DBus.Properties", "Get", "ss", writer_bytes(&w4))
	testing.expect_value(t, rep.error_name, ERR_INVALID_ARGS)
	w5 := writer_make(context.temp_allocator)
	w_string(&w5, "com.example.Test")
	w_string(&w5, "Count")
	w_variant(&w5, "s")
	w_string(&w5, "nine")
	rep = socket_call(t, &client, &server, "/test/Obj", "org.freedesktop.DBus.Properties", "Set", "ssv", writer_bytes(&w5))
	testing.expect_value(t, rep.error_name, ERR_INVALID_ARGS)
}

@(test)
test_server_introspect :: proc(t: ^testing.T) {
	client, server: Connection
	pair_connections(t, &client, &server)
	defer close(&client)
	defer close(&server)
	ctx: Echo_Ctx
	setup_echo_server(t, &server, &ctx)
	testing.expect(t, register_property(&server, "/test/Obj", "com.example.Test", "Count", "u", Value(u32(1))) == nil)
	rep := socket_call(t, &client, &server, "/test/Obj", "org.freedesktop.DBus.Introspectable", "Introspect", "", nil)
	testing.expect(t, !rep.is_error, "introspect ok")
	r := reader_make(rep.message.body)
	xml := r_string(&r)
	testing.expect(t, r.ok, "xml reads")
	testing.expect(t, strings.contains(xml, "com.example.Test"), "xml interface")
	testing.expect(t, strings.contains(xml, "Echo"), "xml method")
	testing.expect(t, strings.contains(xml, "Count"), "xml property")
	testing.expect(t, strings.contains(xml, "org.freedesktop.DBus.Properties"), "xml properties")
}

Signal_Ctx :: struct {
	count: int,
	text:  string,
}

signal_handler :: proc(user: rawptr, msg: ^Message) -> bool {
	ctx := cast(^Signal_Ctx)user
	r := reader_make(msg.body)
	s := r_string(&r)
	if !r.ok {
		return false
	}
	ctx.count += 1
	ctx.text, _ = strings.clone(s, context.temp_allocator)
	return true
}

@(test)
test_signal_handler_dispatch :: proc(t: ^testing.T) {
	client, server: Connection
	pair_connections(t, &client, &server)
	defer close(&client)
	defer close(&server)
	ctx: Signal_Ctx
	set_signal_handler(&client, signal_handler, &ctx)
	w := writer_make(context.temp_allocator)
	w_string(&w, "ping")
	testing.expect(t, send_signal(&server, "", "/test", "com.example.Ping", "Ping", "s", writer_bytes(&w), 0) == nil)
	handled, err := poll_dispatch(&client)
	testing.expect(t, err == nil, "poll dispatch")
	testing.expect_value(t, handled, 1)
	testing.expect_value(t, ctx.count, 1)
	testing.expect_value(t, ctx.text, "ping")
}

@(test)
test_match_rule_strings :: proc(t: ^testing.T) {
	rule := Match_Rule{kind = "signal", interface = "org.freedesktop.DBus", member = "NameOwnerChanged", arg0 = "org.kde.StatusNotifierWatcher"}
	s, ok := match_rule_string(rule)
	testing.expect(t, ok, "rule renders")
	testing.expect_value(t, s, "type='signal',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.kde.StatusNotifierWatcher'")
	empty, eok := match_rule_string(Match_Rule{})
	testing.expect(t, eok && empty == "", "empty rule renders empty")
	bad_kind := Match_Rule{kind = "bogus"}
	_, bok := match_rule_string(bad_kind)
	testing.expect(t, !bok, "bad kind rejected")
	nb := []u8{97, 10, 98}
	newline_val := string(nb)
	bad_val := Match_Rule{member = newline_val}
	_, vok := match_rule_string(bad_val)
	testing.expect(t, !vok, "newline value rejected")
	qb := []u8{97, 39, 98, 92, 99}
	quoted := Match_Rule{arg0 = string(qb)}
	qs, qok := match_rule_string(quoted)
	testing.expect(t, qok, "quoted rule renders")
	eb := []u8{92, 39}
	esc := string(eb)
	testing.expect(t, strings.contains(qs, esc), "single quote escaped")
	bb := []u8{92, 92}
	testing.expect(t, strings.contains(qs, string(bb)), "backslash escaped")
}

@(test)
test_connection_from_fd_rejects_bad_fd :: proc(t: ^testing.T) {
	c: Connection
	testing.expect_value(t, connection_from_fd(&c, -1), Error(Dbus_Error.Bad_Address))
	close(&c)
}

@(test)
test_live_session_bus :: proc(t: ^testing.T) {
	when !DBUS_LIVE_TESTS {
		return
	}
	c: Connection
	if !testing.expect(t, connect(&c) == nil, "live connect") {
		return
	}
	defer close(&c)
	if !testing.expect(t, auth_and_hello(&c, 3000) == nil, "live hello") {
		return
	}
	code, err := request_name(&c, "org.example.FdmDbusLiveTest", 3000)
	testing.expect(t, err == nil && code != 0, "live request name")
	rule := Match_Rule{kind = "signal", interface = "org.freedesktop.DBus", member = "NameOwnerChanged"}
	testing.expect(t, add_match_rule(&c, rule, 3000) == nil, "live add match")
	testing.expect(t, remove_match(&c, "type='signal',interface='org.freedesktop.DBus',member='NameOwnerChanged'", 3000) == nil, "live remove match")
	_, rerr := release_name(&c, "org.example.FdmDbusLiveTest", 3000)
	testing.expect(t, rerr == nil, "live release name")
}
