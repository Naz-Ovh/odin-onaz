package ono

import "core:strconv"
import "core:sync"

// Prometheus text format 0.0.4 writer for Metrics_Table. It reads every shard with relaxed
// atomic loads and sums the shards, so any thread may scrape while the loops count.

@(private)
Metrics_Writer :: struct {
	out: ^[dynamic]u8,
	ok:  bool,
}

@(private)
metrics_w_put :: proc(w: ^Metrics_Writer, data: []u8) {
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
metrics_w_string :: #force_inline proc(w: ^Metrics_Writer, s: string) {
	metrics_w_put(w, transmute([]u8)s)
}

@(private)
metrics_w_u64 :: proc(w: ^Metrics_Writer, value: u64) {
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
	metrics_w_put(w, tmp[i:])
}

@(private)
metrics_w_f64 :: proc(w: ^Metrics_Writer, value: f64) {
	if !w.ok {
		return
	}
	buf: [64]u8
	text, ok := strconv.write_float(buf[:], value, 'g', -1, 64, {})
	if !ok {
		w.ok = false
		return
	}
	metrics_w_string(w, text)
}

@(private)
metrics_w_label_value :: proc(w: ^Metrics_Writer, value: string) {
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
			metrics_w_put(w, transmute([]u8)value[i:j])
		}
		if j >= len(value) {
			return
		}
		switch value[j] {
		case '\\':
			metrics_w_string(w, "\\\\")
		case '"':
			metrics_w_string(w, "\\\"")
		case '\n':
			metrics_w_string(w, "\\n")
		case:
		}
		i = j + 1
	}
}

@(private)
metrics_w_name :: proc(w: ^Metrics_Writer, m: ^Metrics_Table, suffix: string) {
	metrics_w_string(w, m.prefix)
	metrics_w_string(w, suffix)
}

@(private)
metrics_w_header :: proc(w: ^Metrics_Writer, m: ^Metrics_Table, suffix, help, kind: string) {
	metrics_w_string(w, "# HELP ")
	metrics_w_name(w, m, suffix)
	metrics_w_string(w, " ")
	metrics_w_string(w, help)
	metrics_w_string(w, "\n# TYPE ")
	metrics_w_name(w, m, suffix)
	metrics_w_string(w, " ")
	metrics_w_string(w, kind)
	metrics_w_string(w, "\n")
}

@(private)
metrics_route_label :: #force_inline proc(m: ^Metrics_Table, slot: int) -> string {
	if slot <= 0 || slot - 1 >= len(m.routes) {
		return ""
	}
	return m.routes[slot - 1]
}

@(private)
metrics_key_in_previous :: proc(m: ^Metrics_Table, current: ^Metrics_Shard, key: u64) -> bool {
	if m.kept != nil && m.kept != current && metrics_req_find_slot(m, m.kept, key) >= 0 {
		return true
	}
	for s := m.shard_head; s != nil && s != current; s = s.next {
		if metrics_req_find_slot(m, s, key) >= 0 {
			return true
		}
	}
	return false
}

@(private)
metrics_requests_total_for :: proc(m: ^Metrics_Table, key: u64) -> u64 {
	total := u64(0)
	if m.kept != nil {
		if pos := metrics_req_find_slot(m, m.kept, key); pos >= 0 {
			total += metrics_load_u64(&m.kept.req_counts[pos])
		}
	}
	for s := m.shard_head; s != nil; s = s.next {
		if pos := metrics_req_find_slot(m, s, key); pos >= 0 {
			total += metrics_load_u64(&s.req_counts[pos])
		}
	}
	return total
}

