#+build linux
// Linux-only host `unsquashfs` extraction verification for onaz:pack/squashfs.
package pack_squashfs

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import pack "onaz:pack/core"

@(test)
test_squashfs_unsquashfs_roundtrip :: proc(t: ^testing.T) {
	if !os.exists("/usr/bin/unsquashfs") {
		return
	}
	tmp_base, _ := os.temp_directory(context.temp_allocator)
	work, terr := os.make_directory_temp(tmp_base, "onaz-sqfs-*", context.temp_allocator)
	testing.expect(t, terr == nil, "make_directory_temp")
	defer free_all(context.temp_allocator)
	defer _ = os.remove_all(work)

	big := make([]u8, 150_000, context.temp_allocator)
	for i in 0 ..< len(big) {
		big[i] = u8((i * 131) & 0xff)
	}
	incompressible := make([]u8, 4096, context.temp_allocator)
	state := u32(0x12345678)
	for i in 0 ..< len(incompressible) {
		state = state * 1664525 + 1013904223
		incompressible[i] = u8(state >> 24)
	}
	script := transmute([]u8)string("#!/bin/sh\necho squash\n")
	entries := [5]pack.Tree_Entry{
		{path = "AppRun", mode = 0o755, data = script},
		{path = "usr/lib/sample/empty", mode = 0o644},
		{path = "usr/lib/sample/big.dat", mode = 0o644, data = big},
		{path = "usr/lib/sample/rand.dat", mode = 0o644, data = incompressible},
		{path = "usr/bin/sample", mode = 0o777, symlink = "../lib/sample/big.dat"},
	}
	img, err := build(entries[:], 1700000000)
	defer delete(img)
	testing.expect_value(t, err, pack.Error.None)

	sqfs_path := fmt.tprintf("%s/test.sqfs", work)
	out_dir := fmt.tprintf("%s/out", work)
	testing.expect_value(t, pack.write_file_atomic(sqfs_path, img), pack.Error.None)

	st, stdout, stderr, perr := os.process_exec(
		os.Process_Desc{command = []string{"unsquashfs", "-no-progress", "-d", out_dir, sqfs_path}},
		context.temp_allocator,
	)
	delete(stdout, context.temp_allocator)
	delete(stderr, context.temp_allocator)
	testing.expect(t, perr == nil && st.exit_code == 0, "unsquashfs extract")

	got_app, _ := os.read_entire_file(fmt.tprintf("%s/AppRun", out_dir), context.temp_allocator)
	testing.expect_value(t, string(got_app), string(script))
	got_big, _ := os.read_entire_file(fmt.tprintf("%s/usr/lib/sample/big.dat", out_dir), context.temp_allocator)
	testing.expect_value(t, len(got_big), len(big))
	testing.expect(t, strings.compare(string(got_big), string(big)) == 0, "big.dat byte equality")
	got_rand, _ := os.read_entire_file(fmt.tprintf("%s/usr/lib/sample/rand.dat", out_dir), context.temp_allocator)
	testing.expect(t, len(got_rand) == len(incompressible) && strings.compare(string(got_rand), string(incompressible)) == 0, "rand.dat byte equality")
	link_tgt, lerr := os.read_link(fmt.tprintf("%s/usr/bin/sample", out_dir), context.temp_allocator)
	testing.expect(t, lerr == nil && link_tgt == "../lib/sample/big.dat", "symlink target preserved")
}
