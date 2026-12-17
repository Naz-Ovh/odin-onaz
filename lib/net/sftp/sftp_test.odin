package sftp

import "core:os"
import "core:testing"

Test_Link :: struct {
	client: Client,
	server: Server,
	fs: FS_Server,
}

bytes_equal :: proc(a, b: []byte) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

fill_pattern :: proc(dst: []byte, seed: u8) {
	for i in 0 ..< len(dst) {
		dst[i] = u8((int(seed) + i * 13 + (i >> 3)) & 0xFF)
	}
}

test_link_init :: proc(link: ^Test_Link, t: ^testing.T, root_dir := "", cfg := Client_Config{}) -> bool {
	link^ = Test_Link{}
	if err := client_init(&link.client, cfg, context.allocator); err != .None {
		testing.expectf(t, false, "client_init: %v", err)
		return false
	}
	if err := server_init(&link.server); err != .None {
		testing.expectf(t, false, "server_init: %v", err)
		client_destroy(&link.client)
		return false
	}
	fs_cfg := FS_Server_Config{root_dir = root_dir}
	if err := fs_server_init(&link.fs, fs_cfg, context.allocator); err != .None {
		testing.expectf(t, false, "fs_server_init: %v", err)
		fs_server_destroy(&link.fs)
		client_destroy(&link.client)
		return false
	}
	send_buf: [512]byte
	reply_buf: [1024]byte
	n, werr := client_write_init(&link.client, send_buf[:])
	if werr != .None || n <= 0 {
		testing.expectf(t, false, "client_write_init: %v", werr)
		return false
	}
	consumed, sw, _, has_req, serr := server_feed(&link.server, send_buf[:n], reply_buf[:])
	if serr != .None || consumed != n || sw <= 0 || has_req {
		testing.expectf(t, false, "server init handshake: err=%v consumed=%d sw=%d", serr, consumed, sw)
		return false
	}
	cconsumed, ev, cerr := client_feed(&link.client, reply_buf[:sw])
	if cerr != .None || cconsumed != sw || ev.kind != .Version || link.client.version != PROTOCOL_VERSION {
		testing.expectf(t, false, "client version handshake: err=%v kind=%v", cerr, ev.kind)
		return false
	}
	return true
}

test_link_destroy :: proc(link: ^Test_Link) {
	fs_server_destroy(&link.fs)
	client_destroy(&link.client)
	link^ = Test_Link{}
}

test_link_round_trip :: proc(link: ^Test_Link, t: ^testing.T, request: []byte, reply_buf: []byte) -> (ev: Reply_Event, ok: bool) {
	scratch: [64]byte
	consumed, sw, req, has_req, serr := server_feed(&link.server, request, scratch[:])
	_ = sw
	if serr != .None || consumed != len(request) || !has_req {
		testing.expectf(t, false, "server_feed request: err=%v consumed=%d has=%v", serr, consumed, has_req)
		return {}, false
	}
	written, ferr := fs_server_handle(&link.fs, req, reply_buf)
	if ferr != .None || written <= 0 {
		testing.expectf(t, false, "fs_server_handle: err=%v written=%d", ferr, written)
		return {}, false
	}
	cconsumed, event, cerr := client_feed(&link.client, reply_buf[:written])
	if cerr != .None || cconsumed != written {
		testing.expectf(t, false, "client_feed reply: err=%v consumed=%d written=%d", cerr, cconsumed, written)
		return {}, false
	}
	return event, true
}

copy_handle :: proc(t: ^testing.T, h: []byte, out: ^[8]byte) -> []byte {
	testing.expectf(t, len(h) == 8, "handle length %d", len(h))
	if len(h) != 8 {
		return out[:0]
	}
	copy(out[:], h)
	return out[:]
}

