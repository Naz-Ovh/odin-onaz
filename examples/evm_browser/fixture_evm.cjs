// Deterministic loopback fixtures for typed ERC20 balance eth_call, fee
// history, transaction preparation and submission. Signing stays in the
// caller; these fixtures validate params and return fixed results or
// input-keyed failures. Never contacts a live chain.
"use strict";

const ERC20_FIXTURE_ADDRESS = "0x00000000000000000000000000000000000000e2";
const ERC20_MALFORMED_ADDRESS = "0x00000000000000000000000000000000000000e3";
const ERC20_REVERT_ADDRESS = "0x00000000000000000000000000000000000000e4";
const ERC20_BALANCE_OF_SELECTOR = "0x70a08231";
const ERC20_FIXTURE_BALANCE_WORD = "0x" + "0".repeat(49) + "de0b6b3a7640000";
const FIXTURE_SENDER_ADDRESS = "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266";
const FIXTURE_RECIPIENT_ADDRESS = "0x70997970c51812dc3a010c7d01b50e0d17dc79c8";
const FIXTURE_RECEIPT_BLOCK_NUMBER = "0x10";
const FIXTURE_RECEIPT_BLOCK_HASH = "0x" + "22".repeat(32);
const FIXTURE_SEND_REJECT_PREFIX = "0xdeadbeef";

// Reproducible signed EIP-1559 loopback transaction produced with repository
// tx.tx_sign / tx.signed_tx_encode / tx.signed_tx_hash using the public Anvil
// test key #0 (0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80):
// type 0x02, chainId 31337, nonce 42, maxPriorityFeePerGas 0x77359400 (2 gwei),
// maxFeePerGas 0xee6b2800 (4 gwei = 2*fixture base fee 0x3b9aca00 + priority),
// gasLimit 21000 (fixture eth_estimateGas), to 0x70997970c51812dc3a010c7d01b50e0d17dc79c8,
// value 1 wei, input empty, access_list empty. Sender 0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266.
// Tests assert the sample submits exactly this signed wire payload.
const FIXTURE_RAW_TX = "0x02f86c827a692a847735940084ee6b28008252089470997970c51812dc3a010c7d01b50e0d17dc79c80180c001a076a2153cc6ff974c517d6d82a4223b5d53140888ea65361d3d5025af47cd8b30a0128bbb30d586c933b5d5e1e756dbc580310cbf483e06c6bc56d98288752c7992";
const FIXTURE_TX_HASH = "0xebb6cdb3083d24c0ff2779d888ed12e7ca9bf6a8c8a8d5c80f5e2127c19cdcbe";

const FEE_HISTORY_MAX_BLOCKS = 1024;
const FEE_HISTORY_MAX_PERCENTILES = 16;

function invalid_params_behavior() {
	return { delay: 0, error: { code: -32602, message: "invalid params" } };
}

function is_hex_data(value) {
	return typeof value === "string" && /^0x(?:[0-9a-fA-F]{2})*$/.test(value);
}

function is_hex_quantity(value) {
	return typeof value === "string" && /^0x[0-9a-fA-F]+$/.test(value);
}

function is_address(value) {
	return typeof value === "string" && /^0x[0-9a-fA-F]{40}$/.test(value);
}

function is_block_tag(value) {
	if (typeof value === "string") {
		return value === "latest" || value === "earliest" || value === "pending" ||
			value === "safe" || value === "finalized" || is_hex_quantity(value);
	}
	if (!value || typeof value !== "object" || Array.isArray(value)) {
		return false;
	}
	const has_number = typeof value.blockNumber === "string" && is_hex_quantity(value.blockNumber);
	const has_hash = typeof value.blockHash === "string" && /^0x[0-9a-fA-F]{64}$/.test(value.blockHash);
	return has_number !== has_hash;
}

function encode_error_string(message) {
	const body = Buffer.from(message, "utf8");
	const length_word = body.length.toString(16).padStart(64, "0");
	const hex = body.toString("hex");
	const padded = hex + "0".repeat((64 - (hex.length % 64)) % 64);
	return "0x08c379a0" + "0".repeat(62) + "20" + length_word + padded;
}

