// Zero-allocation AWS Signature Version 4 formatting, signing and presigning.
package s3

import "core:crypto"
import "core:crypto/hmac"
import "core:crypto/sha2"

ALGORITHM :: "AWS4-HMAC-SHA256"
EMPTY_SHA256 :: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
UNSIGNED_PAYLOAD :: "UNSIGNED-PAYLOAD"
AWS4_REQUEST :: "aws4_request"

MAX_QUERY_PARAMS :: 32
MAX_SIGN_HEADERS :: 32
MAX_CANONICAL_QUERY :: 2048
MAX_CANONICAL_HEADERS :: 4096
MAX_CANONICAL_REQUEST :: 8192
MAX_STRING_TO_SIGN :: 512
MAX_SIGNING_SCOPE :: 512

Sign_Header :: struct {
	name:  string,
	value: string,
}

Query_Param :: struct {
	name:  string,
	value: string,
}

Sign_Request :: struct {
	method:       string,
	host:         string,
	path:         string,
	query:        []Query_Param,
	headers:      []Sign_Header,
	payload_hash: string,
	access_key:   string,
	region:       string,
	service:      string,
	amz_date:     string,
}

Presign_Request :: struct {
	method:          string,
	host:            string,
	path:            string,
	query:           []Query_Param,
	access_key:      string,
	region:          string,
	service:         string,
	amz_date:        string,
	session_token:   string,
	expires_seconds: int,
}

Stack_Writer :: struct {
	buf:      []u8,
	len:      int,
	overflow: bool,
}

writer_put_byte :: proc (w: ^Stack_Writer, b: u8) {
	if w.overflow || len(w.buf) - w.len < 1 {
		w.overflow = true
		return
	}
	w.buf[w.len] = b
	w.len += 1
}

writer_put_string :: proc (w: ^Stack_Writer, s: string) {
	if w.overflow { return }
	if len(s) > len(w.buf) - w.len {
		w.overflow = true
		return
	}
	copy(w.buf[w.len:], s)
	w.len += len(s)
}

writer_put_bytes :: proc (w: ^Stack_Writer, b: []u8) {
	if w.overflow { return }
	if len(b) > len(w.buf) - w.len {
		w.overflow = true
		return
	}
	copy(w.buf[w.len:], b)
	w.len += len(b)
}

writer_put_u64 :: proc (w: ^Stack_Writer, value: u64) {
	digits: [20]u8
	n := len(digits)
	v := value
	for {
		n -= 1
		digits[n] = u8('0' + v % 10)
		v /= 10
		if v == 0 { break }
	}
	writer_put_bytes(w, digits[n:])
}

writer_put_hex :: proc (w: ^Stack_Writer, data: []u8) {
	hex := "0123456789abcdef"
	for b in data {
		writer_put_byte(w, hex[b >> 4])
		writer_put_byte(w, hex[b & 0x0f])
	}
}

is_unreserved_uri_byte :: #force_inline proc "contextless" (b: u8) -> bool {
	return (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9') ||
		b == '-' || b == '_' || b == '.' || b == '~'
}

writer_put_uri_encoded :: proc (w: ^Stack_Writer, s: string, preserve_slash: bool) {
	hex := "0123456789ABCDEF"
	for i in 0 ..< len(s) {
		b := s[i]
		if is_unreserved_uri_byte(b) || (preserve_slash && b == '/') {
			writer_put_byte(w, b)
		} else {
			writer_put_byte(w, '%')
			writer_put_byte(w, hex[b >> 4])
			writer_put_byte(w, hex[b & 0x0f])
		}
	}
}

write_canonical_path :: proc (w: ^Stack_Writer, path: string) {
	if len(path) == 0 {
		writer_put_byte(w, '/')
		return
	}
	if path[0] != '/' { writer_put_byte(w, '/') }
	writer_put_uri_encoded(w, path, true)
}

