// Session-bus connection: address parsing, EXTERNAL auth, Hello, and
// queued message polling. The flow mirrors the Rust tray's
// connect_and_auth + Bus::call (crates/fdm-tray/src/tray/linux.rs).
package dbus

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/linux"

// D-Bus connection failures.
Dbus_Error :: enum u8 {
	None,
	No_Address,
	Bad_Address,
	Unsupported,
	Auth_Failed,
	Hello_Failed,
	Invalid_Message,
	Connection_Lost,
	Timed_Out,
	Remote_Error,
	Invalid_Argument,
}
// A connection, system, or allocation error.
Error :: union #shared_nil {
	Dbus_Error,
	linux.Errno,
	runtime.Allocator_Error,
}

IN_CAP :: 16384
OUT_CAP :: 8192
POOL_CAP :: 16384
QUEUE_MAX :: 8

// Connection is a nonblocking session-bus socket with a parsed
// message queue. A zero connection is closed. Message strings and
// bodies in the queue are copies into the connection pool, so they
// stay valid until the pool wraps (drain after every poll_read).
Connection :: struct {
	fd:           linux.Fd,
	open:         bool,
	allocator:    runtime.Allocator,
	out:          [OUT_CAP]u8,
	out_len:      int,
	in_buf:       [IN_CAP]u8,
	in_len:       int,
	skip:         int,
	queue:        [QUEUE_MAX]Message,
	q_head:       int,
	q_count:      int,
	pool:         [POOL_CAP]u8,
	pool_off:     int,
	next_serial:  u32,
	auth_buf:     [256]u8,
	auth_len:     int,
	unique_name:  string,
	pending:      [QUEUE_MAX]Message,
	p_head:       int,
	p_count:      int,
	objects:      [dynamic]Registered_Object,
	signal_handler: Signal_Handler,
	signal_user:  rawptr,
}

now_ms :: proc() -> i64 {
	ts, e := linux.clock_gettime(.MONOTONIC)
	if e != nil {
		return 0
	}
	return i64(ts.time_sec) * 1000 + i64(ts.time_nsec) / 1000000
}

remaining_ms :: proc(deadline: i64) -> i32 {
	rem := deadline - now_ms()
	if rem < 0 {
		return 0
	}
	if rem > 60000 {
		return 60000
	}
	return i32(rem)
}

// connect opens the session-bus socket (no auth yet).
@(require_results)
connect :: proc(c: ^Connection, allocator := context.allocator) -> (err: Error) {
	c^ = {}
	sun: linux.Sock_Addr_Un
	have := false
	if addr, found := os.lookup_env("DBUS_SESSION_BUS_ADDRESS", context.temp_allocator); found && len(addr) > 0 {
		have = parse_bus_address(addr, &sun, context.temp_allocator)
	}
	if !have {
		if dir, ok := os.lookup_env("XDG_RUNTIME_DIR", context.temp_allocator); ok && len(dir) > 0 {
			path := strings.concatenate({dir, "/bus"}, context.temp_allocator)
			have = set_path_addr(&sun, path)
		}
	}
	if !have {
		return Dbus_Error.No_Address
	}
	return open_unix(c, &sun, allocator)
}

// open_unix connects the socket at sun and initialises c.
@(require_results)
open_unix :: proc(c: ^Connection, sun: ^linux.Sock_Addr_Un, allocator: runtime.Allocator) -> Error {
	c^ = {}
	fd, serr := linux.socket(.UNIX, .STREAM, {.NONBLOCK, .CLOEXEC}, .HOPOPT)
	if serr != nil {
		return serr
	}
	c.fd = fd
	c.open = true
	c.allocator = allocator
	c.next_serial = 1
	cerr := linux.connect(fd, sun)
	if cerr == .EINPROGRESS {
		if werr := wait_writable(c, 150); werr != nil {
			close(c)
			return werr
		}
		return nil
	}
	if cerr != nil {
		close(c)
		return cerr
	}
	return nil
}

set_path_addr :: proc(sun: ^linux.Sock_Addr_Un, path: string) -> bool {
	if len(path) >= len(sun.sun_path) {
		return false
	}
	sun.sun_family = .UNIX
	copy(sun.sun_path[:], transmute([]u8)path)
	return true
}

