package ono

import "core:net"
import "core:os"
import "onaz:net/loop"

// UNIX_MODE_DEFAULT lets the owner and the group connect, such as a proxy in the app's group.
@(private)
UNIX_MODE_DEFAULT :: os.Permissions{.Read_User, .Write_User, .Read_Group, .Write_Group}

// endpoint_from_host reads an IPv4 or IPv6 literal, with or without brackets, or "localhost".
@(private)
endpoint_from_host :: proc(host: string, port: int) -> (ep: net.Endpoint, ok: bool) {
	if port < 0 || port > 65535 {
		return {}, false
	}
	addr: net.Address = net.IP4_Any
	if host == "localhost" {
		addr = net.IP4_Loopback
	} else if len(host) != 0 && host != "0.0.0.0" {
		if v4, is_v4 := net.parse_ip4_address(host); is_v4 {
			addr = v4
		} else {
			addr = ip6_from_host(host) or_return
		}
	}
	return net.Endpoint{address = addr, port = port}, true
}

// ip6_from_host accepts "::1" and "[::1]", but no port: core:net would silently drop one.
@(private)
ip6_from_host :: proc(host: string) -> (net.IP6_Address, bool) {
	literal := host
	if literal[0] == '[' {
		if len(literal) < 2 || literal[len(literal) - 1] != ']' {
			return {}, false
		}
		literal = literal[1:len(literal) - 1]
	}
	if len(literal) == 0 || literal[0] == '[' {
		return {}, false
	}
	return net.parse_ip6_address(literal)
}

// start_unix serves on a Unix socket at path with the file rights mode; stop removes the file.
// A socket nobody serves is replaced. A served one, or another file, gives an error.
start_unix :: proc(
	a: ^App($State),
	path: string,
	loops := 0,
	mode := UNIX_MODE_DEFAULT,
) -> (Running_Server(State), loop.Error) {
	rs: Running_Server(State)
	if a == nil {
		return rs, .Invalid
	}
	root := app_root(a)
	if root == nil {
		return rs, .Invalid
	}
	app_compile(root)
	if aerr := async_runtime_start_for(root); aerr != .None {
		return rs, aerr
	}
	count, _ := resolve_launch_count(loops)
	if !loop.UNIX_SHARED {
		count = 1
	}
	allocator := root.allocator
	if allocator.procedure == nil {
		allocator = context.allocator
	}
	unix, aerr := new(loop.Unix_Listener, allocator)
	if aerr != nil {
		return rs, .Allocation
	}
	opened, err := loop.unix_open(path, mode)
	if err != .None {
		free(unix, allocator)
		return rs, err
	}
	unix^ = opened
	mount_mark_started(root, 1)
	return launch_workers(root, net.Endpoint{}, unix, count, false, allocator)
}

// listen_unix blocks after starting the server, as listen does.
listen_unix :: proc(a: ^App($State), path: string, loops := 0, mode := UNIX_MODE_DEFAULT) -> loop.Error {
	rs, err := start_unix(a, path, loops, mode)
	if err != .None {
		return err
	}
	return serve_until_exit(&rs)
}
