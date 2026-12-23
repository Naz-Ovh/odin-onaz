// Strict opt-in js_wasm32 build helpers, independent NFT read vectors, and the
// WASM harness for the browser Fetch/Provider adapter regression suite.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { spawnSync } = require("child_process");
const {
	create_fake_fetch,
	create_fake_provider,
	response_ok,
	install_runtime,
	settle,
} = require("../simulation_test/fixtures.cjs");

const TEST_DIR = __dirname;
const REPO_ROOT = path.resolve(TEST_DIR, "..", "..", "..");
const HOST_JS_PATH = path.join(REPO_ROOT, "lib", "chain", "evm", "rpc", "browser", "host.js");

const VET = [
	"-vet",
	"-vet-style",
	"-vet-semicolon",
	"-vet-tabs",
	"-vet-using-param",
	"-vet-nil-deref",
	"-vet-uninitialized",
	"-vet-atomic-access",
	"-disallow-do",
	"-warnings-as-errors",
];

const TOKEN20 = "0x" + "33".repeat(20);
const TOKEN721 = "0x" + "71".repeat(20);
const TOKEN1155 = "0x" + "22".repeat(20);
const OWNER = "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266";
const OPERATOR = "0x70997970c51812dc3a010c7d01b50e0d17dc79c8";
const URL = "http://nft.test/rpc";

const STATUS_OK = 0;
const STATUS_BEGIN_ERR = 10;
const STATUS_EVENT_ERR = 11;
const STATUS_DECODE_ERR = 12;

const ERR_ABI_INVALID_PADDING = 10;
const ERR_ABI_INVALID_BOOL = 11;
const ERR_ABI_INVALID_LENGTH = 12;
const ERR_ABI_INPUT_TOO_SHORT = 13;
const ERR_TYPES_INVALID_LENGTH = 20;
const ERR_TYPES_INVALID_HEX = 21;
const ERR_TYPES_OVERFLOW = 22;
const ERR_RPC_WRONG_TYPE = 30;

function word(value) {
	const hex = BigInt(value).toString(16).padStart(64, "0");
	if (hex.length > 64) {
		throw new Error("word overflow");
	}
	return hex;
}

function addr_word(address) {
	if (!/^0x[0-9a-fA-F]{40}$/.test(address)) {
		throw new Error("invalid fixture address");
	}
	return "00".repeat(12) + address.slice(2).toLowerCase();
}

function hex_data(selector, ...parts) {
	return "0x" + selector + parts.join("");
}

function encode_balance_of_batch_data(accounts, ids) {
	if (accounts.length !== ids.length) {
		throw new Error("unequal batch arrays");
	}
	const count = accounts.length;
	const parts = [
		"4e1273f4",
		word(64n),
		word(BigInt(96 + 32 * count)),
		word(BigInt(count)),
		...accounts.map(addr_word),
		word(BigInt(count)),
		...ids.map((id) => word(BigInt(id))),
	];
	return "0x" + parts.join("");
}

const DATA_OWNER_OF = hex_data("6352211e", word(42));
const DATA_ERC721_BALANCE = hex_data("70a08231", addr_word(OWNER));
const DATA_GET_APPROVED = hex_data("081812fc", word(42));
const DATA_ERC721_APPROVAL = hex_data(
	"e985e9c5",
	addr_word(OWNER),
	addr_word(OPERATOR),
);
const DATA_ERC1155_BALANCE = hex_data(
	"00fdd58e",
	addr_word(OWNER),
	word(7),
);
const DATA_ERC1155_APPROVAL = hex_data(
	"e985e9c5",
	addr_word(OWNER),
	addr_word(OPERATOR),
);
const DATA_BATCH_BALANCE = encode_balance_of_batch_data([OWNER, OPERATOR], [7, 42]);
const DATA_METADATA_NAME = hex_data("06fdde03");
const DATA_METADATA_SYMBOL = hex_data("95d89b41");
const DATA_METADATA_DECIMALS = hex_data("313ce567");
const DATA_METADATA_TOTAL_SUPPLY = hex_data("18160ddd");
const DATA_METADATA_TOKEN_URI = hex_data("c87b56dd", word(42));
const DATA_METADATA_URI = hex_data("0e89341c", word(7));
const DATA_PERMIT_NONCES = hex_data("7ecebe00", addr_word(OWNER));
const DATA_PERMIT_DOMAIN = hex_data("3644e515");