function validate_call_object(call) {
	if (!call || typeof call !== "object" || Array.isArray(call)) {
		return false;
	}
	if (call.from !== undefined && !is_address(call.from)) {
		return false;
	}
	if (call.to !== undefined && !is_address(call.to)) {
		return false;
	}
	if (call.data !== undefined && !is_hex_data(call.data)) {
		return false;
	}
	if (call.input !== undefined && !is_hex_data(call.input)) {
		return false;
	}
	for (const field of ["value", "gas", "gasPrice", "maxFeePerGas", "maxPriorityFeePerGas"]) {
		if (call[field] !== undefined && !is_hex_quantity(call[field])) {
			return false;
		}
	}
	return call.to !== undefined || call.data !== undefined || call.input !== undefined;
}

function fixture_call(params) {
	if (!Array.isArray(params) || params.length < 1 || params.length > 2) {
		return invalid_params_behavior();
	}
	const call = params[0];
	if (!call || typeof call !== "object" || Array.isArray(call)) {
		return invalid_params_behavior();
	}
	if (typeof call.to !== "string" || !is_address(call.to)) {
		return invalid_params_behavior();
	}
	if (typeof call.data !== "string" || !is_hex_data(call.data)) {
		return invalid_params_behavior();
	}
	if (params.length === 2 && !is_block_tag(params[1])) {
		return invalid_params_behavior();
	}
	const to = call.to.toLowerCase();
	const data = call.data.toLowerCase();
	if (to === ERC20_FIXTURE_ADDRESS) {
		if (data.length !== 74 || !data.startsWith(ERC20_BALANCE_OF_SELECTOR)) {
			return invalid_params_behavior();
		}
		return { delay: 0, result: ERC20_FIXTURE_BALANCE_WORD };
	}
	if (to === ERC20_MALFORMED_ADDRESS) {
		return { delay: 0, result: "0x1234" };
	}
	if (to === ERC20_REVERT_ADDRESS) {
		return {
			delay: 0,
			error: {
				code: 3,
				message: "execution reverted",
				data: encode_error_string("fixture revert"),
			},
		};
	}
	return { delay: 0, error: { code: -32000, message: "fixture call target", data: "0x" } };
}

function fixture_transaction_count(params) {
	if (!Array.isArray(params) || params.length < 1 || params.length > 2) {
		return invalid_params_behavior();
	}
	if (!is_address(params[0])) {
		return invalid_params_behavior();
	}
	if (params.length === 2 && !is_block_tag(params[1])) {
		return invalid_params_behavior();
	}
	if (params[0].toLowerCase() === FIXTURE_SENDER_ADDRESS) {
		return { delay: 0, result: "0x2a" };
	}
	return { delay: 0, result: "0x0" };
}

function fixture_estimate_gas(params) {
	if (!Array.isArray(params) || params.length !== 1) {
		return invalid_params_behavior();
	}
	const call = params[0];
	if (!validate_call_object(call)) {
		return invalid_params_behavior();
	}
	const to = typeof call.to === "string" ? call.to.toLowerCase() : "";
	const data = typeof call.data === "string"
		? call.data
		: (typeof call.input === "string" ? call.input : "");
	if (to === ERC20_REVERT_ADDRESS) {
		return {
			delay: 0,
			error: {
				code: 3,
				message: "execution reverted",
				data: encode_error_string("fixture revert"),
			},
		};
	}
	if (to === ERC20_FIXTURE_ADDRESS || data.length > 2) {
		return { delay: 0, result: "0x9c40" };
	}
	return { delay: 0, result: "0x5208" };
}

function fixture_send_raw_transaction(params) {
	if (!Array.isArray(params) || params.length !== 1) {
		return invalid_params_behavior();
	}
	const raw = params[0];
	if (typeof raw !== "string" || !/^0x(?:[0-9a-fA-F]{2})+$/.test(raw)) {
		return invalid_params_behavior();
	}
	const lower = raw.toLowerCase();
	if (lower.startsWith(FIXTURE_SEND_REJECT_PREFIX)) {
		return {
			delay: 0,
			error: {
				code: -32000,
				message: "fixture transaction rejected",
				data: FIXTURE_SEND_REJECT_PREFIX,
			},
		};
	}
	if (lower !== FIXTURE_RAW_TX) {
		return {
			delay: 0,
			error: {
				code: -32000,
				message: "fixture transaction payload mismatch",
				data: "0x0",
			},
		};
	}
	return { delay: 0, result: FIXTURE_TX_HASH };
}

