package sftp

import "core:os"
import "core:testing"

@(test)
test_fs_server_v3_and_extensions :: proc(t: ^testing.T) {
	root, derr := os.make_directory_temp("", "onaz-sftp-fs-*", context.allocator)
	if derr != nil {
		testing.expectf(t, false, "make_directory_temp: %v", derr)
		return
	}
	defer delete(root, context.allocator)
	defer _ = os.remove_all(root)

	link: Test_Link
	if !test_link_init(&link, t, root) {
		return
	}
	defer test_link_destroy(&link)

	sbuf: [1024]byte
	rbuf: [8192]byte
	handle_buf: [8]byte
	dir_handle_buf: [8]byte
	written: int
	werr: Error
	ev: Reply_Event
	ok: bool
	open_id: u32
	lid: u32

	// Sandbox escape must be rejected.
	written, _, werr = write_stat(&link.client, sbuf[:], "/../../etc/passwd")
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Status)
	testing.expect_value(t, ev.status, Status_Code.Permission_Denied)

	// Open/create, positional write, fstat, fsetstat truncate, close.
	open_attrs := Attrs{flags = {.Permissions}, permissions = 0o100644}
	written, open_id, werr = write_open(&link.client, sbuf[:], "/hello.bin", {.Read, .Write, .Creat, .Trunc}, open_attrs, 11)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Handle)
	testing.expect_value(t, ev.request_id, open_id)
	testing.expect_value(t, ev.user_tag, u64(11))
	handle := copy_handle(t, ev.handle, &handle_buf)

	payload := transmute([]byte)string("abcdefghij")
	written, _, werr = write_write(&link.client, sbuf[:], handle, 0, payload, 12)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)
	// Positional overwrite at offset 5.
	written, _, werr = write_write(&link.client, sbuf[:], handle, 5, transmute([]byte)string("XYZ"), 13)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)

	written, _, werr = write_fstat(&link.client, sbuf[:], handle, 14)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Attrs)
	testing.expect_value(t, ev.attrs.size, u64(10))
	testing.expect(t, .Size in ev.attrs.flags, "fstat size flag")
	testing.expect(t, .Permissions in ev.attrs.flags, "fstat perms flag")

	// fsetstat truncates open file to 6 bytes.
	written, _, werr = write_fsetstat(&link.client, sbuf[:], handle, Attrs{flags = {.Size}, size = 6}, 15)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)
	written, _, werr = write_fsync(&link.client, sbuf[:], handle, 16)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Status)
	testing.expect_value(t, ev.status, Status_Code.OK)
	written, _, werr = write_fstatvfs(&link.client, sbuf[:], handle, 17)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Extended_Reply)
	testing.expect_value(t, len(ev.data), 88)

	written, _, werr = write_close(&link.client, sbuf[:], handle, 18)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)
	// Stale handle is rejected after close.
	written, _, werr = write_read(&link.client, sbuf[:], handle, 0, 4, 19)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.Failure)

	// Stat, lstat, read and EOF, setstat.
	written, _, werr = write_stat(&link.client, sbuf[:], "/hello.bin", 20)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Attrs)
	testing.expect_value(t, ev.attrs.size, u64(6))
	testing.expect_value(t, ev.attrs.permissions & 0o777, u32(0o644))
	testing.expect_value(t, ev.attrs.permissions & 0o170000, u32(0o100000))
	written, _, werr = write_lstat(&link.client, sbuf[:], "/hello.bin", 21)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Attrs)
	written, _, werr = write_setstat(&link.client, sbuf[:], "/hello.bin", Attrs{flags = {.Size}, size = 3}, 22)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)
	written, _, werr = write_lsetstat(&link.client, sbuf[:], "/hello.bin", Attrs{flags = {.Permissions}, permissions = 0o100600}, 23)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)

	written, _, werr = write_open(&link.client, sbuf[:], "/hello.bin", {.Read}, Attrs{}, 24)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	handle = copy_handle(t, ev.handle, &handle_buf)
	written, _, werr = write_read(&link.client, sbuf[:], handle, 0, 64, 25)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Data)
	testing.expect(t, bytes_equal(ev.data, transmute([]byte)string("abc")), "read truncated content")
	written, _, werr = write_read(&link.client, sbuf[:], handle, 3, 4, 26)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Status)
	testing.expect_value(t, ev.status, Status_Code.EOF)
	written, _, werr = write_close(&link.client, sbuf[:], handle, 27)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)

	// mkdir, opendir, create child, readdir, EOF, rename, posix-rename, remove, rmdir.
	written, _, werr = write_mkdir(&link.client, sbuf[:], "/sub", Attrs{flags = {.Permissions}, permissions = 0o040755}, 30)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)
	written, _, werr = write_open(&link.client, sbuf[:], "/sub/a.txt", {.Write, .Creat, .Trunc}, Attrs{}, 31)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	handle = copy_handle(t, ev.handle, &handle_buf)
	written, _, werr = write_write(&link.client, sbuf[:], handle, 0, transmute([]byte)string("child"), 32)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	written, _, werr = write_close(&link.client, sbuf[:], handle, 33)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	written, _, werr = write_opendir(&link.client, sbuf[:], "/sub", 34)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Handle)
	dir_handle := copy_handle(t, ev.handle, &dir_handle_buf)
	written, _, werr = write_readdir(&link.client, sbuf[:], dir_handle, 35)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Name)
	found_child := false
	it := name_iter_init(ev.names_raw)
	for {
		entry, has := name_iter_next(&it)
		if !has {
			break
		}
		if entry.filename == "a.txt" {
			found_child = true
			testing.expect(t, .Permissions in entry.attrs.flags, "dirent attrs")
		}
	}
	testing.expect(t, found_child, "readdir lists a.txt")
	written, _, werr = write_readdir(&link.client, sbuf[:], dir_handle, 36)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Status)
	testing.expect_value(t, ev.status, Status_Code.EOF)
	written, _, werr = write_close(&link.client, sbuf[:], dir_handle, 37)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)

	written, _, werr = write_rename(&link.client, sbuf[:], "/sub/a.txt", "/sub/b.txt", 38)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)
	written, _, werr = write_posix_rename(&link.client, sbuf[:], "/sub/b.txt", "/sub/c.txt", 39)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Status)
	testing.expect_value(t, ev.status, Status_Code.OK)
	written, _, werr = write_stat(&link.client, sbuf[:], "/sub/b.txt", 40)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Status)
	testing.expect_value(t, ev.status, Status_Code.No_Such_File)

	// realpath, expand-path, statvfs, limits, home-directory, users-groups-by-id.
	written, _, werr = write_realpath(&link.client, sbuf[:], "/sub/../hello.bin", 41)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Name)
	rit := name_iter_init(ev.names_raw)
	rentry, rfound := name_iter_next(&rit)
	testing.expect(t, rfound && rentry.filename == "/hello.bin", "realpath canonical")
	written, _, werr = write_expand_path(&link.client, sbuf[:], "/sub/../x", 42)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Name)
	eit := name_iter_init(ev.names_raw)
	eentry, efound := name_iter_next(&eit)
	testing.expect(t, efound && eentry.filename == "/x", "expand-path canonical")
	written, _, werr = write_statvfs(&link.client, sbuf[:], "/", 43)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Extended_Reply)
	testing.expect_value(t, len(ev.data), 88)
	written, lid, werr = write_limits(&link.client, sbuf[:], 44)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Extended_Reply)
	testing.expect_value(t, ev.request_id, lid)
	testing.expect_value(t, ev.limits.max_packet_len, u64(MAX_PACKET_SIZE))
	testing.expect(t, ev.limits.max_open_handles == 256, "limits max handles")
	testing.expect(t, ev.limits.max_read_len > 0 && ev.limits.max_write_len > 0, "limits io bounds")
	written, _, werr = write_home_directory(&link.client, sbuf[:], 45)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Name)
	hit := name_iter_init(ev.names_raw)
	hentry, hfound := name_iter_next(&hit)
	testing.expect(t, hfound && hentry.filename == "/", "home directory virtual root")
	uids := [1]u32{1}
	gids := [1]u32{2}
	written, _, werr = write_users_groups_by_id(&link.client, sbuf[:], uids[:], gids[:], 46)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Extended_Reply)
	ug_it := reader_init(ev.data)
	uc, uok := reader_read_u32(&ug_it)
	_, uname_ok := reader_read_string(&ug_it)
	gc, gok := reader_read_u32(&ug_it)
	_, gname_ok := reader_read_string(&ug_it)
	testing.expect(t, uok && uname_ok && gok && gname_ok && uc == 1 && gc == 1, "users-groups reply shape")

	// hardlink, symlink, readlink, copy-data.
	written, _, werr = write_open(&link.client, sbuf[:], "/orig.txt", {.Read, .Write, .Creat, .Trunc}, Attrs{}, 50)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	orig_handle_buf: [8]byte
	orig_handle := copy_handle(t, ev.handle, &orig_handle_buf)
	written, _, werr = write_write(&link.client, sbuf[:], orig_handle, 0, transmute([]byte)string("copy-source"), 51)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	written, _, werr = write_open(&link.client, sbuf[:], "/dst.txt", {.Read, .Write, .Creat, .Trunc}, Attrs{}, 52)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	dst_handle_buf: [8]byte
	dst_handle := copy_handle(t, ev.handle, &dst_handle_buf)
	written, _, werr = write_copy_data(&link.client, sbuf[:], orig_handle, 0, 11, dst_handle, 2, 53)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Status)
	testing.expect_value(t, ev.status, Status_Code.OK)
	written, _, werr = write_close(&link.client, sbuf[:], orig_handle, 54)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	written, _, werr = write_read(&link.client, sbuf[:], dst_handle, 0, 32, 55)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	expected_dst := []byte{0, 0, 'c', 'o', 'p', 'y', '-', 's', 'o', 'u', 'r', 'c', 'e'}
	testing.expect(t, bytes_equal(ev.data, expected_dst), "copy-data destination content")
	written, _, werr = write_close(&link.client, sbuf[:], dst_handle, 56)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	written, _, werr = write_hardlink(&link.client, sbuf[:], "/orig.txt", "/hard.txt", 57)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)
	written, _, werr = write_stat(&link.client, sbuf[:], "/hard.txt", 58)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Attrs)
	testing.expect_value(t, ev.attrs.size, u64(11))

	written, _, werr = write_symlink(&link.client, sbuf[:], "orig.txt", "/sym.lnk", 59)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)
	written, _, werr = write_readlink(&link.client, sbuf[:], "/sym.lnk", 60)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.kind, Packet_Type.Name)
	l_it := name_iter_init(ev.names_raw)
	l_entry, l_ok := name_iter_next(&l_it)
	testing.expect(t, l_ok && l_entry.filename == "orig.txt", "readlink target")

	// cleanup tree via SFTP remove/rmdir.
	written, _, werr = write_remove(&link.client, sbuf[:], "/sym.lnk", 61)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)
	removals := []struct{ path: string, tag: u64 }{
		{"/hard.txt", 62},
		{"/orig.txt", 63},
		{"/dst.txt", 64},
		{"/hello.bin", 65},
		{"/sub/c.txt", 66},
	}
	for item in removals {
		written, _, werr = write_remove(&link.client, sbuf[:], item.path, item.tag)
		testing.expect_value(t, werr, Error.None)
		ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
		if !ok {
			return
		}
		testing.expect_value(t, ev.status, Status_Code.OK)
	}
	written, _, werr = write_rmdir(&link.client, sbuf[:], "/sub", 67)
	testing.expect_value(t, werr, Error.None)
	ev, ok = test_link_round_trip(&link, t, sbuf[:written], rbuf[:])
	if !ok {
		return
	}
	testing.expect_value(t, ev.status, Status_Code.OK)
}

