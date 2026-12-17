// SigV4 vectors, zero-allocation proof, XML parsing and loopback client tests.
package s3
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
S3_TEST_BUCKET :: "test-bucket"
S3_TEST_MAX_REQUESTS :: 48
S3_TEST_MAX_OBJECTS :: 8
S3_TEST_ERROR_XML :: `<?xml version="1.0" encoding="UTF-8"?><Error><Code>NoSuchKey</Code><Message>The specified key does not exist.</Message><RequestId>REQ-TEST-123</RequestId></Error>`
Stored_Object :: struct {
	used:               bool,
	key_buf:            [128]u8,
	key_len:            int,
	data:               [1024]u8,
	data_len:           int,
	content_type_buf:   [64]u8,
	content_type_len:   int,
	etag_buf:           [64]u8,
	etag_len:           int,
	last_modified_buf:  [40]u8,
	last_modified_len:  int,
}
Captured_Request :: struct {
	method_buf:         [16]u8,
	method_len:         int,
	path_buf:           [256]u8,
	path_len:           int,
	query_buf:          [512]u8,
	query_len:          int,
	host_buf:           [128]u8,
	host_len:           int,
	auth_buf:           [512]u8,
	auth_len:           int,
	sha_buf:            [80]u8,
	sha_len:            int,
	date_buf:           [40]u8,
	date_len:           int,
	content_type_buf:   [80]u8,
	content_type_len:   int,
	body_buf:           [1024]u8,
	body_len:           int,
}
S3_Test_Server :: struct {
	listen:          net.TCP_Socket,
	bound:           net.Endpoint,
	path_style:      bool,
	allocator:       runtime.Allocator,
	mu:              sync.Mutex,
	stop:            bool,
	failed:          bool,
	requests:        [S3_TEST_MAX_REQUESTS]Captured_Request,
	request_count:   int,
	objects:         [S3_TEST_MAX_OBJECTS]Stored_Object,
	object_count:    int,
	part_buf:        [1024]u8,
	part_len:        int,
	part_count:      int,
}
Test_Response :: struct {
	status:          int,
	reason:          string,
	headers:         string,
	body:            []u8,
	declared_length: int,
}
copy_field :: proc (dst: []u8, dst_len: ^int, src: string) {
	n := min(len(src), len(dst))
	copy(dst[:n], src)
	dst_len^ = n
}
field_text :: proc (buf: []u8, length: int) -> string {
	return string(buf[:length])
}
ascii_lower_test :: #force_inline proc "contextless" (b: u8) -> u8 {
	if b >= 'A' && b <= 'Z' { return b + ('a' - 'A') }
	return b
}
test_eq_ci :: proc (a, b: string) -> bool {
	if len(a) != len(b) { return false }
	for i in 0 ..< len(a) {
		if ascii_lower_test(a[i]) != ascii_lower_test(b[i]) { return false }
	}
	return true
}
test_header_value :: proc (head: string, name: string) -> (value: string, ok: bool) {
	start := 0
	for start < len(head) {
		line_end := len(head)
		rel := strings.index(head[start:], "\r\n")
		if rel >= 0 { line_end = start + rel }
		line := head[start:line_end]
		if colon := strings.index_byte(line, ':'); colon > 0 {
			if test_eq_ci(strings.trim_space(line[:colon]), name) { return strings.trim_space(line[colon + 1:]), true }
		}
		if line_end == len(head) { break }
		start = line_end + 2
	}
	return "", false
}
test_request_content_length :: proc (head: string) -> int {
	value, ok := test_header_value(head, "Content-Length")
	if !ok { return 0 }
	total := 0
	for i in 0 ..< len(value) {
		b := value[i]
		if b < '0' || b > '9' { return 0 }
		total = total * 10 + int(b - '0')
		if total > 65536 { return 0 }
	}
	return total
}
test_percent_decode :: proc (dst: []u8, src: string) -> (string, bool) {
	pos := 0
	for i := 0; i < len(src); {
		if pos >= len(dst) { return "", false }
		if src[i] == '%' {
			if i + 2 >= len(src) { return "", false }
			hi := src[i + 1]
			lo := src[i + 2]
			nibble := proc (b: u8) -> (u8, bool) {
				switch {
				case b >= '0' && b <= '9':
					return b - '0', true
				case b >= 'a' && b <= 'f':
					return b - 'a' + 10, true
				case b >= 'A' && b <= 'F':
					return b - 'A' + 10, true
				}
				return 0, false
			}
			hv, hok := nibble(hi)
			lv, lok := nibble(lo)
			if !hok || !lok { return "", false }
			dst[pos] = hv * 16 + lv
			pos += 1
			i += 3
		} else {
			dst[pos] = src[i]
			pos += 1
			i += 1
		}
	}
	return string(dst[:pos]), true
}
test_send_all :: proc (sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 { return false }
		sent += n
	}
	return true
}
test_send_response :: proc (sock: net.TCP_Socket, resp: Test_Response) {
	head_buf: [1024]u8
	w := Stack_Writer{buf = head_buf[:]}
	writer_put_string(&w, "HTTP/1.1 ")
	writer_put_u64(&w, u64(resp.status))
	writer_put_byte(&w, ' ')
	writer_put_string(&w, resp.reason)
	writer_put_string(&w, "\r\nContent-Length: ")
	length := resp.declared_length
	if length < 0 { length = len(resp.body) }
	writer_put_u64(&w, u64(length))
	writer_put_string(&w, "\r\nConnection: close\r\n")
	writer_put_string(&w, resp.headers)
	writer_put_string(&w, "\r\n")
	if w.overflow { return }
	if !test_send_all(sock, head_buf[:w.len]) { return }
	if len(resp.body) > 0 { _ = test_send_all(sock, resp.body) }
}
test_header_line :: proc (w: ^Stack_Writer, name, value: string) {
	writer_put_string(w, name)
	writer_put_string(w, ": ")
	writer_put_string(w, value)
	writer_put_string(w, "\r\n")
}
test_find_object :: proc (server: ^S3_Test_Server, key: string) -> ^Stored_Object {
	for i in 0 ..< server.object_count {
		obj := &server.objects[i]
		if !obj.used { continue }
		if field_text(obj.key_buf[:], obj.key_len) == key { return obj }
	}
	return nil
}
test_etag_for_len :: proc (buf: []u8, length: int) -> string {
	w := Stack_Writer{buf = buf}
	writer_put_string(&w, "\"etag-")
	writer_put_u64(&w, u64(length))
	writer_put_byte(&w, '"')
	return string(buf[:w.len])
}
test_store_object :: proc (server: ^S3_Test_Server, key: string, data: []u8, content_type: string) -> ^Stored_Object {
	obj := test_find_object(server, key)
	if obj == nil {
		if server.object_count >= S3_TEST_MAX_OBJECTS { return nil }
		obj = &server.objects[server.object_count]
		server.object_count += 1
	}
	obj^ = Stored_Object{used = true}
	copy_field(obj.key_buf[:], &obj.key_len, key)
	n := min(len(data), len(obj.data))
	copy(obj.data[:n], data[:n])
	obj.data_len = n
	ct := content_type
	if len(ct) == 0 { ct = "application/octet-stream" }
	copy_field(obj.content_type_buf[:], &obj.content_type_len, ct)
	etag := test_etag_for_len(obj.etag_buf[:], n)
	obj.etag_len = len(etag)
	copy_field(obj.last_modified_buf[:], &obj.last_modified_len, "Wed, 01 Jan 2026 00:00:00 GMT")
	return obj
}
test_delete_object :: proc (server: ^S3_Test_Server, key: string) {
	obj := test_find_object(server, key)
	if obj != nil { obj.used = false }
}
test_write_xml_escaped :: proc (w: ^Stack_Writer, s: string) {
	for i in 0 ..< len(s) {
		switch s[i] {
		case '&':
			writer_put_string(w, "&amp;")
		case '<':
			writer_put_string(w, "&lt;")
		case '>':
			writer_put_string(w, "&gt;")
		case '"':
			writer_put_string(w, "&quot;")
		case '\'':
			writer_put_string(w, "&apos;")
		case:
			writer_put_byte(w, s[i])
		}
	}
}
test_object_headers :: proc (w: ^Stack_Writer, obj: ^Stored_Object) {
	test_header_line(w, "ETag", field_text(obj.etag_buf[:], obj.etag_len))
	test_header_line(w, "Content-Type", field_text(obj.content_type_buf[:], obj.content_type_len))
	test_header_line(w, "Last-Modified", field_text(obj.last_modified_buf[:], obj.last_modified_len))
}
test_list_xml :: proc ( server: ^S3_Test_Server, query: string, body_buf: []u8) -> []u8 {
	prefix := ""
	_ = query
	w := Stack_Writer{buf = body_buf}
	writer_put_string(&w, "<ListBucketResult><Name>")
	writer_put_string(&w, S3_TEST_BUCKET)
	writer_put_string(&w, "</Name><IsTruncated>false</IsTruncated>")
	for i in 0 ..< server.object_count {
		obj := &server.objects[i]
		if !obj.used { continue }
		key := field_text(obj.key_buf[:], obj.key_len)
		if len(prefix) > 0 && !strings.has_prefix(key, prefix) { continue }
		writer_put_string(&w, "<Contents><Key>")
		test_write_xml_escaped(&w, key)
		writer_put_string(&w, "</Key><LastModified>")
		writer_put_string(&w, field_text(obj.last_modified_buf[:], obj.last_modified_len))
		writer_put_string(&w, "</LastModified><ETag>")
		writer_put_string(&w, field_text(obj.etag_buf[:], obj.etag_len))
		writer_put_string(&w, "</ETag><Size>")
		writer_put_u64(&w, u64(obj.data_len))
		writer_put_string(&w, "</Size></Contents>")
	}
	writer_put_string(&w, "</ListBucketResult>")
	return body_buf[:w.len]
}
test_extract_key :: proc (server: ^S3_Test_Server, path: string) -> string {
	if server.path_style {
		prefix := "/" + S3_TEST_BUCKET
		if path == prefix { return "" }
		if len(path) > len(prefix) && strings.has_prefix(path, prefix) && path[len(prefix)] == '/' { return path[len(prefix) + 1:] }
		return ""
	}
	if len(path) > 0 && path[0] == '/' { return path[1:] }
	return ""
}
test_dispatch_locked :: proc ( server: ^S3_Test_Server, method, decoded_path, query, content_type: string, body: []u8, body_buf: []u8,
	header_buf: []u8,
) -> Test_Response {
	key := test_extract_key(server, decoded_path)
	body_w := Stack_Writer{buf = body_buf}
	header_w := Stack_Writer{buf = header_buf}
	resp := Test_Response{status = 200, reason = "OK", declared_length = -1}
	switch {
	case method == "POST" && strings.contains(query, "uploads"):
		writer_put_string(&body_w, "<InitiateMultipartUploadResult><Bucket>")
		writer_put_string(&body_w, S3_TEST_BUCKET)
		writer_put_string(&body_w, "</Bucket><Key>")
		test_write_xml_escaped(&body_w, key)
		writer_put_string(&body_w, "</Key><UploadId>upload-1</UploadId></InitiateMultipartUploadResult>")
		test_header_line(&header_w, "Content-Type", "application/xml")
		resp.body = body_buf[:body_w.len]
	case method == "POST" && strings.contains(query, "uploadId="):
		writer_put_string(&body_w, "<CompleteMultipartUploadResult><Bucket>")
		writer_put_string(&body_w, S3_TEST_BUCKET)
		writer_put_string(&body_w, "</Bucket><Key>")
		test_write_xml_escaped(&body_w, key)
		writer_put_string(&body_w, "</Key><ETag>\"mp-etag\"</ETag></CompleteMultipartUploadResult>")
		test_header_line(&header_w, "Content-Type", "application/xml")
		resp.body = body_buf[:body_w.len]
	case method == "PUT" && strings.contains(query, "partNumber="):
		n := min(len(body), len(server.part_buf))
		copy(server.part_buf[:n], body[:n])
		server.part_len = n
		server.part_count += 1
		test_header_line(&header_w, "ETag", "\"part-etag\"")
		resp.body = body_buf[:0]
	case method == "PUT":
		obj := test_store_object(server, key, body, content_type)
		if obj == nil {
			resp.status = 500
			resp.reason = "Internal Server Error"
			resp.body = body_buf[:0]
		} else {
			test_header_line(&header_w, "ETag", field_text(obj.etag_buf[:], obj.etag_len))
			resp.body = body_buf[:0]
		}
	case method == "DELETE" && strings.contains(query, "uploadId="):
		resp.status = 204
		resp.reason = "No Content"
		resp.body = body_buf[:0]
	case method == "DELETE":
		test_delete_object(server, key)
		resp.status = 204
		resp.reason = "No Content"
		resp.body = body_buf[:0]
	case method == "HEAD":
		obj := test_find_object(server, key)
		if obj == nil {
			resp.status = 404
			resp.reason = "Not Found"
			resp.body = body_buf[:0]
			resp.declared_length = 0
		} else {
			test_object_headers(&header_w, obj)
			resp.body = body_buf[:0]
			resp.declared_length = obj.data_len
		}
	case method == "GET" && strings.contains(query, "list-type=2"):
		resp.body = test_list_xml(server, query, body_buf)
		test_header_line(&header_w, "Content-Type", "application/xml")
	case method == "GET":
		obj := test_find_object(server, key)
		if obj == nil {
			resp.status = 404
			resp.reason = "Not Found"
			test_header_line(&header_w, "Content-Type", "application/xml")
			copy(body_buf, S3_TEST_ERROR_XML)
			resp.body = body_buf[:len(S3_TEST_ERROR_XML)]
		} else {
			test_object_headers(&header_w, obj)
			copy(body_buf, obj.data[:obj.data_len])
			resp.body = body_buf[:obj.data_len]
		}
	case:
		resp.status = 400
		resp.reason = "Bad Request"
		resp.body = body_buf[:0]
	}
	if header_w.overflow || body_w.overflow {
		resp.status = 500
		resp.reason = "Internal Server Error"
		resp.body = body_buf[:0]
	}
	resp.headers = string(header_buf[:header_w.len])
	return resp
}
test_capture_request :: proc ( server: ^S3_Test_Server, method, decoded_path, query, host, auth, sha, date, content_type: string,
	body: []u8,
) {
	if server.request_count >= S3_TEST_MAX_REQUESTS { return }
	slot := &server.requests[server.request_count]
	server.request_count += 1
	slot^ = Captured_Request{}
	copy_field(slot.method_buf[:], &slot.method_len, method)
	copy_field(slot.path_buf[:], &slot.path_len, decoded_path)
	copy_field(slot.query_buf[:], &slot.query_len, query)
	copy_field(slot.host_buf[:], &slot.host_len, host)
	copy_field(slot.auth_buf[:], &slot.auth_len, auth)
	copy_field(slot.sha_buf[:], &slot.sha_len, sha)
	copy_field(slot.date_buf[:], &slot.date_len, date)
	copy_field(slot.content_type_buf[:], &slot.content_type_len, content_type)
	n := min(len(body), len(slot.body_buf))
	copy(slot.body_buf[:n], body[:n])
	slot.body_len = n
}
test_serve_client :: proc (server: ^S3_Test_Server, client: net.TCP_Socket) {
	defer net.close(client)
	buf: [8192]u8
	have := 0
	head_end := -1
	body_len := 0
	for {
		if have >= len(buf) { return }
		n, rerr := net.recv_tcp(client, buf[have:])
		if rerr != nil || n <= 0 { return }
		have += n
		if head_end < 0 {
			if idx := strings.index(string(buf[:have]), "\r\n\r\n"); idx >= 0 {
				head_end = idx
				body_len = test_request_content_length(string(buf[:head_end]))
			}
		}
		if head_end >= 0 && have >= head_end + 4 + body_len { break }
	}
	head := string(buf[:head_end])
	line_end := strings.index(head, "\r\n")
	if line_end < 0 { return }
	request_line := head[:line_end]
	space1 := strings.index_byte(request_line, ' ')
	if space1 < 0 { return }
	method := request_line[:space1]
	rest := request_line[space1 + 1:]
	space2 := strings.index_byte(rest, ' ')
	if space2 < 0 { return }
	target := rest[:space2]
	path_raw := target
	query := ""
	if qmark := strings.index_byte(target, '?'); qmark >= 0 {
		path_raw = target[:qmark]
		query = target[qmark + 1:]
	}
	decoded_buf: [512]u8
	decoded_path, dok := test_percent_decode(decoded_buf[:], path_raw)
	if !dok { return }
	host, _ := test_header_value(head, "Host")
	auth, _ := test_header_value(head, "Authorization")
	sha, _ := test_header_value(head, "X-Amz-Content-Sha256")
	date, _ := test_header_value(head, "X-Amz-Date")
	content_type, _ := test_header_value(head, "Content-Type")
	body := buf[head_end + 4:head_end + 4 + body_len]
	body_buf: [4096]u8
	header_buf: [512]u8
	sync.mutex_lock(&server.mu)
	test_capture_request(server, method, decoded_path, query, host, auth, sha, date, content_type, body)
	resp := test_dispatch_locked(server, method, decoded_path, query, content_type, body, body_buf[:], header_buf[:])
	sync.mutex_unlock(&server.mu)
	test_send_response(client, resp)
}
test_server_thread :: proc (data: rawptr) {
	server := cast(^S3_Test_Server)data
	for {
		client, _, aerr := net.accept_tcp(server.listen)
		if aerr != nil {
			sync.mutex_lock(&server.mu)
			server.failed = true
			sync.mutex_unlock(&server.mu)
			return
		}
		sync.mutex_lock(&server.mu)
		stopped := server.stop
		sync.mutex_unlock(&server.mu)
		if stopped {
			net.close(client)
			return
		}
		test_serve_client(server, client)
	}
}
start_test_server :: proc ( t: ^testing.T, path_style: bool, ipv6: bool, allocator: runtime.Allocator) -> ( server: ^S3_Test_Server,
	port: int,
	th: ^thread.Thread,
	ok: bool,
) {
	server = new(S3_Test_Server, allocator)
	server.allocator = allocator
	server.path_style = path_style
	ep: net.Endpoint
	if ipv6 {
		ep = net.Endpoint{address = net.IP6_Loopback, port = 0}
	} else {
		ep = net.Endpoint{address = net.IP4_Loopback, port = 0}
	}
	listen, lerr := net.listen_tcp(ep)
	if !testing.expect(t, lerr == nil, "s3 test listen failed") {
		free(server, allocator)
		return
	}
	server.listen = listen
	bound, berr := net.bound_endpoint(listen)
	if !testing.expect(t, berr == nil, "s3 test bound_endpoint failed") {
		net.close(listen)
		free(server, allocator)
		return
	}
	server.bound = bound
	th = thread.create_and_start_with_data(cast(rawptr)server, test_server_thread)
	if !testing.expect(t, th != nil, "s3 test server thread failed") {
		net.close(listen)
		free(server, allocator)
		return
	}
	return server, int(bound.port), th, true
}
stop_test_server :: proc (t: ^testing.T, server: ^S3_Test_Server, th: ^thread.Thread) {
	sync.mutex_lock(&server.mu)
	server.stop = true
	sync.mutex_unlock(&server.mu)
	dummy, derr := net.dial_tcp(server.bound)
	if derr == nil { net.close(dummy) }
	thread.join(th)
	thread.destroy(th)
	net.close(server.listen)
	testing.expect(t, !server.failed, "s3 test server failed")
	free(server, server.allocator)
}

