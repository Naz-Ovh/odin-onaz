package upstream

import "core:mem"
import "core:net"
import "core:strconv"
import "core:time"

// alloc_bytes takes n bytes from the allocator. The caller frees them with free_bytes.
@(private, require_results)
alloc_bytes :: proc(n: int, allocator: mem.Allocator) -> (data: []u8, ok: bool) {
	err: mem.Allocator_Error
	data, err = mem.alloc_bytes_non_zeroed(n, 1, allocator)
	return data, err == nil
}

@(private)
free_bytes :: proc(data: []u8, allocator: mem.Allocator) {
	if len(data) > 0 {
		_ = mem.free_bytes(data, allocator)
	}
}

@(private, require_results)
dup_string :: proc(s: string, allocator: mem.Allocator) -> (out: string, ok: bool) {
	if len(s) == 0 {
		return "", true
	}
	data := alloc_bytes(len(s), allocator) or_return
	copy(data, s)
	return string(data), true
}

@(private)
has_prefix :: proc(s, prefix: string) -> bool {
	return len(s) >= len(prefix) && s[:len(prefix)] == prefix
}

// name_ok accepts the characters of a host name. Nothing that could end a header line.
@(private)
name_ok :: proc(s: string) -> bool {
	if len(s) == 0 || len(s) > 253 {
		return false
	}
	for i in 0 ..< len(s) {
		c := s[i]
		switch {
		case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9', c == '-', c == '.', c == '_':
		case:
			return false
		}
	}
	return true
}

// split_authority cuts "host", "host:port", "[v6]" or "[v6]:port". The default port is 80.
@(private)
split_authority :: proc(rest: string) -> (host: string, port: int, v6, ok: bool) {
	port = 80
	text := rest
	if len(text) > 0 && text[len(text) - 1] == '/' {
		text = text[:len(text) - 1]
	}
	if len(text) == 0 {
		return
	}
	port_text: string
	has_port := false
	if text[0] == '[' {
		close := -1
		for i in 1 ..< len(text) {
			if text[i] == ']' {
				close = i
				break
			}
		}
		if close < 0 {
			return
		}
		host, v6 = text[1:close], true
		after := text[close + 1:]
		if len(after) > 0 {
			if after[0] != ':' {
				return
			}
			port_text, has_port = after[1:], true
		}
	} else {
		host = text
		for i := len(text) - 1; i >= 0; i -= 1 {
			if text[i] == ':' {
				host, port_text, has_port = text[:i], text[i + 1:], true
				break
			}
		}
	}
	if has_port {
		n, parsed := strconv.parse_int(port_text, 10)
		if !parsed || n < 1 || n > 65535 {
			return
		}
		port = n
	}
	return host, port, v6, true
}

// compose_host writes the Host header value into a string from the allocator.
@(private, require_results)
compose_host :: proc(host: string, port: int, v6: bool, allocator: mem.Allocator) -> (string, bool) {
	buf: [320]u8
	h := Head_Out{buf = buf[:]}
	if v6 {
		put(&h, "[")
	}
	put(&h, host)
	if v6 {
		put(&h, "]")
	}
	if port != 80 {
		put(&h, ":")
		put_number(&h, u64(port), 10)
	}
	return dup_string(string(buf[:h.n]), allocator)
}

// parse_target reads one target text and resolves its host name. Call it once for each target.
@(private, require_results)
parse_target :: proc(text: string, allocator: mem.Allocator) -> (t: Target, err: Error) {
	if has_prefix(text, "unix:") {
		path := text[len("unix:"):]
		if len(path) == 0 {
			return {}, .Bad_Target
		}
		for i in 0 ..< len(path) {
			if path[i] == 0 {
				return {}, .Bad_Target
			}
		}
		ok: bool
		if t.path, ok = dup_string(path, allocator); !ok {
			return {}, .Out_Of_Memory
		}
		t.unix, t.host = true, "localhost"
		return t, .None
	}
	if has_prefix(text, "https://") {
		return {}, .Unsupported_Scheme
	}
	if !has_prefix(text, "http://") {
		return {}, .Bad_Target
	}
	host, port, v6, ok := split_authority(text[len("http://"):])
	if !ok {
		return {}, .Bad_Target
	}
	addr := net.parse_address(host)
	switch {
	case v6:
		if _, is6 := addr.(net.IP6_Address); !is6 {
			return {}, .Bad_Target
		}
	case addr == nil:
		if !name_ok(host) {
			return {}, .Bad_Target
		}
		addr = resolve_name(host) or_return
	}
	t.endpoint = net.Endpoint{address = addr, port = port}
	if t.host, ok = compose_host(host, port, v6, allocator); !ok {
		return {}, .Out_Of_Memory
	}
	return t, .None
}

// resolve_name asks the system once. An IPv4 address is preferred.
@(private, require_results)
resolve_name :: proc(host: string) -> (addr: net.Address, err: Error) {
	ep4, ep6, rerr := net.resolve(host)
	if ep4.address != nil {
		return ep4.address, .None
	}
	if ep6.address != nil {
		return ep6.address, .None
	}
	_ = rerr
	return nil, .Resolve_Failed
}

@(private)
target_free :: proc(t: ^Target, allocator: mem.Allocator) {
	if t.path != "" {
		free_bytes(transmute([]u8)t.path, allocator)
	}
	// The host of a Unix target is a literal, not an allocation.
	if !t.unix && t.host != "" {
		free_bytes(transmute([]u8)t.host, allocator)
	}
	delete(t.idle)
	t^ = {}
}

// target_is_down tells whether the target is still left out. An old mark is cleared.
@(private)
target_is_down :: proc(c: ^Client, t: ^Target, now: time.Tick) -> bool {
	if !t.down {
		return false
	}
	if time.tick_diff(now, t.down_until) > 0 {
		return true
	}
	t.down = false
	c.down_count -= 1
	return false
}

// mark_down leaves a target out for a few seconds after it failed to connect.
@(private)
mark_down :: proc(c: ^Client, t: ^Target) {
	if len(c.targets) < 2 {
		return
	}
	if !t.down {
		c.down_count += 1
	}
	t.down = true
	t.down_until = time.tick_add(time.tick_now(), DOWN_MS * time.Millisecond)
}

// choose_target picks the target with the fewest open exchanges, starting at a place that
// moves on each call, so equal targets take turns. Targets that are down are skipped unless
// all are down. A wanted target is taken as it is.
@(private, require_results)
choose_target :: proc(c: ^Client, wanted: int) -> (index: int, err: Error) {
	n := len(c.targets)
	if wanted >= 0 {
		if wanted >= n {
			return 0, .Invalid
		}
		return wanted, .None
	}
	if n == 1 {
		return 0, .None
	}
	now: time.Tick
	if c.down_count > 0 {
		now = time.tick_now()
	}
	start := c.rr
	c.rr = (c.rr + 1) % n
	best, best_any := -1, -1
	for k in 0 ..< n {
		i := (start + k) % n
		t := &c.targets[i]
		if best_any < 0 || t.open < c.targets[best_any].open {
			best_any = i
		}
		if c.down_count > 0 && target_is_down(c, t, now) {
			continue
		}
		if best < 0 || t.open < c.targets[best].open {
			best = i
		}
	}
	return best if best >= 0 else best_any, .None
}
