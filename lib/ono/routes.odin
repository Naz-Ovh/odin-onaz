package ono

import "core:io"
import "core:slice"
import "core:strconv"
import "core:strings"

// Route_Info describes one registered route. middleware is the number of middleware that run for it.
// The strings live as long as the app.
Route_Info :: struct {
	method:     string,
	pattern:    string,
	name:       string,
	middleware: int,
	host:       string,
}

// Route_Meta is the part of a route that a mounted app reports to its parent: its name and the
// number of middleware that run for it, including mounted routes inside it.
@(private)
Route_Meta :: struct {
	name:             string,
	middleware_count: int,
}

// route_name_for returns the name of a pattern in root, or "".
@(private)
route_name_for :: proc(root: ^App($S), pattern: string) -> string {
	for named in root.named {
		if named.pattern == pattern {
			return named.name
		}
	}
	return ""
}

// route_method_label returns the method name of a router method bit.
@(private)
route_method_label :: proc(router: ^Router, bit: u8) -> string {
	if bit == ALL_BIT {
		return "ALL"
	}
	if int(bit) < FIRST_CUSTOM_BIT {
		return router_method_name(Router_Method(bit))
	}
	index := int(bit) - FIRST_CUSTOM_BIT
	if router != nil && index >= 0 && index < len(router.customs) {
		return router.customs[index]
	}
	return ""
}

// mount_of_route returns the mount record that made a mounted route, or nil.
@(private)
mount_of_route :: proc(root: ^App($S), route: ^Route_Record(S)) -> ^Mount_Record(S) {
	if !route._mount || route.run_data == nil {
		return nil
	}
	d := (^Mount_Route_Data)(route.run_data)
	for &m in root.mounts {
		if m.sub_addr == d.sub && m.prefix == d.prefix {
			return &m
		}
	}
	return nil
}

// route_meta_for_record returns the name and middleware count of one route record.
@(private)
route_meta_for_record :: proc(root: ^App($S), route: ^Route_Record(S)) -> Route_Meta {
	meta := Route_Meta{name = route.name}
	if len(meta.name) == 0 {
		meta.name = route_name_for(root, route.pattern)
	}
	if len(route.chain) > 1 {
		meta.middleware_count = len(route.chain) - 1
	}
	if route._mount {
		if d := (^Mount_Route_Data)(route.run_data); d != nil {
			if m := mount_of_route(root, route); m != nil && m.route_meta != nil {
				inner := m.route_meta(d.sub, d.route_index)
				if len(inner.name) > 0 {
					meta.name = inner.name
				}
				meta.middleware_count += inner.middleware_count
			}
		}
	}
	return meta
}

// route_meta_of returns the name and middleware count of a route in its own app.
@(private)
route_meta_of :: proc(a: ^App($S), route_index: int) -> Route_Meta {
	root := app_root(a)
	if root == nil || route_index < 0 || route_index >= len(root.routes) {
		return {}
	}
	return route_meta_for_record(root, &root.routes[route_index])
}

// routes lists every route of the app and of its mounted apps, with host routes included.
// Fails: nil for a nil app, no routes, or when allocator has no memory.
// Memory: the slice is allocated with allocator (caller frees it); its strings belong to the app.
// See: url_for, route_pattern
routes :: proc(a: ^App($S), allocator := context.allocator) -> []Route_Info {
	root := app_root(a)
	if root == nil {
		return nil
	}
	alloc := allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	app_compile(root)
	total := len(root.routes)
	for &record in root.hosts {
		total += len(record.routes)
	}
	if total == 0 {
		return nil
	}
	list, err := make([]Route_Info, total, alloc)
	if err != nil {
		return nil
	}
	at := 0
	for &route, i in root.routes {
		meta := route_meta_for_record(root, &route)
		bit: u8
		if i < len(root.router.defs) {
			bit = root.router.defs[i].bit
		}
		list[at] = Route_Info{
			method     = route_method_label(&root.router, bit),
			pattern    = route.pattern,
			name       = meta.name,
			middleware = meta.middleware_count,
			host       = "",
		}
		at += 1
	}
	for &record in root.hosts {
		for &route, i in record.routes {
			meta := route_meta_for_record(root, &route)
			bit: u8
			if i < len(record.router.defs) {
				bit = record.router.defs[i].bit
			}
			list[at] = Route_Info{
				method     = route_method_label(&record.router, bit),
				pattern    = route.pattern,
				name       = meta.name,
				middleware = meta.middleware_count,
				host       = record.pattern,
			}
			at += 1
		}
	}
	return list[:at]
}

@(private)
route_info_less :: proc(a, b: Route_Info) -> bool {
	if a.pattern != b.pattern {
		return a.pattern < b.pattern
	}
	if a.host != b.host {
		return a.host < b.host
	}
	if a.method != b.method {
		return a.method < b.method
	}
	return a.name < b.name
}

@(private)
routes_cell :: proc(b: ^strings.Builder, text: string, width: int, last: bool) {
	strings.write_string(b, text)
	if last {
		return
	}
	for _ in len(text) ..< width {
		strings.write_byte(b, ' ')
	}
	strings.write_string(b, "  ")
}

// routes_print writes a tidy table of every route, sorted by pattern, to w.
routes_print :: proc(a: ^App($S), w: io.Writer) -> io.Error {
	list := routes(a)
	defer delete(list)
	if len(list) > 1 {
		slice.sort_by(list, route_info_less)
	}
	method_w, pattern_w, name_w, host_w := len("METHOD"), len("PATTERN"), len("NAME"), len("HOST")
	for r in list {
		method_w = max(method_w, len(r.method))
		pattern_w = max(pattern_w, len(r.pattern))
		name_w = max(name_w, len(r.name))
		host_w = max(host_w, len(r.host))
	}
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	routes_cell(&b, "METHOD", method_w, false)
	routes_cell(&b, "PATTERN", pattern_w, false)
	routes_cell(&b, "NAME", name_w, false)
	routes_cell(&b, "MW", 2, false)
	routes_cell(&b, "HOST", host_w, true)
	strings.write_byte(&b, '\n')
	for r in list {
		mw_buf: [24]u8
		mw_text := strconv.write_int(mw_buf[:], i64(r.middleware), 10)
		routes_cell(&b, r.method, method_w, false)
		routes_cell(&b, r.pattern, pattern_w, false)
		routes_cell(&b, r.name, name_w, false)
		routes_cell(&b, mw_text, 2, false)
		routes_cell(&b, r.host, host_w, true)
		strings.write_byte(&b, '\n')
	}
	_, err := io.write_string(w, strings.to_string(b))
	return err
}