encode_piece_into :: proc (pool: []u8, pos: ^int, s: string) -> (out: string) {
	start := pos^
	hex := "0123456789ABCDEF"
	for i in 0 ..< len(s) {
		b := s[i]
		if is_unreserved_uri_byte(b) {
			if len(pool) - pos^ < 1 { return "" }
			pool[pos^] = b
			pos^ += 1
		} else {
			if len(pool) - pos^ < 3 { return "" }
			pool[pos^] = '%'
			pool[pos^ + 1] = hex[b >> 4]
			pool[pos^ + 2] = hex[b & 0x0f]
			pos^ += 3
		}
	}
	return string(pool[start:pos^])
}

Query_Entry :: struct {
	name:  string,
	value: string,
}

string_less :: proc (a, b: string) -> bool {
	n := min(len(a), len(b))
	for i in 0 ..< n {
		if a[i] != b[i] { return a[i] < b[i] }
	}
	return len(a) < len(b)
}

query_entry_less :: proc (a, b: Query_Entry) -> bool {
	if a.name != b.name { return string_less(a.name, b.name) }
	return string_less(a.value, b.value)
}

header_entry_less :: proc (a, b: Query_Entry) -> bool {
	if a.name != b.name { return string_less(a.name, b.name) }
	return string_less(a.value, b.value)
}

sort_query_entries :: proc (entries: []Query_Entry) {
	for i in 1 ..< len(entries) {
		key := entries[i]
		j := i
		for j > 0 && query_entry_less(key, entries[j - 1]) {
			entries[j] = entries[j - 1]
			j -= 1
		}
		entries[j] = key
	}
}

sort_header_entries :: proc (entries: []Query_Entry) {
	for i in 1 ..< len(entries) {
		key := entries[i]
		j := i
		for j > 0 && header_entry_less(key, entries[j - 1]) {
			entries[j] = entries[j - 1]
			j -= 1
		}
		entries[j] = key
	}
}

prepare_query :: proc (
	params: []Query_Param,
	entries: []Query_Entry,
	pool: []u8,
) -> (
	count: int,
	err: Error,
) {
	if len(params) > len(entries) { return 0, .Buffer_Too_Small }
	pos := 0
	for p, i in params {
		name := encode_piece_into(pool, &pos, p.name)
		if name == "" && len(p.name) > 0 { return 0, .Buffer_Too_Small }
		value := encode_piece_into(pool, &pos, p.value)
		if value == "" && len(p.value) > 0 { return 0, .Buffer_Too_Small }
		entries[i] = Query_Entry{name = name, value = value}
	}
	sort_query_entries(entries[:len(params)])
	return len(params), .None
}

write_canonical_query :: proc (w: ^Stack_Writer, entries: []Query_Entry) {
	for entry, i in entries {
		if i > 0 { writer_put_byte(w, '&') }
		writer_put_string(w, entry.name)
		writer_put_byte(w, '=')
		writer_put_string(w, entry.value)
	}
}

append_header_entry :: proc (
	entries: []Query_Entry,
	count: ^int,
	pool: []u8,
	pos: ^int,
	name: string,
	value: string,
) -> Error {
	if count^ >= len(entries) { return .Buffer_Too_Small }
	name_start := pos^
	for i in 0 ..< len(name) {
		b := name[i]
		if b >= 'A' && b <= 'Z' { b += 'a' - 'A' }
		if b <= 32 || b >= 127 || b == ':' { return .Invalid_Argument }
		if len(pool) - pos^ < 1 { return .Buffer_Too_Small }
		pool[pos^] = b
		pos^ += 1
	}
	name_slice := string(pool[name_start:pos^])
	value_start := pos^
	start := 0
	for start < len(value) && (value[start] == ' ' || value[start] == '\t') {
		start += 1
	}
	end := len(value)
	for end > start && (value[end - 1] == ' ' || value[end - 1] == '\t') {
		end -= 1
	}
	prev_space := false
	for i in start ..< end {
		b := value[i]
		if b == ' ' || b == '\t' {
			if prev_space { continue }
			prev_space = true
			if len(pool) - pos^ < 1 { return .Buffer_Too_Small }
			pool[pos^] = ' '
			pos^ += 1
			continue
		}
		if b < 32 || b == 127 { return .Invalid_Argument }
		prev_space = false
		if len(pool) - pos^ < 1 { return .Buffer_Too_Small }
		pool[pos^] = b
		pos^ += 1
	}
	value_slice := string(pool[value_start:pos^])
	entries[count^] = Query_Entry{name = name_slice, value = value_slice}
	count^ += 1
	return .None
}

