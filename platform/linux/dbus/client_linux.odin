// General client operations: serial-matched method calls with
// error mapping, match rules, name ownership, and alternate bus
// addresses. Routing of interleaved signals/calls shares
// route_message with the object server (server_linux.odin).
package dbus

import "base:runtime"
import "core:os"
import "core:strings"
import "core:sys/linux"

// Standard D-Bus error names sent by the object server.
ERR_UNKNOWN_OBJECT :: "org.freedesktop.DBus.Error.UnknownObject"
ERR_UNKNOWN_INTERFACE :: "org.freedesktop.DBus.Error.UnknownInterface"
ERR_UNKNOWN_METHOD :: "org.freedesktop.DBus.Error.UnknownMethod"
ERR_UNKNOWN_PROPERTY :: "org.freedesktop.DBus.Error.UnknownProperty"
ERR_INVALID_ARGS :: "org.freedesktop.DBus.Error.InvalidArgs"
ERR_FAILED :: "org.freedesktop.DBus.Error.Failed"

// Reply is the outcome of a method call matched by serial. message
// follows the same pool lifetime as next_message results.
Reply :: struct {
	is_error:   bool,
	error_name: string,
	error_text: string,
	message:    Message,
}

// alloc_serial returns the next outbound serial (never zero).
alloc_serial :: proc(c: ^Connection) -> u32 {
	serial := c.next_serial
	c.next_serial += 1
	if c.next_serial == 0 {
		c.next_serial = 1
	}
	return serial
}

// send_message encodes hdr (its serial is allocated when zero),
// queues it, and flushes within timeout_ms.
send_message :: proc(c: ^Connection, hdr: Header, body: []u8, timeout_ms: i32) -> (serial: u32, err: Error) {
	h := hdr
	if h.serial == 0 {
		h.serial = alloc_serial(c)
	}
	bytes := encode_message(h, body, context.temp_allocator)
	queue_bytes(c, bytes, timeout_ms) or_return
	flush(c, timeout_ms) or_return
	return h.serial, nil
}

// send_signal broadcasts (dest "") or targets one signal.
send_signal :: proc(c: ^Connection, dest, path, iface, member, sig: string, body: []u8, timeout_ms: i32) -> Error {
	hdr := Header{msg_type = MSG_SIGNAL, path = path, interface = iface, member = member, signature = sig}
	if len(dest) > 0 {
		hdr.destination = dest
	}
	_, err := send_message(c, hdr, body, timeout_ms)
	return err
}

// reply_to sends a method-return reply to req.
reply_to :: proc(c: ^Connection, req: ^Message, sig: string, body: []u8) -> Error {
	hdr := Header{msg_type = MSG_METHOD_RETURN, reply_serial = req.serial, signature = sig}
	if req.sender != nil {
		hdr.destination = req.sender.?
	}
	_, err := send_message(c, hdr, body, 0)
	return err
}

// send_error_reply sends an error reply with name and message text.
send_error_reply :: proc(c: ^Connection, req: ^Message, name, text: string) -> Error {
	w := writer_make(context.temp_allocator)
	w_string(&w, text)
	hdr := Header{msg_type = MSG_ERROR, reply_serial = req.serial, error_name = name, signature = "s"}
	if req.sender != nil {
		hdr.destination = req.sender.?
	}
	_, err := send_message(c, hdr, writer_bytes(&w), 0)
	return err
}

// route_message consumes msg via the signal handler or the object
// server. Returns false when the caller should stash the message.
route_message :: proc(c: ^Connection, msg: ^Message) -> bool {
	if msg.msg_type == MSG_SIGNAL && c.signal_handler != nil {
		return c.signal_handler(c.signal_user, msg)
	}
	if msg.msg_type == MSG_METHOD_CALL && len(c.objects) > 0 {
		return serve_message(c, msg)
	}
	return false
}

make_reply :: proc(msg: Message) -> Reply {
	rep := Reply{message = msg}
	if msg.msg_type == MSG_ERROR {
		rep.is_error = true
		if msg.error_name != nil {
			rep.error_name = msg.error_name.?
		}
		if len(msg.signature) > 0 && msg.signature[0] == 's' {
			r := reader_make(msg.body)
			text := r_string(&r)
			if r.ok {
				rep.error_text = text
			}
		}
	}
	return rep
}