@(test)
test_sigv4_official_vectors :: proc (t: ^testing.T) {
	// AWS S3 GET /test.txt header-signing example.
	s3_key := derive_signing_key( "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", "20130524", "us-east-1", "s3")
	headers := []Sign_Header{
		{name = "Range", value = "bytes=0-9"},
		{name = "x-amz-content-sha256", value = EMPTY_SHA256},
		{name = "x-amz-date", value = "20130524T000000Z"},
	}
	auth_buf: [512]u8
	n, err := sign_request_into(auth_buf[:], Sign_Request{ method = "GET", host = "examplebucket.s3.amazonaws.com", path = "/test.txt",
		headers = headers,
		payload_hash = EMPTY_SHA256,
		access_key = "AKIAIOSFODNN7EXAMPLE",
		region = "us-east-1",
		service = "s3",
		amz_date = "20130524T000000Z",
	}, s3_key)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(auth_buf[:n]), "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
	// AWS presigned URL example.
	url_buf: [1024]u8
	pn, perr := presign_url(url_buf[:], "https", Presign_Request{ method = "GET", host = "examplebucket.s3.amazonaws.com", path = "/test.txt",
		access_key = "AKIAIOSFODNN7EXAMPLE",
		region = "us-east-1",
		service = "s3",
		amz_date = "20130524T000000Z",
		expires_seconds = 86400,
	}, s3_key)
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, string(url_buf[:pn]), "https://examplebucket.s3.amazonaws.com/test.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request&X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400&X-Amz-SignedHeaders=host&X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404")
	// Official general SigV4 test-suite vectors.
	suite_key := derive_signing_key( "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "20150830", "us-east-1", "service")
	suite_headers := []Sign_Header{{name = "X-Amz-Date", value = "20150830T123600Z"}}
	suite_base := Sign_Request{
		host = "example.amazonaws.com",
		path = "/",
		headers = suite_headers,
		payload_hash = EMPTY_SHA256,
		access_key = "AKIDEXAMPLE",
		region = "us-east-1",
		service = "service",
		amz_date = "20150830T123600Z",
	}
	get_req := suite_base
	get_req.method = "GET"
	gn, gerr := sign_request_into(auth_buf[:], get_req, suite_key)
	testing.expect_value(t, gerr, Error.None)
	testing.expect_value(t, string(auth_buf[:gn]), "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31")
	post_req := suite_base
	post_req.method = "POST"
	pn2, perr2 := sign_request_into(auth_buf[:], post_req, suite_key)
	testing.expect_value(t, perr2, Error.None)
	testing.expect_value(t, string(auth_buf[:pn2]), "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=5da7c1a2acd57cee7505fc6676e4e544621c30862966e37dddb68e92efbe5d6b")
	query_req := suite_base
	query_req.method = "GET"
	query_req.query = []Query_Param{
		{name = "Param2", value = "value2"},
		{name = "Param1", value = "value1"},
	}
	qn, qerr := sign_request_into(auth_buf[:], query_req, suite_key)
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, string(auth_buf[:qn]), "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=b97d918cfa904a5beff61c982a1b6f458b799221646efd99d3219ec94cdf2500")
	// URI path encoding and query encoding stay strict.
	path_w := Stack_Writer{buf = url_buf[:]}
	write_canonical_path(&path_w, "/test$file.text/a b")
	testing.expect_value(t, string(url_buf[:path_w.len]), "/test%24file.text/a%20b")
}

