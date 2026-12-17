// Thin onaz:net/http S3/R2/MinIO/B2/Spaces client over the SigV4 signer.
package s3

import "base:runtime"
import "core:crypto"
import "core:strings"
import "core:time"
import "onaz:net/http"

MAX_WIRE_HEADERS :: 32
MAX_URL_BYTES :: 8192
MAX_PATH_BYTES :: 4096
MAX_HOST_BYTES :: 512
MAX_AUTH_BYTES :: 1024

Target_Kind :: enum u8 {
	Object,
	Bucket,
	Raw,
}

Target :: struct {
	scheme: string,
	host:   string,
	path:   string,
}

append_into_slice :: proc (dst: []u8, pos: ^int, text: string) -> bool {
	if len(text) > len(dst) - pos^ { return false }
	copy(dst[pos^:], text)
	pos^ += len(text)
	return true
}

@(require_results)
build_target :: proc (
	cfg: ^Config,
	kind: Target_Kind,
	name: string,
	host_buf: []u8,
	path_buf: []u8,
) -> (
	target: Target,
	err: Error,
) {
	if cfg == nil || len(cfg.endpoint) == 0 || len(cfg.region) == 0 ||
		len(cfg.credentials.access_key) == 0 || len(cfg.credentials.secret_key) == 0 {
		return {}, .Invalid_Argument
	}
	parsed, perr := http.parse_url(cfg.endpoint)
	if perr != nil || len(parsed.authority) == 0 || len(parsed.userinfo) > 0 { return {}, .Invalid_Argument }
	if len(parsed.path) > 1 { return {}, .Invalid_Argument }
	target.scheme = parsed.scheme
	host_pos := 0
	path_pos := 0
	switch kind {
	case .Raw:
		if !append_into_slice(host_buf, &host_pos, parsed.authority) { return {}, .Buffer_Too_Small }
		if len(name) == 0 {
			if !append_into_slice(path_buf, &path_pos, "/") { return {}, .Buffer_Too_Small }
		} else {
			if name[0] != '/' {
				if !append_into_slice(path_buf, &path_pos, "/") { return {}, .Buffer_Too_Small }
			}
			if !append_into_slice(path_buf, &path_pos, name) { return {}, .Buffer_Too_Small }
		}
	case .Object, .Bucket:
		if len(cfg.bucket) == 0 { return {}, .Invalid_Argument }
		if kind == .Object && len(name) == 0 { return {}, .Invalid_Argument }
		if cfg.force_path_style {
			if !append_into_slice(host_buf, &host_pos, parsed.authority) { return {}, .Buffer_Too_Small }
			if !append_into_slice(path_buf, &path_pos, "/") { return {}, .Buffer_Too_Small }
			if !append_into_slice(path_buf, &path_pos, cfg.bucket) { return {}, .Buffer_Too_Small }
			if kind == .Object {
				if !append_into_slice(path_buf, &path_pos, "/") { return {}, .Buffer_Too_Small }
				if !append_into_slice(path_buf, &path_pos, name) { return {}, .Buffer_Too_Small }
			}
		} else {
			if !append_into_slice(host_buf, &host_pos, cfg.bucket) { return {}, .Buffer_Too_Small }
			if !append_into_slice(host_buf, &host_pos, ".") { return {}, .Buffer_Too_Small }
			if !append_into_slice(host_buf, &host_pos, parsed.authority) { return {}, .Buffer_Too_Small }
			if !append_into_slice(path_buf, &path_pos, "/") { return {}, .Buffer_Too_Small }
			if kind == .Object {
				if !append_into_slice(path_buf, &path_pos, name) { return {}, .Buffer_Too_Small }
			}
		}
	}
	target.host = string(host_buf[:host_pos])
	target.path = string(path_buf[:path_pos])
	return target, .None
}

