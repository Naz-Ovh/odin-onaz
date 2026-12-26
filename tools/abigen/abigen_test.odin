package main

import "core:os"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"

@(private)
read_fixture :: proc(name: string, allocator := context.allocator) -> ([]u8, bool) {
	dirs := [3]string{
		"tools/abigen/testdata/",
		"testdata/",
		"packages/onaz/tools/abigen/testdata/",
	}
	for dir in dirs {
		path := strings.concatenate([]string{dir, name}, context.temp_allocator)
		data, err := os.read_entire_file(path, allocator)
		if err == nil {
			return data, true
		}
	}
	return nil, false
}

@(private)
generate_fixture :: proc(t: ^testing.T, abi_name, package_name: string, allocator := context.allocator) -> (string, bool) {
	raw, ok := read_fixture(abi_name, allocator)
	testing.expect(t, ok, "fixture not found")
	if !ok {
		return "", false
	}
	defer delete(raw, allocator)
	got, err := generate_odin(raw, package_name, "", allocator)
	testing.expect_value(t, err, abi.Error.None)
	if err != .None {
		return "", false
	}
	return got, true
}

@(private)
check_golden :: proc(t: ^testing.T, abi_name, golden_name, package_name: string) {
	got, ok := generate_fixture(t, abi_name, package_name)
	if !ok {
		return
	}
	defer delete(got)
	want_bytes, found := read_fixture(golden_name)
	testing.expect(t, found, "golden fixture not found")
	if !found {
		return
	}
	defer delete(want_bytes)
	want := string(want_bytes)
	testing.expect_value(t, len(got), len(want))
	testing.expect(t, got == want, "generated output differs from golden file")
	testing.expect(t, !strings.contains(got, "Abi_Value"))
	testing.expect(t, !strings.contains(got, "parse_types"))
}

@(test)
test_erc20_golden :: proc(t: ^testing.T) {
	check_golden(t, "erc20.abi.json", "erc20_gen.odin.golden", "erc20")
}

@(test)
test_erc721_golden :: proc(t: ^testing.T) {
	check_golden(t, "erc721.abi.json", "erc721_gen.odin.golden", "erc721")
}

@(test)
test_tricky_golden :: proc(t: ^testing.T) {
	check_golden(t, "tricky.abi.json", "tricky_gen.odin.golden", "tricky")
}

@(test)
test_clash_golden :: proc(t: ^testing.T) {
	raw, ok := read_fixture("clash.abi.json")
	testing.expect(t, ok, "fixture not found")
	if !ok {
		return
	}
	defer delete(raw)
	got, gerr := generate_odin(raw, "staticgen", "", context.allocator)
	testing.expect_value(t, gerr, abi.Error.None)
	if gerr != .None {
		return
	}
	defer delete(got)
	want_bytes, found := read_fixture("clash_gen.odin.golden")
	testing.expect(t, found, "golden fixture not found")
	if !found {
		return
	}
	defer delete(want_bytes)
	testing.expect(t, got == string(want_bytes), "generated output differs from golden file")
}

@(test)
test_static_all_golden :: proc(t: ^testing.T) {
	raw, ok := read_fixture("static_all.abi.json")
	testing.expect(t, ok, "fixture not found")
	if !ok {
		return
	}
	defer delete(raw)
	got, gerr := generate_odin(raw, "staticgen", "Static", context.allocator)
	testing.expect_value(t, gerr, abi.Error.None)
	if gerr != .None {
		return
	}
	defer delete(got)
	want_bytes, found := read_fixture("static_all_gen.odin.golden")
	testing.expect(t, found, "golden fixture not found")
	if !found {
		return
	}
	defer delete(want_bytes)
	testing.expect(t, got == string(want_bytes), "generated output differs from golden file")
	testing.expect(t, !strings.contains(got, "abi.encode_call("))
	testing.expect(t, !strings.contains(got, "_to_abi_"))
	testing.expect(t, !strings.contains(got, "_free_borrowed_"))
}

@(test)
test_dynamic_all_golden :: proc(t: ^testing.T) {
	raw, ok := read_fixture("dynamic_all.abi.json")
	testing.expect(t, ok, "fixture not found")
	if !ok {
		return
	}
	defer delete(raw)
	got, gerr := generate_odin(raw, "staticgen", "Dyn", context.allocator)
	testing.expect_value(t, gerr, abi.Error.None)
	if gerr != .None {
		return
	}
	defer delete(got)
	want_bytes, found := read_fixture("dynamic_gen.odin.golden")
	testing.expect(t, found, "golden fixture not found")
	if !found {
		return
	}
	defer delete(want_bytes)
	testing.expect(t, got == string(want_bytes), "generated output differs from golden file")
	testing.expect(t, !strings.contains(got, "abi.encode_call("))
	testing.expect(t, !strings.contains(got, "_to_abi_"))
	testing.expect(t, !strings.contains(got, "_free_borrowed_"))
}