@(private)
metrics_shard_sum :: proc(m: ^Metrics_Table, field: int, index: int) -> u64 {
	total := u64(0)
	add := proc(s: ^Metrics_Shard, field, index: int) -> u64 {
		switch field {
		case 0:
			return metrics_load_u64(&s.hist_total[index])
		case 1:
			return metrics_load_u64(&s.hist_sum_ns[index])
		case 2:
			return metrics_load_u64(&s.body_bytes[index])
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
metrics_hist_bucket_sum :: proc(m: ^Metrics_Table, index: int) -> u64 {
	total := u64(0)
	if m.kept != nil {
		total += metrics_load_u64(&m.kept.hist_counts[index])
	}
	for s := m.shard_head; s != nil; s = s.next {
		total += metrics_load_u64(&s.hist_counts[index])
	}
	return total
}

@(private)
metrics_write_requests_total :: proc(w: ^Metrics_Writer, m: ^Metrics_Table) {
	metrics_w_header(w, m, "http_requests_total", "Total number of HTTP requests.", "counter")
	cur := m.kept
	if cur == nil {
		cur = m.shard_head
	}
	for cur != nil {
		for idx in 0 ..< m.req_cap {
			key := metrics_load_u64(&cur.req_keys[idx])
			if key == 0 || metrics_key_in_previous(m, cur, key) {
				continue
			}
			total := metrics_requests_total_for(m, key)
			if total == 0 {
				continue
			}
			slot := int((key >> 20) - 1)
			method := int((key >> 16) & 7)
			status := u16(key & 0xffff)
			if slot < 0 || slot >= m.route_slots || method >= METRICS_METHOD_COUNT {
				continue
			}
			metrics_w_name(w, m, "http_requests_total")
			metrics_w_string(w, `{method="`)
			metrics_w_string(w, METRICS_METHOD_NAMES[method])
			metrics_w_string(w, `",route="`)
			metrics_w_label_value(w, metrics_route_label(m, slot))
			metrics_w_string(w, `",status="`)
			metrics_w_u64(w, u64(status))
			metrics_w_string(w, `"} `)
			metrics_w_u64(w, total)
			metrics_w_string(w, "\n")
		}
		if cur == m.kept {
			cur = m.shard_head
		} else {
			cur = cur.next
		}
	}
}

@(private)
metrics_write_duration :: proc(w: ^Metrics_Writer, m: ^Metrics_Table) {
	metrics_w_header(w, m, "http_request_duration_seconds", "HTTP request duration in seconds.", "histogram")
	for slot in 0 ..< m.route_slots {
		total := metrics_shard_sum(m, 0, slot)
		if total == 0 {
			continue
		}
		route := metrics_route_label(m, slot)
		cumulative := u64(0)
		for bi in 0 ..< m.bucket_count {
			cumulative += metrics_hist_bucket_sum(m, slot * m.bucket_count + bi)
			metrics_w_name(w, m, "http_request_duration_seconds_bucket")
			metrics_w_string(w, `{route="`)
			metrics_w_label_value(w, route)
			metrics_w_string(w, `",le="`)
			metrics_w_f64(w, m.buckets[bi])
			metrics_w_string(w, `"} `)
			metrics_w_u64(w, cumulative)
			metrics_w_string(w, "\n")
		}
		metrics_w_name(w, m, "http_request_duration_seconds_bucket")
		metrics_w_string(w, `{route="`)
		metrics_w_label_value(w, route)
		metrics_w_string(w, `",le="+Inf"} `)
		metrics_w_u64(w, total)
		metrics_w_string(w, "\n")

		sum_ns := metrics_shard_sum(m, 1, slot)
		metrics_w_name(w, m, "http_request_duration_seconds_sum")
		metrics_w_string(w, `{route="`)
		metrics_w_label_value(w, route)
		metrics_w_string(w, `"} `)
		metrics_w_f64(w, f64(sum_ns) * 1e-9)
		metrics_w_string(w, "\n")

		metrics_w_name(w, m, "http_request_duration_seconds_count")
		metrics_w_string(w, `{route="`)
		metrics_w_label_value(w, route)
		metrics_w_string(w, `"} `)
		metrics_w_u64(w, total)
		metrics_w_string(w, "\n")
	}
}

@(private)
metrics_write_in_progress :: proc(w: ^Metrics_Writer, m: ^Metrics_Table) {
	metrics_w_header(w, m, "http_requests_in_progress", "HTTP requests in progress.", "gauge")
	total := u64(0)
	if m.kept != nil {
		total += metrics_load_u64(&m.kept.in_progress)
	}
	for s := m.shard_head; s != nil; s = s.next {
		total += metrics_load_u64(&s.in_progress)
	}
	if total > 0 {
		metrics_w_name(w, m, "http_requests_in_progress")
		metrics_w_string(w, " ")
		metrics_w_u64(w, total)
		metrics_w_string(w, "\n")
	}
}

@(private)
metrics_write_body_bytes :: proc(w: ^Metrics_Writer, m: ^Metrics_Table) {
	metrics_w_header(w, m, "http_response_body_bytes_total", "Total bytes of HTTP response bodies.", "counter")
	for slot in 0 ..< m.route_slots {
		total := metrics_shard_sum(m, 2, slot)
		if total == 0 {
			continue
		}
		metrics_w_name(w, m, "http_response_body_bytes_total")
		metrics_w_string(w, `{route="`)
		metrics_w_label_value(w, metrics_route_label(m, slot))
		metrics_w_string(w, `"} `)
		metrics_w_u64(w, total)
		metrics_w_string(w, "\n")
	}
}

// metrics_write appends the current Prometheus text format 0.0.4 scrape to out.
@(private)
metrics_write :: proc(m: ^Metrics_Table, out: ^[dynamic]u8) -> bool {
	if m == nil || out == nil || m.route_slots <= 0 || (m.kept == nil && m.shard_head == nil) {
		return false
	}
	sync.mutex_guard(&m.shard_mutex)
	w := Metrics_Writer{out = out, ok = true}
	metrics_write_requests_total(&w, m)
	metrics_write_duration(&w, m)
	metrics_write_in_progress(&w, m)
	metrics_write_body_bytes(&w, m)
	return w.ok
}