@(require_results)
format_amz_date :: proc (unix_sec: i64, buf: []u8) -> (string, Error) {
	if len(buf) < 16 { return "", .Buffer_Too_Small }
	dt, ok := time.time_to_datetime(time.unix(unix_sec, 0))
	if !ok { return "", .Invalid_Argument }
	year := int(dt.year)
	month := int(dt.month)
	day := int(dt.day)
	hour := int(dt.hour)
	minute := int(dt.minute)
	second := int(dt.second)
	if year < 0 || year > 9999 { return "", .Invalid_Argument }
	buf[0] = u8('0' + (year / 1000) % 10)
	buf[1] = u8('0' + (year / 100) % 10)
	buf[2] = u8('0' + (year / 10) % 10)
	buf[3] = u8('0' + year % 10)
	buf[4] = u8('0' + (month / 10) % 10)
	buf[5] = u8('0' + month % 10)
	buf[6] = u8('0' + (day / 10) % 10)
	buf[7] = u8('0' + day % 10)
	buf[8] = 'T'
	buf[9] = u8('0' + (hour / 10) % 10)
	buf[10] = u8('0' + hour % 10)
	buf[11] = u8('0' + (minute / 10) % 10)
	buf[12] = u8('0' + minute % 10)
	buf[13] = u8('0' + (second / 10) % 10)
	buf[14] = u8('0' + second % 10)
	buf[15] = 'Z'
	return string(buf[:16]), .None
}

@(require_results)
build_url :: proc (
	dst: []u8,
	scheme: string,
	host: string,
	raw_path: string,
	query: []Query_Param,
) -> (
	string,
	Error,
) {
	w := Stack_Writer{buf = dst}
	writer_put_string(&w, scheme)
	writer_put_string(&w, "://")
	writer_put_string(&w, host)
	write_canonical_path(&w, raw_path)
	if len(query) > MAX_QUERY_PARAMS { return "", .Buffer_Too_Small }
	if len(query) > 0 {
		entries: [MAX_QUERY_PARAMS]Query_Entry
		pool: [MAX_CANONICAL_QUERY]u8
		count, err := prepare_query(query, entries[:], pool[:])
		if err != .None { return "", err }
		writer_put_byte(&w, '?')
		write_canonical_query(&w, entries[:count])
	}
	if w.overflow { return "", .Buffer_Too_Small }
	return string(dst[:w.len]), .None
}

ascii_lower_byte :: #force_inline proc "contextless" (b: u8) -> u8 {
	if b >= 'A' && b <= 'Z' { return b + ('a' - 'A') }
	return b
}

header_name_equals :: proc (a, b: string) -> bool {
	if len(a) != len(b) { return false }
	for i in 0 ..< len(a) {
		if ascii_lower_byte(a[i]) != ascii_lower_byte(b[i]) { return false }
	}
	return true
}

@(require_results)
find_header :: proc (headers: []http.Header, name: string) -> (value: string, ok: bool) {
	for h in headers {
		if header_name_equals(h.name, name) { return h.value, true }
	}
	return "", false
}

@(require_results)
copy_response_headers :: proc (
	headers: []http.Header,
	allocator: runtime.Allocator,
) -> (
	out: []http.Header,
	storage: []u8,
	err: Error,
) {
	if len(headers) == 0 { return nil, nil, .None }
	total := 0
	for h in headers {
		total += len(h.name) + len(h.value)
	}
	arr, aerr := make([]http.Header, len(headers), allocator)
	if aerr != nil { return nil, nil, .Out_Of_Memory }
	if total > 0 {
		buf, serr := make([]u8, total, allocator)
		if serr != nil {
			runtime.delete(arr, allocator)
			return nil, nil, .Out_Of_Memory
		}
		storage = buf
	}
	pos := 0
	for h, i in headers {
		if len(h.name) > 0 {
			copy(storage[pos:], h.name)
			arr[i].name = string(storage[pos:pos + len(h.name)])
			pos += len(h.name)
		}
		if len(h.value) > 0 {
			copy(storage[pos:], h.value)
			arr[i].value = string(storage[pos:pos + len(h.value)])
			pos += len(h.value)
		}
	}
	return arr, storage, .None
}

@(require_results)
map_http_error :: proc (err: http.Error) -> Error {
	if err == nil { return .None }
	#partial switch e in err {
	case runtime.Allocator_Error:
		return .Out_Of_Memory
	case:
		return .Http_Error
	}
}