prepare_headers :: proc (
	host: string,
	headers: []Sign_Header,
	entries: []Query_Entry,
	pool: []u8,
) -> (
	count: int,
	err: Error,
) {
	pos := 0
	count = 0
	if len(host) == 0 { return 0, .Invalid_Argument }
	herr := append_header_entry(entries, &count, pool, &pos, "host", host)
	if herr != .None { return 0, herr }
	for h in headers {
		if len(h.name) == 4 {
			host_name := "host"
			is_host := true
			for i in 0 ..< 4 {
				b := h.name[i]
				if b >= 'A' && b <= 'Z' { b += 'a' - 'A' }
				if b != host_name[i] {
					is_host = false
					break
				}
			}
			if is_host { continue }
		}
		aerr := append_header_entry(entries, &count, pool, &pos, h.name, h.value)
		if aerr != .None { return 0, aerr }
	}
	sort_header_entries(entries[:count])
	return count, .None
}

write_signed_headers :: proc (out: []u8, entries: []Query_Entry) -> (result: string, err: Error) {
	pos := 0
	first := true
	for entry, i in entries {
		if i > 0 && entry.name == entries[i - 1].name { continue }
		if !first {
			if len(out) - pos < 1 { return "", .Buffer_Too_Small }
			out[pos] = ';'
			pos += 1
		}
		first = false
		if len(entry.name) > len(out) - pos { return "", .Buffer_Too_Small }
		copy(out[pos:], entry.name)
		pos += len(entry.name)
	}
	return string(out[:pos]), .None
}

write_canonical_headers :: proc (w: ^Stack_Writer, entries: []Query_Entry) {
	i := 0
	for i < len(entries) {
		name := entries[i].name
		writer_put_string(w, name)
		writer_put_byte(w, ':')
		j := i
		first := true
		for j < len(entries) && entries[j].name == name {
			if !first { writer_put_byte(w, ',') }
			first = false
			writer_put_string(w, entries[j].value)
			j += 1
		}
		writer_put_byte(w, '\n')
		i = j
	}
}

@(require_results)
sha256_hex_into :: proc (dst: []u8, data: []u8) -> (result: string, err: Error) {
	if len(dst) < 64 { return "", .Buffer_Too_Small }
	digest: [32]u8
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	sha2.final(&ctx, digest[:])
	w := Stack_Writer{buf = dst[:64]}
	writer_put_hex(&w, digest[:])
	crypto.zero_explicit(&digest, size_of(digest))
	if w.overflow { return "", .Buffer_Too_Small }
	return string(dst[:64]), .None
}

@(require_results)
sha256_hex_string :: proc (data: string, dst: []u8) -> (result: string, err: Error) {
	return sha256_hex_into(dst, transmute([]u8)data)
}