@(test)
test_sigv4_zero_allocation :: proc (t: ^testing.T) {
	key := derive_signing_key( "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", "20130524", "us-east-1", "s3")
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old_allocator := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	defer context.allocator = old_allocator
	headers := []Sign_Header{
		{name = "Range", value = "bytes=0-9"},
		{name = "x-amz-content-sha256", value = EMPTY_SHA256},
		{name = "x-amz-date", value = "20130524T000000Z"},
	}
	req := Sign_Request{
		method = "GET",
		host = "examplebucket.s3.amazonaws.com",
		path = "/test.txt",
		query = []Query_Param{{name = "a", value = "b c"}},
		headers = headers,
		payload_hash = EMPTY_SHA256,
		access_key = "AKIAIOSFODNN7EXAMPLE",
		region = "us-east-1",
		service = "s3",
		amz_date = "20130524T000000Z",
	}
	buf: [512]u8
	for _ in 0 ..< 1000 {
		n, err := sign_request_into(buf[:], req, key)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, n > 0)
	}
	url_buf: [1024]u8
	for _ in 0 ..< 1000 {
		n, err := presign_url(url_buf[:], "https", Presign_Request{ method = "GET", host = "examplebucket.s3.amazonaws.com", path = "/test.txt",
			access_key = "AKIAIOSFODNN7EXAMPLE",
			region = "us-east-1",
			service = "s3",
			amz_date = "20130524T000000Z",
			expires_seconds = 86400,
		}, key)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, n > 0)
	}
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.total_memory_allocated, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

