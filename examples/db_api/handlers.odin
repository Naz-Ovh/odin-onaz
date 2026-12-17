// HTTP request parsing, JSON encoding, and CRUD/compat route handlers.
package main

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sync"
import db "onaz:db"
import server "onaz:net/http/server"

Pending_Body :: struct {
	app:      ^App_State,
	method:   [16]u8,
	meth_len: int,
	path:     [256]u8,
	path_len: int,
	query:    [512]u8,
	qry_len:  int,
	body:     [4096]u8,
	body_len: int,
	overflow: bool,
}

send_json :: proc(h: server.Response_Handle, status: int, body: string) {
	_ = server.response_send(h, status, transmute([]u8)body, "application/json")
}

send_err_json :: proc(h: server.Response_Handle, status: int, msg: string) {
	buf: [512]u8
	s := fmt.bprintf(buf[:], "{{\"error\":%q}}", msg)
	send_json(h, status, s)
}

@(private)
json_write_str :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		switch c {
		case '"':
			strings.write_string(b, `\"`)
		case '\\':
			strings.write_string(b, `\\`)
		case '\n':
			strings.write_string(b, `\n`)
		case '\r':
			strings.write_string(b, `\r`)
		case '\t':
			strings.write_string(b, `\t`)
		case:
			if c < 0x20 {
				fmt.sbprintf(b, "\\u%04x", c)
			} else {
				strings.write_byte(b, c)
			}
		}
	}
	strings.write_byte(b, '"')
}

@(private)
write_item_json :: proc(b: ^strings.Builder, item: Item) {
	fmt.sbprintf(b, "{{\"id\":%d,\"name\":", item.id)
	json_write_str(b, item.name)
	fmt.sbprintf(b, ",\"value\":%d,\"note\":", item.value)
	if n, ok := item.note.(string); ok {
		json_write_str(b, n)
	} else {
		strings.write_string(b, "null")
	}
	strings.write_byte(b, '}')
}

@(private)
hex_val :: proc(b: u8) -> (u8, bool) {
	if b >= '0' && b <= '9' {
		return b - '0', true
	}
	if b >= 'a' && b <= 'f' {
		return b - 'a' + 10, true
	}
	if b >= 'A' && b <= 'F' {
		return b - 'A' + 10, true
	}
	return 0, false
}

@(private)
url_decode_into :: proc(src: string, dst: []u8) -> string {
	out := 0
	i := 0
	for i < len(src) && out < len(dst) {
		c := src[i]
		if c == '+' {
			dst[out] = ' '
			out += 1
			i += 1
		} else if c == '%' && i + 2 < len(src) {
			hi, ok1 := hex_val(src[i + 1])
			lo, ok2 := hex_val(src[i + 2])
			if ok1 && ok2 {
				dst[out] = (hi << 4) | lo
				out += 1
				i += 3
				continue
			}
			dst[out] = c
			out += 1
			i += 1
		} else {
			dst[out] = c
			out += 1
			i += 1
		}
	}
	return string(dst[:out])
}

@(private)
parse_query_into :: proc(query: string, inp: ^Item_Input, name_buf, note_buf: []u8) {
	q := query
	for len(q) > 0 {
		amp := strings.index_byte(q, '&')
		pair := q
		if amp >= 0 {
			pair = q[:amp]
			q = q[amp + 1:]
		} else {
			q = ""
		}
		eq := strings.index_byte(pair, '=')
		if eq <= 0 {
			continue
		}
		k := pair[:eq]
		v := pair[eq + 1:]
		switch k {
		case "id":
			if parsed, ok := strconv.parse_i64(v); ok {
				inp.id = parsed
				inp.has_id = true
			}
		case "value":
			if parsed, ok := strconv.parse_i64(v); ok {
				inp.value = parsed
				inp.has_value = true
			}
		case "name":
			inp.name = url_decode_into(v, name_buf)
			inp.has_name = true
		case "note":
			inp.note = url_decode_into(v, note_buf)
		}
	}
}

@(private)
json_skip_ws :: proc(s: string, p: ^int) {
	for p^ < len(s) {
		c := s[p^]
		if c != ' ' && c != '\t' && c != '\r' && c != '\n' {
			break
		}
		p^ += 1
	}
}

