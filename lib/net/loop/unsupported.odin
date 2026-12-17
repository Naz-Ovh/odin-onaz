#+build !linux
#+build !windows
#+build !darwin
package loop

import "core:net"
import "core:os"

@(private = "package", require_results)
backend_pair :: proc() -> ([2]FD, Error) {
	return {}, .Unsupported
}

@(private = "package", require_results)
backend_init :: proc(b: ^Backend) -> Error {
	return .Unsupported
}

@(private = "package")
backend_destroy :: proc(b: ^Backend) {}

@(private = "package", require_results)
backend_wait :: proc(l: ^Loop, timeout: i32) -> Error {
	return .Unsupported
}

@(private = "package", require_results)
backend_wakeup :: proc(b: ^Backend) -> Error {
	return .Unsupported
}

@(private = "package")
backend_close :: proc(fd: FD) {}

@(private = "package", require_results)
backend_watch :: proc(l: ^Loop, s: Socket, p: ^Slot, add: bool) -> Error {
	return .Unsupported
}

@(private = "package", require_results)
backend_tcp :: proc(ep: net.Endpoint, listening, reuse: bool) -> (FD, Error) {
	return 0, .Unsupported
}

@(private = "package", require_results)
backend_unix :: proc(path: string, listening: bool) -> (fd: FD, err: Error) {
	_ = path
	_ = listening
	return {}, .Unsupported
}

@(private = "package", require_results)
backend_port :: proc(fd: FD) -> (int, Error) {
	return 0, .Unsupported
}

@(private = "package", require_results)
backend_connected :: proc(fd: FD) -> bool {
	return false
}

@(private = "package", require_results)
backend_accept :: proc(fd: FD) -> (FD, bool, Error) {
	return 0, false, .Unsupported
}

@(private = "package", require_results)
backend_recv :: proc(fd: FD, data: []u8) -> (int, Error) {
	return 0, .Unsupported
}

@(private = "package", require_results)
backend_shutdown :: proc(fd: FD) -> Error {
	return .Unsupported
}

@(private = "package", require_results)
backend_send :: proc(p: ^Slot, data: []u8, more: bool, prefix: []u8 = nil) -> (int, Error) {
	return 0, .Unsupported
}

@(private = "package", require_results)
backend_sendfile :: proc(l: ^Loop, s: Socket, p: ^Slot, file: ^os.File, offset: ^i64, count: int) -> (int, Error) {
	_ = l
	_ = s
	_ = p
	_ = file
	_ = offset
	_ = count
	return 0, .Unsupported
}

@(private = "package", require_results)
backend_set_tcp_cork :: proc(p: ^Slot, enabled: bool) -> Error {
	_ = p
	_ = enabled
	return .None
}
