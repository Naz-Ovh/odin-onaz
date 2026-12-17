// Adapted from opaste (clipboard-manager/src/wayland/connection_linux.odin); see README.md.
package wayland

import "base:runtime"
import "core:os"
import "core:sys/linux"

// Capacity of the input buffer.
IN_CAP :: 16384
// Capacity of the output buffer.
OUT_CAP :: 8192
// Maximum number of queued descriptors.
FDS_MAX :: 28
// Bounded flush wait in milliseconds.
FLUSH_TIMEOUT_MS :: 1000
// Errors from protocol, system calls, or allocation.
Error :: union #shared_nil {
	Wayland_Error,
	linux.Errno,
	runtime.Allocator_Error,
}
// Linux ancillary message header.
Cmsg_Header :: struct {
	len:   uint,
	level: i32,
	kind:  i32,
}
// A zero connection is closed.
Connection :: struct {
	fd:           linux.Fd,
	open:         bool,
	out:          [OUT_CAP]byte,
	out_len:      int,
	out_fds:      [FDS_MAX]linux.Fd,
	out_fd_count: int,
	input:        [IN_CAP]byte,
	in_start:     int,
	in_end:       int,
	in_fds:       [FDS_MAX]linux.Fd,
	in_fd_head:   int,
	in_fd_count:  int,
	next_id:      u32,
	free_ids:     [dynamic]u32,
	error_object: u32,
	error_code:   u32,
	error_text:   [256]byte,
	error_len:    int,
}
// Initializes a connection around an owned descriptor.
@(private)
adopt :: proc(c: ^Connection, fd: linux.Fd, allocator: runtime.Allocator) {
	c^ = {}
	c.fd = fd
	c.open = true
	c.next_id = 2
	c.free_ids = make([dynamic]u32, allocator)
}
// Connects to the configured compositor socket.
@(require_results)
connect :: proc(c: ^Connection, allocator := context.allocator) -> (err: Error) {
	display, found := os.lookup_env("WAYLAND_DISPLAY", context.temp_allocator)
	if !found || len(display) == 0 {
		display = "wayland-0"
	}
	addr: linux.Sock_Addr_Un
	addr.sun_family = .UNIX
	if display[0] == '/' {
		if len(display) + 1 > len(addr.sun_path) {
			return Wayland_Error.Path_Too_Long
		}
		copy(addr.sun_path[:], transmute([]byte)display)
	} else {
		dir, ok := os.lookup_env("XDG_RUNTIME_DIR", context.temp_allocator)
		if !ok || len(dir) == 0 {
			return Wayland_Error.No_Display
		}
		if len(dir) + 1 + len(display) + 1 > len(addr.sun_path) {
			return Wayland_Error.Path_Too_Long
		}
		copy(addr.sun_path[:], transmute([]byte)dir)
		addr.sun_path[len(dir)] = '/'
		copy(addr.sun_path[len(dir) + 1:], transmute([]byte)display)
	}
	fd, socket_err := linux.socket(.UNIX, .STREAM, {.NONBLOCK, .CLOEXEC}, .HOPOPT)
	if socket_err != nil {
		return socket_err
	}
	defer if err != nil {
		_ = linux.close(fd)
	}
	connect_err := linux.connect(fd, &addr)
	if connect_err == .ENOENT || connect_err == .ECONNREFUSED {
		return Wayland_Error.No_Display
	}
	if connect_err != nil {
		return connect_err
	}
	adopt(c, fd, allocator)
	return nil
}
// Adopts an already connected descriptor without changing its flags.
connect_fd :: proc(c: ^Connection, fd: linux.Fd, allocator := context.allocator) {
	adopt(c, fd, allocator)
}
// Closes the socket and all owned queued descriptors.
close :: proc(c: ^Connection) {
	if c.open {
		_ = linux.close(c.fd)
		for fd in c.out_fds[:c.out_fd_count] {
			_ = linux.close(fd)
		}
		for i in 0 ..< c.in_fd_count {
			_ = linux.close(c.in_fds[(c.in_fd_head + i) % FDS_MAX])
		}
		delete(c.free_ids)
	}
	c^ = {}
}
// Allocates an identifier, reusing deleted client identifiers first.
@(require_results)
new_id :: proc(c: ^Connection) -> (u32, Error) {
	if len(c.free_ids) > 0 {
		id := c.free_ids[len(c.free_ids) - 1]
		_ = pop(&c.free_ids)
		return id, nil
	}
	if c.next_id >= SERVER_ID_MIN {
		return 0, Wayland_Error.Out_Of_Ids
	}
	id := c.next_id
	c.next_id += 1
	return id, nil
}
// Enqueues a request and takes ownership of its descriptors.
@(require_results)
send :: proc(c: ^Connection, m: ^Message) -> Error {
	finish_err := message_finish(m)
	if finish_err != .None {
		for fd in m.fds[:m.fd_count] {
			_ = linux.close(linux.Fd(fd))
		}
		m.fd_count = 0
		return finish_err
	}
	if c.out_len + m.len > OUT_CAP || c.out_fd_count + m.fd_count > FDS_MAX {
		if err := flush(c); err != nil {
			for fd in m.fds[:m.fd_count] {
				_ = linux.close(linux.Fd(fd))
			}
			m.fd_count = 0
			return err
		}
	}
	copy(c.out[c.out_len:], m.buf[:m.len])
	c.out_len += m.len
	for fd in m.fds[:m.fd_count] {
		c.out_fds[c.out_fd_count] = linux.Fd(fd)
		c.out_fd_count += 1
	}
	m.fd_count = 0
	return nil
}
// Sends buffered requests, waiting for writable space for a bounded time.
@(require_results)
flush :: proc(c: ^Connection) -> Error {
	for c.out_len > 0 {
		vec := [1]linux.IO_Vec{{base = raw_data(c.out[:]), len = uint(c.out_len)}}
		control: [(16 + 4 * FDS_MAX + 7) / 8]u64
		msg := linux.Msg_Hdr {
			iov = vec[:],
		}
		if c.out_fd_count > 0 {
			bytes := ([^]byte)(raw_data(control[:]))[:len(control) * 8]
			header := cast(^Cmsg_Header)raw_data(bytes)
			header^ = {
				len   = uint(16 + 4 * c.out_fd_count),
				level = 1,
				kind  = 1,
			}
			for i in 0 ..< c.out_fd_count {
				(cast(^linux.Fd)raw_data(bytes[16 + i * 4:]))^ = c.out_fds[i]
			}
			msg.control = bytes[:(int(header.len) + 7) &~ 7]
		}
		n, err := linux.sendmsg(c.fd, &msg, {.NOSIGNAL, .DONTWAIT})
		if err == .EINTR {
			continue
		}
		if err == .EAGAIN {
			fds := [1]linux.Poll_Fd{{fd = c.fd, events = {.OUT}}}
			for {
				ready, poll_err := linux.poll(fds[:], FLUSH_TIMEOUT_MS)
				if poll_err == .EINTR {
					continue
				}
				if poll_err != nil {
					return poll_err
				}
				if ready == 0 {
					return Wayland_Error.Timed_Out
				}
				break
			}
			continue
		}
		if err == .EPIPE || err == .ECONNRESET || (err == nil && n == 0) {
			return Wayland_Error.Connection_Lost
		}
		if err != nil {
			return err
		}
		for fd in c.out_fds[:c.out_fd_count] {
			_ = linux.close(fd)
		}
		c.out_fd_count = 0
		copy(c.out[:], c.out[n:c.out_len])
		c.out_len -= n
	}
	return nil
}
// Reads available bytes and ancillary descriptors without waiting.
@(require_results)
read_events :: proc(c: ^Connection) -> (received: int, err: Error) {
	if c.in_start > 0 {
		copy(c.input[:], c.input[c.in_start:c.in_end])
		c.in_end -= c.in_start
		c.in_start = 0
	}
	if c.in_end == IN_CAP {
		return 0, Wayland_Error.Message_Too_Large
	}
	control: [(16 + 4 * FDS_MAX + 7) / 8]u64
	bytes := ([^]byte)(raw_data(control[:]))[:len(control) * 8]
	vec := [1]linux.IO_Vec{{base = raw_data(c.input[c.in_end:]), len = uint(IN_CAP - c.in_end)}}
	msg := linux.Msg_Hdr {
		iov     = vec[:],
		control = bytes,
	}
	for {
		n, recv_err := linux.recvmsg(c.fd, &msg, {.DONTWAIT, .CMSG_CLOEXEC})
		if recv_err == .EINTR {
			continue
		}
		if recv_err == .EAGAIN {
			return 0, nil
		}
		if recv_err == .ECONNRESET || (recv_err == nil && n == 0) {
			return 0, Wayland_Error.Connection_Lost
		}
		if recv_err != nil {
			return 0, recv_err
		}
		received = n
		c.in_end += n
		break
	}
	overflow := .CTRUNC in msg.flags
	pos := 0
	for pos + 16 <= len(msg.control) {
		header := cast(^Cmsg_Header)raw_data(bytes[pos:])
		if header.len < 16 || header.len > uint(int(len(msg.control)) - pos) {
			return received, Wayland_Error.Malformed
		}
		if header.level == 1 && header.kind == 1 {
			for i in 0 ..< (int(header.len) - 16) / 4 {
				fd := (cast(^linux.Fd)raw_data(bytes[pos + 16 + i * 4:]))^
				if c.in_fd_count == FDS_MAX {
					_ = linux.close(fd)
					overflow = true
				} else {
					c.in_fds[(c.in_fd_head + c.in_fd_count) % FDS_MAX] = fd
					c.in_fd_count += 1
				}
			}
		}
		pos += (int(header.len) + 7) &~ 7
	}
	if overflow {
		return received, Wayland_Error.Too_Many_Fds
	}
	return received, nil
}
// Waits only for the startup roundtrip, never for the daemon loop.
@(require_results)
wait_readable :: proc(c: ^Connection, timeout_ms: i32) -> Error {
	fds := [1]linux.Poll_Fd{{fd = c.fd, events = {.IN}}}
	for {
		n, err := linux.poll(fds[:], timeout_ms)
		if err == .EINTR {
			continue
		}
		if err != nil {
			return err
		}
		if n == 0 {
			return Wayland_Error.Timed_Out
		}
		if .IN not_in fds[0].revents && (.HUP in fds[0].revents || .ERR in fds[0].revents) {
			return Wayland_Error.Connection_Lost
		}
		return nil
	}
}
// Transfers ownership of the oldest received descriptor to the caller.
@(require_results)
take_fd :: proc(c: ^Connection) -> (linux.Fd, Error) {
	if c.in_fd_count == 0 {
		return {}, Wayland_Error.Malformed
	}
	fd := c.in_fds[c.in_fd_head]
	c.in_fd_head = (c.in_fd_head + 1) % FDS_MAX
	c.in_fd_count -= 1
	return fd, nil
}
// Returns the next event, handling display errors and deleted identifiers.
@(require_results)
next_event :: proc(c: ^Connection) -> (ev: Event, ok: bool, err: Error) {
	for c.in_end - c.in_start >= HEADER_SIZE {
		object, opcode, size, header_err := decode_header(c.input[c.in_start:c.in_end])
		if header_err != .None {
			return {}, false, header_err
		}
		if size > c.in_end - c.in_start {
			return {}, false, nil
		}
		ev = {
			object = object,
			opcode = opcode,
			args = {body = c.input[c.in_start + HEADER_SIZE:c.in_start + size]},
		}
		c.in_start += size
		if object != DISPLAY_ID {
			return ev, true, nil
		}
		switch opcode {
		case 0:
			object_id, e1 := read_object(&ev.args)
			code, e2 := read_uint(&ev.args)
			message, e3 := read_string(&ev.args)
			if e1 != .None || e2 != .None || e3 != .None {
				return {}, false, Wayland_Error.Malformed
			}
			c.error_object = object_id
			c.error_code = code
			c.error_len = copy(c.error_text[:255], transmute([]byte)message)
			return {}, false, Wayland_Error.Protocol_Error
		case 1:
			id, read_err := read_uint(&ev.args)
			if read_err != .None {
				return {}, false, read_err
			}
			if id < SERVER_ID_MIN {
				append(&c.free_ids, id) or_return
			}
		case:
			return {}, false, Wayland_Error.Malformed
		}
	}
	return {}, false, nil
}
// Returns the most recent display error message.
@(require_results)
error_message :: proc(c: ^Connection) -> string {
	return string(c.error_text[:c.error_len])
}
