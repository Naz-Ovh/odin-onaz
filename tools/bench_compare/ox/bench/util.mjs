import fs from "node:fs";
import * as ox from "ox";
const { AbiFunction, Address, Caches, TxEnvelopeEip1559, TxEnvelopeEip7702 } = ox;

export const POOL_N = 33000;
export const VERIFY = "verify";
export const LOOP = "loop";

export const FNV_OFFSET = 0xcbf29ce484222325n;
export const FNV_PRIME = 0x100000001b3n;
export const MASK64 = 0xffffffffffffffffn;

export function fnvBytes(h, bytes) {
	let x = h;
	for (let i = 0; i < bytes.length; i++) {
		x ^= BigInt(bytes[i]);
		x = (x * FNV_PRIME) & MASK64;
	}
	return x;
}

export function fnvStr(h, s) {
	let x = h;
	for (let i = 0; i < s.length; i++) {
		x ^= BigInt(s.charCodeAt(i) & 0xff);
		x = (x * FNV_PRIME) & MASK64;
	}
	return x;
}

export function fnvU8(h, v) {
	return fnvBytes(h, [v & 0xff]);
}

export function fnvU32(h, v) {
	let x = h;
	for (let i = 3; i >= 0; i--) x = fnvU8(x, (v >>> (i * 8)) & 0xff);
	return x;
}

export function fnvU64(h, v) {
	let x = h;
	const b = new Uint8Array(8);
	let y = BigInt(v);
	for (let i = 7; i >= 0; i--) {
		b[i] = Number(y & 0xffn);
		y >>= 8n;
	}
	return fnvBytes(x, b);
}

export function hexToBytes(hex) {
	const s = hex.startsWith("0x") || hex.startsWith("0X") ? hex.slice(2) : hex;
	const out = new Uint8Array(s.length / 2);
	for (let i = 0; i < out.length; i++) {
		out[i] = parseInt(s.slice(i * 2, i * 2 + 2), 16);
	}
	return out;
}

export function fnvHex(h, hex) {
	return fnvBytes(h, hexToBytes(hex));
}

export function fnvU256(h, big) {
	const b = new Uint8Array(32);
	let x = BigInt(big);
	for (let i = 31; i >= 0; i--) {
		b[i] = Number(x & 0xffn);
		x >>= 8n;
	}
	return fnvBytes(h, b);
}

export function fnvU256Low(h, big) {
	const v = BigInt(big) & MASK64;
	return fnvU64(h, v);
}

// Timed-loop sinks use JS numbers (not BigInt) so sink bookkeeping stays cheap.
export function consumeBytes(sink, bytes) {
	if (bytes.length === 0) return (sink ^ 0x9e3779b9) | 0;
	const a = bytes[0];
	const b = bytes[bytes.length - 1];
	const c = bytes[bytes.length >> 1];
	return (((sink ^ bytes.length ^ (a << 8) ^ (b << 16) ^ c) * 16777619) | 0);
}

export function consumeStr(sink, s) {
	if (s.length === 0) return (sink ^ 0x9e3779b9) | 0;
	return (((sink ^ s.length ^ (s.charCodeAt(0) << 8) ^ (s.charCodeAt(s.length - 1) << 16)) * 16777619) | 0);
}

export function consumeBig(sink, v) {
	const x = BigInt(v);
	return (((sink ^ Number(x & 0xffffffffn) ^ Number((x >> 64n) & 0xffffffffn)) * 16777619) | 0);
}

function parseSections(raw) {
	const out = new Map();
	let pos = 0;
	while (pos < raw.length) {
		if (!raw.startsWith("== ", pos)) throw new Error("fixtures: bad header");
		const nameStart = pos + 3;
		const nl = raw.indexOf("\n", nameStart);
		const name = raw.slice(nameStart, nl);
		const valStart = nl + 1;
		let next = raw.indexOf("\n== ", valStart);
		if (next < 0) next = raw.length;
		let valEnd = next;
		if (valEnd > valStart && raw[valEnd - 1] === "\n") valEnd--;
		out.set(name, raw.slice(valStart, valEnd));
		pos = next === raw.length ? raw.length : next + 1;
	}
	return out;
}

function sec(sections, name) {
	const v = sections.get(name);
	if (v === undefined) throw new Error("fixtures: missing " + name);
	return v;
}

function lines(s) {
	return s.split("\n");
}

function parseU256Hex(s) {
	return BigInt(s);
}

