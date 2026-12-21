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
const ERR_TYPES_INVALID_LENGTH = 20;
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

const QUERIES = Object.freeze({
	erc721_owner: Object.freeze({ token: TOKEN721, data: DATA_OWNER_OF, block: "latest" }),
	erc721_balance: Object.freeze({ token: TOKEN721, data: DATA_ERC721_BALANCE, block: "0x2a" }),
	erc721_get_approved: Object.freeze({ token: TOKEN721, data: DATA_GET_APPROVED, block: "pending" }),
	erc721_approval: Object.freeze({ token: TOKEN721, data: DATA_ERC721_APPROVAL, block: "latest" }),
	erc1155_balance: Object.freeze({ token: TOKEN1155, data: DATA_ERC1155_BALANCE, block: "pending" }),
	erc1155_approval: Object.freeze({ token: TOKEN1155, data: DATA_ERC1155_APPROVAL, block: "latest" }),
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