@(private)
json_read_string :: proc(s: string, p: ^int, dst: []u8) -> (string, bool) {
	if p^ >= len(s) || s[p^] != '"' {
		return "", false
	}
	p^ += 1
	out := 0
	for p^ < len(s) {
		c := s[p^]
		if c == '"' {
			p^ += 1
			return string(dst[:out]), true
		}
		if c == '\\' {
			p^ += 1
			if p^ >= len(s) {
				return "", false
			}
			esc := s[p^]
			p^ += 1
			ch := esc
			switch esc {
			case 'n':
				ch = '\n'
			case 'r':
				ch = '\r'
			case 't':
				ch = '\t'
			case '"', '\\', '/':
				ch = esc
			}
			if out < len(dst) {
				dst[out] = ch
				out += 1
			}
			continue
		}
		if out < len(dst) {
			dst[out] = c
			out += 1
		}
		p^ += 1
	}
	return "", false
}

@(private)
json_read_int :: proc(s: string, p: ^int) -> (i64, bool) {
	start := p^
	if p^ < len(s) && s[p^] == '-' {
		p^ += 1
	}
	for p^ < len(s) && s[p^] >= '0' && s[p^] <= '9' {
		p^ += 1
	}
	if p^ == start {
		return 0, false
	}
	return strconv.parse_i64(s[start:p^])
}

@(private)
parse_json_into :: proc(raw: string, inp: ^Item_Input, name_buf, note_buf: []u8) -> bool {
	p := 0
	json_skip_ws(raw, &p)
	if p >= len(raw) || raw[p] != '{' {
		return false
	}
	p += 1
	key_buf: [64]u8
	tmp_buf: [512]u8
	for p < len(raw) {
		json_skip_ws(raw, &p)
		if p < len(raw) && raw[p] == '}' {
			return true
		}
		if p < len(raw) && raw[p] == ',' {
			p += 1
			continue
		}
		k, kok := json_read_string(raw, &p, key_buf[:])
		if !kok {
			return false
		}
		json_skip_ws(raw, &p)
		if p >= len(raw) || raw[p] != ':' {
			return false
		}
		p += 1
		json_skip_ws(raw, &p)
		switch k {
		case "id":
			if v, ok := json_read_int(raw, &p); ok {
				inp.id = v
				inp.has_id = true
			} else {
				return false
			}
		case "value":
			if v, ok := json_read_int(raw, &p); ok {
				inp.value = v
				inp.has_value = true
			} else {
				return false
			}
		case "name":
			if s, ok := json_read_string(raw, &p, name_buf); ok {
				inp.name = s
				inp.has_name = true
			} else {
				return false
			}
		case "note":
			if p + 4 <= len(raw) && raw[p:p + 4] == "null" {
				inp.note = nil
				p += 4
			} else if s, ok := json_read_string(raw, &p, note_buf); ok {
				inp.note = s
			} else {
				return false
			}
		case:
			if p < len(raw) && raw[p] == '"' {
				_, _ = json_read_string(raw, &p, tmp_buf[:])
			} else {
				for p < len(raw) && raw[p] != ',' && raw[p] != '}' {
					p += 1
				}
			}
		}
	}
	return false
}

@(private)
parse_item_input :: proc(query: string, body: []u8, inp: ^Item_Input, name_buf, note_buf: []u8) -> bool {
	if len(query) > 0 {
		parse_query_into(query, inp, name_buf, note_buf)
	}
	trimmed := strings.trim_space(string(body))
	if len(trimmed) > 0 {
		return parse_json_into(trimmed, inp, name_buf, note_buf)
	}
	return true
}