@(require_results)
derive_signing_key :: proc (secret_key, yyyymmdd, region, service: string) -> [32]u8 {
	k_date: [32]u8
	k_region: [32]u8
	k_service: [32]u8
	k_signing: [32]u8
	key_hash: [32]u8
	concat: [260]u8
	defer crypto.zero_explicit(&k_date, size_of(k_date))
	defer crypto.zero_explicit(&k_region, size_of(k_region))
	defer crypto.zero_explicit(&k_service, size_of(k_service))
	defer crypto.zero_explicit(&key_hash, size_of(key_hash))
	defer crypto.zero_explicit(&concat, size_of(concat))

	key_bytes: []u8
	if len(secret_key) <= len(concat) - 4 {
		copy(concat[:4], "AWS4")
		copy(concat[4:], secret_key)
		key_bytes = concat[:4 + len(secret_key)]
	} else {
		ctx: sha2.Context_256
		sha2.init_256(&ctx)
		sha2.update(&ctx, transmute([]u8)string("AWS4"))
		sha2.update(&ctx, transmute([]u8)secret_key)
		sha2.final(&ctx, key_hash[:])
		key_bytes = key_hash[:]
	}
	hmac.sum(.SHA256, k_date[:], transmute([]u8)yyyymmdd, key_bytes)
	hmac.sum(.SHA256, k_region[:], transmute([]u8)region, k_date[:])
	hmac.sum(.SHA256, k_service[:], transmute([]u8)service, k_region[:])
	request_msg := AWS4_REQUEST
	hmac.sum(.SHA256, k_signing[:], transmute([]u8)request_msg, k_service[:])
	k_signing_copy := k_signing
	crypto.zero_explicit(&k_signing, size_of(k_signing))
	return k_signing_copy
}

write_scope :: proc (w: ^Stack_Writer, date_stamp, region, service: string) {
	writer_put_string(w, date_stamp)
	writer_put_byte(w, '/')
	writer_put_string(w, region)
	writer_put_byte(w, '/')
	writer_put_string(w, service)
	writer_put_byte(w, '/')
	writer_put_string(w, AWS4_REQUEST)
}

compute_signature :: proc (
	canonical_request: []u8,
	amz_date, date_stamp, region, service: string,
	key: ^[32]u8,
	out_buf: []u8,
) -> (signature_hex: string, err: Error) {
	if len(out_buf) < 64 { return "", .Buffer_Too_Small }
	canonical_hash_buf: [64]u8 = ---
	defer crypto.zero_explicit(&canonical_hash_buf, size_of(canonical_hash_buf))
	canonical_hash, herr := sha256_hex_into(canonical_hash_buf[:], canonical_request)
	if herr != .None { return "", herr }
	sts_buf: [MAX_STRING_TO_SIGN]u8 = ---
	defer crypto.zero_explicit(&sts_buf, size_of(sts_buf))
	sw := Stack_Writer{buf = sts_buf[:]}
	writer_put_string(&sw, ALGORITHM)
	writer_put_byte(&sw, '\n')
	writer_put_string(&sw, amz_date)
	writer_put_byte(&sw, '\n')
	write_scope(&sw, date_stamp, region, service)
	writer_put_byte(&sw, '\n')
	writer_put_string(&sw, canonical_hash)
	if sw.overflow { return "", .Buffer_Too_Small }
	sig: [32]u8
	hmac.sum(.SHA256, sig[:], sts_buf[:sw.len], key[:])
	defer crypto.zero_explicit(&sig, size_of(sig))
	hex_w := Stack_Writer{buf = out_buf[:64]}
	writer_put_hex(&hex_w, sig[:])
	if hex_w.overflow { return "", .Buffer_Too_Small }
	return string(out_buf[:64]), .None
}