@(test)
test_xml_parser :: proc (t: ^testing.T) {
	allocator := context.allocator
	body := `<ListBucketResult><IsTruncated>true</IsTruncated><NextContinuationToken>tok&amp;1</NextContinuationToken><Contents><Key>dir/a&amp;b.txt</Key><LastModified>2026-01-01T00:00:00.000Z</LastModified><ETag>&quot;etag-1&quot;</ETag><Size>42</Size></Contents><CommonPrefixes><Prefix>dir/</Prefix></CommonPrefixes></ListBucketResult>`
	result, err := xml_parse_list_objects_v2(body, allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, result.is_truncated)
	testing.expect_value(t, result.next_continuation_token, "tok&1")
	testing.expect_value(t, len(result.objects), 1)
	if len(result.objects) == 1 {
		testing.expect_value(t, result.objects[0].key, "dir/a&b.txt")
		testing.expect_value(t, result.objects[0].etag, "\"etag-1\"")
		testing.expect_value(t, result.objects[0].last_modified, "2026-01-01T00:00:00.000Z")
		testing.expect_value(t, result.objects[0].size, u64(42))
	}
	testing.expect_value(t, len(result.common_prefixes), 1)
	if len(result.common_prefixes) == 1 { testing.expect_value(t, result.common_prefixes[0], "dir/") }
	list_result_destroy(&result)
	info, ierr := xml_parse_s3_error(S3_TEST_ERROR_XML, 404, allocator)
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, info.code, "NoSuchKey")
	testing.expect_value(t, info.message, "The specified key does not exist.")
	testing.expect_value(t, info.request_id, "REQ-TEST-123")
	testing.expect_value(t, info.status, u16(404))
	s3_error_destroy(&info)
	bad, berr := xml_parse_list_objects_v2("<ListBucketResult><Contents>", allocator)
	testing.expect_value(t, berr, Error.Invalid_Xml)
	list_result_destroy(&bad)
	bad_err, bad_lerr := xml_parse_s3_error("<Error><Code>x</Error>", 500, allocator)
	testing.expect_value(t, bad_lerr, Error.Invalid_Xml)
	s3_error_destroy(&bad_err)
}

