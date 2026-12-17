// Portable parsers for resolv.conf and hosts files.
package dns

import "base:runtime"
import "core:net"
import "core:strconv"
import "core:strings"
import "core:time"

is_blank :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\r'
}

// next_word returns the next whitespace-delimited token in line starting at pos.
next_word :: proc(line: string, pos: ^int) -> string {
	for pos^ < len(line) && is_blank(line[pos^]) {
		pos^ += 1
	}
	start := pos^
	for pos^ < len(line) && !is_blank(line[pos^]) {
		pos^ += 1
	}
	return line[start:pos^]
}

strip_comment :: proc(line: string, comment_chars: string) -> string {
	for i in 0 ..< len(line) {
		for j in 0 ..< len(comment_chars) {
			if line[i] == comment_chars[j] {
				return line[:i]
			}
		}
	}
	return line
}

clear_search_list :: proc(list: ^[dynamic]string, allocator: runtime.Allocator) {
	for s in list^ {
		delete(s, allocator)
	}
	clear(list)
}

append_search_word :: proc(list: ^[dynamic]string, word: string, allocator: runtime.Allocator) -> Error {
	if len(word) == 0 {
		return .None
	}
	owned, cerr := strings.clone(word, allocator)
	if cerr != nil {
		return .No_Memory
	}
	if _, aerr := append(list, owned); aerr != nil {
		delete(owned, allocator)
		return .No_Memory
	}
	return .None
}

parse_resolv_options :: proc(c: ^Config, line: string, allocator: runtime.Allocator) -> Error {
	pos := 0
	_ = next_word(line, &pos) // "options"
	for {
		word := next_word(line, &pos)
		if len(word) == 0 {
			break
		}
		colon := -1
		for i in 0 ..< len(word) {
			if word[i] == ':' {
				colon = i
				break
			}
		}
		if colon <= 0 {
			continue
		}
		key := word[:colon]
		val := word[colon + 1:]
		n, ok := strconv.parse_int(val, 10)
		if !ok {
			continue
		}
		switch key {
		case "ndots":
			if n < 0 {
				n = 0
			}
			if n > 15 {
				n = 15
			}
			c.ndots = n
		case "timeout":
			if n < 1 {
				n = 1
			}
			if n > 30 {
				n = 30
			}
			c.timeout = time.Duration(n) * time.Second
		case "attempts":
			if n < 1 {
				n = 1
			}
			if n > 5 {
				n = 5
			}
			c.attempts = n
		}
	}
	_ = allocator
	return .None
}

parse_resolv_line :: proc(
	c: ^Config,
	ns: ^[dynamic]net.Endpoint,
	search: ^[dynamic]string,
	line: string,
	allocator: runtime.Allocator,
) -> Error {
	clean := strip_comment(line, "#;")
	pos := 0
	key := next_word(clean, &pos)
	if len(key) == 0 {
		return .None
	}
	switch key {
	case "nameserver":
		word := next_word(clean, &pos)
		addr_text := word
		for i in 0 ..< len(word) {
			if word[i] == '%' {
				addr_text = word[:i]
				break
			}
		}
		addr := net.parse_address(addr_text)
		if addr != nil {
			ep := net.Endpoint{address = addr, port = 53}
			if _, aerr := append(ns, ep); aerr != nil {
				return .No_Memory
			}
		}
	case "domain":
		clear_search_list(search, allocator)
		word := next_word(clean, &pos)
		return append_search_word(search, word, allocator)
	case "search":
		clear_search_list(search, allocator)
		for {
			word := next_word(clean, &pos)
			if len(word) == 0 {
				break
			}
			if err := append_search_word(search, word, allocator); err != .None {
				return err
			}
		}
	case "options":
		return parse_resolv_options(c, clean, allocator)
	}
	return .None
}

// parse_resolv_conf parses resolv.conf text (nameserver, search/domain and
// options ndots/timeout/attempts). Returned slices and strings are allocated
// with allocator; release with config_destroy.
@(require_results)
parse_resolv_conf :: proc(text: string, allocator := context.allocator) -> (cfg: Config, err: Error) {
	cfg.ndots = DEFAULT_NDOTS
	cfg.timeout = DEFAULT_TIMEOUT
	cfg.attempts = DEFAULT_ATTEMPTS
	ns_dyn, nerr := make([dynamic]net.Endpoint, 0, 4, allocator)
	if nerr != nil {
		return {}, .No_Memory
	}
	defer delete(ns_dyn)
	search_dyn, serr := make([dynamic]string, 0, 4, allocator)
	if serr != nil {
		return {}, .No_Memory
	}
	search_moved := false
	defer if !search_moved {
		clear_search_list(&search_dyn, allocator)
	}
	defer delete(search_dyn)
	rest := text
	for len(rest) > 0 {
		line_end := len(rest)
		for i in 0 ..< len(rest) {
			if rest[i] == '\n' {
				line_end = i
				break
			}
		}
		line := rest[:line_end]
		if perr := parse_resolv_line(&cfg, &ns_dyn, &search_dyn, line, allocator); perr != .None {
			err = perr
			return cfg, err
		}
		if line_end == len(rest) {
			break
		}
		rest = rest[line_end + 1:]
	}
	if len(ns_dyn) > 0 {
		ns, merr := make([]net.Endpoint, len(ns_dyn), allocator)
		if merr != nil {
			err = .No_Memory
			return cfg, err
		}
		copy(ns, ns_dyn[:])
		cfg.nameservers = ns
	}
	if len(search_dyn) > 0 {
		search, merr := make([]string, len(search_dyn), allocator)
		if merr != nil {
			if len(cfg.nameservers) > 0 {
				delete(cfg.nameservers, allocator)
			}
			err = .No_Memory
			return cfg, err
		}
		copy(search, search_dyn[:])
		cfg.search = search
		search_moved = true
	}
	return cfg, .None
}

