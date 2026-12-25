package bench_rpc

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:time"
import types "onaz:chain/evm/types"
import rpc "onaz:chain/evm/rpc"

RES_LOGS1_ITERS :: 1000
RES_LOGS1000_ITERS :: 10
RES_LOGS4000_ITERS :: 4
RES_RECEIPT_ITERS :: 1000
RES_BLOCK_ITERS :: 1000
RES_BALANCE_ITERS :: 20000

RES_LOGS1_ALLOC_ITERS :: 200
RES_LOGS1000_ALLOC_ITERS :: 20
RES_LOGS4000_ALLOC_ITERS :: 5
RES_RECEIPT_ALLOC_ITERS :: 200
RES_BLOCK_ALLOC_ITERS :: 200
RES_BALANCE_ALLOC_ITERS :: 500

RES_LOGS1_RESPONSE: string
RES_LOGS1000_RESPONSE: string
RES_LOGS4000_RESPONSE: string
RES_RECEIPT_RESPONSE: string
RES_BLOCK_RESPONSE: string

RES_EXPECTED: [Num_Workloads]u64

@(private)
res_log_json :: proc() -> string {
	b := strings.builder_make()
	strings.write_string(&b, `{"address":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","topics":["0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","0xbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"],"data":"0x`)
	for _ in 0 ..< 64 {
		strings.write_string(&b, "ab")
	}
	strings.write_string(&b, `","blockNumber":"0x10","blockHash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","transactionHash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","transactionIndex":"0x1","logIndex":"0x0","removed":false}`)
	return strings.to_string(b)
}

