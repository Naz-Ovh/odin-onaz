package ono

import "onaz:ono/middleware"
import "core:strconv"
import "core:strings"
import "core:testing"
import zstdpkg "onaz:compress/zstd"
import pb "onaz:encoding/protobuf"

Proto_Inner :: struct {
	code: i64 `pb:"1"`,
	note: string `pb:"2"`,
}

Proto_Req :: struct {
	big:   i64         `pb:"1"`,
	name:  string      `pb:"2"`,
	delta: i64         `pb:"3,sint"`,
	nums:  []i32       `pb:"4,packed"`,
	inner: Proto_Inner `pb:"5"`,
}

@(private)
proto_echo_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	req := bind_proto(c, Proto_Req) or_return
	resp := req
	return proto(c, 201, resp)
}

@(private)
proto_post :: proc(port: int, path: string, payload: []u8) -> Test_Response {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "POST ")
	strings.write_string(&b, path)
	strings.write_string(&b, " HTTP/1.1\r\nHost: x\r\nContent-Type: application/x-protobuf\r\nContent-Length: ")
	len_buf: [32]u8
	strings.write_string(&b, strconv.write_int(len_buf[:], i64(len(payload)), 10))
	strings.write_string(&b, "\r\nConnection: close\r\n\r\n")
	head := strings.to_string(b)
	buf := make([]u8, len(head) + len(payload))
	defer delete(buf)
	copy(buf[:len(head)], transmute([]u8)head)
	copy(buf[len(head):], payload)
	return raw_request(port, transmute(string)buf)
}

@(test)
test_proto_roundtrip :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	post(&app, "/proto/echo", proto_echo_handler)
	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer stop(&rs)

	req := Proto_Req{
		big = 1234567890123,
		name = "proto-payload",
		delta = -42,
		nums = []i32{-7, 0, 12345},
		inner = Proto_Inner{code = 9, note = "nested"},
	}
	wire, merr := pb.marshal(req, context.allocator)
	testing.expect_value(t, merr, pb.Error.None)
	if merr != .None {
		return
	}
	defer delete(wire)

	res := proto_post(rs.port, "/proto/echo", wire)
	testing.expect(t, res.ok, "proto request failed")
	if !res.ok {
		return
	}
	testing.expect_value(t, res.status, 201)
	ct, has_ct := resp_header(&res, "Content-Type")
	testing.expect(t, has_ct && ct == PROTO_CONTENT_TYPE, "protobuf content type")

	got: Proto_Req
	uerr := pb.unmarshal(res.body[:res.body_len], &got, context.allocator)
	testing.expect_value(t, uerr, pb.Error.None)
	if uerr != .None {
		return
	}
	defer delete(got.name)
	defer delete(got.nums)
	defer delete(got.inner.note)

	testing.expect_value(t, got.big, req.big)
	testing.expect_value(t, got.name, req.name)
	testing.expect_value(t, got.delta, req.delta)
	testing.expect_value(t, got.inner.code, req.inner.code)
	testing.expect_value(t, got.inner.note, req.inner.note)
	testing.expect_value(t, len(got.nums), len(req.nums))
	if len(got.nums) == len(req.nums) {
		for i in 0 ..< len(got.nums) {
			testing.expect_value(t, got.nums[i], req.nums[i])
		}
	}
}

@(test)
test_proto_empty_default_and_invalid_body :: proc(t: ^testing.T) {
	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	post(&app, "/proto/echo", proto_echo_handler)
	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer stop(&rs)

	empty_res := proto_post(rs.port, "/proto/echo", nil)
	testing.expect(t, empty_res.ok, "empty proto request failed")
	if empty_res.ok {
		testing.expect_value(t, empty_res.status, 201)
		got: Proto_Req
		uerr := pb.unmarshal(empty_res.body[:empty_res.body_len], &got, context.allocator)
		testing.expect_value(t, uerr, pb.Error.None)
		if uerr == .None {
			testing.expect_value(t, got.big, i64(0))
			testing.expect_value(t, got.name, "")
			testing.expect_value(t, got.delta, i64(0))
			testing.expect_value(t, len(got.nums), 0)
			testing.expect_value(t, got.inner.code, i64(0))
			testing.expect_value(t, got.inner.note, "")
			delete(got.name)
			delete(got.nums)
			delete(got.inner.note)
		}
	}

	bad_type := []u8{0x0f}
	bad_res := proto_post(rs.port, "/proto/echo", bad_type)
	expect_ok(t, &bad_res, 400, "invalid protobuf")

	truncated := []u8{0x12, 0x10, 0x41}
	trunc_res := proto_post(rs.port, "/proto/echo", truncated)
	expect_ok(t, &trunc_res, 400, "invalid protobuf")
}

Proto_Raw_Target :: struct {
	blob:  string `pb:"1"`,
	count: i64    `pb:"2"`,
}

PROTO_RAW_BLOB :: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" +
	"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" +
	"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" +
	"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" +
	"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

@(private)
proto_raw_wire: []u8

@(private)
proto_raw_handler :: proc(c: ^Ctx(Test_State)) -> Res {
	_ = c
	return proto_raw(200, proto_raw_wire)
}

@(test)
test_proto_raw_and_zstd :: proc(t: ^testing.T) {
	want := Proto_Raw_Target{blob = PROTO_RAW_BLOB, count = 55}
	wire, merr := pb.marshal(want, context.allocator)
	testing.expect_value(t, merr, pb.Error.None)
	if merr != .None {
		return
	}
	defer delete(wire)
	testing.expect(t, len(wire) > 256, "raw protobuf payload must exceed zstd threshold")

	proto_raw_wire = wire
	defer {
		proto_raw_wire = nil
	}

	app := app_init(Test_State, Test_State{})
	defer app_destroy(&app)
	use(&app, middleware.zstd)
	get(&app, "/proto/raw", proto_raw_handler)
	rs, err := start(&app, "127.0.0.1", 0)
	if err != .None {
		testing.expectf(t, false, "start failed: %v", err)
		return
	}
	defer stop(&rs)

	req := "GET /proto/raw HTTP/1.1\r\nHost: x\r\nAccept-Encoding: zstd\r\nConnection: close\r\n\r\n"
	res := raw_request(rs.port, req)
	testing.expect(t, res.ok, "raw proto request failed")
	if !res.ok {
		return
	}
	testing.expect_value(t, res.status, 200)
	ct, has_ct := resp_header(&res, "Content-Type")
	testing.expect(t, has_ct && ct == PROTO_CONTENT_TYPE, "raw protobuf content type")
	ce, has_ce := resp_header(&res, "Content-Encoding")
	testing.expect(t, has_ce && ce == "zstd", "raw protobuf zstd encoding")

	plain, zerr := zstdpkg.decompress(res.body[:res.body_len], context.allocator)
	testing.expect_value(t, zerr, zstdpkg.Error.None)
	if zerr != .None {
		return
	}
	defer delete(plain)

	got: Proto_Raw_Target
	uerr := pb.unmarshal(plain, &got, context.allocator)
	testing.expect_value(t, uerr, pb.Error.None)
	if uerr != .None {
		return
	}
	defer delete(got.blob)
	testing.expect_value(t, got.blob, want.blob)
	testing.expect_value(t, got.count, want.count)
}