add_wire_header :: proc (
	wire: []http.Header,
	wire_count: ^int,
	sign_headers: []Sign_Header,
	sign_count: ^int,
	name, value: string,
	skip_existing: bool,
) -> Error {
	if skip_existing {
		for i in 0 ..< wire_count^ {
			if header_name_equals(wire[i].name, name) { return .None }
		}
	}
	if wire_count^ >= len(wire) || sign_count^ >= len(sign_headers) { return .Buffer_Too_Small }
	wire[wire_count^] = http.Header{name = name, value = value}
	wire_count^ += 1
	sign_headers[sign_count^] = Sign_Header{name = name, value = value}
	sign_count^ += 1
	return .None
}

@(require_results)
do_request :: proc (
	cfg: ^Config,
	target: Target,
	method: http.Method,
	query: []Query_Param,
	extra_headers: []http.Header,
	body: []u8,
	accept_all_status: bool,
	error_info: ^S3_Error_Info,
	now_unix: i64,
	allocator: runtime.Allocator,
) -> (
	res: Raw_Response,
	err: Error,
) {
	if cfg == nil || len(cfg.region) == 0 || len(cfg.credentials.access_key) == 0 ||
		len(cfg.credentials.secret_key) == 0 {
		return {}, .Invalid_Argument
	}
	unix_sec := now_unix
	if unix_sec == 0 { unix_sec = time.time_to_unix(time.now()) }
	date_buf: [16]u8
	amz_date, derr := format_amz_date(unix_sec, date_buf[:])
	if derr != .None { return {}, derr }
	payload_hash := EMPTY_SHA256
	hash_buf: [64]u8
	if len(body) > 0 {
		ph, herr := sha256_hex_into(hash_buf[:], body)
		if herr != .None { return {}, herr }
		payload_hash = ph
	}
	key := derive_signing_key(cfg.credentials.secret_key, amz_date[:8], cfg.region, "s3")
	defer crypto.zero_explicit(&key, size_of(key))

	wire: [MAX_WIRE_HEADERS]http.Header
	sign_list: [MAX_WIRE_HEADERS]Sign_Header
	wire_count := 0
	sign_count := 0
	if herr := add_wire_header(wire[:], &wire_count, sign_list[:], &sign_count, "x-amz-content-sha256", payload_hash, false); herr != .None { return {}, herr }
	if herr := add_wire_header(wire[:], &wire_count, sign_list[:], &sign_count, "x-amz-date", amz_date, false); herr != .None { return {}, herr }
	if len(cfg.credentials.session_token) > 0 {
		if herr := add_wire_header(wire[:], &wire_count, sign_list[:], &sign_count, "x-amz-security-token", cfg.credentials.session_token, false); herr != .None {
			return {}, herr
		}
	}
	for h in extra_headers {
		if header_name_equals(h.name, "authorization") { continue }
		if herr := add_wire_header(wire[:], &wire_count, sign_list[:], &sign_count, h.name, h.value, true); herr != .None { return {}, herr }
	}
	for h in cfg.http_options.headers {
		if header_name_equals(h.name, "authorization") { continue }
		if header_name_equals(h.name, "host") || header_name_equals(h.name, "content-length") { return {}, .Invalid_Argument }
		if herr := add_wire_header(wire[:], &wire_count, sign_list[:], &sign_count, h.name, h.value, true); herr != .None { return {}, herr }
	}

	auth_buf: [MAX_AUTH_BYTES]u8
	auth_len, aerr := sign_request_into(
		auth_buf[:],
		Sign_Request{
			method = http.method_string(method),
			host = target.host,
			path = target.path,
			query = query,
			headers = sign_list[:sign_count],
			payload_hash = payload_hash,
			access_key = cfg.credentials.access_key,
			region = cfg.region,
			service = "s3",
			amz_date = amz_date,
		},
		key,
	)
	if aerr != .None { return {}, aerr }
	if wire_count >= len(wire) { return {}, .Buffer_Too_Small }
	wire[wire_count] = http.Header{name = "Authorization", value = string(auth_buf[:auth_len])}
	wire_count += 1

	url_buf: [MAX_URL_BYTES]u8
	url_text, uerr := build_url(url_buf[:], target.scheme, target.host, target.path, query)
	if uerr != .None { return {}, uerr }
	opts := cfg.http_options
	opts.headers = wire[:wire_count]

	http_res: http.Result
	http_err: http.Error
	http_res, http_err = http.request(method, url_text, body, opts, allocator)
	defer http.result_destroy(&http_res)
	if http_err != nil { return {}, map_http_error(http_err) }
	status := http_res.status
	if !accept_all_status && (status < 200 || status > 299) {
		err_body, berr := http.body_read_all(&http_res, allocator)
		if berr != nil { return {}, map_http_error(berr) }
		parsed_info: S3_Error_Info
		parsed := false
		if len(err_body) > 0 {
			info, perr := xml_parse_s3_error(string(err_body), status, allocator)
			if perr == .None {
				if len(info.code) > 0 || len(info.message) > 0 || len(info.request_id) > 0 {
					parsed_info = info
					parsed = true
				} else {
					s3_error_destroy(&info)
				}
			}
		}
		if err_body != nil { runtime.delete(err_body, allocator) }
		if parsed {
			if error_info != nil {
				error_info^ = parsed_info
			} else {
				s3_error_destroy(&parsed_info)
			}
			return {}, .S3_Error
		}
		if error_info != nil { error_info^ = S3_Error_Info{status = status, allocator = allocator} }
		return {}, .Bad_Status
	}
	body_bytes, berr := http.body_read_all(&http_res, allocator)
	if berr != nil { return {}, map_http_error(berr) }
	headers_copy, storage, cerr := copy_response_headers(http_res.headers, allocator)
	if cerr != .None {
		if body_bytes != nil { runtime.delete(body_bytes, allocator) }
		return {}, cerr
	}
	return Raw_Response{
		status = status,
		headers = headers_copy,
		body = body_bytes,
		allocator = allocator,
		header_storage = storage,
	}, .None
}

