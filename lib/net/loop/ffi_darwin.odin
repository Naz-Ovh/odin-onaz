#+build darwin
package loop

import "core:c"
import "core:sys/posix"

foreign import onaz_libsystem "system:System"

// Darwin sendfile transfers file bytes to a socket in the kernel.
@(default_calling_convention = "c")
foreign onaz_libsystem {
	@(link_name = "sendfile")
	darwin_sendfile :: proc(
		from_fd: posix.FD,
		to_fd: posix.FD,
		offset: ^posix.off_t,
		len: ^posix.off_t,
		hdtr: rawptr,
		flags: c.int,
	) -> c.int ---

	@(link_name = "flock")
	darwin_flock :: proc(fd: posix.FD, operation: c.int) -> c.int ---
}

// flock operations from <sys/file.h>.
@(private = "package")
LOCK_EX :: c.int(0x02)

@(private = "package")
LOCK_NB :: c.int(0x04)

// Darwin socket options and TCP corking options missing from core:sys/posix.
// Values are from <sys/socket.h> and <netinet/tcp.h> on Darwin.
@(private = "package")
SO_NOSIGPIPE :: c.int(0x1022)

@(private = "package")
SO_REUSEPORT :: c.int(0x0200)

@(private = "package")
TCP_NOPUSH :: c.int(0x04)

// Darwin reads and writes integer socket options as a four-byte int.
@(private = "package", require_results)
setsockopt_int :: proc(fd: posix.FD, level, option: c.int, value: i32) -> Error {
	v := value
	if posix.setsockopt(fd, level, posix.Sock_Option(option), &v, size_of(v)) != .OK {
		return .System
	}
	return .None
}
