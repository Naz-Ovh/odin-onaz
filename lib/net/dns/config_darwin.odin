#+build darwin
package dns

import "core:os"

RESOLV_CONF_PATH :: "/etc/resolv.conf"
HOSTS_PATH :: "/etc/hosts"

// load_config reads and parses /etc/resolv.conf.
@(require_results)
load_config :: proc(allocator := context.allocator) -> (Config, Error) {
	data, rerr := os.read_entire_file(RESOLV_CONF_PATH, allocator)
	if rerr != nil {
		return {}, .Read_Conf
	}
	defer delete(data, allocator)
	return parse_resolv_conf(string(data), allocator)
}

// load_hosts reads and parses /etc/hosts.
@(require_results)
load_hosts :: proc(allocator := context.allocator) -> ([]Hosts_Entry, Error) {
	data, rerr := os.read_entire_file(HOSTS_PATH, allocator)
	if rerr != nil {
		return nil, .Read_Hosts
	}
	defer delete(data, allocator)
	return parse_hosts(string(data), allocator)
}