@(require_results)
sign_request_into :: proc (dst: []u8, req: Sign_Request, signing_key: [32]u8) -> (int, Error) {
	if len(req.method) == 0 || len(req.host) == 0 || len(req.access_key) == 0 ||
		len(req.region) == 0 || len(req.service) == 0 || len(req.amz_date) < 8 ||
		len(req.payload_hash) == 0 {
		return 0, .Invalid_Argument
	}
	key := signing_key
	defer crypto.zero_explicit(&key, size_of(key))

	// Scratch arrays are uninitialized; every byte read is written first.
	query_entries: [MAX_QUERY_PARAMS]Query_Entry = ---
	query_pool: [MAX_CANONICAL_QUERY]u8 = ---
	qcount, qerr := prepare_query(req.query, query_entries[:], query_pool[:])
	if qerr != .None { return 0, qerr }
	header_entries: [MAX_SIGN_HEADERS]Query_Entry = ---
	header_pool: [MAX_CANONICAL_HEADERS]u8 = ---
	if len(req.headers) > MAX_SIGN_HEADERS - 1 { return 0, .Buffer_Too_Small }
	hcount, herr := prepare_headers(req.host, req.headers, header_entries[:], header_pool[:])
	if herr != .None { return 0, herr }
	signed_buf: [MAX_CANONICAL_HEADERS]u8 = ---
	signed_headers, serr := write_signed_headers(signed_buf[:], header_entries[:hcount])
	if serr != .None { return 0, serr }

	canonical_buf: [MAX_CANONICAL_REQUEST]u8 = ---
	cw := Stack_Writer{buf = canonical_buf[:]}
	writer_put_string(&cw, req.method)
	writer_put_byte(&cw, '\n')
	write_canonical_path(&cw, req.path)
	writer_put_byte(&cw, '\n')
	write_canonical_query(&cw, query_entries[:qcount])
	writer_put_byte(&cw, '\n')
	write_canonical_headers(&cw, header_entries[:hcount])
	writer_put_byte(&cw, '\n')
	writer_put_string(&cw, signed_headers)
	writer_put_byte(&cw, '\n')
	writer_put_string(&cw, req.payload_hash)
	if cw.overflow { return 0, .Buffer_Too_Small }

	date_stamp := req.amz_date[:8]
	sig_hex_buf: [64]u8 = ---
	sig_hex, cerr := compute_signature(
		canonical_buf[:cw.len],
		req.amz_date,
		date_stamp,
		req.region,
		req.service,
		&key,
		sig_hex_buf[:],
	)
	if cerr != .None { return 0, cerr }

	aw := Stack_Writer{buf = dst}
	writer_put_string(&aw, ALGORITHM)
	writer_put_string(&aw, " Credential=")
	writer_put_string(&aw, req.access_key)
	writer_put_byte(&aw, '/')
	write_scope(&aw, date_stamp, req.region, req.service)
	writer_put_string(&aw, ", SignedHeaders=")
	writer_put_string(&aw, signed_headers)
	writer_put_string(&aw, ", Signature=")
	writer_put_string(&aw, sig_hex)
	if aw.overflow { return 0, .Buffer_Too_Small }
	return aw.len, .None
}

