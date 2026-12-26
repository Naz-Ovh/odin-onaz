import * as ox from "ox";
import { UserOperation } from "ox/erc4337";
const { Block, Json, Log, RpcRequest, RpcResponse, TransactionReceipt } = ox;
import {
	FNV_OFFSET,
	LOOP,
	VERIFY,
	consumeBig,
	consumeStr,
	fnvBytes,
	fnvHex,
	fnvStr,
	fnvU64,
	fnvU8,
	hexToBytes,
} from "./util.mjs";

function present(v) {
	return v !== null && v !== undefined;
}

function feedOptU64(h, v) {
	if (present(v)) return fnvU64(fnvU8(h, 1), BigInt(v));
	return fnvU8(h, 0);
}

function feedOptHash(h, v) {
	if (present(v)) return fnvHex(fnvU8(h, 1), v);
	return fnvU8(h, 0);
}

function feedOptAddr(h, v) {
	if (present(v)) return fnvHex(fnvU8(h, 1), v);
	return fnvU8(h, 0);
}

function feedLog(h, l) {
	h = fnvBytes(h, hexToBytes(l.address));
	h = fnvU64(h, l.topics.length);
	for (const t of l.topics) h = fnvHex(h, t);
	const data = hexToBytes(l.data);
	h = fnvU64(h, data.length);
	h = fnvBytes(h, data);
	h = feedOptU64(h, l.blockNumber);
	h = feedOptHash(h, l.blockHash);
	h = feedOptHash(h, l.transactionHash);
	h = feedOptU64(h, l.transactionIndex);
	h = feedOptU64(h, l.logIndex);
	h = fnvU8(h, l.removed ? 1 : 0);
	return h;
}

function consumeLog(sink, l) {
	sink = consumeStr(sink, l.address);
	if (present(l.logIndex)) sink = consumeBig(sink, l.logIndex);
	sink = (sink ^ l.data.length) | 0;
	return sink;
}

function logsRow(f, raw, mode, iters) {
	if (mode === VERIFY) {
		const parsed = JSON.parse(raw);
		const result = RpcResponse.parse(parsed);
		let h = FNV_OFFSET;
		for (const rpcLog of result) h = feedLog(h, Log.fromRpc(rpcLog));
		return h;
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		const parsed = JSON.parse(raw);
		const result = RpcResponse.parse(parsed);
		sink = (sink ^ result.length) | 0;
		// Every library decodes every log; reading only two would skip the work.
		const logs = result.map((rpcLog) => Log.fromRpc(rpcLog));
		if (logs.length > 0) {
			sink = consumeLog(sink, logs[0]);
			sink = consumeLog(sink, logs[logs.length - 1]);
		}
	}
	return sink;
}

export function row_rpc_logs_1(f, mode, iters) { return logsRow(f, f.rpcLogs1, mode, iters); }
export function row_rpc_logs_1000(f, mode, iters) { return logsRow(f, f.rpcLogs1000, mode, iters); }
export function row_rpc_logs_4000(f, mode, iters) { return logsRow(f, f.rpcLogs4000, mode, iters); }

function typeNumber(t) {
	switch (t) {
		case "legacy": return 0;
		case "eip2930": return 1;
		case "eip1559": return 2;
		case "eip4844": return 3;
		case "eip7702": return 4;
		case "eip8141": return 6;
		default: return 0;
	}
}

function feedReceipt(h, r) {
	h = fnvHex(h, r.transactionHash);
	h = fnvU64(h, r.transactionIndex ?? 0);
	h = feedOptHash(h, r.blockHash);
	h = feedOptU64(h, r.blockNumber);
	h = fnvHex(h, r.from);
	h = feedOptAddr(h, r.to);
	h = feedOptAddr(h, r.contractAddress);
	h = fnvU64(h, r.cumulativeGasUsed);
	h = fnvU64(h, r.gasUsed);
	h = fnvU64(fnvU8(h, 1), r.effectiveGasPrice);
	h = fnvU64(fnvU8(h, 1), r.status === "success" ? 1 : 0);
	h = fnvU64(fnvU8(h, 1), typeNumber(r.type));
	h = fnvU64(h, r.logs.length);
	for (const l of r.logs) h = feedLog(h, l);
	return h;
}

export function row_rpc_receipt(f, mode, iters) {
	const raw = f.rpcReceipt;
	if (mode === VERIFY) {
		const parsed = JSON.parse(raw);
		const receipt = TransactionReceipt.fromRpc(RpcResponse.parse(parsed));
		return feedReceipt(FNV_OFFSET, receipt);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		const parsed = JSON.parse(raw);
		const r = TransactionReceipt.fromRpc(RpcResponse.parse(parsed));
		sink = consumeStr(sink, r.transactionHash);
		sink = consumeBig(sink, r.gasUsed);
		sink = (sink ^ r.logs.length) | 0;
		if (r.logs.length > 0) sink = consumeLog(sink, r.logs[0]);
	}
	return sink;
}

function feedBlock(h, b) {
	h = feedOptU64(h, b.number);
	h = feedOptHash(h, b.hash);
	h = fnvHex(h, b.parentHash);
	h = fnvU64(h, b.timestamp);
	h = fnvU64(h, b.gasLimit);
	h = fnvU64(h, b.gasUsed);
	h = feedOptU64(h, b.baseFeePerGas);
	h = fnvHex(h, b.miner);
	h = fnvU64(h, b.transactions.length);
	for (const t of b.transactions) h = fnvHex(h, t);
	return h;
}

export function row_rpc_block(f, mode, iters) {
	const raw = f.rpcBlock;
	if (mode === VERIFY) {
		const parsed = JSON.parse(raw);
		const block = Block.fromRpc(RpcResponse.parse(parsed));
		return feedBlock(FNV_OFFSET, block);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		const parsed = JSON.parse(raw);
		const b = Block.fromRpc(RpcResponse.parse(parsed));
		sink = consumeBig(sink, b.timestamp);
		sink = consumeBig(sink, b.gasUsed);
		sink = (sink ^ b.transactions.length) | 0;
		if (b.transactions.length > 0) sink = consumeStr(sink, b.transactions[0]);
	}
	return sink;
}

export function row_rpc_get_balance_request(f, mode, iters) {
	if (mode === VERIFY) {
		const req = RpcRequest.from({
			id: f.balanceId,
			method: "eth_getBalance",
			params: [f.balanceAddr, f.balanceBlock],
		});
		const canon = Json.canonicalize(req);
		if (canon !== f.balanceCanonical) throw new Error("balance request fixture mismatch");
		return fnvStr(FNV_OFFSET, canon);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		const req = RpcRequest.from({
			id: f.balanceId + (i & 7),
			method: "eth_getBalance",
			params: [f.balanceAddr, f.balanceBlock],
		});
		sink = consumeStr(sink, JSON.stringify(req));
	}
	return sink;
}

export function row_userop_v08_hash(f, mode, iters) {
	if (mode === VERIFY) {
		const h = UserOperation.hash(f.userop, f.useropOptions);
		if (h !== f.useropHash) throw new Error("userop hash fixture mismatch");
		return fnvHex(FNV_OFFSET, h);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		f.userop.nonce = 42n + BigInt(i & 7);
		sink = consumeStr(sink, UserOperation.hash(f.userop, f.useropOptions));
	}
	return sink;
}