export function loadFixtures(path) {
	const raw = fs.readFileSync(path, "utf8");
	const sections = parseSections(raw);
	const f = {};
	f.sections = sections;
	f.addrLower = lines(sec(sections, "addresses_lower"));
	f.addrChecksum = lines(sec(sections, "addresses_checksum"));
	f.u256Dec = lines(sec(sections, "u256_dec"));
	f.u256Hex = lines(sec(sections, "u256_hex"));
	f.u256DecBig = f.u256Dec.map((s) => BigInt(s));
	f.u256HexBig = f.u256Hex.map((s) => parseU256Hex(s));
	f.keccak = ["keccak_32", "keccak_68", "keccak_4096"].map((k) => hexToBytes(sec(sections, k)));
	f.transferSig = sec(sections, "transfer_sig");
	f.transferAddr = lines(sec(sections, "transfer_addresses"));
	f.transferAmount = lines(sec(sections, "transfer_amounts")).map((s) => BigInt(s));
	f.transferCalldata = lines(sec(sections, "transfer_calldatas"));
	f.nestedType = sec(sections, "nested_type");
	const naddr = lines(sec(sections, "nested_addresses"));
	const namt = lines(sec(sections, "nested_amounts"));
	const ndata = lines(sec(sections, "nested_bytes"));
	f.nestedItems = [0, 1, 2].map((i) => ({ addr: naddr[i], amount: BigInt(namt[i]), data: ndata[i] }));
	f.nestedEncoded = sec(sections, "nested_encoded");
	f.tx1559Raw = sec(sections, "tx1559_raw");
	f.tx1559Hash = sec(sections, "tx1559_hash");
	f.tx1559Env = TxEnvelopeEip1559.from({
		chainId: Number(sec(sections, "tx1559_chain_id")),
		nonce: BigInt(sec(sections, "tx1559_nonce")),
		maxPriorityFeePerGas: BigInt(sec(sections, "tx1559_max_priority_fee")),
		maxFeePerGas: BigInt(sec(sections, "tx1559_max_fee")),
		gas: BigInt(sec(sections, "tx1559_gas_limit")),
		to: sec(sections, "tx1559_to"),
		value: BigInt(sec(sections, "tx1559_value")),
		data: sec(sections, "tx1559_data"),
	}, {
		signature: {
			r: sec(sections, "tx1559_r"),
			s: sec(sections, "tx1559_s"),
			yParity: Number(sec(sections, "tx1559_y_parity")),
		},
	});
	f.tx1559To = sec(sections, "tx1559_to");
	f.tx7702Raw = sec(sections, "tx7702_raw");
	f.tx7702Hash = sec(sections, "tx7702_hash");
	f.tx7702Auth = {
		chainId: Number(sec(sections, "tx7702_auth_chain_id")),
		address: sec(sections, "tx7702_auth_address"),
		nonce: BigInt(sec(sections, "tx7702_auth_nonce")),
		r: sec(sections, "tx7702_auth_r"),
		s: sec(sections, "tx7702_auth_s"),
		yParity: Number(sec(sections, "tx7702_auth_y_parity")),
	};
	f.tx7702Base = {
		chainId: Number(sec(sections, "tx7702_chain_id")),
		nonce: BigInt(sec(sections, "tx7702_nonce")),
		maxPriorityFeePerGas: BigInt(sec(sections, "tx7702_max_priority_fee")),
		maxFeePerGas: BigInt(sec(sections, "tx7702_max_fee")),
		gas: BigInt(sec(sections, "tx7702_gas_limit")),
		to: sec(sections, "tx7702_to"),
		value: BigInt(sec(sections, "tx7702_value")),
		data: sec(sections, "tx7702_data"),
		authorizationList: [f.tx7702Auth],
	};
	f.tx7702Env = TxEnvelopeEip7702.from(f.tx7702Base, {
		signature: {
			r: sec(sections, "tx7702_r"),
			s: sec(sections, "tx7702_s"),
			yParity: Number(sec(sections, "tx7702_y_parity")),
		},
	});
	f.permitTd = JSON.parse(sec(sections, "eip712_permit"));
	f.permitHash = sec(sections, "eip712_permit_hash");
	f.mailTd = JSON.parse(sec(sections, "eip712_mail"));
	f.mailHash = sec(sections, "eip712_mail_hash");
	f.secpPriv = sec(sections, "secp_private_key");
	f.secpPayload = sec(sections, "secp_payload");
	f.secpSigHex = sec(sections, "secp_signature");
	f.secpSig = {
		r: "0x" + f.secpSigHex.slice(2, 66),
		s: "0x" + f.secpSigHex.slice(66, 130),
		yParity: parseInt(f.secpSigHex.slice(130, 132), 16),
	};
	f.secpAddr = sec(sections, "secp_address");
	f.rpcLogs1 = sec(sections, "rpc_logs_1_response");
	f.rpcLogs1000 = sec(sections, "rpc_logs_1000_response");
	f.rpcLogs4000 = sec(sections, "rpc_logs_4000_response");
	f.rpcReceipt = sec(sections, "rpc_receipt_response");
	f.rpcBlock = sec(sections, "rpc_block_response");
	f.balanceId = Number(sec(sections, "balance_id"));
	f.balanceAddr = sec(sections, "balance_address");
	f.balanceBlock = sec(sections, "balance_block");
	f.balanceCanonical = sec(sections, "balance_request_canonical");
	f.userop = {
		sender: sec(sections, "userop_sender"),
		nonce: BigInt(sec(sections, "userop_nonce")),
		callData: sec(sections, "userop_call_data"),
		callGasLimit: BigInt(sec(sections, "userop_call_gas_limit")),
		verificationGasLimit: BigInt(sec(sections, "userop_verification_gas_limit")),
		preVerificationGas: BigInt(sec(sections, "userop_pre_verification_gas")),
		maxFeePerGas: BigInt(sec(sections, "userop_max_fee")),
		maxPriorityFeePerGas: BigInt(sec(sections, "userop_max_priority_fee")),
		signature: "0x",
	};
	f.useropOptions = {
		chainId: Number(sec(sections, "userop_chain_id")),
		entryPointAddress: sec(sections, "userop_entry_point"),
		entryPointVersion: "0.8",
	};
	f.useropHash = sec(sections, "userop_hash");
	f.transferHuman = "function " + f.transferSig;
	f.transferFnStatic = AbiFunction.from(f.transferHuman);
	f.nestedEncodeArgs = [f.nestedItems.map((it) => [it.addr, it.amount, it.data])];
	// Pools: unique addresses derived deterministically from fixture base.
	f.poolLower = new Array(POOL_N);
	f.poolChecksum = new Array(POOL_N);
	const base = f.addrLower[0];
	for (let i = 0; i < POOL_N; i++) {
		const lower = base.slice(0, 34) + (i >>> 0).toString(16).padStart(8, "0");
		f.poolLower[i] = lower;
		f.poolChecksum[i] = Address.checksum(lower);
	}
	Caches.clear();
	return f;
}