// config_destroy releases a Config produced by parse_resolv_conf / load_config.
config_destroy :: proc(cfg: ^Config, allocator := context.allocator) {
	if cfg == nil {
		return
	}
	for s in cfg.search {
		delete(s, allocator)
	}
	if len(cfg.search) > 0 {
		delete(cfg.search, allocator)
	}
	if len(cfg.nameservers) > 0 {
		delete(cfg.nameservers, allocator)
	}
	cfg^ = {}
}

hosts_append_entry :: proc(
	entries: ^[dynamic]Hosts_Entry,
	address: net.Address,
	name: string,
	allocator: runtime.Allocator,
) -> Error {
	if len(name) == 0 {
		return .None
	}
	owned, cerr := strings.clone(name, allocator)
	if cerr != nil {
		return .No_Memory
	}
	if _, aerr := append(entries, Hosts_Entry{address = address, name = owned}); aerr != nil {
		delete(owned, allocator)
		return .No_Memory
	}
	return .None
}

// hosts_destroy frees a slice returned by parse_hosts / load_hosts.
hosts_destroy :: proc(entries: []Hosts_Entry, allocator := context.allocator) {
	for entry in entries {
		delete(entry.name, allocator)
	}
	if len(entries) > 0 {
		delete(entries, allocator)
	}
}

// parse_hosts parses an /etc/hosts file. One Hosts_Entry is produced per
// hostname alias, in file and alias order; invalid lines are ignored.
@(require_results)
parse_hosts :: proc(text: string, allocator := context.allocator) -> (entries: []Hosts_Entry, err: Error) {
	dyn, derr := make([dynamic]Hosts_Entry, 0, 8, allocator)
	if derr != nil {
		return nil, .No_Memory
	}
	defer if err != .None {
		for entry in dyn {
			delete(entry.name, allocator)
		}
		delete(dyn)
	}
	rest := text
	for len(rest) > 0 {
		line_end := len(rest)
		for i in 0 ..< len(rest) {
			if rest[i] == '\n' {
				line_end = i
				break
			}
		}
		clean := strip_comment(rest[:line_end], "#")
		pos := 0
		addr_word := next_word(clean, &pos)
		if len(addr_word) > 0 {
			addr := net.parse_address(addr_word)
			if addr != nil {
				for {
					alias := next_word(clean, &pos)
					if len(alias) == 0 {
						break
					}
					if aerr := hosts_append_entry(&dyn, addr, alias, allocator); aerr != .None {
						err = aerr
						return nil, err
					}
				}
			}
		}
		if line_end == len(rest) {
			break
		}
		rest = rest[line_end + 1:]
	}
	if len(dyn) == 0 {
		delete(dyn)
		return nil, .None
	}
	out, merr := make([]Hosts_Entry, len(dyn), allocator)
	if merr != nil {
		err = .No_Memory
		return nil, err
	}
	copy(out, dyn[:])
	delete(dyn)
	return out, .None
}

// hosts_lookup returns all hosts-file addresses for host in the requested
// families, preserving file order.
@(require_results)
hosts_lookup :: proc(
	entries: []Hosts_Entry,
	host: string,
	family_mask: Family_Mask,
	allocator := context.allocator,
) -> (out: []net.Address, err: Error) {
	dyn, derr := make([dynamic]net.Address, 0, 4, allocator)
	if derr != nil {
		return nil, .No_Memory
	}
	defer delete(dyn)
	for entry in entries {
		if !names_equal(entry.name, host) {
			continue
		}
		ok := false
		#partial switch addr in entry.address {
		case net.IP4_Address:
			ok = .IP4 in family_mask
		case net.IP6_Address:
			ok = .IP6 in family_mask
		}
		if !ok {
			continue
		}
		duplicate := false
		for existing in dyn {
			if existing == entry.address {
				duplicate = true
				break
			}
		}
		if duplicate {
			continue
		}
		if _, aerr := append(&dyn, entry.address); aerr != nil {
			return nil, .No_Memory
		}
	}
	if len(dyn) == 0 {
		return nil, .Host_Not_Found
	}
	result, merr := make([]net.Address, len(dyn), allocator)
	if merr != nil {
		return nil, .No_Memory
	}
	copy(result, dyn[:])
	return result, .None
}
