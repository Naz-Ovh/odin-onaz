mod common;
mod counting_alloc;
mod fixtures;
mod rows_abi;
mod rows_rpc;
mod rows_tx;
mod rows_types;

use common::{Mode, RowDef, RowResult};
use fixtures::{init_fixtures, Ctx};
use std::fmt::Write as _;

#[global_allocator]
static ALLOCATOR: counting_alloc::CountingAllocator = counting_alloc::CountingAllocator;

#[cfg(feature = "fast")]
const IMPL_NAME: &str = "alloy-fast";
#[cfg(not(feature = "fast"))]
const IMPL_NAME: &str = "alloy-default";

#[cfg(feature = "fast")]
const CRYPTO_BACKEND: &str = "secp256k1 crate; keccak asm-keccak";
#[cfg(not(feature = "fast"))]
const CRYPTO_BACKEND: &str = "k256 crate; keccak RustCrypto sha3";

static ROW_TABLE: &[RowDef] = &[
    RowDef { id: "keccak_32", iters: 20000, alloc_n: 100, run: rows_types::row_keccak_32 },
    RowDef { id: "keccak_68", iters: 20000, alloc_n: 100, run: rows_types::row_keccak_68 },
    RowDef { id: "keccak_4096", iters: 500, alloc_n: 20, run: rows_types::row_keccak_4096 },
    RowDef { id: "address_parse_lower", iters: 50000, alloc_n: 100, run: rows_types::row_address_parse_lower },
    RowDef { id: "address_parse_checksum", iters: 5000, alloc_n: 100, run: rows_types::row_address_parse_checksum },
    RowDef { id: "address_checksum_write", iters: 5000, alloc_n: 100, run: rows_types::row_address_checksum_write },
    RowDef { id: "u256_dec_read", iters: 50000, alloc_n: 100, run: rows_types::row_u256_dec_read },
    RowDef { id: "u256_hex_read", iters: 50000, alloc_n: 100, run: rows_types::row_u256_hex_read },
    RowDef { id: "u256_dec_write", iters: 20000, alloc_n: 100, run: rows_types::row_u256_dec_write },
    RowDef { id: "u256_hex_write", iters: 20000, alloc_n: 100, run: rows_types::row_u256_hex_write },
    RowDef { id: "erc20_encode_static", iters: 20000, alloc_n: 100, run: rows_abi::row_erc20_encode_static },
    RowDef { id: "erc20_encode_generated", iters: 20000, alloc_n: 100, run: rows_abi::row_erc20_encode_generated },
    RowDef { id: "erc20_encode_dynamic", iters: 5000, alloc_n: 100, run: rows_abi::row_erc20_encode_dynamic },
    RowDef { id: "erc20_decode_static", iters: 20000, alloc_n: 100, run: rows_abi::row_erc20_decode_static },
    RowDef { id: "erc20_decode_direct", iters: 20000, alloc_n: 100, run: rows_abi::row_erc20_decode_direct },
    RowDef { id: "erc20_decode_dynamic", iters: 5000, alloc_n: 100, run: rows_abi::row_erc20_decode_dynamic },
    RowDef { id: "tuple_array_encode", iters: 2000, alloc_n: 50, run: rows_abi::row_tuple_array_encode },
    RowDef { id: "tuple_array_decode", iters: 2000, alloc_n: 50, run: rows_abi::row_tuple_array_decode },
    RowDef { id: "tx1559_encode", iters: 5000, alloc_n: 20, run: rows_tx::row_tx1559_encode },
    RowDef { id: "tx1559_decode", iters: 2000, alloc_n: 10, run: rows_tx::row_tx1559_decode },
    RowDef { id: "tx1559_hash", iters: 2000, alloc_n: 20, run: rows_tx::row_tx1559_hash },
    RowDef { id: "tx7702_encode", iters: 2000, alloc_n: 20, run: rows_tx::row_tx7702_encode },
    RowDef { id: "eip712_permit_hash", iters: 1000, alloc_n: 10, run: rows_tx::row_eip712_permit_hash },
    RowDef { id: "eip712_mail_hash", iters: 1000, alloc_n: 10, run: rows_tx::row_eip712_mail_hash },
    RowDef { id: "secp256k1_sign", iters: 200, alloc_n: 10, run: rows_tx::row_secp_sign },
    RowDef { id: "secp256k1_recover", iters: 100, alloc_n: 10, run: rows_tx::row_secp_recover },
    RowDef { id: "rpc_logs_1", iters: 1000, alloc_n: 100, run: rows_rpc::row_rpc_logs_1 },
    RowDef { id: "rpc_logs_1000", iters: 10, alloc_n: 3, run: rows_rpc::row_rpc_logs_1000 },
    RowDef { id: "rpc_logs_4000", iters: 3, alloc_n: 1, run: rows_rpc::row_rpc_logs_4000 },
    RowDef { id: "rpc_receipt", iters: 500, alloc_n: 10, run: rows_rpc::row_rpc_receipt },
    RowDef { id: "rpc_block", iters: 500, alloc_n: 10, run: rows_rpc::row_rpc_block },
    RowDef { id: "rpc_get_balance_request", iters: 10000, alloc_n: 100, run: rows_rpc::row_rpc_get_balance_request },
    RowDef { id: "userop_v08_hash", iters: 1, alloc_n: 1, run: na_row },
];