@(require_results)
get_object :: proc (
	cfg: ^Config,
	key: string,
	error_info: ^S3_Error_Info = nil,
	allocator := context.allocator,
) -> (
	body: []u8,
	err: Error,
) {
	host_buf: [MAX_HOST_BYTES]u8
	path_buf: [MAX_PATH_BYTES]u8
	target, terr := build_target(cfg, .Object, key, host_buf[:], path_buf[:])
	if terr != .None { return nil, terr }
	res, rerr := do_request(cfg, target, .GET, nil, nil, nil, false, error_info, 0, allocator)
	if rerr != .None { return nil, rerr }
	defer raw_response_destroy(&res)
	body = res.body
	res.body = nil
	return body, .None
}

@(require_results)
put_object :: proc (
	cfg: ^Config,
	key: string,
	data: []u8,
	error_info: ^S3_Error_Info = nil,
	allocator := context.allocator,
) -> Error {
	host_buf: [MAX_HOST_BYTES]u8
	path_buf: [MAX_PATH_BYTES]u8
	target, terr := build_target(cfg, .Object, key, host_buf[:], path_buf[:])
	if terr != .None { return terr }
	res, rerr := do_request(cfg, target, .PUT, nil, nil, data, false, error_info, 0, allocator)
	if rerr != .None { return rerr }
	raw_response_destroy(&res)
	return .None
}