is_reply_for :: proc(msg: Message, serial: u32) -> bool {
	return (msg.msg_type == MSG_METHOD_RETURN || msg.msg_type == MSG_ERROR) &&
		msg.reply_serial != nil && msg.reply_serial.? == serial
}

// wait_reply waits for the reply to a call sent with send_call.
// Interleaved signals and calls are routed; other replies are
// stashed for later next_message/wait_reply calls.
wait_reply :: proc(c: ^Connection, serial: u32, timeout_ms: i32) -> (Reply, Error) {
	// A matching reply may already sit in the pending stash.
	saved: [QUEUE_MAX]Message
	saved_n := 0
	for c.p_count > 0 {
		msg, ok := take_pending(c)
		if !ok { break }
		saved[saved_n] = msg
		saved_n += 1
	}
	for i in 0 ..< saved_n {
		msg := saved[i]
		if is_reply_for(msg, serial) {
			return make_reply(msg), nil
		}
		if !route_message(c, &msg) {
			stash_message(c, msg)
		}
	}
	deadline := now_ms() + i64(timeout_ms)
	for {
		if remaining_ms(deadline) <= 0 {
			return {}, Dbus_Error.Timed_Out
		}
		if werr := wait_readable(c, remaining_ms(deadline)); werr != nil {
			return {}, werr
		}
		if _, perr := poll_read(c); perr != nil {
			return {}, perr
		}
		for {
			msg, has := pop_queue(c)
			if !has { break }
			if is_reply_for(msg, serial) {
				return make_reply(msg), nil
			}
			if !route_message(c, &msg) {
				stash_message(c, msg)
			}
		}
	}
}

// call_method sends a method call and waits for its serial reply.
// Error replies map to Reply.is_error with the D-Bus error name
// and message; transport failures return an Error instead.
call_method :: proc(
	c: ^Connection, dest, path, iface, member, sig: string, body: []u8, timeout_ms: i32,
) -> (Reply, Error) {
	serial, serr := send_call(c, dest, path, iface, member, sig, body, timeout_ms)
	if serr != nil {
		return {}, serr
	}
	return wait_reply(c, serial, timeout_ms)
}

// Match_Rule is one AddMatch rule. Empty fields are omitted.
Match_Rule :: struct {
	kind, sender, interface, member, path, path_namespace, destination, arg0, arg1: string,
}

match_value_ok :: proc(v: string) -> bool {
	for ch in transmute([]u8)v {
		if ch == 10 || ch == 13 || ch == 0 {
			return false
		}
	}
	return true
}

// match_rule_string renders rule in bus syntax, e.g.
// type='signal',interface='org.freedesktop.DBus',member='NameOwnerChanged'.
// Single quotes and backslashes in values are backslash-escaped.
match_rule_string :: proc(rule: Match_Rule, allocator := context.temp_allocator) -> (string, bool) {
	switch rule.kind {
	case "", "signal", "method_call", "method_return", "error":
	case:
		return "", false
	}
	parts := [9]struct{ key, val: string }{
		{"type=", rule.kind},
		{"sender=", rule.sender},
		{"interface=", rule.interface},
		{"member=", rule.member},
		{"path=", rule.path},
		{"path_namespace=", rule.path_namespace},
		{"destination=", rule.destination},
		{"arg0=", rule.arg0},
		{"arg1=", rule.arg1},
	}
	b := strings.builder_make(allocator)
	first := true
	for part in parts {
		if len(part.val) == 0 {
			continue
		}
		if !match_value_ok(part.val) {
			return "", false
		}
		if !first {
			strings.write_byte(&b, ',')
		}
		first = false
		strings.write_string(&b, part.key)
		strings.write_byte(&b, 39)
		for ch in transmute([]u8)part.val {
			if ch == 39 || ch == 92 {
				strings.write_byte(&b, 92)
			}
			strings.write_byte(&b, ch)
		}
		strings.write_byte(&b, 39)
	}
	return strings.to_string(b), true
}

