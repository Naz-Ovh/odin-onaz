// Portable unit tests for onaz:pack/squashfs.
package pack_squashfs

import "core:encoding/endian"
import "core:testing"
import pack "onaz:pack/core"

@(test)
test_squashfs_superblock_and_multiblock :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	big := make([]u8, 200_000, context.temp_allocator)
	for i in 0 ..< len(big) {
		big[i] = u8((i * 73 + (i >> 5)) & 0xff)
	}
	small := transmute([]u8)string("hello squashfs\n")
	entries := [4]pack.Tree_Entry{
		{path = "empty.txt", mode = 0o644, data = nil},
		{path = "bin/run", mode = 0o755, data = small},
		{path = "bin/alias", mode = 0o777, symlink = "run"},
		{path = "share/big.bin", mode = 0o644, data = big},
	}

	img, err := build(entries[:], 1700000000)
	defer delete(img)
	testing.expect_value(t, err, pack.Error.None)
	testing.expect(t, len(img) >= 4096 && len(img) % 4096 == 0, "4KiB padded image")

	magic, _ := endian.get_u32(img[0:4], .Little)
	inodes, _ := endian.get_u32(img[4:8], .Little)
	blk_sz, _ := endian.get_u32(img[12:16], .Little)
	comp, _ := endian.get_u16(img[20:22], .Little)
	major, _ := endian.get_u16(img[28:30], .Little)
	testing.expect_value(t, magic, SQFS_MAGIC)
	testing.expect_value(t, inodes, u32(7))
	testing.expect_value(t, blk_sz, DATA_BLOCK_SIZE)
	testing.expect_value(t, comp, COMP_ZLIB)
	testing.expect_value(t, major, u16(4))
}