const QUERIES = Object.freeze({
	erc721_owner: Object.freeze({ token: TOKEN721, data: DATA_OWNER_OF, block: "latest" }),
	erc721_balance: Object.freeze({ token: TOKEN721, data: DATA_ERC721_BALANCE, block: "0x2a" }),
	erc721_get_approved: Object.freeze({ token: TOKEN721, data: DATA_GET_APPROVED, block: "pending" }),
	erc721_approval: Object.freeze({ token: TOKEN721, data: DATA_ERC721_APPROVAL, block: "latest" }),
	erc1155_balance: Object.freeze({ token: TOKEN1155, data: DATA_ERC1155_BALANCE, block: "pending" }),
	erc1155_approval: Object.freeze({ token: TOKEN1155, data: DATA_ERC1155_APPROVAL, block: "latest" }),
	batch_balance: Object.freeze({ token: TOKEN1155, data: DATA_BATCH_BALANCE, block: "pending" }),
	metadata_name: Object.freeze({ token: TOKEN20, data: DATA_METADATA_NAME, block: "latest" }),
	metadata_symbol: Object.freeze({ token: TOKEN20, data: DATA_METADATA_SYMBOL, block: "pending" }),
	metadata_decimals: Object.freeze({ token: TOKEN20, data: DATA_METADATA_DECIMALS, block: "0x2a" }),
	metadata_total_supply: Object.freeze({ token: TOKEN20, data: DATA_METADATA_TOTAL_SUPPLY, block: "latest" }),
	metadata_token_uri: Object.freeze({ token: TOKEN721, data: DATA_METADATA_TOKEN_URI, block: "pending" }),
	metadata_uri: Object.freeze({ token: TOKEN1155, data: DATA_METADATA_URI, block: "latest" }),
	permit_nonces: Object.freeze({ token: TOKEN20, data: DATA_PERMIT_NONCES, block: "0x7" }),
	permit_domain: Object.freeze({ token: TOKEN20, data: DATA_PERMIT_DOMAIN, block: "pending" }),
});

const ADDR_RESULT_A = "ab".repeat(20);
const ADDR_RESULT_B = "cd".repeat(20);
const RESULT_OWNER = "0x" + "00".repeat(12) + ADDR_RESULT_A;
const RESULT_GET_APPROVED = "0x" + "00".repeat(12) + ADDR_RESULT_B;
const ERC721_BALANCE_HEX = "00".repeat(16) + "0123456789abcdef" + "fedcba9876543210";
const ERC1155_BALANCE_HEX = "ff".repeat(32);
const RESULT_ERC721_BALANCE = "0x" + ERC721_BALANCE_HEX;
const RESULT_ERC1155_BALANCE = "0x" + ERC1155_BALANCE_HEX;
const RESULT_TRUE = "0x" + "00".repeat(31) + "01";
const RESULT_FALSE = "0x" + "00".repeat(32);

const VALUE_OWNER = Buffer.from(ADDR_RESULT_A, "hex");
const VALUE_APPROVED = Buffer.from(ADDR_RESULT_B, "hex");
const VALUE_ERC721_BALANCE = Buffer.from(ERC721_BALANCE_HEX, "hex");
const VALUE_ERC1155_BALANCE = Buffer.from(ERC1155_BALANCE_HEX, "hex");
const VALUE_TRUE = Buffer.from([1]);
const VALUE_FALSE = Buffer.from([0]);

function encode_uint256_array_result(values) {
	const parts = [
		word(32n),
		word(BigInt(values.length)),
		...values.map((value) => value.toString("hex")),
	];
	return "0x" + parts.join("");
}