bus_call_no_reply :: proc(c: ^Connection, member, rule: string, timeout_ms: i32) -> Error {
	w := writer_make(context.temp_allocator)
	w_string(&w, rule)
	rep, err := call_method(c, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", member, "s", writer_bytes(&w), timeout_ms)
	if err != nil {
		return err
	}
	if rep.is_error {
		return Dbus_Error.Remote_Error
	}
	return nil
}

// add_match subscribes to signals matching a raw match-rule string.
add_match :: proc(c: ^Connection, rule: string, timeout_ms: i32) -> Error {
	return bus_call_no_reply(c, "AddMatch", rule, timeout_ms)
}

// add_match_rule renders rule and subscribes to it.
add_match_rule :: proc(c: ^Connection, rule: Match_Rule, timeout_ms: i32) -> Error {
	s, ok := match_rule_string(rule, context.temp_allocator)
	if !ok {
		return Dbus_Error.Invalid_Argument
	}
	return add_match(c, s, timeout_ms)
}

// remove_match drops a raw match-rule subscription.
remove_match :: proc(c: ^Connection, rule: string, timeout_ms: i32) -> Error {
	return bus_call_no_reply(c, "RemoveMatch", rule, timeout_ms)
}

// request_name asks the bus for a well-known name (flags 0) and
// returns the RequestName result code (1 = primary owner).
request_name :: proc(c: ^Connection, name: string, timeout_ms: i32) -> (u32, Error) {
	w := writer_make(context.temp_allocator)
	w_string(&w, name)
	w_u32(&w, 0)
	rep, err := call_method(c, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName", "su", writer_bytes(&w), timeout_ms)
	if err != nil {
		return 0, err
	}
	if rep.is_error {
		return 0, Dbus_Error.Remote_Error
	}
	r := reader_make(rep.message.body)
	code := r_u32(&r)
	if !r.ok {
		return 0, Dbus_Error.Invalid_Message
	}
	return code, nil
}

// release_name gives up a previously requested well-known name.
release_name :: proc(c: ^Connection, name: string, timeout_ms: i32) -> (u32, Error) {
	w := writer_make(context.temp_allocator)
	w_string(&w, name)
	rep, err := call_method(c, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ReleaseName", "s", writer_bytes(&w), timeout_ms)
	if err != nil {
		return 0, err
	}
	if rep.is_error {
		return 0, Dbus_Error.Remote_Error
	}
	r := reader_make(rep.message.body)
	code := r_u32(&r)
	if !r.ok {
		return 0, Dbus_Error.Invalid_Message
	}
	return code, nil
}

// connect_to opens a connection to a full D-Bus address string
// (unix:path=, unix:abstract=, in a ;-separated list).
connect_to :: proc(c: ^Connection, address: string, allocator := context.allocator) -> Error {
	sun: linux.Sock_Addr_Un
	if !parse_bus_address(address, &sun, context.temp_allocator) {
		return Dbus_Error.Bad_Address
	}
	return open_unix(c, &sun, allocator)
}

// connect_system opens the system bus: DBUS_SYSTEM_BUS_ADDRESS when
// set, else the well-known /run/dbus/system_bus_socket path.
connect_system :: proc(c: ^Connection, allocator := context.allocator) -> Error {
	if addr, found := os.lookup_env("DBUS_SYSTEM_BUS_ADDRESS", context.temp_allocator); found && len(addr) > 0 {
		return connect_to(c, addr, allocator)
	}
	return connect_to(c, "unix:path=/run/dbus/system_bus_socket", allocator)
}

// connection_from_fd adopts a connected stream socket (for example
// one end of a socketpair) as a non-blocking D-Bus connection.
connection_from_fd :: proc(c: ^Connection, fd_value: linux.Fd, allocator := context.allocator) -> Error {
	if fd_value < 0 {
		return Dbus_Error.Bad_Address
	}
	flags, ferr := linux.fcntl_getfl(fd_value, .GETFL)
	if ferr != nil {
		return ferr
	}
	flags += {.NONBLOCK}
	if serr := linux.fcntl_setfl(fd_value, .SETFL, flags); serr != nil {
		return serr
	}
	c^ = {}
	c.fd = fd_value
	c.open = true
	c.allocator = allocator
	c.next_serial = 1
	return nil
}

// conn_allocator resolves the connection allocator (context default
// for a zero Connection value used only in tests).
conn_allocator :: proc(c: ^Connection) -> runtime.Allocator {
	if c.allocator.procedure == nil {
		return context.allocator
	}
	return c.allocator
}