@(test)
test_decode_all_golden :: proc(t: ^testing.T) {
	raw, ok := read_fixture("decode_all.abi.json")
	testing.expect(t, ok, "fixture not found")
	if !ok {
		return
	}
	defer delete(raw)
	got, gerr := generate_odin(raw, "staticgen", "Dec", context.allocator)
	testing.expect_value(t, gerr, abi.Error.None)
	if gerr != .None {
		return
	}
	defer delete(got)
	want_bytes, found := read_fixture("decode_gen.odin.golden")
	testing.expect(t, found, "golden fixture not found")
	if !found {
		return
	}
	defer delete(want_bytes)
	testing.expect(t, got == string(want_bytes), "generated output differs from golden file")
	testing.expect(t, !strings.contains(got, "Abi_Value"))
	testing.expect(t, !strings.contains(got, "parse_types"))
	testing.expect(t, strings.contains(got, "abi.word_reader_"))
}

@(test)
test_events_all_golden :: proc(t: ^testing.T) {
	raw, ok := read_fixture("events_all.abi.json")
	testing.expect(t, ok, "fixture not found")
	if !ok {
		return
	}
	defer delete(raw)
	got, gerr := generate_odin(raw, "staticgen", "Ev", context.allocator)
	testing.expect_value(t, gerr, abi.Error.None)
	if gerr != .None {
		return
	}
	defer delete(got)
	want_bytes, found := read_fixture("events_gen.odin.golden")
	testing.expect(t, found, "golden fixture not found")
	if !found {
		return
	}
	defer delete(want_bytes)
	testing.expect(t, got == string(want_bytes), "generated output differs from golden file")
	testing.expect(t, !strings.contains(got, "Abi_Value"))
	testing.expect(t, !strings.contains(got, "parse_types"))
	testing.expect(t, strings.contains(got, "abi.word_reader_"))
}

@(test)
test_deterministic_output :: proc(t: ^testing.T) {
	first, ok1 := generate_fixture(t, "tricky.abi.json", "tricky")
	if !ok1 {
		return
	}
	defer delete(first)
	second, ok2 := generate_fixture(t, "tricky.abi.json", "tricky")
	if !ok2 {
		return
	}
	defer delete(second)
	testing.expect(t, first == second, "two runs produced different bytes")
}

@(test)
test_foundry_artifact_object :: proc(t: ^testing.T) {
	raw, found := read_fixture("erc20.abi.json")
	testing.expect(t, found, "fixture not found")
	if !found {
		return
	}
	defer delete(raw)
	artifact := strings.concatenate([]string{`{"abi":`, string(raw), `,"bytecode":"0x6000"}`}, context.allocator)
	defer delete(artifact)
	got, gerr := generate_odin(transmute([]u8)artifact, "erc20", "", context.allocator)
	testing.expect_value(t, gerr, abi.Error.None)
	if gerr != .None {
		return
	}
	defer delete(got)
	golden_bytes, ok := read_fixture("erc20_gen.odin.golden")
	testing.expect(t, ok, "golden fixture not found")
	if !ok {
		return
	}
	defer delete(golden_bytes)
	testing.expect(t, got == string(golden_bytes), "artifact ABI did not match array ABI")
}

@(test)
test_prefix_names :: proc(t: ^testing.T) {
	raw, found := read_fixture("erc20.abi.json")
	testing.expect(t, found, "fixture not found")
	if !found {
		return
	}
	defer delete(raw)
	got, gerr := generate_odin(raw, "erc20", "Token", context.allocator)
	testing.expect_value(t, gerr, abi.Error.None)
	if gerr != .None {
		return
	}
	defer delete(got)
	testing.expect(t, strings.contains(got, "Token_TRANSFER_SELECTOR ::"))
	testing.expect(t, strings.contains(got, "Token_transfer_encode :: proc("))
	testing.expect(t, strings.contains(got, "Token_Transfer_Event :: struct"))
	testing.expect(t, strings.contains(got, "Token_Transfer_decode :: proc("))
	testing.expect(t, strings.contains(got, "token_abigen_destroy_"))
	testing.expect(t, !strings.contains(got, "parse_types"))
	testing.expect(t, !strings.contains(got, "Abi_Value"))
}

@(test)
test_tricky_features :: proc(t: ^testing.T) {
	got, ok := generate_fixture(t, "tricky.abi.json", "tricky")
	if !ok {
		return
	}
	defer delete(got)
	// Overloads are numbered in canonical-signature order.
	testing.expect(t, strings.contains(got, "over_0_encode :: proc(s: string, flags: []bool"))
	testing.expect(t, strings.contains(got, "over_1_encode :: proc(x: types.U256"))
	// Tuples, nested arrays and fixed arrays preserve structure.
	testing.expect(t, strings.contains(got, "Process_Order_Tuple :: struct"))
	testing.expect(t, strings.contains(got, "amounts: []types.U256,"))
	testing.expect(t, strings.contains(got, "matrix_: [][2]types.U256"))
	testing.expect(t, strings.contains(got, "labels: [2]string"))
	// Indexed dynamic and multi-word static event inputs are topic hashes.
	testing.expect(t, strings.contains(got, "memo: [32]u8,"))
	testing.expect(t, strings.contains(got, "pair: [32]u8,"))
	// Custom error wrapper carries the selector check.
	testing.expect(t, strings.contains(got, "INSUFFICIENT_BALANCE_SELECTOR ::"))
	testing.expect(t, strings.contains(got, "Insufficient_Balance_decode :: proc("))
}
