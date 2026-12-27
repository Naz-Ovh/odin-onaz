#+build linux, darwin
package ono

import "core:c"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "onaz:net/loop"

// unix_who sends one request over a Unix socket and returns the body of the answer.
@(private)
unix_who :: proc(t: ^testing.T, path, extra: string, buf: []u8) -> string {
	fd := posix.socket(.UNIX, .STREAM, .IP)
	if fd < 0 {
		testing.expect(t, false, "socket")
		return ""
	}
	defer posix.close(fd)
	addr: posix.sockaddr_un
	addr.sun_family = .UNIX
	copy(addr.sun_path[:], path)
	if posix.connect(fd, cast(^posix.sockaddr)&addr, size_of(addr)) != .OK {
		testing.expectf(t, false, "connect %s: %v", path, posix.errno())
		return ""
	}
	limit := posix.timeval{tv_sec = 15}
	testing.expect(t, posix.setsockopt(fd, posix.SOL_SOCKET, .RCVTIMEO, &limit, size_of(limit)) == .OK)
	request := strings.concatenate({"GET /who HTTP/1.1\r\nHost: x\r\n", extra, "Connection: close\r\n\r\n"})
	defer delete(request)
	sent := posix.send(fd, raw_data(request), c.size_t(len(request)), {})
	testing.expect_value(t, int(sent), len(request))
	used := 0
	for used < len(buf) {
		n := posix.recv(fd, raw_data(buf[used:]), c.size_t(len(buf)) - c.size_t(used), {})
		if n <= 0 {
			break
		}
		used += int(n)
	}
	reply := string(buf[:used])
	cut := strings.index(reply, "\r\n\r\n")
	return reply[cut + 4:] if cut >= 0 else reply
}

@(private)
unix_ask :: proc(t: ^testing.T, opts: App_Options, extra: string, want: string) {
	path := "build/.tmp/ono-proxy.sock"
	err := os.make_directory_all("build/.tmp")
	testing.expect(t, err == nil || err == os.General_Error.Exist)
	_ = os.remove(path)
	defer _ = os.remove(path)
	app := app_init(Test_State, Test_State{}, opts)
	defer app_destroy(&app)
	get(&app, "/who", proxy_who)
	rs, serr := start_unix(&app, path)
	testing.expect_value(t, serr, loop.Error.None)
	if serr != .None {
		return
	}
	defer stop(&rs)
	buf: [512]u8
	testing.expect_value(t, unix_who(t, path, extra, buf[:]), want)
}

@(test)
test_client_address_of_a_unix_peer :: proc(t: ^testing.T) {
	forged := "X-Forwarded-For: 8.8.8.8\r\n"
	unix_ask(t, App_Options{trusted_proxies = []string{"unix"}}, forged, "8.8.8.8")
	// A Unix peer has no address of its own: with no header there is nothing to report.
	unix_ask(t, App_Options{trusted_proxies = []string{"unix"}}, "", "unknown")
	// A Unix peer that is not listed is not believed, and has no address to report.
	unix_ask(t, App_Options{trusted_proxies = []string{"127.0.0.1"}}, forged, "unknown")
	unix_ask(t, App_Options{}, forged, "unknown")
}