function fixture_get_transaction_receipt(params) {
	if (!Array.isArray(params) || params.length !== 1) {
		return invalid_params_behavior();
	}
	if (typeof params[0] !== "string" || !/^0x[0-9a-fA-F]{64}$/.test(params[0])) {
		return invalid_params_behavior();
	}
	if (params[0].toLowerCase() !== FIXTURE_TX_HASH) {
		return { delay: 0, result: null };
	}
	return {
		delay: 0,
		result: {
			blockHash: FIXTURE_RECEIPT_BLOCK_HASH,
			blockNumber: FIXTURE_RECEIPT_BLOCK_NUMBER,
			contractAddress: null,
			cumulativeGasUsed: "0x5208",
			effectiveGasPrice: "0xee6b2800",
			from: FIXTURE_SENDER_ADDRESS,
			gasUsed: "0x5208",
			logs: [],
			logsBloom: "0x" + "00".repeat(256),
			status: "0x1",
			to: FIXTURE_RECIPIENT_ADDRESS,
			transactionHash: FIXTURE_TX_HASH,
			transactionIndex: "0x0",
			type: "0x2",
		},
	};
}

function fixture_fee_history(params) {
	if (!Array.isArray(params) || params.length !== 3) {
		return invalid_params_behavior();
	}
	const block_count_raw = params[0];
	const newest = params[1];
	const percentiles = params[2];
	if (!is_hex_quantity(block_count_raw) || typeof newest !== "string" || !is_block_tag(newest)) {
		return invalid_params_behavior();
	}
	const block_count_big = BigInt(block_count_raw);
	if (block_count_big < 1n || block_count_big > BigInt(FEE_HISTORY_MAX_BLOCKS)) {
		return invalid_params_behavior();
	}
	if (!Array.isArray(percentiles) || percentiles.length > FEE_HISTORY_MAX_PERCENTILES) {
		return invalid_params_behavior();
	}
	let previous = -1;
	for (const percentile of percentiles) {
		if (typeof percentile !== "number" || !Number.isFinite(percentile) ||
			percentile < 0 || percentile > 100 || percentile <= previous) {
			return invalid_params_behavior();
		}
		previous = percentile;
	}
	const block_count = Number(block_count_big);
	let newest_number = 16n;
	if (newest === "earliest") {
		newest_number = 0n;
	} else if (newest.startsWith("0x")) {
		newest_number = BigInt(newest);
	}
	const oldest = newest_number >= block_count_big
		? newest_number - block_count_big + 1n
		: 0n;
	const base_fee = "0x3b9aca00";
	const result = {
		oldestBlock: "0x" + oldest.toString(16),
		baseFeePerGas: Array.from({ length: block_count + 1 }, () => base_fee),
		gasUsedRatio: Array.from({ length: block_count }, () => 0.5),
	};
	if (percentiles.length > 0) {
		const row = percentiles.map((percentile) =>
			"0x" + Math.round(1_000_000_000 * (1 + percentile / 100)).toString(16));
		result.reward = Array.from({ length: block_count }, () => row.slice());
	}
	return { delay: 0, result };
}

// fixture_evm_rpc returns a behavior for handled methods, or null so the
// caller keeps its existing default handling for other methods.
function fixture_evm_rpc(method, params) {
	switch (method) {
	case "eth_call":
		return fixture_call(params);
	case "eth_getTransactionCount":
		return fixture_transaction_count(params);
	case "eth_estimateGas":
		return fixture_estimate_gas(params);
	case "eth_gasPrice":
		if (params != null && !(Array.isArray(params) && params.length === 0)) {
			return invalid_params_behavior();
		}
		return { delay: 0, result: "0x3b9aca00" };
	case "eth_maxPriorityFeePerGas":
		if (params != null && !(Array.isArray(params) && params.length === 0)) {
			return invalid_params_behavior();
		}
		return { delay: 0, result: "0x77359400" };
	case "eth_feeHistory":
		return fixture_fee_history(params);
	case "eth_getTransactionReceipt":
		return fixture_get_transaction_receipt(params);
	case "eth_sendRawTransaction":
		return fixture_send_raw_transaction(params);
	default:
		return null;
	}
}

module.exports = {
	fixture_evm_rpc,
	ERC20_FIXTURE_ADDRESS,
	ERC20_MALFORMED_ADDRESS,
	ERC20_REVERT_ADDRESS,
	ERC20_FIXTURE_BALANCE_WORD,
	FIXTURE_SENDER_ADDRESS,
	FIXTURE_RECIPIENT_ADDRESS,
	FIXTURE_RECEIPT_BLOCK_NUMBER,
	FIXTURE_RECEIPT_BLOCK_HASH,
	FIXTURE_RAW_TX,
	FIXTURE_TX_HASH,
};
