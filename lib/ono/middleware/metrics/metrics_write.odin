package metrics

import "core:strconv"
import "core:sync"

// Prometheus text format 0.0.4 writer for Table. It reads every shard with relaxed
// atomic loads and sums the shards, so any thread may scrape while the loops count.

@(private)
Writer :: struct {
	out: ^[dynamic]u8,
	ok:  bool,
}

@(private)
w_put :: proc(w: ^Writer, data: []u8) {
	if !w.ok || len(data) == 0 {
		return
	}
	old := len(w.out^)
	if err := resize(w.out, old + len(data)); err != nil {
		w.ok = false
		return
	}
	copy(w.out^[old:], data)
}

@(private)
w_string :: #force_inline proc(w: ^Writer, s: string) {
	w_put(w, transmute([]u8)s)
}

@(private)
metrics_w_u64 :: proc(w: ^Writer, value: u64) {
	if !w.ok {
		return
	}
	tmp: [24]u8
	i := len(tmp)
	v := value
	for {
		i -= 1
		tmp[i] = u8('0' + v % 10)
		v /= 10
		if v == 0 {
			break
		}
	}
	w_put(w, tmp[i:])
}

@(private)
metrics_w_f64 :: proc(w: ^Writer, value: f64) {
	if !w.ok {
		return
	}
	buf: [64]u8
	text, ok := strconv.write_float(buf[:], value, 'g', -1, 64, {})
	if !ok {
		w.ok = false
		return
	}
	w_string(w, text)
}

@(private)
w_label_value :: proc(w: ^Writer, value: string) {
	i := 0
	for i < len(value) {
		j := i
		for j < len(value) {
			c := value[j]
			if c == '\\' || c == '"' || c == '\n' {
				break
			}
			j += 1
		}
		if j > i {
			w_put(w, transmute([]u8)value[i:j])
		}
		if j >= len(value) {
			return
		}
		switch value[j] {
		case '\\':
			w_string(w, "\\\\")
		case '"':
			w_string(w, "\\\"")
		case '\n':
			w_string(w, "\\n")
		case:
		}
		i = j + 1
	}
}

@(private)
w_name :: proc(w: ^Writer, m: ^Table, suffix: string) {
	w_string(w, m.prefix)
	w_string(w, suffix)
}

@(private)
w_header :: proc(w: ^Writer, m: ^Table, suffix, help, kind: string) {
	w_string(w, "# HELP ")
	w_name(w, m, suffix)
	w_string(w, " ")
	w_string(w, help)
	w_string(w, "\n# TYPE ")
	w_name(w, m, suffix)
	w_string(w, " ")
	w_string(w, kind)
	w_string(w, "\n")
}

@(private)
route_label :: #force_inline proc(m: ^Table, slot: int) -> string {
	if slot <= 0 || slot - 1 >= len(m.routes) {
		return ""
	}
	return m.routes[slot - 1]
}

@(private)
key_in_previous :: proc(m: ^Table, current: ^Shard, key: u64) -> bool {
	if m.kept != nil && m.kept != current && req_find_slot(m, m.kept, key) >= 0 {
		return true
	}
	for s := m.shard_head; s != nil && s != current; s = s.next {
		if req_find_slot(m, s, key) >= 0 {
			return true
		}
	}
	return false
}

@(private)
requests_total_for :: proc(m: ^Table, key: u64) -> u64 {
	total := u64(0)
	if m.kept != nil {
		if pos := req_find_slot(m, m.kept, key); pos >= 0 {
			total += load_u64(&m.kept.req_counts[pos])
		}
	}
	for s := m.shard_head; s != nil; s = s.next {
		if pos := req_find_slot(m, s, key); pos >= 0 {
			total += load_u64(&s.req_counts[pos])
		}
	}
	return total
}

@(private)
shard_sum :: proc(m: ^Table, field: int, index: int) -> u64 {
	total := u64(0)
	add := proc(s: ^Shard, field, index: int) -> u64 {
		switch field {
		case 0:
			return load_u64(&s.hist_total[index])
		case 1:
			return load_u64(&s.hist_sum_ns[index])
		case 2:
			return load_u64(&s.body_bytes[index])
		}
		return 0
	}
	if m.kept != nil {
		total += add(m.kept, field, index)
	}
	for s := m.shard_head; s != nil; s = s.next {
		total += add(s, field, index)
	}
	return total
}

@(private)
hist_bucket_sum :: proc(m: ^Table, index: int) -> u64 {
	total := u64(0)
	if m.kept != nil {
		total += load_u64(&m.kept.hist_counts[index])
	}
	for s := m.shard_head; s != nil; s = s.next {
		total += load_u64(&s.hist_counts[index])
	}
	return total
}