function abi_string_result(text) {
	const bytes = Buffer.from(text, "utf8");
	const padded = Math.ceil(bytes.length / 32) * 32;
	const out = Buffer.alloc(64 + padded);
	Buffer.from(word(32n), "hex").copy(out, 0);
	Buffer.from(word(BigInt(bytes.length)), "hex").copy(out, 32);
	bytes.copy(out, 64);
	return "0x" + out.toString("hex");
}

const BATCH_VALUE_0 = Buffer.from("a1".repeat(32), "hex");
const BATCH_VALUE_1 = Buffer.from("b2".repeat(32), "hex");
const RESULT_BATCH_OK = encode_uint256_array_result([BATCH_VALUE_0, BATCH_VALUE_1]);
const VALUE_BATCH = Buffer.concat([BATCH_VALUE_0, BATCH_VALUE_1]);
const RESULT_BATCH_TRUNCATED = RESULT_BATCH_OK.slice(0, -2);
const RESULT_BATCH_TRAILING = RESULT_BATCH_OK + "00";
const RESULT_BATCH_COUNT_MISMATCH = encode_uint256_array_result([BATCH_VALUE_0]);

const METADATA_NAME_TEXT = "Onaz Token";
const METADATA_SYMBOL_TEXT = "ONAZ";
const METADATA_TOKEN_URI_TEXT = "https://nft.example/token/42";
const METADATA_URI_TEXT = "ipfs://metadata/7";
const RESULT_METADATA_NAME = abi_string_result(METADATA_NAME_TEXT);
const RESULT_METADATA_SYMBOL = abi_string_result(METADATA_SYMBOL_TEXT);
const RESULT_METADATA_TOKEN_URI = abi_string_result(METADATA_TOKEN_URI_TEXT);
const RESULT_METADATA_URI = abi_string_result(METADATA_URI_TEXT);
const VALUE_METADATA_NAME = Buffer.from(METADATA_NAME_TEXT, "utf8");
const VALUE_METADATA_SYMBOL = Buffer.from(METADATA_SYMBOL_TEXT, "utf8");
const VALUE_METADATA_TOKEN_URI = Buffer.from(METADATA_TOKEN_URI_TEXT, "utf8");
const VALUE_METADATA_URI = Buffer.from(METADATA_URI_TEXT, "utf8");
const RESULT_DECIMALS = "0x" + word(18n);
const VALUE_DECIMALS = Buffer.from([18]);
const RESULT_TOTAL_SUPPLY = "0x" + word(1000000000n);
const VALUE_TOTAL_SUPPLY = Buffer.from(word(1000000000n), "hex");
const RESULT_METADATA_NAME_HUGE_LEN = "0x" + word(32n) + word(1000000n);
const RESULT_METADATA_NAME_TRAILING = RESULT_METADATA_NAME + "00";
const RESULT_METADATA_TOKEN_URI_BAD_PADDING = "0x" + word(32n) + word(2n) +
	"6f6b" + "00".repeat(29) + "01";
const RESULT_DECIMALS_OVERFLOW = "0x" + word(256n);
const RESULT_TOTAL_SUPPLY_WRONG_LEN = "0x1234";

const RESULT_PERMIT_NONCES = "0x" + word(7n);
const VALUE_PERMIT_NONCES = Buffer.from(word(7n), "hex");
const DOMAIN_BYTES = "5a".repeat(32);
const RESULT_PERMIT_DOMAIN = "0x" + DOMAIN_BYTES;
const VALUE_PERMIT_DOMAIN = Buffer.from(DOMAIN_BYTES, "hex");
const RESULT_PERMIT_NONCES_SHORT = "0x1234";
const RESULT_PERMIT_DOMAIN_LONG = "0x" + "00".repeat(33);
const RESULT_PERMIT_DOMAIN_BAD_HEX = "0x" + "g".repeat(64);