@(test)
test_init_extensions_and_scheduler :: proc(t: ^testing.T) {
	link: Test_Link
	if !test_link_init(&link, t) {
		return
	}
	defer test_link_destroy(&link)
	all := all_extensions()
	testing.expect(t, link.client.extensions == all, "all extensions negotiated")
	testing.expect(t, Extension.Limits in link.client.extensions, "limits negotiated")
	testing.expect(t, link.server.client_version == PROTOCOL_VERSION, "server version")

	extra: [32]byte
	_, werr := client_write_init(&link.client, extra[:])
	testing.expect_value(t, werr, Error.Invalid_State)

	ts: Transfer_Scheduler
	transfer_scheduler_init(&ts, 4)
	testing.expect(t, ts.window == 1 && ts.in_flight == 0, "scheduler starts at 1")
	testing.expect(t, transfer_scheduler_can_send(&ts), "can send first")
	transfer_scheduler_on_send(&ts)
	testing.expect(t, ts.in_flight == 1 && !transfer_scheduler_can_send(&ts), "one in flight blocks")
	transfer_scheduler_on_reply(&ts)
	testing.expect(t, ts.window == 2 && ts.in_flight == 0, "ramp to 2")
	transfer_scheduler_on_send(&ts)
	transfer_scheduler_on_send(&ts)
	testing.expect(t, ts.in_flight == 2 && !transfer_scheduler_can_send(&ts), "window 2 full")
	transfer_scheduler_on_reply(&ts)
	testing.expect(t, ts.window == 3 && ts.in_flight == 1 && transfer_scheduler_can_send(&ts), "ramp to 3")
	for _ in 0 ..< 10 {
		transfer_scheduler_on_reply(&ts)
	}
	testing.expect(t, ts.window == 4, "ramp capped at depth")
	testing.expect(t, ts.in_flight == 0, "in_flight floor at zero")
}