@(private)
write_requests_total :: proc(w: ^Writer, m: ^Table) {
	w_header(w, m, "http_requests_total", "Total number of HTTP requests.", "counter")
	cur := m.kept
	if cur == nil {
		cur = m.shard_head
	}
	for cur != nil {
		for idx in 0 ..< m.req_cap {
			key := load_u64(&cur.req_keys[idx])
			if key == 0 || key_in_previous(m, cur, key) {
				continue
			}
			total := requests_total_for(m, key)
			if total == 0 {
				continue
			}
			slot := int((key >> 20) - 1)
			method := int((key >> 16) & 7)
			status := u16(key & 0xffff)
			if slot < 0 || slot >= m.route_slots || method >= METHOD_COUNT {
				continue
			}
			w_name(w, m, "http_requests_total")
			w_string(w, `{method="`)
			w_string(w, METRICS_METHOD_NAMES[method])
			w_string(w, `",route="`)
			w_label_value(w, route_label(m, slot))
			w_string(w, `",status="`)
			metrics_w_u64(w, u64(status))
			w_string(w, `"} `)
			metrics_w_u64(w, total)
			w_string(w, "\n")
		}
		if cur == m.kept {
			cur = m.shard_head
		} else {
			cur = cur.next
		}
	}
}

@(private)
write_duration :: proc(w: ^Writer, m: ^Table) {
	w_header(w, m, "http_request_duration_seconds", "HTTP request duration in seconds.", "histogram")
	for slot in 0 ..< m.route_slots {
		total := shard_sum(m, 0, slot)
		if total == 0 {
			continue
		}
		route := route_label(m, slot)
		cumulative := u64(0)
		for bi in 0 ..< m.bucket_count {
			cumulative += hist_bucket_sum(m, slot * m.bucket_count + bi)
			w_name(w, m, "http_request_duration_seconds_bucket")
			w_string(w, `{route="`)
			w_label_value(w, route)
			w_string(w, `",le="`)
			metrics_w_f64(w, m.buckets[bi])
			w_string(w, `"} `)
			metrics_w_u64(w, cumulative)
			w_string(w, "\n")
		}
		w_name(w, m, "http_request_duration_seconds_bucket")
		w_string(w, `{route="`)
		w_label_value(w, route)
		w_string(w, `",le="+Inf"} `)
		metrics_w_u64(w, total)
		w_string(w, "\n")

		sum_ns := shard_sum(m, 1, slot)
		w_name(w, m, "http_request_duration_seconds_sum")
		w_string(w, `{route="`)
		w_label_value(w, route)
		w_string(w, `"} `)
		metrics_w_f64(w, f64(sum_ns) * 1e-9)
		w_string(w, "\n")

		w_name(w, m, "http_request_duration_seconds_count")
		w_string(w, `{route="`)
		w_label_value(w, route)
		w_string(w, `"} `)
		metrics_w_u64(w, total)
		w_string(w, "\n")
	}
}

@(private)
write_in_progress :: proc(w: ^Writer, m: ^Table) {
	w_header(w, m, "http_requests_in_progress", "HTTP requests in progress.", "gauge")
	total := u64(0)
	if m.kept != nil {
		total += load_u64(&m.kept.in_progress)
	}
	for s := m.shard_head; s != nil; s = s.next {
		total += load_u64(&s.in_progress)
	}
	if total > 0 {
		w_name(w, m, "http_requests_in_progress")
		w_string(w, " ")
		metrics_w_u64(w, total)
		w_string(w, "\n")
	}
}

@(private)
write_body_bytes :: proc(w: ^Writer, m: ^Table) {
	w_header(w, m, "http_response_body_bytes_total", "Total bytes of HTTP response bodies.", "counter")
	for slot in 0 ..< m.route_slots {
		total := shard_sum(m, 2, slot)
		if total == 0 {
			continue
		}
		w_name(w, m, "http_response_body_bytes_total")
		w_string(w, `{route="`)
		w_label_value(w, route_label(m, slot))
		w_string(w, `"} `)
		metrics_w_u64(w, total)
		w_string(w, "\n")
	}
}

// write appends the current Prometheus text format 0.0.4 scrape to out.
write :: proc(m: ^Table, out: ^[dynamic]u8) -> bool {
	if m == nil || out == nil || m.route_slots <= 0 || (m.kept == nil && m.shard_head == nil) {
		return false
	}
	sync.mutex_guard(&m.shard_mutex)
	w := Writer{out = out, ok = true}
	write_requests_total(&w, m)
	write_duration(&w, m)
	write_in_progress(&w, m)
	write_body_bytes(&w, m)
	return w.ok
}
