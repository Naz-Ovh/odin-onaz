#+build linux
package preferences

import "core:sys/linux"
import "core:testing"
import "onaz:platform"
import dbus "onaz:platform/linux/dbus"

// sent_members reads what the watcher wrote and returns the method names.
@(private = "file")
expect_calls :: proc(t: ^testing.T, peer: linux.Fd, members: []string, loc := #caller_location) -> (last_serial: u32) {
	buf: [4096]u8
	n, err := linux.read(peer, buf[:])
	testing.expect(t, err == nil, "peer read", loc = loc)
	off := 0
	for member in members {
		msg, used, status := dbus.decode_message(buf[off:n])
		testing.expect_value(t, status, dbus.Decode_Status.Ok, loc = loc)
		testing.expect_value(t, msg.member.? or_else "", member, loc = loc)
		last_serial = msg.serial
		off += used
	}
	testing.expect_value(t, off, n, loc = loc)
	return
}

// deliver sends one portal message and runs it through the platform wait.
@(private = "file")
deliver :: proc(t: ^testing.T, w: ^Watcher, peer: linux.Fd, hdr: dbus.Header, body: []u8) -> (changed: bool) {
	bytes := dbus.encode_message(hdr, body, context.allocator)
	defer delete(bytes)
	// encode_message has no sender field, so add it as the bus would.
	stamped := with_sender(bytes, OWNER)
	defer delete(stamped)
	_, err := linux.write(peer, stamped)
	testing.expect(t, err == nil, "peer write")
	return pump(t, w)
}

@(private = "file")
pump :: proc(t: ^testing.T, w: ^Watcher) -> (changed: bool) {
	batch, err := platform.wait_events(w.platform, 1000)
	testing.expect(t, err == nil && len(batch) == 1, "one external event")
	for ev in batch {
		ready := ev.(platform.External_Ready) or_continue
		mine: bool
		mine, changed = handle(w, ready)
		testing.expect(t, mine, "the watcher owns its event")
	}
	return
}

// with_sender appends a sender header field to an encoded message.
@(private = "file")
with_sender :: proc(bytes: []u8, sender: string) -> []u8 {
	fields := int(dbus.read_u32le(bytes[12:16]))
	body := bytes[dbus.align8_up(16 + fields):]
	w := dbus.writer_make(context.allocator)
	append(&w.buf, ..bytes[:16 + fields])
	dbus.hdr_field_string(&w, dbus.HDR_SENDER, "s", sender)
	n := u32(len(w.buf) - 16)
	for i in 0 ..< 4 {
		w.buf[12 + i] = u8(n >> uint(8 * i))
	}
	dbus.w_align(&w, 8)
	append(&w.buf, ..body)
	return w.buf[:]
}

@(test)
test_fallback_change_and_lost_connection :: proc(t: ^testing.T) {
	p, perr := platform.platform_init()
	testing.expect(t, perr == nil && p != nil, "platform_init")
	defer platform.platform_destroy(p)
	pair: [2]linux.Fd
	testing.expect(t, linux.socketpair(.UNIX, .STREAM, .HOPOPT, &pair) == nil, "socketpair")
	peer := pair[1]
	conn := new(dbus.Connection)
	testing.expect(t, dbus.connection_from_fd(conn, pair[0]) == nil, "adopt fd")

	w: Watcher
	defer stop(&w)
	testing.expect_value(t, attach(&w, p, conn, context.allocator), Error.None)
	serial := expect_calls(t, peer, {"AddMatch", "AddMatch", "ReadOne"})

	missing := dbus.Header{
		msg_type = dbus.MSG_ERROR, serial = 1, reply_serial = serial, error_name = PORTAL_NOT_FOUND,
	}
	testing.expect(t, !deliver(t, &w, peer, missing, nil), "a fallback changes nothing")
	serial = expect_calls(t, peer, {"AddMatch", "ReadOne"})

	body := variant_body(nil, "b", 0)
	defer delete(body.buf)
	answer := dbus.Header{msg_type = dbus.MSG_METHOD_RETURN, serial = 2, reply_serial = serial, signature = "v"}
	testing.expect(t, deliver(t, &w, peer, answer, body.buf[:]), "animations off is a change")
	testing.expect_value(t, current(&w), Preferences{reduced_motion = true})

	id := w.backend.wait_id
	testing.expect(t, linux.close(peer) == nil, "close peer")
	testing.expect(t, !pump(t, &w), "a lost bus keeps the value")
	testing.expect(t, w.backend.conn == nil, "the connection is freed")
	testing.expect(t, platform.external_wait_unregister(p, id) != nil, "already unregistered")
	mine, changed := handle(&w, {id = id})
	testing.expect(t, mine && !changed, "a queued stale event stays ours")
	batch, err := platform.wait_events(p, 0)
	testing.expect(t, err == nil && len(batch) == 0, "nothing stays ready")
}