@(test)
test_path_style_crud_and_errors :: proc (t: ^testing.T) {
	allocator := context.allocator
	server, port, th, ok := start_test_server(t, true, false, allocator)
	if !ok { return }
	defer stop_test_server(t, server, th)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://127.0.0.1:%d", port)
	cfg := Config{
		endpoint = endpoint,
		region = "us-east-1",
		bucket = S3_TEST_BUCKET,
		credentials = Credentials{access_key = "AKIAIOSFODNN7EXAMPLE", secret_key = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"},
		force_path_style = true,
	}
	payload := transmute([]u8)string("hello s3")
	testing.expect_value(t, put_object(&cfg, "hello.txt", payload), Error.None)
	testing.expect_value(t, server.request_count, 1)
	req0 := &server.requests[0]
	testing.expect_value(t, field_text(req0.method_buf[:], req0.method_len), "PUT")
	testing.expect_value(t, field_text(req0.path_buf[:], req0.path_len), "/test-bucket/hello.txt")
	testing.expect_value(t, field_text(req0.sha_buf[:], req0.sha_len), "f2ff189a4ef686231302becc266e6c8d5eee814b868d11631f7660073fc9b613")
	testing.expect_value(t, len(field_text(req0.date_buf[:], req0.date_len)), 16)
	testing.expect(t, strings.has_prefix(field_text(req0.auth_buf[:], req0.auth_len), "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/"))
	meta, herr := head_object(&cfg, "hello.txt")
	testing.expect_value(t, herr, Error.None)
	testing.expect_value(t, meta.content_length, u64(8))
	testing.expect_value(t, meta.etag, "\"etag-8\"")
	testing.expect_value(t, meta.content_type, "application/octet-stream")
	testing.expect_value(t, meta.last_modified, "Wed, 01 Jan 2026 00:00:00 GMT")
	object_meta_destroy(&meta)
	got, gerr := get_object(&cfg, "hello.txt")
	testing.expect_value(t, gerr, Error.None)
	testing.expect_value(t, string(got), "hello s3")
	runtime.delete(got, allocator)
	list, lerr := list_objects_v2(&cfg, List_Params{prefix = "hello", max_keys = 10})
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, len(list.objects), 1)
	if len(list.objects) == 1 {
		testing.expect_value(t, list.objects[0].key, "hello.txt")
		testing.expect_value(t, list.objects[0].size, u64(8))
		testing.expect_value(t, list.objects[0].etag, "\"etag-8\"")
	}
	testing.expect(t, !list.is_truncated)
	list_result_destroy(&list)
	testing.expect_value(t, delete_object(&cfg, "hello.txt"), Error.None)
	info: S3_Error_Info
	missing, merr := get_object(&cfg, "missing.txt", &info)
	testing.expect_value(t, merr, Error.S3_Error)
	testing.expect(t, missing == nil)
	testing.expect_value(t, info.code, "NoSuchKey")
	testing.expect_value(t, info.message, "The specified key does not exist.")
	testing.expect_value(t, info.request_id, "REQ-TEST-123")
	testing.expect_value(t, info.status, u16(404))
	s3_error_destroy(&info)
	raw, rerr := request_raw(&cfg, .GET, "/test-bucket/not-there")
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, raw.status, u16(404))
	raw_response_destroy(&raw)
	presigned, perr := presign_get(&cfg, "hello.txt", 60, 1700000000)
	testing.expect_value(t, perr, Error.None)
	testing.expect(t, strings.has_prefix(presigned, "http://127.0.0.1:"))
	testing.expect(t, strings.contains(presigned, "/test-bucket/hello.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256"))
	runtime.delete(presigned, allocator)
}