const CASES = Object.freeze([
	{
		id: 1, source: "fetch", query: "erc721_owner", result: RESULT_OWNER,
		expect: { status: STATUS_OK, value: VALUE_OWNER },
	},
	{
		id: 2, source: "provider", query: "erc721_owner", result: RESULT_OWNER,
		expect: { status: STATUS_OK, value: VALUE_OWNER },
	},
	{
		id: 3, source: "fetch", query: "erc721_balance", result: RESULT_ERC721_BALANCE,
		expect: { status: STATUS_OK, value: VALUE_ERC721_BALANCE },
	},
	{
		id: 4, source: "provider", query: "erc721_balance", result: RESULT_ERC721_BALANCE,
		expect: { status: STATUS_OK, value: VALUE_ERC721_BALANCE },
	},
	{
		id: 5, source: "fetch", query: "erc721_get_approved", result: RESULT_GET_APPROVED,
		expect: { status: STATUS_OK, value: VALUE_APPROVED },
	},
	{
		id: 6, source: "provider", query: "erc721_get_approved", result: RESULT_GET_APPROVED,
		expect: { status: STATUS_OK, value: VALUE_APPROVED },
	},
	{
		id: 7, source: "fetch", query: "erc721_approval", result: RESULT_TRUE,
		expect: { status: STATUS_OK, value: VALUE_TRUE },
	},
	{
		id: 8, source: "provider", query: "erc721_approval", result: RESULT_FALSE,
		expect: { status: STATUS_OK, value: VALUE_FALSE },
	},
	{
		id: 9, source: "fetch", query: "erc1155_balance", result: RESULT_ERC1155_BALANCE,
		expect: { status: STATUS_OK, value: VALUE_ERC1155_BALANCE },
	},
	{
		id: 10, source: "provider", query: "erc1155_balance", result: RESULT_ERC1155_BALANCE,
		expect: { status: STATUS_OK, value: VALUE_ERC1155_BALANCE },
	},
	{
		id: 11, source: "fetch", query: "erc1155_approval", result: RESULT_TRUE,
		expect: { status: STATUS_OK, value: VALUE_TRUE },
	},
	{
		id: 12, source: "provider", query: "erc1155_approval", result: RESULT_FALSE,
		expect: { status: STATUS_OK, value: VALUE_FALSE },
	},
	{
		id: 13, source: "fetch", query: "erc721_owner", result: "0x1234",
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_TYPES_INVALID_LENGTH },
	},
	{
		id: 14, source: "provider", query: "erc721_balance", result: "0x" + "00".repeat(33),
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_TYPES_INVALID_LENGTH },
	},
	{
		id: 15, source: "fetch", query: "erc721_get_approved",
		result: "0x" + "01" + "00".repeat(11) + ADDR_RESULT_B,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_ABI_INVALID_PADDING },
	},
	{
		id: 16, source: "provider", query: "erc721_approval",
		result: "0x" + "00".repeat(31) + "02",
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_ABI_INVALID_BOOL },
	},
	{
		id: 17, source: "fetch", query: "erc1155_balance", result: null,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_RPC_WRONG_TYPE },
	},
	{
		id: 18, source: "provider", query: "erc1155_approval",
		result: "0x" + "01" + "00".repeat(31),
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_ABI_INVALID_PADDING },
	},
	{
		id: 19, source: "fetch", query: "batch_balance", result: RESULT_BATCH_OK,
		expect: { status: STATUS_OK, value: VALUE_BATCH },
	},
	{
		id: 20, source: "provider", query: "batch_balance", result: RESULT_BATCH_OK,
		expect: { status: STATUS_OK, value: VALUE_BATCH },
	},
	{
		id: 21, source: "fetch", query: "batch_balance", result: RESULT_BATCH_TRUNCATED,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_ABI_INPUT_TOO_SHORT },
	},
	{
		id: 22, source: "provider", query: "batch_balance", result: RESULT_BATCH_TRAILING,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_ABI_INVALID_LENGTH },
	},
	{
		id: 23, source: "fetch", query: "batch_balance", result: RESULT_BATCH_COUNT_MISMATCH,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_ABI_INVALID_LENGTH },
	},
	{
		id: 25, source: "fetch", query: "metadata_name", result: RESULT_METADATA_NAME,
		expect: { status: STATUS_OK, value: VALUE_METADATA_NAME },
	},
	{
		id: 26, source: "provider", query: "metadata_name", result: RESULT_METADATA_NAME,
		expect: { status: STATUS_OK, value: VALUE_METADATA_NAME },
	},
	{
		id: 27, source: "fetch", query: "metadata_symbol", result: RESULT_METADATA_SYMBOL,
		expect: { status: STATUS_OK, value: VALUE_METADATA_SYMBOL },
	},
	{
		id: 28, source: "provider", query: "metadata_symbol", result: RESULT_METADATA_SYMBOL,
		expect: { status: STATUS_OK, value: VALUE_METADATA_SYMBOL },
	},
	{
		id: 29, source: "fetch", query: "metadata_decimals", result: RESULT_DECIMALS,
		expect: { status: STATUS_OK, value: VALUE_DECIMALS },
	},
	{
		id: 30, source: "provider", query: "metadata_decimals", result: RESULT_DECIMALS,
		expect: { status: STATUS_OK, value: VALUE_DECIMALS },
	},
	{
		id: 31, source: "fetch", query: "metadata_total_supply", result: RESULT_TOTAL_SUPPLY,
		expect: { status: STATUS_OK, value: VALUE_TOTAL_SUPPLY },
	},
	{
		id: 32, source: "provider", query: "metadata_total_supply", result: RESULT_TOTAL_SUPPLY,
		expect: { status: STATUS_OK, value: VALUE_TOTAL_SUPPLY },
	},
	{
		id: 33, source: "fetch", query: "metadata_token_uri", result: RESULT_METADATA_TOKEN_URI,
		expect: { status: STATUS_OK, value: VALUE_METADATA_TOKEN_URI },
	},
	{
		id: 34, source: "provider", query: "metadata_token_uri", result: RESULT_METADATA_TOKEN_URI,
		expect: { status: STATUS_OK, value: VALUE_METADATA_TOKEN_URI },
	},
	{
		id: 35, source: "fetch", query: "metadata_uri", result: RESULT_METADATA_URI,
		expect: { status: STATUS_OK, value: VALUE_METADATA_URI },
	},
	{
		id: 36, source: "provider", query: "metadata_uri", result: RESULT_METADATA_URI,
		expect: { status: STATUS_OK, value: VALUE_METADATA_URI },
	},
	{
		id: 37, source: "fetch", query: "metadata_name", result: RESULT_METADATA_NAME_HUGE_LEN,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_ABI_INPUT_TOO_SHORT },
	},
	{
		id: 38, source: "provider", query: "metadata_name", result: RESULT_METADATA_NAME_TRAILING,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_ABI_INVALID_LENGTH },
	},
	{
		id: 39, source: "fetch", query: "metadata_token_uri",
		result: RESULT_METADATA_TOKEN_URI_BAD_PADDING,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_ABI_INVALID_PADDING },
	},
	{
		id: 40, source: "provider", query: "metadata_decimals", result: RESULT_DECIMALS_OVERFLOW,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_TYPES_OVERFLOW },
	},
	{
		id: 41, source: "fetch", query: "metadata_total_supply",
		result: RESULT_TOTAL_SUPPLY_WRONG_LEN,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_TYPES_INVALID_LENGTH },
	},
	{
		id: 42, source: "provider", query: "metadata_uri", result: null,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_RPC_WRONG_TYPE },
	},
	{
		id: 43, source: "fetch", query: "permit_nonces", result: RESULT_PERMIT_NONCES,
		expect: { status: STATUS_OK, value: VALUE_PERMIT_NONCES },
	},
	{
		id: 44, source: "provider", query: "permit_nonces", result: RESULT_PERMIT_NONCES,
		expect: { status: STATUS_OK, value: VALUE_PERMIT_NONCES },
	},
	{
		id: 45, source: "fetch", query: "permit_domain", result: RESULT_PERMIT_DOMAIN,
		expect: { status: STATUS_OK, value: VALUE_PERMIT_DOMAIN },
	},
	{
		id: 46, source: "provider", query: "permit_domain", result: RESULT_PERMIT_DOMAIN,
		expect: { status: STATUS_OK, value: VALUE_PERMIT_DOMAIN },
	},
	{
		id: 47, source: "fetch", query: "permit_nonces", result: RESULT_PERMIT_NONCES_SHORT,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_TYPES_INVALID_LENGTH },
	},
	{
		id: 48, source: "provider", query: "permit_domain", result: RESULT_PERMIT_DOMAIN_LONG,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_TYPES_INVALID_LENGTH },
	},
	{
		id: 49, source: "fetch", query: "permit_nonces", result: null,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_RPC_WRONG_TYPE },
	},
	{
		id: 50, source: "provider", query: "permit_domain", result: RESULT_PERMIT_DOMAIN_BAD_HEX,
		expect: { status: STATUS_DECODE_ERR, error_tag: ERR_TYPES_INVALID_HEX },
	},
]);

