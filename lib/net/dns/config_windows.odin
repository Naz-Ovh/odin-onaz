#+build windows
package dns

import "core:net"
import "core:os"
import "core:sys/windows"

WINDOWS_HOSTS_SUFFIX :: "\\System32\\drivers\\etc\\hosts"
WINDOWS_DEFAULT_ROOT :: "C:\\Windows"
WINDOWS_ERROR_BUFFER_OVERFLOW :: 111

win_sockaddr_to_address :: proc(sa: windows.SOCKET_ADDRESS) -> (addr: net.Address, ok: bool) {
	if sa.lpSockaddr == nil || sa.iSockaddrLength <= 0 {
		return nil, false
	}
	base := sa.lpSockaddr
	if base.sa_family == u16(windows.AF_INET) {
		if int(sa.iSockaddrLength) < size_of(windows.sockaddr_in) {
			return nil, false
		}
		in4 := cast(^windows.sockaddr_in)base
		bytes := transmute([4]u8)in4.sin_addr.s_addr
		return net.IP4_Address(bytes), true
	}
	if base.sa_family == u16(windows.AF_INET6) {
		if int(sa.iSockaddrLength) < size_of(windows.sockaddr_in6) {
			return nil, false
		}
		in6 := cast(^windows.sockaddr_in6)base
		words: [8]u16be
		for i in 0 ..< 8 {
			hi := u16(in6.sin6_addr.s6_addr[i * 2])
			lo := u16(in6.sin6_addr.s6_addr[i * 2 + 1])
			words[i] = u16be((hi << 8) | lo)
		}
		return net.IP6_Address(words), true
	}
	return nil, false
}

append_unique_endpoint :: proc(list: ^[dynamic]net.Endpoint, ep: net.Endpoint) -> Error {
	for existing in list^ {
		if existing.address == ep.address && existing.port == ep.port {
			return .None
		}
	}
	if _, aerr := append(list, ep); aerr != nil {
		return .No_Memory
	}
	return .None
}

collect_windows_nameservers :: proc(allocator := context.allocator) -> (servers: []net.Endpoint, err: Error) {
	windows.ensure_winsock_initialized()
	size: u32
	ret := windows.GetAdaptersAddresses(.Unspecified, {}, nil, nil, &size)
	if ret != WINDOWS_ERROR_BUFFER_OVERFLOW && ret != 0 {
		return nil, .Read_Conf
	}
	if size == 0 {
		return nil, .No_Nameservers
	}
	words := (int(size) + 7) / 8
	buf, merr := make([]u64, words, allocator)
	if merr != nil {
		return nil, .No_Memory
	}
	defer delete(buf, allocator)
	head: [^]windows.IP_Adapter_Addresses = cast([^]windows.IP_Adapter_Addresses)(raw_data(buf))
	ret = windows.GetAdaptersAddresses(.Unspecified, {}, nil, head, &size)
	if ret != 0 {
		return nil, .Read_Conf
	}
	dyn, derr := make([dynamic]net.Endpoint, 0, 4, allocator)
	if derr != nil {
		return nil, .No_Memory
	}
	defer delete(dyn)
	adapter := (^windows.IP_Adapter_Addresses)(raw_data(buf))
	for adapter != nil {
		if adapter.OperStatus == .Up {
			dns := adapter.FirstDnsServerAddress
			for dns != nil {
				if addr, ok := win_sockaddr_to_address(dns.Address); ok {
					if aerr := append_unique_endpoint(&dyn, net.Endpoint{address = addr, port = 53}); aerr != .None {
						return nil, aerr
					}
				}
				dns = dns.Next
			}
		}
		adapter = adapter.Next
	}
	if len(dyn) == 0 {
		return nil, .No_Nameservers
	}
	out, oerr := make([]net.Endpoint, len(dyn), allocator)
	if oerr != nil {
		return nil, .No_Memory
	}
	copy(out, dyn[:])
	return out, .None
}

// load_config obtains DNS server endpoints from GetAdaptersAddresses.
@(require_results)
load_config :: proc(allocator := context.allocator) -> (cfg: Config, err: Error) {
	servers, serr := collect_windows_nameservers(allocator)
	if serr != .None {
		return {}, serr
	}
	cfg.ndots = DEFAULT_NDOTS
	cfg.timeout = DEFAULT_TIMEOUT
	cfg.attempts = DEFAULT_ATTEMPTS
	cfg.nameservers = servers
	return cfg, .None
}

windows_hosts_path :: proc(allocator := context.allocator) -> (path: string, err: Error) {
	root, found := os.lookup_env("SystemRoot", allocator)
	owned := found && len(root) > 0
	root_text := root
	if !owned {
		root_text = WINDOWS_DEFAULT_ROOT
	}
	need := len(root_text) + len(WINDOWS_HOSTS_SUFFIX)
	buf, merr := make([]u8, need, allocator)
	if merr != nil {
		if owned {
			delete(root, allocator)
		}
		return "", .No_Memory
	}
	copy(buf[:len(root_text)], root_text)
	copy(buf[len(root_text):], WINDOWS_HOSTS_SUFFIX)
	if owned {
		delete(root, allocator)
	}
	return string(buf), .None
}

// load_hosts reads %SystemRoot%\System32\drivers\etc\hosts.
@(require_results)
load_hosts :: proc(allocator := context.allocator) -> ([]Hosts_Entry, Error) {
	path, perr := windows_hosts_path(allocator)
	if perr != .None {
		return nil, perr
	}
	defer delete(path, allocator)
	data, rerr := os.read_entire_file(path, allocator)
	if rerr != nil {
		return nil, .Read_Hosts
	}
	defer delete(data, allocator)
	return parse_hosts(string(data), allocator)
}