@(test)
test_multipart_and_virtual_host :: proc (t: ^testing.T) {
	allocator := context.allocator
	server, port, th, ok := start_test_server(t, false, true, allocator)
	if !ok { return }
	defer stop_test_server(t, server, th)
	endpoint_buf: [128]u8
	endpoint := fmt.bprintf(endpoint_buf[:], "http://localhost:%d", port)
	cfg := Config{
		endpoint = endpoint,
		region = "auto",
		bucket = S3_TEST_BUCKET,
		credentials = Credentials{access_key = "AKIAIOSFODNN7EXAMPLE", secret_key = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"},
		force_path_style = false,
	}
	testing.expect_value(t, put_object(&cfg, "virtual.txt", transmute([]u8)string("virtual host")), Error.None)
	got, gerr := get_object(&cfg, "virtual.txt")
	testing.expect_value(t, gerr, Error.None)
	testing.expect_value(t, string(got), "virtual host")
	runtime.delete(got, allocator)
	req0 := &server.requests[0]
	testing.expect_value(t, field_text(req0.path_buf[:], req0.path_len), "/virtual.txt")
	host := field_text(req0.host_buf[:], req0.host_len)
	testing.expect(t, strings.has_prefix(host, S3_TEST_BUCKET + ".localhost:"))
	upload_id, uerr := create_multipart_upload(&cfg, "big.bin")
	testing.expect_value(t, uerr, Error.None)
	testing.expect_value(t, upload_id, "upload-1")
	etag1, p1err := upload_part(&cfg, "big.bin", upload_id, 1, transmute([]u8)string("part-one"))
	testing.expect_value(t, p1err, Error.None)
	testing.expect_value(t, etag1, "\"part-etag\"")
	etag2, p2err := upload_part(&cfg, "big.bin", upload_id, 2, transmute([]u8)string("part-two"))
	testing.expect_value(t, p2err, Error.None)
	testing.expect_value(t, etag2, "\"part-etag\"")
	parts := []Completed_Part{
		{part_number = 1, etag = etag1},
		{part_number = 2, etag = etag2},
	}
	complete_etag, cerr := complete_multipart_upload(&cfg, "big.bin", upload_id, parts)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, complete_etag, "\"mp-etag\"")
	testing.expect_value(t, abort_multipart_upload(&cfg, "big.bin", upload_id), Error.None)
	testing.expect_value(t, server.part_count, 2)
	// Complete request carried the XML part list; captured slot is the 6th request.
	complete_slot := &server.requests[5]
	complete_body := field_text(complete_slot.body_buf[:], complete_slot.body_len)
	testing.expect(t, strings.contains(complete_body, "<PartNumber>1</PartNumber>"))
	testing.expect(t, strings.contains(complete_body, "<ETag>&quot;part-etag&quot;</ETag>"))
	testing.expect(t, strings.contains(field_text(complete_slot.query_buf[:], complete_slot.query_len), "uploadId=upload-1"))
	presigned, perr := presign_put(&cfg, "virtual.txt", 300, 1700000000)
	testing.expect_value(t, perr, Error.None)
	testing.expect(t, strings.has_prefix(presigned, "http://" + S3_TEST_BUCKET + ".localhost:"))
	testing.expect(t, strings.contains(presigned, "/virtual.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256"))
	free_owned_string(upload_id, allocator)
	free_owned_string(etag1, allocator)
	free_owned_string(etag2, allocator)
	free_owned_string(complete_etag, allocator)
	runtime.delete(presigned, allocator)
}