function write_test_overlay(file_path) {
	const replace = {};
	function walk(dir) {
		for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
			if (entry.name === ".git" || entry.name === "node_modules") {
				continue;
			}
			const full = path.join(dir, entry.name);
			if (entry.isDirectory()) {
				walk(full);
			} else if (entry.name.endsWith("_test.odin")) {
				replace[path.resolve(full)] = "";
			}
		}
	}
	walk(path.join(REPO_ROOT, "lib"));
	fs.writeFileSync(file_path, JSON.stringify({ Replace: replace }));
}

function build_opt_in_wasm(wasm_path) {
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-nft-test-"));
	const overlay_path = path.join(temp_dir, "overlay.json");
	try {
		write_test_overlay(overlay_path);
		const args = [
			"build",
			TEST_DIR,
			`-collection:onaz=${path.join(REPO_ROOT, "lib")}`,
			"-target:js_wasm32",
			`-overlay:${overlay_path}`,
			...VET,
			`-out:${wasm_path}`,
		];
		const result = spawnSync("odin", args, { stdio: "inherit" });
		if (result.status !== 0) {
			throw new Error(`odin build failed with exit ${result.status}`);
		}
	} finally {
		try {
			fs.unlinkSync(overlay_path);
		} catch (_err) {
			// Already gone.
		}
		try {
			fs.rmdirSync(temp_dir);
		} catch (_err) {
			// Already gone.
		}
	}
}

