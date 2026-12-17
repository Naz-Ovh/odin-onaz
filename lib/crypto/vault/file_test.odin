package vault

import "core:os"
import "core:testing"

@(test)
test_load_file_rejects_oversize :: proc(t: ^testing.T) {
	dir, err := os.make_directory_temp("", "onaz-vault-*", context.allocator)
	testing.expect(t, err == nil)
	if err != nil { return }
	defer delete(dir)
	defer _ = os.remove(dir)
	path, alloc_err := os.join_path({dir, "big"}, context.allocator)
	testing.expect(t, alloc_err == nil)
	if alloc_err != nil { return }
	defer delete(path)
	defer _ = os.remove(path)
	big := make([]u8, MAX_BLOB_FILE_BYTES + 1)
	defer delete(big)
	_ = os.write_entire_file(path, big)
	_, load_err := load_file(path)
	testing.expect_value(t, load_err, .Invalid_Params)
}

@(test)
test_file_round_trip :: proc(t: ^testing.T) {
	dir, err := os.make_directory_temp("", "onaz-vault-*", context.allocator)
	testing.expect(t, err == nil)
	if err != nil { return }
	defer delete(dir)
	defer _ = os.remove(dir)
	path, alloc_err := os.join_path({dir, "vault"}, context.allocator)
	testing.expect(t, alloc_err == nil)
	if alloc_err != nil { return }
	defer delete(path)
	defer _ = os.remove(path)
	input := []u8{1, 2, 3, 4}
	testing.expect_value(t, save_file(path, input), .None)
	input2 := []u8{5, 6}
	testing.expect_value(t, save_file(path, input2), .None)
	output, load_err := load_file(path)
	testing.expect_value(t, load_err, .None)
	if load_err == .None {
		defer delete(output)
		testing.expect_value(t, string(output), string(input2))
	}
}
