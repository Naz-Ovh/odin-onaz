#+build darwin
package loop

import "core:c"
import "core:sys/posix"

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