@(require_results)
head_object :: proc (
	cfg: ^Config,
	key: string,
	error_info: ^S3_Error_Info = nil,
	allocator := context.allocator,
) -> (
	meta: Object_Meta,
	err: Error,
) {
	host_buf: [MAX_HOST_BYTES]u8
	path_buf: [MAX_PATH_BYTES]u8
	target, terr := build_target(cfg, .Object, key, host_buf[:], path_buf[:])
	if terr != .None { return meta, terr }
	res, rerr := do_request(cfg, target, .HEAD, nil, nil, nil, false, error_info, 0, allocator)
	if rerr != .None { return meta, rerr }
	defer raw_response_destroy(&res)
	meta.allocator = allocator
	if cl, ok := find_header(res.headers, "Content-Length"); ok {
		value, parsed := parse_u64_decimal_text(cl)
		if parsed { meta.content_length = value }
	}
	if value, ok := find_header(res.headers, "ETag"); ok {
		cloned, cerr := clone_owned_string(value, allocator)
		if cerr != .None {
			object_meta_destroy(&meta)
			return meta, cerr
		}
		meta.etag = cloned
	}
	if value, ok := find_header(res.headers, "Content-Type"); ok {
		cloned, cerr := clone_owned_string(value, allocator)
		if cerr != .None {
			object_meta_destroy(&meta)
			return meta, cerr
		}
		meta.content_type = cloned
	}
	if value, ok := find_header(res.headers, "Last-Modified"); ok {
		cloned, cerr := clone_owned_string(value, allocator)
		if cerr != .None {
			object_meta_destroy(&meta)
			return meta, cerr
		}
		meta.last_modified = cloned
	}
	return meta, .None
}

@(require_results)
delete_object :: proc (
	cfg: ^Config,
	key: string,
	error_info: ^S3_Error_Info = nil,
	allocator := context.allocator,
) -> Error {
	host_buf: [MAX_HOST_BYTES]u8
	path_buf: [MAX_PATH_BYTES]u8
	target, terr := build_target(cfg, .Object, key, host_buf[:], path_buf[:])
	if terr != .None { return terr }
	res, rerr := do_request(cfg, target, .DELETE, nil, nil, nil, false, error_info, 0, allocator)
	if rerr != .None { return rerr }
	raw_response_destroy(&res)
	return .None
}

@(require_results)
list_objects_v2 :: proc (
	cfg: ^Config,
	params: List_Params = {},
	error_info: ^S3_Error_Info = nil,
	allocator := context.allocator,
) -> (
	result: List_Result,
	err: Error,
) {
	if params.max_keys < 0 { return result, .Invalid_Argument }
	host_buf: [MAX_HOST_BYTES]u8
	path_buf: [MAX_PATH_BYTES]u8
	target, terr := build_target(cfg, .Bucket, "", host_buf[:], path_buf[:])
	if terr != .None { return result, terr }
	query: [8]Query_Param
	qcount := 0
	query[qcount] = Query_Param{name = "list-type", value = "2"}
	qcount += 1
	if len(params.prefix) > 0 {
		query[qcount] = Query_Param{name = "prefix", value = params.prefix}
		qcount += 1
	}
	if len(params.delimiter) > 0 {
		query[qcount] = Query_Param{name = "delimiter", value = params.delimiter}
		qcount += 1
	}
	if len(params.continuation_token) > 0 {
		query[qcount] = Query_Param{name = "continuation-token", value = params.continuation_token}
		qcount += 1
	}
	if len(params.start_after) > 0 {
		query[qcount] = Query_Param{name = "start-after", value = params.start_after}
		qcount += 1
	}
	max_buf: [24]u8
	if params.max_keys > 0 {
		w := Stack_Writer{buf = max_buf[:]}
		writer_put_u64(&w, u64(params.max_keys))
		if w.overflow { return result, .Buffer_Too_Small }
		query[qcount] = Query_Param{name = "max-keys", value = string(max_buf[:w.len])}
		qcount += 1
	}
	res, rerr := do_request(cfg, target, .GET, query[:qcount], nil, nil, false, error_info, 0, allocator)
	if rerr != .None { return result, rerr }
	defer raw_response_destroy(&res)
	parsed, perr := xml_parse_list_objects_v2(string(res.body), allocator)
	if perr != .None { return result, perr }
	return parsed, .None
}