function read_bytes(wmi, ptr, len) {
	if (len <= 0 || ptr === 0) {
		return Buffer.alloc(0);
	}
	const bytes = new Uint8Array(wmi.memory.buffer, ptr >>> 0, len);
	return Buffer.from(bytes);
}

function instantiate(wasm_bytes, fetch_harness, provider_harness) {
	const wmi = new window.odin.WasmMemoryInterface();
	wmi.setIntSize(4);
	const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
	const host = require(HOST_JS_PATH);
	const bridge_imports = host.create_imports(wmi, {
		fetch: fetch_harness.fetch,
		provider: provider_harness.provider,
	});
	const reports = [];
	const test_imports = {
		nft_test_report(case_id, status, error_tag, value_ptr, value_len) {
			reports.push({
				case_id: Number(case_id),
				status: Number(status),
				error_tag: Number(error_tag),
				value: read_bytes(wmi, Number(value_ptr) >>> 0, Number(value_len)),
			});
		},
	};
	const imports = {
		...base_imports,
		...bridge_imports,
		evm_nft_test: test_imports,
	};
	const instance = new WebAssembly.Instance(new WebAssembly.Module(wasm_bytes), imports);
	const exports = instance.exports;
	wmi.setExports(exports);
	wmi.setMemory(exports.memory);
	exports._start();
	return {
		wmi,
		exports,
		reports,
		call(name, ...args) {
			return exports[name](...args, exports.default_context_ptr());
		},
	};
}

module.exports = {
	URL,
	STATUS_OK,
	STATUS_BEGIN_ERR,
	STATUS_EVENT_ERR,
	STATUS_DECODE_ERR,
	QUERIES,
	CASES,
	build_opt_in_wasm,
	create_fake_fetch,
	create_fake_provider,
	response_ok,
	install_runtime,
	instantiate,
	settle,
};