@(test)
test_pipelined_upload_download_64 :: proc(t: ^testing.T) {
	root, derr := os.make_directory_temp("", "onaz-sftp-pipe-*", context.allocator)
	if derr != nil {
		testing.expectf(t, false, "make_directory_temp: %v", derr)
		return
	}
	defer delete(root, context.allocator)
	defer _ = os.remove_all(root)

	link: Test_Link
	cfg := Client_Config{pipeline_depth = 64, block_size = 4096, max_packet_size = MAX_PACKET_SIZE}
	if !test_link_init(&link, t, root, cfg) {
		return
	}
	defer test_link_destroy(&link)

	written: int
	werr: Error
	ev: Reply_Event
	ok: bool
	open_id: u32
	close_id: u32

	DEPTH :: 64
	BLOCK :: 4096
	total := DEPTH * BLOCK
	source := make([]byte, total, context.allocator)
	defer delete(source)
	for i in 0 ..< DEPTH {
		fill_pattern(source[i * BLOCK:(i + 1) * BLOCK], u8(i))
	}
	req_storage := make([]byte, DEPTH * (BLOCK + 128), context.allocator)
	defer delete(req_storage)
	req_len: [DEPTH]int
	req_off: [DEPTH]int
	req_id: [DEPTH]u32
	reply_len: [DEPTH]int
	reply_off: [DEPTH]int

	sbuf: [512]byte
	rbuf: [8192]byte
	written, open_id, werr = write_open(&link.client, sbuf[:], "/big.bin", {.Read, .Write, .Creat, .Trunc}, Attrs{}, 77)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Handle)
	testing.expect_value(t, ev.request_id, open_id)
	testing.expect_value(t, ev.user_tag, u64(77))
	handle_buf: [8]byte
	handle := copy_handle(t, ev.handle, &handle_buf)

	// Queue 64 writes without waiting for any reply.
	for i in 0 ..< DEPTH {
		off := i * (BLOCK + 128)
		req_off[i] = off
		n, id, err := write_write(
			&link.client,
			req_storage[off:off + BLOCK + 128],
			handle,
			u64(i * BLOCK),
			source[i * BLOCK:(i + 1) * BLOCK],
			u64(100 + i),
		)
		testing.expect_value(t, err, Error.None)
		req_len[i] = n
		req_id[i] = id
	}
	_, full_id, full_err := write_write(&link.client, rbuf[:], handle, 0, []byte{1}, 999)
	testing.expect_value(t, full_err, Error.Pipeline_Full)
	testing.expect_value(t, full_id, u32(0))

	// Process requests in order, collecting 64 small status replies.
	reply_storage := make([]byte, DEPTH * 64, context.allocator)
	defer delete(reply_storage)
	reply_cursor := 0
	scratch: [64]byte
	for i in 0 ..< DEPTH {
		pkt := req_storage[req_off[i]:req_off[i] + req_len[i]]
		consumed, sw, req, has_req, serr := server_feed(&link.server, pkt, scratch[:])
		_ = sw
		testing.expect_value(t, serr, Error.None)
		testing.expect_value(t, consumed, len(pkt))
		testing.expect(t, has_req, "write request parsed")
		if serr != .None || !has_req {
			return
		}
		n, ferr := fs_server_handle(&link.fs, req, reply_storage[reply_cursor:])
		testing.expect_value(t, ferr, Error.None)
		reply_off[i] = reply_cursor
		reply_len[i] = n
		reply_cursor += n
	}

	// Feed replies in reverse order: slot-index matching must be O(1) and exact.
	for i := DEPTH - 1; i >= 0; i -= 1 {
		pkt := reply_storage[reply_off[i]:reply_off[i] + reply_len[i]]
		consumed, rev, cerr := client_feed(&link.client, pkt)
		testing.expect_value(t, cerr, Error.None)
		testing.expect_value(t, consumed, reply_len[i])
		testing.expect_value(t, rev.kind, Packet_Type.Status)
		testing.expect_value(t, rev.status, Status_Code.OK)
		testing.expect_value(t, rev.user_tag, u64(100 + i))
		testing.expect_value(t, rev.request_id, req_id[i])
		testing.expect_value(t, rev.slot_index, int(req_id[i] & 0xFFFF))
	}

	// Close the upload handle.
	written, close_id, werr = write_close(&link.client, sbuf[:], handle, 88)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.request_id, close_id)
	testing.expect_value(t, ev.kind, Packet_Type.Status)
	testing.expect_value(t, ev.status, Status_Code.OK)
	testing.expect_value(t, ev.user_tag, u64(88))

	// Download all 64 chunks with 64 requests in flight.
	written, open_id, werr = write_open(&link.client, sbuf[:], "/big.bin", {.Read}, Attrs{}, 78)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Handle)
	handle = copy_handle(t, ev.handle, &handle_buf)
	dl_replies := make([]byte, DEPTH * (BLOCK + 64), context.allocator)
	defer delete(dl_replies)
	reply_cursor = 0
	for i in 0 ..< DEPTH {
		off := i * (BLOCK + 128)
		req_off[i] = off
		n, id, err := write_read(&link.client, req_storage[off:off + BLOCK + 128], handle, u64(i * BLOCK), u32(BLOCK), u64(200 + i))
		testing.expect_value(t, err, Error.None)
		req_len[i] = n
		req_id[i] = id
	}
	_, full_id, full_err = write_read(&link.client, rbuf[:], handle, 0, u32(BLOCK), 998)
	testing.expect_value(t, full_err, Error.Pipeline_Full)
	testing.expect_value(t, full_id, u32(0))
	for i in 0 ..< DEPTH {
		pkt := req_storage[req_off[i]:req_off[i] + req_len[i]]
		consumed, _, req, has_req, serr := server_feed(&link.server, pkt, scratch[:])
		testing.expect_value(t, serr, Error.None)
		testing.expect_value(t, consumed, len(pkt))
		testing.expect(t, has_req, "read request parsed")
		if serr != .None || !has_req {
			return
		}
		n, ferr := fs_server_handle(&link.fs, req, dl_replies[reply_cursor:])
		testing.expect_value(t, ferr, Error.None)
		reply_off[i] = reply_cursor
		reply_len[i] = n
		reply_cursor += n
	}
	for i := DEPTH - 1; i >= 0; i -= 1 {
		pkt := dl_replies[reply_off[i]:reply_off[i] + reply_len[i]]
		consumed, rev, cerr := client_feed(&link.client, pkt)
		testing.expect_value(t, cerr, Error.None)
		testing.expect_value(t, consumed, reply_len[i])
		testing.expect_value(t, rev.kind, Packet_Type.Data)
		testing.expect_value(t, rev.user_tag, u64(200 + i))
		testing.expect_value(t, rev.request_id, req_id[i])
		testing.expect(t, bytes_equal(rev.data, source[i * BLOCK:(i + 1) * BLOCK]), "downloaded chunk matches")
	}
	written, _, werr = write_read(&link.client, sbuf[:], handle, u64(total), u32(BLOCK), 500)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Status)
	testing.expect_value(t, ev.status, Status_Code.EOF)
	written, _, werr = write_close(&link.client, sbuf[:], handle, 501)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)
}