@(require_results)
presign_url :: proc (
	dst: []u8,
	scheme: string,
	req: Presign_Request,
	signing_key: [32]u8,
) -> (
	int,
	Error,
) {
	if len(scheme) == 0 || len(req.method) == 0 || len(req.host) == 0 ||
		len(req.access_key) == 0 || len(req.region) == 0 || len(req.service) == 0 ||
		len(req.amz_date) < 8 || req.expires_seconds <= 0 || req.expires_seconds > 604800 {
		return 0, .Invalid_Argument
	}
	key := signing_key
	defer crypto.zero_explicit(&key, size_of(key))

	scope_buf: [MAX_SIGNING_SCOPE]u8 = ---
	sw := Stack_Writer{buf = scope_buf[:]}
	write_scope(&sw, req.amz_date[:8], req.region, req.service)
	if sw.overflow { return 0, .Buffer_Too_Small }
	scope := string(scope_buf[:sw.len])

	cred_buf: [MAX_SIGNING_SCOPE + 256]u8 = ---
	cred_w := Stack_Writer{buf = cred_buf[:]}
	writer_put_string(&cred_w, req.access_key)
	writer_put_byte(&cred_w, '/')
	writer_put_string(&cred_w, scope)
	if cred_w.overflow { return 0, .Buffer_Too_Small }
	credential := string(cred_buf[:cred_w.len])

	expires_buf: [24]u8 = ---
	exp_w := Stack_Writer{buf = expires_buf[:]}
	writer_put_u64(&exp_w, u64(req.expires_seconds))
	if exp_w.overflow { return 0, .Buffer_Too_Small }
	expires_text := string(expires_buf[:exp_w.len])

	if len(req.query) > MAX_QUERY_PARAMS - 6 { return 0, .Buffer_Too_Small }
	params: [MAX_QUERY_PARAMS]Query_Param = ---
	pcount := 0
	for q in req.query {
		params[pcount] = q
		pcount += 1
	}
	params[pcount] = Query_Param{name = "X-Amz-Algorithm", value = ALGORITHM}
	pcount += 1
	params[pcount] = Query_Param{name = "X-Amz-Credential", value = credential}
	pcount += 1
	params[pcount] = Query_Param{name = "X-Amz-Date", value = req.amz_date}
	pcount += 1
	params[pcount] = Query_Param{name = "X-Amz-Expires", value = expires_text}
	pcount += 1
	if len(req.session_token) > 0 {
		params[pcount] = Query_Param{name = "X-Amz-Security-Token", value = req.session_token}
		pcount += 1
	}
	params[pcount] = Query_Param{name = "X-Amz-SignedHeaders", value = "host"}
	pcount += 1

	query_entries: [MAX_QUERY_PARAMS]Query_Entry = ---
	query_pool: [MAX_CANONICAL_QUERY]u8 = ---
	qcount, qerr := prepare_query(params[:pcount], query_entries[:], query_pool[:])
	if qerr != .None { return 0, qerr }
	canonical_query_buf: [MAX_CANONICAL_QUERY]u8 = ---
	qw := Stack_Writer{buf = canonical_query_buf[:]}
	write_canonical_query(&qw, query_entries[:qcount])
	if qw.overflow { return 0, .Buffer_Too_Small }
	canonical_query := string(canonical_query_buf[:qw.len])

	canonical_buf: [MAX_CANONICAL_REQUEST]u8 = ---
	cw := Stack_Writer{buf = canonical_buf[:]}
	writer_put_string(&cw, req.method)
	writer_put_byte(&cw, '\n')
	write_canonical_path(&cw, req.path)
	writer_put_byte(&cw, '\n')
	writer_put_string(&cw, canonical_query)
	writer_put_byte(&cw, '\n')
	host_entries: [MAX_SIGN_HEADERS]Query_Entry = ---
	host_pool: [MAX_CANONICAL_HEADERS]u8 = ---
	host_count, host_err := prepare_headers(req.host, nil, host_entries[:], host_pool[:])
	if host_err != .None { return 0, host_err }
	write_canonical_headers(&cw, host_entries[:host_count])
	writer_put_byte(&cw, '\n')
	writer_put_string(&cw, "host")
	writer_put_byte(&cw, '\n')
	writer_put_string(&cw, UNSIGNED_PAYLOAD)
	if cw.overflow { return 0, .Buffer_Too_Small }

	sig_hex_buf: [64]u8 = ---
	sig_hex, sig_err := compute_signature(
		canonical_buf[:cw.len],
		req.amz_date,
		req.amz_date[:8],
		req.region,
		req.service,
		&key,
		sig_hex_buf[:],
	)
	if sig_err != .None { return 0, sig_err }

	uw := Stack_Writer{buf = dst}
	writer_put_string(&uw, scheme)
	writer_put_string(&uw, "://")
	writer_put_string(&uw, req.host)
	write_canonical_path(&uw, req.path)
	writer_put_byte(&uw, '?')
	writer_put_string(&uw, canonical_query)
	writer_put_string(&uw, "&X-Amz-Signature=")
	writer_put_string(&uw, sig_hex)
	if uw.overflow { return 0, .Buffer_Too_Small }
	return uw.len, .None
}