fn na_row(_ctx: &mut Ctx, _mode: Mode, _iters: usize) -> u64 {
    0
}

fn is_na(id: &str) -> bool {
    id == "userop_v08_hash"
}

fn print_results(results: &[RowResult], verify_only: bool) {
    let mut out = String::new();
    let _ = write!(out, "{{\"impl\":\"{}\",\"backend\":\"{}\",\"rows\":{{", IMPL_NAME, CRYPTO_BACKEND);
    for (i, r) in results.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        let _ = write!(out, "\"{}\":", r.id);
        if r.na {
            out.push_str("{\"na\":true}");
            continue;
        }
        let _ = write!(out, "{{\"checksum\":\"{:016x}\"", r.checksum);
        if !verify_only {
            let _ = write!(out, ",\"ns\":{:.3}", r.ns);
            if r.cpu_ns >= 0.0 {
                let _ = write!(out, ",\"cpu_ns\":{:.3}", r.cpu_ns);
            } else {
                out.push_str(",\"cpu_ns\":null");
            }
            if r.allocs >= 0.0 {
                let _ = write!(out, ",\"allocs\":{:.3},\"bytes\":{:.1},\"peak\":{}", r.allocs, r.bytes, r.peak);
            } else {
                out.push_str(",\"allocs\":null,\"bytes\":null,\"peak\":null");
            }
        }
        out.push('}');
    }
    out.push_str("}}");
    println!("@@ALLOY {}", out);
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let verify_only = args.iter().skip(1).any(|a| a == "--verify-only");
    let mut ctx = init_fixtures(!verify_only);
    let mut results: Vec<RowResult> = ROW_TABLE
        .iter()
        .map(|d| RowResult {
            id: d.id,
            na: is_na(d.id),
            checksum: 0,
            ns: 0.0,
            cpu_ns: -1.0,
            allocs: -1.0,
            bytes: 0.0,
            peak: 0,
        })
        .collect();
    for (r, d) in results.iter_mut().zip(ROW_TABLE.iter()) {
        if !r.na {
            r.checksum = (d.run)(&mut ctx, Mode::Verify, 1);
        }
    }
    if !verify_only {
        for (r, d) in results.iter_mut().zip(ROW_TABLE.iter()) {
            if r.na {
                continue;
            }
            let (ns, cpu) = common::measure_loop(d.run, &mut ctx, d.iters);
            r.ns = ns;
            r.cpu_ns = cpu.unwrap_or(-1.0);
            let stats = counting_alloc::measure(d.alloc_n, |n| (d.run)(&mut ctx, Mode::Loop, n));
            assert_eq!(stats.remaining, 0, "leaked bytes in {}", d.id);
            r.allocs = stats.allocs as f64 / d.alloc_n as f64;
            r.bytes = stats.bytes as f64 / d.alloc_n as f64;
            r.peak = stats.peak;
        }
    }
    print_results(&results, verify_only);
}