@(require_results)
create_multipart_upload :: proc (
	cfg: ^Config,
	key: string,
	error_info: ^S3_Error_Info = nil,
	allocator := context.allocator,
) -> (
	upload_id: string,
	err: Error,
) {
	host_buf: [MAX_HOST_BYTES]u8
	path_buf: [MAX_PATH_BYTES]u8
	target, terr := build_target(cfg, .Object, key, host_buf[:], path_buf[:])
	if terr != .None { return "", terr }
	query := []Query_Param{{name = "uploads", value = ""}}
	res, rerr := do_request(cfg, target, .POST, query, nil, nil, false, error_info, 0, allocator)
	if rerr != .None { return "", rerr }
	defer raw_response_destroy(&res)
	value, found, xerr := xml_extract_tag(string(res.body), "UploadId", allocator)
	if xerr != .None { return "", xerr }
	if !found || len(value) == 0 {
		if len(value) > 0 { free_owned_string(value, allocator) }
		return "", .Invalid_Xml
	}
	return value, .None
}

@(require_results)
upload_part :: proc (
	cfg: ^Config,
	key: string,
	upload_id: string,
	part_number: int,
	data: []u8,
	error_info: ^S3_Error_Info = nil,
	allocator := context.allocator,
) -> (
	etag: string,
	err: Error,
) {
	if len(upload_id) == 0 || part_number < 1 || part_number > 10000 { return "", .Invalid_Argument }
	host_buf: [MAX_HOST_BYTES]u8
	path_buf: [MAX_PATH_BYTES]u8
	target, terr := build_target(cfg, .Object, key, host_buf[:], path_buf[:])
	if terr != .None { return "", terr }
	part_buf: [24]u8
	pw := Stack_Writer{buf = part_buf[:]}
	writer_put_u64(&pw, u64(part_number))
	if pw.overflow { return "", .Buffer_Too_Small }
	query: [2]Query_Param
	query[0] = Query_Param{name = "partNumber", value = string(part_buf[:pw.len])}
	query[1] = Query_Param{name = "uploadId", value = upload_id}
	res, rerr := do_request(cfg, target, .PUT, query[:], nil, data, false, error_info, 0, allocator)
	if rerr != .None { return "", rerr }
	defer raw_response_destroy(&res)
	value, found := find_header(res.headers, "ETag")
	if !found { return "", .Bad_Status }
	cloned, cerr := clone_owned_string(value, allocator)
	if cerr != .None { return "", cerr }
	return cloned, .None
}

@(require_results)
complete_multipart_upload :: proc (
	cfg: ^Config,
	key: string,
	upload_id: string,
	parts: []Completed_Part,
	error_info: ^S3_Error_Info = nil,
	allocator := context.allocator,
) -> (
	etag: string,
	err: Error,
) {
	if len(upload_id) == 0 || len(parts) == 0 { return "", .Invalid_Argument }
	for part in parts {
		if part.part_number < 1 || part.part_number > 10000 || len(part.etag) == 0 { return "", .Invalid_Argument }
	}
	host_buf: [MAX_HOST_BYTES]u8
	path_buf: [MAX_PATH_BYTES]u8
	target, terr := build_target(cfg, .Object, key, host_buf[:], path_buf[:])
	if terr != .None { return "", terr }
	body_builder := strings.builder_make(allocator)
	defer strings.builder_destroy(&body_builder)
	strings.write_string(&body_builder, "<CompleteMultipartUpload>")
	for part in parts {
		strings.write_string(&body_builder, "<Part><PartNumber>")
		strings.write_int(&body_builder, part.part_number)
		strings.write_string(&body_builder, "</PartNumber><ETag>")
		write_xml_escaped(&body_builder, part.etag)
		strings.write_string(&body_builder, "</ETag></Part>")
	}
	strings.write_string(&body_builder, "</CompleteMultipartUpload>")
	xml_body := strings.to_string(body_builder)
	body_bytes := transmute([]u8)xml_body
	query := []Query_Param{{name = "uploadId", value = upload_id}}
	extra := []http.Header{{name = "Content-Type", value = "application/xml"}}
	res, rerr := do_request(cfg, target, .POST, query, extra, body_bytes, false, error_info, 0, allocator)
	if rerr != .None { return "", rerr }
	defer raw_response_destroy(&res)
	value, found, xerr := xml_extract_tag(string(res.body), "ETag", allocator)
	if xerr != .None { return "", xerr }
	if !found { return "", .Invalid_Xml }
	return value, .None
}