next_rand :: proc(s: ^u32) -> u32 {
	s^ = s^ * 1664525 + 1013904223
	return s^
}

@(test)
test_corrupt_packets_and_fuzz :: proc(t: ^testing.T) {
	link: Test_Link
	if !test_link_init(&link, t) {
		return
	}
	defer test_link_destroy(&link)

	buf: [512]byte
	reply_buf: [1024]byte
	scratch: [64]byte
	consumed: int
	cerr: Error
	serr: Error
	req: Server_Request
	has_req: bool

	consumed, _, cerr = client_feed(&link.client, buf[:3])
	testing.expect_value(t, cerr, Error.Need_More_Data)
	testing.expect_value(t, consumed, 0)

	put_u32_be(buf[:], 0, u32(MAX_PACKET_SIZE + 100))
	consumed, _, cerr = client_feed(&link.client, buf[:64])
	testing.expect_value(t, cerr, Error.Packet_Too_Large)
	testing.expect_value(t, consumed, 0)

	put_u32_be(buf[:], 0, 0)
	_, _, cerr = client_feed(&link.client, buf[:4])
	testing.expect_value(t, cerr, Error.Protocol_Error)

	put_u32_be(buf[:], 0, 20)
	_, _, cerr = client_feed(&link.client, buf[:10])
	testing.expect_value(t, cerr, Error.Need_More_Data)

	// Complete reply-like packet with unknown request id.
	put_u32_be(buf[:], 0, 5)
	buf[4] = u8(Packet_Type.Status)
	put_u32_be(buf[:], 5, 0xDEAD0001)
	put_u32_be(buf[:], 9, 0)
	_, _, cerr = client_feed(&link.client, buf[:9])
	testing.expect_value(t, cerr, Error.Unknown_Request_Id)
	buf[4] = u8(Packet_Type.Open)
	_, _, cerr = client_feed(&link.client, buf[:9])
	testing.expect_value(t, cerr, Error.Protocol_Error)

	// Valid Status but unknown id.
	w := writer_init(buf[:], MAX_PACKET_SIZE)
	writer_begin_packet(&w, .Status)
	writer_write_u32(&w, 0xDEAD0001)
	writer_write_u32(&w, 0)
	writer_write_string(&w, "")
	writer_write_string(&w, "")
	writer_end_packet(&w)
	_, _, cerr = client_feed(&link.client, buf[:w.pos])
	testing.expect_value(t, cerr, Error.Unknown_Request_Id)

	// Server rejects non-INIT before handshake? It is initialized, so bad flags Open fails.
	w = writer_init(buf[:], MAX_PACKET_SIZE)
	writer_begin_packet(&w, .Open)
	writer_write_u32(&w, 7)
	writer_write_string(&w, "/x")
	writer_write_u32(&w, 0xFFFFFFFF)
	writer_write_u32(&w, 0)
	writer_end_packet(&w)
	_, _, _, _, serr = server_feed(&link.server, buf[:w.pos], scratch[:])
	testing.expect_value(t, serr, Error.Protocol_Error)

	// Server rejects INIT v2.
	w = writer_init(buf[:], MAX_PACKET_SIZE)
	writer_begin_packet(&w, .Init)
	writer_write_u32(&w, 2)
	writer_end_packet(&w)
	_, _, _, _, serr = server_feed(&link.server, buf[:w.pos], scratch[:])
	testing.expect_value(t, serr, Error.Invalid_State)
	fresh: Server
	testing.expect_value(t, server_init(&fresh), Error.None)
	_, _, _, _, serr = server_feed(&fresh, buf[:w.pos], scratch[:])
	testing.expect_value(t, serr, Error.Unsupported_Version)

	// Server parses unknown extension request with raw borrowed payload.
	w = writer_init(buf[:], MAX_PACKET_SIZE)
	writer_begin_packet(&w, .Extended)
	writer_write_u32(&w, 9)
	writer_write_string(&w, "unknown-ext@example.com")
	writer_write_string(&w, "opaque")
	writer_end_packet(&w)
	_, _, req, has_req, serr = server_feed(&link.server, buf[:w.pos], scratch[:])
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, has_req && req.type == .Extended, "unknown extension parsed")
	testing.expect(t, req.extension_name == "unknown-ext@example.com", "extension name")
	raw_expected := []byte{0, 0, 0, 6, 'o', 'p', 'a', 'q', 'u', 'e'}
	testing.expect(t, bytes_equal(req.extension_data, raw_expected), "extension raw payload")
	reply_len, ferr := fs_server_handle(&link.fs, req, reply_buf[:])
	testing.expect_value(t, ferr, Error.None)
	rr := reader_init(reply_buf[:reply_len])
	_, fl_ok := reader_read_u32(&rr)
	typ_raw, tt_ok := reader_read_u8(&rr)
	rid, rid_ok := reader_read_u32(&rr)
	code_raw, code_ok := reader_read_u32(&rr)
	testing.expect(t, fl_ok && tt_ok && rid_ok && code_ok, "status reply shape")
	testing.expect_value(t, Packet_Type(typ_raw), Packet_Type.Status)
	testing.expect_value(t, rid, u32(9))
	testing.expect_value(t, Status_Code(code_raw), Status_Code.Op_Unsupported)

	// Fuzz both parsers with random unframed and framed payloads.
	state: u32 = 0x12345678
	fuzz: [256]byte
	for _ in 0 ..< 50000 {
		n := int(next_rand(&state) % 200)
		for j in 0 ..< n {
			fuzz[j] = u8(next_rand(&state) >> 11)
		}
		_, _, _ = client_feed(&link.client, fuzz[:n])
		_, _, _, _, _ = server_feed(&link.server, fuzz[:n], scratch[:])
	}
	for _ in 0 ..< 50000 {
		n := int(next_rand(&state) % 120) + 1
		put_u32_be(fuzz[:], 0, u32(n))
		for j in 0 ..< n {
			fuzz[4 + j] = u8(next_rand(&state) >> 11)
		}
		_, _, _ = client_feed(&link.client, fuzz[:4 + n])
		_, _, _, _, _ = server_feed(&link.server, fuzz[:4 + n], scratch[:])
	}
	testing.expect(t, true, "fuzz loop completed without panic")
}

