package bench_compare

import "core:fmt"
import "core:strings"

@(private)
ROW_TABLE := [33]Row_Def{
	{"keccak_32", 5000, 100, row_keccak_32, true},
	{"keccak_68", 10000, 100, row_keccak_68, true},
	{"keccak_4096", 200, 20, row_keccak_4096, true},
	{"address_parse_lower", 50000, 100, row_address_parse_lower, true},
	{"address_parse_checksum", 5000, 100, row_address_parse_checksum, true},
	{"address_checksum_write", 5000, 100, row_address_checksum_write, true},
	{"u256_dec_read", 50000, 100, row_u256_dec_read, true},
	{"u256_hex_read", 50000, 100, row_u256_hex_read, true},
	{"u256_dec_write", 20000, 100, row_u256_dec_write, true},
	{"u256_hex_write", 20000, 100, row_u256_hex_write, true},
	{"erc20_encode_static", 20000, 100, row_erc20_encode_static, true},
	{"erc20_encode_generated", 20000, 100, row_erc20_encode_generated, true},
	{"erc20_encode_dynamic", 5000, 100, row_erc20_encode_dynamic, true},
	{"erc20_decode_static", 20000, 100, row_erc20_decode_static, true},
	{"erc20_decode_direct", 20000, 100, row_erc20_decode_direct, true},
	{"erc20_decode_dynamic", 5000, 100, row_erc20_decode_dynamic, true},
	{"tuple_array_encode", 2000, 50, row_tuple_array_encode, true},
	{"tuple_array_decode", 2000, 50, row_tuple_array_decode, true},
	{"tx1559_encode", 5000, 20, row_tx1559_encode, true},
	{"tx1559_decode", 2000, 10, row_tx1559_decode, true},
	{"tx1559_hash", 2000, 20, row_tx1559_hash, true},
	{"tx7702_encode", 2000, 20, row_tx7702_encode, true},
	{"eip712_permit_hash", 300, 10, row_eip712_permit_hash, true},
	{"eip712_mail_hash", 300, 10, row_eip712_mail_hash, true},
	{"secp256k1_sign", 200, 10, row_secp_sign, true},
	{"secp256k1_recover", 100, 10, row_secp_recover, true},
	{"rpc_logs_1", 1000, 100, row_rpc_logs_1, true},
	{"rpc_logs_1000", 3, 3, row_rpc_logs_1000, true},
	{"rpc_logs_4000", 1, 1, row_rpc_logs_4000, true},
	{"rpc_receipt", 500, 10, row_rpc_receipt, true},
	{"rpc_block", 500, 10, row_rpc_block, true},
	{"rpc_get_balance_request", 10000, 100, row_rpc_get_balance_request, true},
	{"userop_v08_hash", 500, 100, row_userop_v08_hash, true},
}

@(private)
write_cell_f64 :: proc(b: ^strings.Builder, v: f64) {
	if v < 0 {
		strings.write_string(b, "null")
	} else {
		fmt.sbprintf(b, "%.3f", v)
	}
}

@(private)
print_results :: proc(results: []Row_Result, verify_only: bool) {
	for r in results {
		b := strings.builder_make()
		defer strings.builder_destroy(&b)
		strings.write_string(&b, `{"id":"`)
		strings.write_string(&b, r.id)
		strings.write_string(&b, `","checksum":"`)
		fmt.sbprintf(&b, "%016x", r.checksum)
		strings.write_byte(&b, '"')
		if !verify_only {
			if r.has_ns {
				strings.write_string(&b, `,"ns":`)
				write_cell_f64(&b, r.ns)
			} else {
				strings.write_string(&b, `,"ns":null`)
			}
			strings.write_string(&b, `,"cpu_ns":`)
			if r.has_cpu {
				write_cell_f64(&b, r.cpu_ns)
			} else {
				strings.write_string(&b, "null")
			}
			if r.allocs >= 0 {
				fmt.sbprintf(
					&b, `,"allocs":%.3f,"bytes":%.1f,"peak":%d`,
					r.allocs, r.bytes, r.peak,
				)
			} else {
				strings.write_string(&b, `,"allocs":null,"bytes":null,"peak":null`)
			}
		}
		strings.write_byte(&b, '}')
		fmt.printfln("@@ODIN_ROW %s", strings.to_string(b))
	}
}
main :: proc() {
	verify_only := verify_only_from_args()
	ctx: Ctx
	init_fixtures(&ctx, !verify_only)
	results := make([]Row_Result, len(ROW_TABLE))
	defer delete(results)
	for def, i in ROW_TABLE {
		results[i].id = def.id
		results[i].checksum = def.run(&ctx, .Verify, 1)
		results[i].has_ns = false
		results[i].has_cpu = false
		results[i].allocs = -1
		results[i].bytes = 0
	}
	if !verify_only {
		for def, i in ROW_TABLE {
			ns, cpu_ns, _ := measure_loop(def.run, &ctx, def.iters)
			results[i].has_ns = true
			results[i].ns = ns
			if cpu_ns >= 0 {
				results[i].has_cpu = true
				results[i].cpu_ns = cpu_ns
			}
			if def.has_alloc {
				allocs, bytes, peak := measure_alloc(def.run, &ctx, def.alloc_n)
				results[i].allocs = f64(allocs) / f64(def.alloc_n)
				results[i].bytes = f64(bytes) / f64(def.alloc_n)
				results[i].peak = peak
			}
		}
	}
	print_results(results[:], verify_only)
}