// parse_bus_address handles unix:path= and unix:abstract= transports
// in a ;-separated address list. Percent-decoding is applied.
parse_bus_address :: proc(addr: string, sun: ^linux.Sock_Addr_Un, allocator: runtime.Allocator) -> bool {
	parts := strings.split(addr, ";", allocator)
	for part in parts {
		if !strings.has_prefix(part, "unix:") {
			continue
		}
		params := part[5:]
		path_val: string
		have_path := false
		abstract_val: string
		have_abstract := false
		for kv in strings.split(params, ",", allocator) {
			eq := strings.index_byte(kv, '=')
			if eq < 0 {
				continue
			}
			key, val := kv[:eq], kv[eq + 1:]
			switch key {
			case "path":
				path_val = percent_decode(val, allocator)
				have_path = true
			case "abstract":
				abstract_val = percent_decode(val, allocator)
				have_abstract = true
			case:
			}
		}
		if have_abstract {
			if len(abstract_val) >= len(sun.sun_path) - 1 {
				continue
			}
			sun.sun_family = .UNIX
			sun.sun_path[0] = 0
			copy(sun.sun_path[1:], transmute([]u8)abstract_val)
			return true
		}
		if have_path && set_path_addr(sun, path_val) {
			return true
		}
	}
	return false
}

percent_decode :: proc(s: string, allocator: runtime.Allocator) -> string {
	out := make([dynamic]u8, allocator)
	b := transmute([]u8)s
	i := 0
	for i < len(b) {
		if b[i] == '%' && i + 2 < len(b) {
			hi, ok1 := hex_val(b[i + 1])
			lo, ok2 := hex_val(b[i + 2])
			if ok1 && ok2 {
				append(&out, hi * 16 + lo)
				i += 3
				continue
			}
		}
		append(&out, b[i])
		i += 1
	}
	return string(out[:])
}

hex_val :: proc(c: u8) -> (u8, bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10, true
	case:
		return 0, false
	}
}

// close releases the socket; a zero connection is safe to close.
close :: proc(c: ^Connection) {
	free_objects(c)
	if c.open {
		_ = linux.close(c.fd)
	}
	if len(c.unique_name) > 0 {
		delete(c.unique_name, c.allocator)
	}
	c^ = {}
}

// fd returns the socket descriptor.
fd :: proc(c: ^Connection) -> linux.Fd {
	return c.fd
}

wait_writable :: proc(c: ^Connection, timeout_ms: i32) -> Error {
	fds := [1]linux.Poll_Fd{{fd = c.fd, events = {.OUT}}}
	for {
		n, e := linux.poll(fds[:], timeout_ms)
		if e == .EINTR {
			continue
		}
		if e != nil {
			return e
		}
		if n == 0 {
			return Dbus_Error.Timed_Out
		}
		return nil
	}
}

// wait_readable blocks until the socket is readable or the timeout lapses.
@(require_results)
wait_readable :: proc(c: ^Connection, timeout_ms: i32) -> Error {
	fds := [1]linux.Poll_Fd{{fd = c.fd, events = {.IN}}}
	for {
		n, e := linux.poll(fds[:], timeout_ms)
		if e == .EINTR {
			continue
		}
		if e != nil {
			return e
		}
		if n == 0 {
			return Dbus_Error.Timed_Out
		}
		return nil
	}
}

// flush writes queued bytes, waiting for writability within the timeout.
flush :: proc(c: ^Connection, timeout_ms: i32) -> Error {
	deadline := now_ms() + i64(timeout_ms)
	for c.out_len > 0 {
		n, e := linux.write(c.fd, c.out[:c.out_len])
		if e == .EINTR {
			continue
		}
		if e == .EAGAIN {
			if werr := wait_writable(c, remaining_ms(deadline)); werr != nil {
				return werr
			}
			continue
		}
		if e != nil {
			return e
		}
		if n == 0 {
			return Dbus_Error.Connection_Lost
		}
		copy(c.out[:], c.out[n:c.out_len])
		c.out_len -= n
	}
	return nil
}

queue_bytes :: proc(c: ^Connection, bytes: []u8, timeout_ms: i32) -> Error {
	if len(bytes) + c.out_len > OUT_CAP {
		if err := flush(c, timeout_ms); err != nil {
			return err
		}
		if len(bytes) > OUT_CAP {
			return Dbus_Error.Invalid_Message
		}
	}
	copy(c.out[c.out_len:], bytes)
	c.out_len += len(bytes)
	return nil
}