@(private)
find_fuzz_corpus_dir :: proc() -> (string, bool) {
	for cand in ([3]string{"lib/net/sftp/testdata/fuzz", "net/sftp/testdata/fuzz", "testdata/fuzz"}) {
		fi, err := os.stat(cand, context.allocator)
		if err == nil {
			ok := fi.type == .Directory
			os.file_info_delete(fi, context.allocator)
			if ok {
				return cand, true
			}
		}
	}
	return "", false
}

@(test)
test_fuzz_corpus_regression :: proc(t: ^testing.T) {
	dir, found := find_fuzz_corpus_dir()
	if !found {
		testing.expect(t, false, "fuzz corpus directory not found")
		return
	}
	infos, derr := os.read_all_directory_by_path(dir, context.allocator)
	if derr != nil {
		testing.expectf(t, false, "read fuzz dir: %v", derr)
		return
	}
	defer os.file_info_slice_delete(infos, context.allocator)
	link: Test_Link
	if !test_link_init(&link, t) {
		return
	}
	defer test_link_destroy(&link)
	scratch: [2048]byte
	seen := 0
	total: i64 = 0
	for fi in infos {
		if fi.type != .Regular {
			continue
		}
		data, rerr := os.read_entire_file(fi.fullpath, context.allocator)
		if rerr != nil {
			testing.expectf(t, false, "read seed %s: %v", fi.name, rerr)
			continue
		}
		seen += 1
		total += i64(len(data))
		_, _, _ = client_feed(&link.client, data)
		_, _, _, _, _ = server_feed(&link.server, data, scratch[:])
		fresh_client: Client
		if client_init(&fresh_client, Client_Config{}, context.allocator) == .None {
			init_buf: [64]byte
			_, _ = client_write_init(&fresh_client, init_buf[:])
			_, _, _ = client_feed(&fresh_client, data)
			client_destroy(&fresh_client)
		}
		fresh_server: Server
		if server_init(&fresh_server) == .None {
			_, _, _, _, _ = server_feed(&fresh_server, data, scratch[:])
		}
		delete(data, context.allocator)
	}
	testing.expectf(t, seen >= 20 && seen <= 30, "unexpected fuzz corpus count %d", seen)
	testing.expectf(t, total > 0 && total < 32 * 1024, "fuzz corpus size %d", total)
}