write_xml_escaped :: proc (b: ^strings.Builder, text: string) {
	for i in 0 ..< len(text) {
		switch text[i] {
		case '&':
			strings.write_string(b, "&amp;")
		case '<':
			strings.write_string(b, "&lt;")
		case '>':
			strings.write_string(b, "&gt;")
		case '"':
			strings.write_string(b, "&quot;")
		case '\'':
			strings.write_string(b, "&apos;")
		case:
			strings.write_byte(b, text[i])
		}
	}
}

@(require_results)
abort_multipart_upload :: proc (
	cfg: ^Config,
	key: string,
	upload_id: string,
	error_info: ^S3_Error_Info = nil,
	allocator := context.allocator,
) -> Error {
	if len(upload_id) == 0 { return .Invalid_Argument }
	host_buf: [MAX_HOST_BYTES]u8
	path_buf: [MAX_PATH_BYTES]u8
	target, terr := build_target(cfg, .Object, key, host_buf[:], path_buf[:])
	if terr != .None { return terr }
	query := []Query_Param{{name = "uploadId", value = upload_id}}
	res, rerr := do_request(cfg, target, .DELETE, query, nil, nil, false, error_info, 0, allocator)
	if rerr != .None { return rerr }
	raw_response_destroy(&res)
	return .None
}

@(require_results)
presign_object :: proc (
	cfg: ^Config,
	method: string,
	key: string,
	expires_seconds: int,
	now_unix: i64,
	allocator: runtime.Allocator,
) -> (
	url: string,
	err: Error,
) {
	host_buf: [MAX_HOST_BYTES]u8
	path_buf: [MAX_PATH_BYTES]u8
	target, terr := build_target(cfg, .Object, key, host_buf[:], path_buf[:])
	if terr != .None { return "", terr }
	unix_sec := now_unix
	if unix_sec == 0 { unix_sec = time.time_to_unix(time.now()) }
	date_buf: [16]u8
	amz_date, derr := format_amz_date(unix_sec, date_buf[:])
	if derr != .None { return "", derr }
	key_bytes := derive_signing_key(
		cfg.credentials.secret_key,
		amz_date[:8],
		cfg.region,
		"s3",
	)
	defer crypto.zero_explicit(&key_bytes, size_of(key_bytes))
	url_buf: [MAX_URL_BYTES]u8
	n, perr := presign_url(
		url_buf[:],
		target.scheme,
		Presign_Request{
			method = method,
			host = target.host,
			path = target.path,
			access_key = cfg.credentials.access_key,
			region = cfg.region,
			service = "s3",
			amz_date = amz_date,
			session_token = cfg.credentials.session_token,
			expires_seconds = expires_seconds,
		},
		key_bytes,
	)
	if perr != .None { return "", perr }
	return clone_owned_string(string(url_buf[:n]), allocator)
}

@(require_results)
presign_get :: proc (
	cfg: ^Config,
	key: string,
	expires_seconds := 3600,
	now_unix: i64 = 0,
	allocator := context.allocator,
) -> (
	string,
	Error,
) {
	return presign_object(cfg, "GET", key, expires_seconds, now_unix, allocator)
}

@(require_results)
presign_put :: proc (
	cfg: ^Config,
	key: string,
	expires_seconds := 3600,
	now_unix: i64 = 0,
	allocator := context.allocator,
) -> (
	string,
	Error,
) {
	return presign_object(cfg, "PUT", key, expires_seconds, now_unix, allocator)
}

@(require_results)
request_raw :: proc (
	cfg: ^Config,
	method: http.Method,
	path: string,
	query: []Query_Param = nil,
	headers: []http.Header = nil,
	body: []u8 = nil,
	allocator := context.allocator,
) -> (
	Raw_Response,
	Error,
) {
	host_buf: [MAX_HOST_BYTES]u8
	path_buf: [MAX_PATH_BYTES]u8
	target, terr := build_target(cfg, .Raw, path, host_buf[:], path_buf[:])
	if terr != .None { return {}, terr }
	return do_request(cfg, target, method, query, headers, body, true, nil, 0, allocator)
}
