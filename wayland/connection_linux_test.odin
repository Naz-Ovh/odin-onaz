// Adapted from opaste (clipboard-manager/src/wayland/connection_linux_test.odin); see README.md.
#+build linux
#+private
package wayland

import "core:sys/linux"
import "core:testing"

// Creates a nonblocking socket pair for connection tests.
@(require_results)
test_pair :: proc(a, b: ^Connection) -> linux.Errno {
	pair: [2]linux.Fd
	err := linux.socketpair(.UNIX, .STREAM, .HOPOPT, &pair)
	if err != nil {
		return err
	}
	err = linux.fcntl(pair[0], .SETFL, linux.Open_Flags{.NONBLOCK})
	if err == nil {
		err = linux.fcntl(pair[1], .SETFL, linux.Open_Flags{.NONBLOCK})
	}
	if err != nil {
		_ = linux.close(pair[0])
		_ = linux.close(pair[1])
		return err
	}
	connect_fd(a, pair[0])
	connect_fd(b, pair[1])
	return nil
}
// Checks descriptor transfer, ownership, and event decoding.
@(test)
test_fd_transfer :: proc(t: ^testing.T) {
	client, server: Connection
	err := test_pair(&client, &server)
	if !testing.expect(t, err == nil) {
		return
	}
	defer close(&client)
	defer close(&server)
	pipes: [2]linux.Fd
	if !testing.expect(t, linux.pipe2(&pipes, {.NONBLOCK, .CLOEXEC}) == nil) {
		return
	}
	defer _ = linux.close(pipes[0])
	m: Message
	message_begin(&m, 7, 3)
	put_string(&m, "text/plain")
	testing.expect(t, put_fd(&m, i32(pipes[1])))
	testing.expect(t, send(&client, &m) == nil)
	testing.expect(t, flush(&client) == nil)
	_, read_err := read_events(&server)
	testing.expect(t, read_err == nil)
	ev, ok, event_err := next_event(&server)
	testing.expect(t, ok && event_err == nil)
	testing.expect_value(t, ev.object, 7)
	testing.expect_value(t, ev.opcode, 3)
	s, string_err := read_string(&ev.args)
	testing.expect_value(t, string_err, .None)
	testing.expect_value(t, s, "text/plain")
	fd, fd_err := take_fd(&server)
	if !testing.expect(t, fd_err == nil) {
		return
	}
	defer _ = linux.close(fd)
	_, write_err := linux.write(fd, transmute([]byte)string("hi"))
	testing.expect(t, write_err == nil)
	buf: [2]byte
	n, pipe_err := linux.read(pipes[0], buf[:])
	testing.expect(t, pipe_err == nil)
	testing.expect_value(t, n, 2)
	testing.expect_value(t, string(buf[:]), "hi")
}
// Checks display events and registry globals.
@(test)
test_events :: proc(t: ^testing.T) {
	client, server: Connection
	if !testing.expect(t, test_pair(&client, &server) == nil) {
		return
	}
	defer close(&client)
	defer close(&server)
	id, id_err := new_id(&client)
	testing.expect(t, id_err == nil)
	testing.expect_value(t, id, 2)
	m: Message
	message_begin(&m, 1, 1)
	put_uint(&m, 5)
	testing.expect(t, send(&server, &m) == nil)
	testing.expect(t, flush(&server) == nil)
	_, re := read_events(&client)
	testing.expect(t, re == nil)
	_, ok, e := next_event(&client)
	testing.expect(t, !ok && e == nil)
	id, id_err = new_id(&client)
	testing.expect(t, id_err == nil)
	testing.expect_value(t, id, 5)
	message_begin(&m, 2, 0)
	put_uint(&m, 9)
	put_string(&m, "wl_seat")
	put_uint(&m, 7)
	testing.expect(t, send(&server, &m) == nil)
	testing.expect(t, flush(&server) == nil)
	_, re = read_events(&client)
	testing.expect(t, re == nil)
	ev, found, ee := next_event(&client)
	testing.expect(t, found && ee == nil)
	g, ge := read_global(&ev)
	testing.expect_value(t, ge, .None)
	testing.expect_value(t, g.name, 9)
	testing.expect_value(t, g.interface, "wl_seat")
	testing.expect_value(t, g.version, 7)
	message_begin(&m, 1, 0)
	put_object(&m, 3)
	put_uint(&m, 2)
	put_string(&m, "bad")
	testing.expect(t, send(&server, &m) == nil)
	testing.expect(t, flush(&server) == nil)
	_, re = read_events(&client)
	testing.expect(t, re == nil)
	_, _, ee = next_event(&client)
	testing.expect(t, ee == Error(Wayland_Error.Protocol_Error))
	testing.expect_value(t, client.error_code, 2)
	testing.expect_value(t, error_message(&client), "bad")
}
// Checks that incomplete messages remain buffered.
@(test)
test_partial :: proc(t: ^testing.T) {
	client, server: Connection
	if !testing.expect(t, test_pair(&client, &server) == nil) {
		return
	}
	defer close(&client)
	defer close(&server)
	m: Message
	message_begin(&m, 4, 2)
	put_uint(&m, 10)
	put_uint(&m, 11)
	testing.expect_value(t, message_finish(&m), .None)
	_, we := linux.write(server.fd, m.buf[:6])
	testing.expect(t, we == nil)
	_, re := read_events(&client)
	testing.expect(t, re == nil)
	_, ok, e := next_event(&client)
	testing.expect(t, !ok && e == nil)
	_, we = linux.write(server.fd, m.buf[6:m.len])
	testing.expect(t, we == nil)
	_, re = read_events(&client)
	testing.expect(t, re == nil)
	ev, found, ee := next_event(&client)
	testing.expect(t, found && ee == nil)
	testing.expect_value(t, ev.object, 4)
	testing.expect_value(t, ev.opcode, 2)
}
// Checks that closing a zero connection is safe.
@(test)
test_zero_close :: proc(t: ^testing.T) {
	c: Connection
	close(&c)
	close(&c)
	testing.expect(t, !c.open)
}