// auth_and_hello completes EXTERNAL auth, BEGIN, and the Hello call
// within one overall timeout budget.
@(require_results)
auth_and_hello :: proc(c: ^Connection, timeout_ms: i32) -> Error {
	deadline := now_ms() + i64(timeout_ms)
	// AUTH EXTERNAL <hex of the decimal uid string>, per the tray code.
	dec := fmt.tprintf("%d", int(linux.getuid()))
	hex := make([dynamic]u8, context.temp_allocator)
	for b in transmute([]u8)dec {
		hexd := "0123456789abcdef"
		append(&hex, hexd[b >> 4], hexd[b & 0x0f])
	}
	auth_line := fmt.tprintf("\x00AUTH EXTERNAL %s\r\n", string(hex[:]))
	queue_bytes(c, transmute([]u8)auth_line, remaining_ms(deadline)) or_return
	flush(c, remaining_ms(deadline)) or_return
	line, lerr := read_auth_line(c, remaining_ms(deadline))
	if lerr != nil {
		return lerr
	}
	if !strings.has_prefix(line, "OK ") {
		return Dbus_Error.Auth_Failed
	}
	begin_line := "BEGIN\r\n"
	queue_bytes(c, transmute([]u8)begin_line, remaining_ms(deadline)) or_return
	flush(c, remaining_ms(deadline)) or_return
	serial, serr := send_call(c, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "Hello", "", nil, remaining_ms(deadline))
	if serr != nil {
		return Dbus_Error.Hello_Failed
	}
	for {
		if remaining_ms(deadline) <= 0 {
			return Dbus_Error.Timed_Out
		}
		if werr := wait_readable(c, remaining_ms(deadline)); werr != nil {
			return werr
		}
		if _, perr := poll_read(c); perr != nil {
			return perr
		}
		for {
			msg, ok := next_message(c)
			if !ok {
				break
			}
			if msg.msg_type == MSG_ERROR {
				if msg.reply_serial != nil && msg.reply_serial.? == serial {
					return Dbus_Error.Hello_Failed
				}
				continue
			}
			if msg.msg_type == MSG_METHOD_RETURN {
				if msg.reply_serial == nil || msg.reply_serial.? != serial {
					continue
				}
				r := reader_make(msg.body)
				name := r_string(&r)
				if !r.ok {
					return Dbus_Error.Hello_Failed
				}
				if len(c.unique_name) > 0 {
					delete(c.unique_name, c.allocator)
				}
				c.unique_name = strings.clone(name, c.allocator)
				return nil
			}
		}
	}
}

read_auth_line :: proc(c: ^Connection, timeout_ms: i32) -> (string, Error) {
	deadline := now_ms() + i64(timeout_ms)
	for {
		if idx := index_byte(c.auth_buf[:c.auth_len], '\n'); idx >= 0 {
			line := string(c.auth_buf[:idx + 1])
			rest := c.auth_len - idx - 1
			copy(c.auth_buf[:], c.auth_buf[idx + 1:c.auth_len])
			c.auth_len = rest
			return line, nil
		}
		if remaining_ms(deadline) <= 0 {
			return "", Dbus_Error.Timed_Out
		}
		if werr := wait_readable(c, remaining_ms(deadline)); werr != nil {
			return "", werr
		}
		if c.auth_len >= len(c.auth_buf) {
			return "", Dbus_Error.Auth_Failed
		}
		n, e := linux.read(c.fd, c.auth_buf[c.auth_len:])
		if e == .EINTR || e == .EAGAIN {
			continue
		}
		if e != nil {
			return "", e
		}
		if n == 0 {
			return "", Dbus_Error.Connection_Lost
		}
		c.auth_len += n
	}
}

index_byte :: proc(bytes: []u8, target: u8) -> int {
	for b, i in bytes {
		if b == target {
			return i
		}
	}
	return -1
}

// send_call encodes and queues one method call, flushed within the
// timeout. Returns its serial for reply matching.
send_call :: proc(
	c: ^Connection, dest, path, iface, member, sig: string, body: []u8, timeout_ms: i32,
) -> (serial: u32, err: Error) {
	serial = c.next_serial
	c.next_serial += 1
	if c.next_serial == 0 {
		c.next_serial = 1
	}
	bytes := encode_message(
		Header{
			msg_type = MSG_METHOD_CALL, serial = serial,
			path = path, interface = iface, member = member,
			destination = dest, signature = sig,
		},
		body, context.temp_allocator,
	)
	queue_bytes(c, bytes, timeout_ms) or_return
	flush(c, timeout_ms) or_return
	return serial, nil
}