handle_health :: proc(srv: ^server.Server, req: ^server.Request) {
	_ = srv
	app := cast(^App_State)req.user_data
	b := strings.builder_make(0, 512, app.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"ok":true,"drivers":{`)
	for i in 0 ..< len(app.slots) {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		s := &app.slots[i]
		sync.mutex_lock(&s.mu)
		reqs := s.requests
		errs := s.errors
		sync.mutex_unlock(&s.mu)
		fmt.sbprintf(&b, "%q:{{\"enabled\":%v,\"mode\":%q,\"requests\":%d,\"errors\":%d}}", s.slug, s.enabled, s.mode, reqs, errs)
	}
	strings.write_string(&b, "}}")
	send_json(req.resp, 200, strings.to_string(b))
}

handle_compat :: proc(srv: ^server.Server, req: ^server.Request) {
	_ = srv
	app := cast(^App_State)req.user_data
	ok, body := app_run_compat(app, app.allocator)
	defer delete(body, app.allocator)
	send_json(req.resp, 200 if ok else 500, body)
}

@(private)
split_api_path :: proc(path: string) -> (driver_slug: string, tail: string, id: i64, has_id: bool, ok: bool) {
	if !strings.has_prefix(path, "/api/") {
		return "", "", 0, false, false
	}
	rest := path[len("/api/"):]
	slash := strings.index_byte(rest, '/')
	if slash <= 0 {
		return "", "", 0, false, false
	}
	drv := rest[:slash]
	after := rest[slash + 1:]
	if after == "items" || after == "tx-test" || after == "sqli-test" {
		return drv, after, 0, false, true
	}
	if strings.has_prefix(after, "items/") {
		id_str := after[len("items/"):]
		if parsed, pok := strconv.parse_i64(id_str); pok {
			return drv, "items/:id", parsed, true, true
		}
	}
	return drv, after, 0, false, false
}

@(private)
dispatch_items :: proc(app: ^App_State, h: server.Response_Handle, slot: ^Backend_Slot, method, tail, query: string, id: i64, body: []u8) {
	a := app.allocator
	if tail == "items" && method == "GET" {
		rows, err := backend_list_items(slot, a)
		if err != .None {
			send_err_json(h, 500, "list failed")
			return
		}
		defer db.free_owned_structs(Item, rows, a)
		b := strings.builder_make(0, 512, a)
		defer strings.builder_destroy(&b)
		fmt.sbprintf(&b, "{{\"driver\":%q,\"count\":%d,\"items\":[", slot.slug, len(rows))
		for r, i in rows {
			if i > 0 {
				strings.write_byte(&b, ',')
			}
			write_item_json(&b, r)
		}
		strings.write_string(&b, "]}")
		send_json(h, 200, strings.to_string(b))
		return
	}
	if tail == "items" && method == "POST" {
		name_buf: [512]u8
		note_buf: [512]u8
		inp: Item_Input
		if !parse_item_input(query, body, &inp, name_buf[:], note_buf[:]) || !inp.has_id || !inp.has_name {
			send_err_json(h, 400, "expected id and name in json body or query")
			return
		}
		if err := backend_create_item(slot, inp); err != .None {
			send_err_json(h, 409 if err == .Server_Error else 500, "insert failed")
			return
		}
		b := strings.builder_make(0, 256, a)
		defer strings.builder_destroy(&b)
		fmt.sbprintf(&b, "{{\"driver\":%q,\"item\":", slot.slug)
		write_item_json(&b, Item{id = inp.id, name = inp.name, value = inp.value, note = inp.note})
		strings.write_byte(&b, '}')
		send_json(h, 201, strings.to_string(b))
		return
	}
	if tail == "items/:id" && method == "GET" {
		row, err := backend_get_item(slot, id, a)
		if err == .No_Rows {
			send_err_json(h, 404, "item not found")
			return
		}
		if err != .None {
			send_err_json(h, 500, "get failed")
			return
		}
		defer db.free_owned_struct(Item, &row, a)
		b := strings.builder_make(0, 256, a)
		defer strings.builder_destroy(&b)
		fmt.sbprintf(&b, "{{\"driver\":%q,\"item\":", slot.slug)
		write_item_json(&b, row)
		strings.write_byte(&b, '}')
		send_json(h, 200, strings.to_string(b))
		return
	}
	if tail == "items/:id" && method == "PUT" {
		name_buf: [512]u8
		note_buf: [512]u8
		inp: Item_Input
		if !parse_item_input(query, body, &inp, name_buf[:], note_buf[:]) || !inp.has_name {
			send_err_json(h, 400, "expected name in json body or query")
			return
		}
		found, err := backend_update_item(slot, id, inp)
		if err != .None {
			send_err_json(h, 500, "update failed")
			return
		}
		if !found {
			send_err_json(h, 404, "item not found")
			return
		}
		b := strings.builder_make(0, 256, a)
		defer strings.builder_destroy(&b)
		fmt.sbprintf(&b, "{{\"driver\":%q,\"updated\":true,\"item\":", slot.slug)
		write_item_json(&b, Item{id = id, name = inp.name, value = inp.value, note = inp.note})
		strings.write_byte(&b, '}')
		send_json(h, 200, strings.to_string(b))
		return
	}
	if tail == "items/:id" && method == "DELETE" {
		found, err := backend_delete_item(slot, id)
		if err != .None {
			send_err_json(h, 500, "delete failed")
			return
		}
		if !found {
			send_err_json(h, 404, "item not found")
			return
		}
		buf: [128]u8
		send_json(h, 200, fmt.bprintf(buf[:], "{{\"driver\":%q,\"deleted\":%d}}", slot.slug, id))
		return
	}
	send_err_json(h, 405, "method not allowed")
}

@(private)
dispatch_api :: proc(app: ^App_State, h: server.Response_Handle, method, path, query: string, body: []u8) {
	drv, tail, id, _, ok := split_api_path(path)
	if !ok {
		send_err_json(h, 404, "unknown endpoint")
		return
	}
	slot, found := app_find_slot(app, drv)
	if !found {
		send_err_json(h, 404, "unknown driver")
		return
	}
	if !slot.enabled {
		send_err_json(h, 503, "driver not configured")
		return
	}
	if tail == "tx-test" {
		if method != "POST" {
			send_err_json(h, 405, "method not allowed")
			return
		}
		base := i64(700_000_000) + sync.atomic_add(&app.compat_seq, 4)
		tx_ok, msg := backend_run_tx_test(slot, base, app.allocator)
		buf: [256]u8
		s := fmt.bprintf(buf[:], "{{\"driver\":%q,\"tx_passed\":%v,\"error\":%q}}", slot.slug, tx_ok, msg)
		send_json(h, 200 if tx_ok else 500, s)
		return
	}
	if tail == "sqli-test" {
		if method != "POST" {
			send_err_json(h, 405, "method not allowed")
			return
		}
		base := i64(800_000_000) + sync.atomic_add(&app.compat_seq, 4)
		sq_ok, msg := backend_run_sqli_test(slot, base, app.allocator)
		buf: [256]u8
		s := fmt.bprintf(buf[:], "{{\"driver\":%q,\"sqli_safe\":%v,\"error\":%q}}", slot.slug, sq_ok, msg)
		send_json(h, 200 if sq_ok else 500, s)
		return
	}
	dispatch_items(app, h, slot, method, tail, query, id, body)
}

handle_api_immediate :: proc(srv: ^server.Server, req: ^server.Request) {
	_ = srv
	app := cast(^App_State)req.user_data
	dispatch_api(app, req.resp, req.method, req.path, req.query, nil)
}

handle_api_body_start :: proc(srv: ^server.Server, req: ^server.Request) {
	_ = srv
	app := cast(^App_State)req.user_data
	has_body := req.chunked || req.content_length != nil
	if !has_body {
		req.user_data = nil
		dispatch_api(app, req.resp, req.method, req.path, req.query, nil)
		return
	}
	pb, aerr := new(Pending_Body, app.allocator)
	if aerr != nil {
		req.user_data = nil
		send_err_json(req.resp, 500, "out of memory")
		return
	}
	pb.app = app
	pb.meth_len = min(len(req.method), len(pb.method))
	copy(pb.method[:pb.meth_len], transmute([]u8)req.method[:pb.meth_len])
	pb.path_len = min(len(req.path), len(pb.path))
	copy(pb.path[:pb.path_len], transmute([]u8)req.path[:pb.path_len])
	pb.qry_len = min(len(req.query), len(pb.query))
	copy(pb.query[:pb.qry_len], transmute([]u8)req.query[:pb.qry_len])
	req.user_data = rawptr(pb)
}

handle_api_body_chunk :: proc(srv: ^server.Server, req: ^server.Request, data: []u8, last: bool) {
	_ = srv
	pb := cast(^Pending_Body)req.user_data
	if pb == nil {
		return
	}
	if len(data) > len(pb.body) - pb.body_len {
		pb.overflow = true
	} else if len(data) > 0 {
		copy(pb.body[pb.body_len:], data)
		pb.body_len += len(data)
	}
	if !last {
		return
	}
	app := pb.app
	alloc := app.allocator
	if pb.overflow {
		free(pb, alloc)
		req.user_data = nil
		send_err_json(req.resp, 413, "body too large")
		return
	}
	dispatch_api(
		app,
		req.resp,
		string(pb.method[:pb.meth_len]),
		string(pb.path[:pb.path_len]),
		string(pb.query[:pb.qry_len]),
		pb.body[:pb.body_len],
	)
	free(pb, alloc)
	req.user_data = nil
}

handle_api_body_abort :: proc(srv: ^server.Server, req: ^server.Request) {
	_ = srv
	pb := cast(^Pending_Body)req.user_data
	if pb != nil {
		free(pb, pb.app.allocator)
		req.user_data = nil
	}
}

build_api_router :: proc(router: ^server.Router, app: ^App_State, allocator := context.allocator) {
	server.router_init(router, allocator)
	_ = server.router_add(router, "GET", "/health", server.Handler{user_data = app, on_request = handle_health})
	_ = server.router_add(router, "GET", "/api/compat", server.Handler{user_data = app, on_request = handle_compat})
	_ = server.router_add(router, "GET", "/api/*", server.Handler{user_data = app, on_request = handle_api_immediate})
	_ = server.router_add(router, "DELETE", "/api/*", server.Handler{user_data = app, on_request = handle_api_immediate})
	body_handler := server.Handler{
		user_data = app,
		on_request = handle_api_body_start,
		on_body = handle_api_body_chunk,
		on_aborted = handle_api_body_abort,
	}
	_ = server.router_add(router, "POST", "/api/*", body_handler)
	_ = server.router_add(router, "PUT", "/api/*", body_handler)
}