@(private)
res_logs_array :: proc(count: int, one: string) -> string {
	b := strings.builder_make()
	strings.write_byte(&b, '[')
	for i in 0 ..< count {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, one)
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

@(private)
res_response :: proc(result_json: string) -> string {
	b := strings.builder_make()
	strings.write_string(&b, `{"jsonrpc":"2.0","id":1,"result":`)
	strings.write_string(&b, result_json)
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
res_tx_json :: proc() -> string {
	b := strings.builder_make()
	strings.write_string(&b, `{"blockHash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","blockNumber":"0x10","from":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","gas":"0x5208","gasPrice":"0x3b9aca00","hash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","input":"0xa9059cbb","nonce":"0x2a","to":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","transactionIndex":"0x0","value":"0xde0b6b3a7640000","type":"0x2","maxFeePerGas":"0x77359400","maxPriorityFeePerGas":"0x3b9aca00","chainId":"0x1"}`)
	return strings.to_string(b)
}

@(private)
res_receipt_result :: proc(one_log: string) -> string {
	b := strings.builder_make()
	strings.write_string(&b, `{"transactionHash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","transactionIndex":"0x1","from":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","cumulativeGasUsed":"0x5208","gasUsed":"0x5208","blockHash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","blockNumber":"0x10","to":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","contractAddress":null,"effectiveGasPrice":"0x3b9aca00","status":"0x1","type":"0x2","logs":`)
	strings.write_string(&b, res_logs_array(4, one_log))
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
res_block_result :: proc(tx: string) -> string {
	b := strings.builder_make()
	strings.write_string(&b, `{"parentHash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","timestamp":"0x66f0c0a0","gasLimit":"0x1c9c380","gasUsed":"0x5208","miner":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","number":"0x10","hash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","baseFeePerGas":"0x3b9aca00","transactions":[`)
	strings.write_string(&b, tx)
	strings.write_string(&b, `]}`)
	return strings.to_string(b)
}

// init_result_fixtures builds the large result fixtures once before timing.
init_result_fixtures :: proc() {
	one := res_log_json()
	RES_LOGS1_RESPONSE = res_response(res_logs_array(1, one))
	RES_LOGS1000_RESPONSE = res_response(res_logs_array(1000, one))
	RES_LOGS4000_RESPONSE = res_response(res_logs_array(4000, one))
	RES_RECEIPT_RESPONSE = res_response(res_receipt_result(one))
	RES_BLOCK_RESPONSE = res_response(res_block_result(res_tx_json()))

	// Preflight expected sinks through the public client API.
	c1 := rpc.client_init(rpc.Mock_Transport{entries = []rpc.Mock_Entry{{method = "eth_getLogs", response = RES_LOGS1_RESPONSE}}})
	defer rpc.client_destroy(&c1)
	s1, _ := res_call_logs(&c1, context.allocator)
	RES_EXPECTED[int(Workload_Id.Logs_1)] = s1
	c1000 := rpc.client_init(rpc.Mock_Transport{entries = []rpc.Mock_Entry{{method = "eth_getLogs", response = RES_LOGS1000_RESPONSE}}})
	defer rpc.client_destroy(&c1000)
	s1000, _ := res_call_logs(&c1000, context.allocator)
	RES_EXPECTED[int(Workload_Id.Logs_1000)] = s1000
	c4000 := rpc.client_init(rpc.Mock_Transport{entries = []rpc.Mock_Entry{{method = "eth_getLogs", response = RES_LOGS4000_RESPONSE}}})
	defer rpc.client_destroy(&c4000)
	s4000, _ := res_call_logs(&c4000, context.allocator)
	RES_EXPECTED[int(Workload_Id.Logs_4000)] = s4000
	cr := rpc.client_init(rpc.Mock_Transport{entries = []rpc.Mock_Entry{{method = "eth_getTransactionReceipt", response = RES_RECEIPT_RESPONSE}}})
	defer rpc.client_destroy(&cr)
	sr, _ := res_call_receipt(&cr, context.allocator)
	RES_EXPECTED[int(Workload_Id.Receipt_Client)] = sr
	cb := rpc.client_init(rpc.Mock_Transport{entries = []rpc.Mock_Entry{{method = "eth_getBlockByNumber", response = RES_BLOCK_RESPONSE}}})
	defer rpc.client_destroy(&cb)
	sb, _ := res_call_block(&cb, context.allocator)
	RES_EXPECTED[int(Workload_Id.Block_Client)] = sb
	cbal := rpc.client_init(rpc.Mock_Transport{entries = []rpc.Mock_Entry{{method = "eth_getBalance", response = BALANCE_RESPONSE}}})
	defer rpc.client_destroy(&cbal)
	sbal, _ := res_call_balance(&cbal, context.allocator)
	RES_EXPECTED[int(Workload_Id.Balance_Client)] = sbal
}

@(private, require_results)
res_call_logs :: proc(c: ^rpc.Client, allocator: runtime.Allocator) -> (u64, bool) {
	logs, err := rpc.get_logs(c, rpc.Log_Filter{}, allocator)
	if err != nil {
		rpc.error_destroy(&err, allocator)
		return 0, false
	}
	sink: u64
	for l in logs {
		sink += u64(l.address[0]) + u64(len(l.topics)) + u64(len(l.data))
	}
	rpc.logs_destroy(&logs, allocator)
	return sink, true
}

@(private, require_results)
res_call_receipt :: proc(c: ^rpc.Client, allocator: runtime.Allocator) -> (u64, bool) {
	mr, err := rpc.get_transaction_receipt(c, types.Hash{}, allocator)
	if err != nil {
		rpc.error_destroy(&err, allocator)
		return 0, false
	}
	r, ok := mr.?
	if !ok {
		return 0, false
	}
	sink := r.gas_used + u64(len(r.logs))
	rpc.receipt_destroy(&r, allocator)
	return sink, true
}

@(private, require_results)
res_call_block :: proc(c: ^rpc.Client, allocator: runtime.Allocator) -> (u64, bool) {
	mb, err := rpc.get_block_by_number(c, rpc.Block_Tag_Name.Latest, false, allocator)
	if err != nil {
		rpc.error_destroy(&err, allocator)
		return 0, false
	}
	b, ok := mb.?
	if !ok {
		return 0, false
	}
	sink := b.timestamp + u64(len(b.transactions))
	rpc.block_header_destroy(&b, allocator)
	return sink, true
}

@(private, require_results)
res_call_balance :: proc(c: ^rpc.Client, allocator: runtime.Allocator) -> (u64, bool) {
	v, err := rpc.get_balance(c, BALANCE_ADDR, rpc.Block_Tag_Name.Latest, allocator)
	if err != nil {
		rpc.error_destroy(&err, allocator)
		return 0, false
	}
	return word_sink(0, v), true
}

@(private, require_results)
res_logs_row :: proc(
	id: Workload_Id,
	label: string,
	response: string,
	iters, warm: int,
) -> Timing_Result {
	c := rpc.client_init(rpc.Mock_Transport{entries = []rpc.Mock_Entry{{method = "eth_getLogs", response = response}}})
	defer rpc.client_destroy(&c)
	sink: u64
	for _ in 0 ..< warm {
		s, ok := res_call_logs(&c, context.allocator)
		assert(ok)
		sink += s
	}
	wall0 := time.tick_now()
	cpu0, cpu0_ok := self_cpu_seconds()
	for _ in 0 ..< iters {
		s, ok := res_call_logs(&c, context.allocator)
		assert(ok)
		sink += s
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu1, cpu1_ok := self_cpu_seconds()
	cpu_s: f64
	cpu_ok := cpu0_ok && cpu1_ok
	if cpu_ok {
		cpu_s = cpu1 - cpu0
	}
	want := RES_EXPECTED[int(id)] * u64(iters + warm)
	assert(sink == want, "bench_rpc: result row sink mismatch")
	return finish_timing(id, label, iters, 0, sink, wall_s, cpu_s, cpu_ok)
}

bench_logs_1 :: proc() -> Timing_Result {
	return res_logs_row(.Logs_1, "logs_1_client", RES_LOGS1_RESPONSE, RES_LOGS1_ITERS, 250)
}
bench_logs_1000 :: proc() -> Timing_Result {
	return res_logs_row(.Logs_1000, "logs_1000_client", RES_LOGS1000_RESPONSE, RES_LOGS1000_ITERS, 2)
}
bench_logs_4000 :: proc() -> Timing_Result {
	return res_logs_row(.Logs_4000, "logs_4000_client", RES_LOGS4000_RESPONSE, RES_LOGS4000_ITERS, 1)
}

@(private, require_results)
res_simple_timing :: proc(
	id: Workload_Id,
	label: string,
	method: string,
	response: string,
	iters, warm: int,
) -> Timing_Result {
	c := rpc.client_init(rpc.Mock_Transport{entries = []rpc.Mock_Entry{{method = method, response = response}}})
	defer rpc.client_destroy(&c)
	call :: proc(id: Workload_Id, c: ^rpc.Client, allocator: runtime.Allocator) -> (u64, bool) {
		switch id {
		case .Receipt_Client: return res_call_receipt(c, allocator)
		case .Block_Client: return res_call_block(c, allocator)
		case .Balance_Client: return res_call_balance(c, allocator)
		case .Full_Round_Trip, .Round_Trip_OneShot, .Begin_Builder, .Complete_Only,
			.Decode_Only, .Batch16_Round_Trip, .Logs_1, .Logs_1000, .Logs_4000:
			return 0, false
		}
		return 0, false
	}
	sink: u64
	for _ in 0 ..< warm {
		s, ok := call(id, &c, context.allocator)
		assert(ok)
		sink += s
	}
	wall0 := time.tick_now()
	cpu0, cpu0_ok := self_cpu_seconds()
	for _ in 0 ..< iters {
		s, ok := call(id, &c, context.allocator)
		assert(ok)
		sink += s
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu1, cpu1_ok := self_cpu_seconds()
	cpu_s: f64
	cpu_ok := cpu0_ok && cpu1_ok
	if cpu_ok {
		cpu_s = cpu1 - cpu0
	}
	want := RES_EXPECTED[int(id)] * u64(iters + warm)
	assert(sink == want, "bench_rpc: result row sink mismatch")
	return finish_timing(id, label, iters, 0, sink, wall_s, cpu_s, cpu_ok)
}

bench_receipt_client :: proc() -> Timing_Result {
	return res_simple_timing(.Receipt_Client, "receipt_client", "eth_getTransactionReceipt", RES_RECEIPT_RESPONSE, RES_RECEIPT_ITERS, 250)
}
bench_block_client :: proc() -> Timing_Result {
	return res_simple_timing(.Block_Client, "block_client", "eth_getBlockByNumber", RES_BLOCK_RESPONSE, RES_BLOCK_ITERS, 250)
}
bench_balance_client :: proc() -> Timing_Result {
	return res_simple_timing(.Balance_Client, "balance_client", "eth_getBalance", BALANCE_RESPONSE, RES_BALANCE_ITERS, 5000)
}

@(private, require_results)
res_alloc_logs :: proc(id: Workload_Id, label: string, response: string, iters: int) -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)
	c := rpc.client_init(rpc.Mock_Transport{entries = []rpc.Mock_Entry{{method = "eth_getLogs", response = response}}}, ta)
	sink: u64
	for _ in 0 ..< iters {
		s, ok := res_call_logs(&c, ta)
		assert(ok)
		sink += s
	}
	rpc.client_destroy(&c)
	assert(sink == RES_EXPECTED[int(id)] * u64(iters))
	return finish_alloc(id, label, &track, iters, sink)
}

alloc_logs_1 :: proc() -> Alloc_Result {
	return res_alloc_logs(.Logs_1, "logs_1_client", RES_LOGS1_RESPONSE, RES_LOGS1_ALLOC_ITERS)
}
alloc_logs_1000 :: proc() -> Alloc_Result {
	return res_alloc_logs(.Logs_1000, "logs_1000_client", RES_LOGS1000_RESPONSE, RES_LOGS1000_ALLOC_ITERS)
}
alloc_logs_4000 :: proc() -> Alloc_Result {
	return res_alloc_logs(.Logs_4000, "logs_4000_client", RES_LOGS4000_RESPONSE, RES_LOGS4000_ALLOC_ITERS)
}

@(private, require_results)
res_alloc_simple :: proc(id: Workload_Id, label: string, method, response: string, iters: int) -> Alloc_Result {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	mem.tracking_allocator_reset(&track)
	c := rpc.client_init(rpc.Mock_Transport{entries = []rpc.Mock_Entry{{method = method, response = response}}}, ta)
	sink: u64
	for _ in 0 ..< iters {
		s: u64
		ok: bool
		ok = true
		switch id {
		case .Receipt_Client: s, ok = res_call_receipt(&c, ta)
		case .Block_Client: s, ok = res_call_block(&c, ta)
		case .Balance_Client: s, ok = res_call_balance(&c, ta)
		case .Full_Round_Trip, .Round_Trip_OneShot, .Begin_Builder, .Complete_Only,
			.Decode_Only, .Batch16_Round_Trip, .Logs_1, .Logs_1000, .Logs_4000:
			ok = false
		}
		assert(ok)
		sink += s
	}
	rpc.client_destroy(&c)
	assert(sink == RES_EXPECTED[int(id)] * u64(iters))
	return finish_alloc(id, label, &track, iters, sink)
}

alloc_receipt_client :: proc() -> Alloc_Result {
	return res_alloc_simple(.Receipt_Client, "receipt_client", "eth_getTransactionReceipt", RES_RECEIPT_RESPONSE, RES_RECEIPT_ALLOC_ITERS)
}
alloc_block_client :: proc() -> Alloc_Result {
	return res_alloc_simple(.Block_Client, "block_client", "eth_getBlockByNumber", RES_BLOCK_RESPONSE, RES_BLOCK_ALLOC_ITERS)
}
alloc_balance_client :: proc() -> Alloc_Result {
	return res_alloc_simple(.Balance_Client, "balance_client", "eth_getBalance", BALANCE_RESPONSE, RES_BALANCE_ALLOC_ITERS)
}