// poll_read receives available bytes and queues complete messages.
// Returns how many were queued by this call.
poll_read :: proc(c: ^Connection) -> (int, Error) {
	if !c.open {
		return 0, Dbus_Error.Connection_Lost
	}
	for c.in_len < IN_CAP {
		n, e := linux.read(c.fd, c.in_buf[c.in_len:])
		if e == .EINTR || e == .EAGAIN {
			break
		}
		if e != nil {
			return 0, e
		}
		if n == 0 {
			return 0, Dbus_Error.Connection_Lost
		}
		c.in_len += n
	}
	added := 0
	off := 0
	for {
		msg, consumed, status := decode_message(c.in_buf[off:c.in_len])
		if status == .Incomplete {
			break
		}
		if status == .Invalid {
			return 0, Dbus_Error.Invalid_Message
		}
		if enqueue_copy(c, msg) {
			added += 1
		}
		// Messages pack back-to-back: the next starts right after the body.
		off += consumed
	}
	if off > 0 {
		copy(c.in_buf[:], c.in_buf[off:c.in_len])
		c.in_len -= off
	}
	return added, nil
}

enqueue_copy :: proc(c: ^Connection, msg: Message) -> bool {
	if c.q_count >= QUEUE_MAX {
		return false
	}
	needed := len(msg.body) + len(msg.signature)
	if msg.path != nil {
		needed += len(msg.path.?)
	}
	if msg.interface != nil {
		needed += len(msg.interface.?)
	}
	if msg.member != nil {
		needed += len(msg.member.?)
	}
	if msg.error_name != nil {
		needed += len(msg.error_name.?)
	}
	if msg.sender != nil {
		needed += len(msg.sender.?)
	}
	if needed > POOL_CAP {
		return false
	}
	if c.pool_off + needed > POOL_CAP {
		if c.q_count > 0 {
			return false
		}
		c.pool_off = 0
	}
	cp := msg
	if msg.path != nil {
		cp.path = pool_copy_str(c, msg.path.?)
	}
	if msg.interface != nil {
		cp.interface = pool_copy_str(c, msg.interface.?)
	}
	if msg.member != nil {
		cp.member = pool_copy_str(c, msg.member.?)
	}
	if msg.error_name != nil {
		cp.error_name = pool_copy_str(c, msg.error_name.?)
	}
	if msg.sender != nil {
		cp.sender = pool_copy_str(c, msg.sender.?)
	}
	cp.signature = pool_copy_str(c, msg.signature)
	if len(msg.body) > 0 {
		body := c.pool[c.pool_off:c.pool_off + len(msg.body)]
		copy(body, msg.body)
		c.pool_off += len(body)
		cp.body = body
	}
	idx := (c.q_head + c.q_count) % QUEUE_MAX
	c.queue[idx] = cp
	c.q_count += 1
	return true
}

pool_copy_str :: proc(c: ^Connection, s: string) -> string {
	if len(s) == 0 {
		return ""
	}
	dst := c.pool[c.pool_off:c.pool_off + len(s)]
	copy(dst, transmute([]u8)s)
	c.pool_off += len(s)
	return string(dst)
}

// next_message pops the oldest message: stashed (routed-aside)
// messages first, then the raw receive queue.
next_message :: proc(c: ^Connection) -> (Message, bool) {
	if msg, ok := take_pending(c); ok {
		return msg, true
	}
	return pop_queue(c)
}

// pop_queue pops the oldest raw queued message, bypassing pending.
pop_queue :: proc(c: ^Connection) -> (Message, bool) {
	if c.q_count == 0 {
		return {}, false
	}
	msg := c.queue[c.q_head]
	c.q_head = (c.q_head + 1) % QUEUE_MAX
	c.q_count -= 1
	return msg, true
}

// take_pending pops the oldest stashed message.
take_pending :: proc(c: ^Connection) -> (Message, bool) {
	if c.p_count == 0 {
		return {}, false
	}
	msg := c.pending[c.p_head]
	c.p_head = (c.p_head + 1) % QUEUE_MAX
	c.p_count -= 1
	return msg, true
}

// stash_message keeps a routed-aside message for next_message.
// Returns false when the pending ring is full (message dropped).
stash_message :: proc(c: ^Connection, msg: Message) -> bool {
	if c.p_count >= QUEUE_MAX {
		return false
	}
	idx := (c.p_head + c.p_count) % QUEUE_MAX
	c.pending[idx] = msg
	c.p_count += 1
	return true
}
