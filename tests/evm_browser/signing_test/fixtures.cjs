// Strict opt-in js_wasm32 build helpers, independent known-answer vectors and
// the WASM harness for the browser signing/eip712/siwe/tx/token/wallet suite.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { execFileSync, spawnSync } = require("child_process");
const { FIXTURE_RAW_TX, FIXTURE_TX_HASH } = require("../../../examples/evm_browser/fixture_evm.cjs");

const TEST_DIR = __dirname;
const REPO_ROOT = path.resolve(TEST_DIR, "..", "..", "..");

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

const ANVIL_KEY = "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80";
const ANVIL0 = "f39fd6e51aad88f6f4ce6ab8827279cfffb92266";
const ANVIL1 = "70997970c51812dc3a010c7d01b50e0d17dc79c8";
const TOKEN20 = "3333333333333333333333333333333333333333";
const TOKEN721 = "7171717171717171717171717171717171717171";
const TOKEN1155 = "2222222222222222222222222222222222222222";

const SIWE_SPEC = `example.com wants you to sign in with your Ethereum account:
0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2

I accept the ExampleOrg Terms of Service: https://example.com/tos

URI: https://example.com/login
Version: 1
Chain ID: 1
Nonce: 32891756
Issued At: 2021-09-30T16:25:24Z
Resources:
- ipfs://bafybeiemxf5abjwjbikoz4mc3a3dla6ual3jsgpdr4cjr3oz3evfyavhwq/
- https://example.com/my-web2-claim.json`;

const SIWE_ANVIL_TEXT = `https://example.com wants you to sign in with your Ethereum account:
0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266

Sign in to the test app.

URI: https://example.com/login
Version: 1
Chain ID: 1
Nonce: 32891756
Issued At: 2021-09-30T16:25:24Z
Expiration Time: 2021-09-30T17:25:24Z`;

// Known answers provenance:
// - EIP-191 personal hashes: lib/chain/evm/eip712/eip712_test.odin:55,57.
// - EIP-191 validator hash: OpenSSL KECCAK-256 over 0x19||0x00||validator||data.
// - EIP-712 Mail values: eip712_test.odin:8-11 (official EIP-712 examples).
// - SIWE spec text: lib/chain/evm/siwe/siwe_test.odin:11-23; SIWE hashes below
//   are OpenSSL KECCAK-256 over EIP-191 personal_sign preimages of that text
//   and the Anvil-signed message fields from siwe_test.odin:217-233.
// - Legacy EIP-155 tx/hash/signed raw: EIP-155 specification Example; sender
//   0x9d8a62... derived independently with Node secp256k1 ECDH + OpenSSL.
// - EIP-2930/EIP-7702 unsigned wires: hand-derived literals in
//   lib/chain/evm/tx/encode_contract_test.odin:65,75; their signing hashes are
//   OpenSSL KECCAK-256 of those exact bytes. EIP-7702 auth hash is OpenSSL
//   KECCAK-256 of 0x05 || rlp([31337, address 0x11*20, nonce 7]).
// - Token calldata: ERC-20 transfer from client/tokens_test.odin:19-22;
//   ERC-721 approve/setApprovalForAll/safeTransferFrom from
//   erc721_approval_test.odin:83,111,116,161; ERC-1155 batch empty/one from
//   erc1155_batch_test.odin:100-142; other layouts follow ERC-20/721/1155
//   ABI rules with selectors computed independently with OpenSSL KECCAK-256.
// - Wallet signed EIP-1559 bytes: examples/evm_browser/fixture_evm.cjs:25-32.
// - ECDSA signatures are verified independently in JS with curve math against
//   the public key derived from the public Anvil test key #0 and the known
//   digest above; never by comparing against library-computed values.
const ERC20_TRANSFER = "a9059cbb" + addr_word(ANVIL1) + word(1000000);
const ERC20_APPROVE = "095ea7b3" + addr_word(ANVIL1) + word(1000000);
const ERC20_TRANSFER_FROM = "23b872dd" + addr_word(ANVIL0) + addr_word(ANVIL1) +
	word(1000000);
const ERC721_APPROVE = "095ea7b3" + addr_word(ANVIL1) + word(42);
const ERC721_SET_TRUE = "a22cb465" + addr_word(ANVIL1) + word(1);
const ERC721_SET_FALSE = "a22cb465" + addr_word(ANVIL1) + word(0);
const ERC721_STF_DATA = "b88d4fde" + addr_word(ANVIL0) + addr_word(ANVIL1) +
	word(42) + word(128) + word(4) + "deadbeef" + "00".repeat(28);
const ERC721_STF_3 = "42842e0e" + addr_word(ANVIL0) + addr_word(ANVIL1) + word(42);
const ERC1155_STF = "f242432a" + addr_word(ANVIL0) + addr_word(ANVIL1) +
	word(0x42) + word(0x2a) + word(0xa0) + word(4) + "deadbeef" + "00".repeat(28);
const ERC1155_BATCH_ONE = "2eb2c2d6" + addr_word(ANVIL0) + addr_word(ANVIL1) +
	word(0xa0) + word(0xe0) + word(0x120) + word(1) + word(0x42) +
	word(1) + word(0x2a) + word(4) + "deadbeef" + "00".repeat(28);
const ERC1155_BATCH_EMPTY = "2eb2c2d6" + addr_word(ANVIL0) + addr_word(ANVIL1) +
	word(0xa0) + word(0xc0) + word(0xe0) + word(0) + word(0) + word(0);

const EXPECTED_HEX = Object.freeze({
	1: "b453bd4e271eed985cbab8231da609c4ce0a9cf1f763b6c1594e76315510e0f1",
	2: "d9eba16ed0ecae432b71fe008c98cc872bb4cc214d3220a36f365326cf807d68",
	3: "2b16d39ebe1dd0acc5e4ec87fbbea0f23a17f0dac388fd41dc66265626f2a86e",
	12: "f2cee375fa42b42143804025fc449deafd50cc031ca257e0b194a650a912090f",
	13: "c52c0ee5d84264471806290a3f2c4cecfc5490626bf912d01f240d7a274b371e",
	14: "be609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2",
	15: "be609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2",
	302: "c84148344eb461be363f0b49a7c73bb603f78113b25c2fc4624873716fce2daa",
	401: "ec098504a817c800825208943535353535353535353535353535353535353535880de0b6b3a764000080018080",
	402: "daf5a779ae972f972197303d7b574746c7ef83eadac0f2791ad23db92e4c8e53",
	403: "f86c098504a817c800825208943535353535353535353535353535353535353535880de0b6b3a76400008025a028ef61340bd939bc2195fe537567866003e1a15d3c71ff63e1590620aa636276a067cbe9d8997f761aecb703304b3800ccf555c9f3dc64214b297fb1966a3b6d83",
	404: "9d8a62f656a8d1615c1294fd71e9cfb3e4855a4f",
	411: "01ca018080825208808080c0",
	412: "fcc78465d82c14f045f0071864b93af0f92df6d4fa2e7016a468c3be0bc55571",
	421: "04f83b018080808252089400000000000000000000000000000000000000008080c0dbda8094000000000000000000000000000000000000000080800102",
	422: "fe5eadc4d5f93113d134fc9444629e85e768a6e85bbafb13ae0d4c9778037b87",
	424: ANVIL0,
	431: "11916096a47ab20a4cff9edc287014e0578c74e449eb0e4b4b5bb0d3c9982bcb",
	433: ANVIL0,
	501: ERC20_TRANSFER,
	502: ERC20_APPROVE,
	503: ERC20_TRANSFER_FROM,
	504: ERC20_TRANSFER,
	505: ERC20_APPROVE,
	506: ERC20_TRANSFER_FROM,
	511: ERC721_APPROVE,
	512: ERC721_SET_TRUE,
	513: ERC721_SET_FALSE,
	514: ERC721_STF_DATA,
	515: ERC721_STF_3,
	516: ERC721_APPROVE,
	517: ERC721_SET_TRUE,
	518: ERC721_STF_DATA,
	519: ERC721_STF_3,
	521: ERC1155_STF,
	522: ERC1155_BATCH_ONE,
	523: ERC1155_BATCH_EMPTY,
	524: ERC721_SET_TRUE,
	525: ERC1155_STF,
	526: ERC1155_BATCH_ONE,
	527: ERC721_SET_TRUE,
	602: FIXTURE_RAW_TX.slice(2),
});

const EXPECTED_TEXT = Object.freeze({
	11: "Mail(Person from,Person to,string contents)Person(string name,address wallet)",
	301: SIWE_SPEC,
	303: SIWE_ANVIL_TEXT,
});

// Known digests verified independently with OpenSSL KECCAK-256 from the
// documented EIP-191/EIP-712/EIP-155/EIP-7702 preimages.
const SIGNATURE_DIGESTS = Object.freeze({
	16: "be609aee343fb3c4b28e1df9e632fca64fcfaede20f02e86244efddf30957bd2",
	21: "d9eba16ed0ecae432b71fe008c98cc872bb4cc214d3220a36f365326cf807d68",
	304: "3309f06defb9913430cf24686f3b18aefac0d39e50537e60ce3dc7976ab10bc2",
	413: "fcc78465d82c14f045f0071864b93af0f92df6d4fa2e7016a468c3be0bc55571",
	423: "fe5eadc4d5f93113d134fc9444629e85e768a6e85bbafb13ae0d4c9778037b87",
	432: "11916096a47ab20a4cff9edc287014e0578c74e449eb0e4b4b5bb0d3c9982bcb",
	601: "d9eba16ed0ecae432b71fe008c98cc872bb4cc214d3220a36f365326cf807d68",
});

function word(value) {
	const hex = BigInt(value).toString(16).padStart(64, "0");
	if (hex.length > 64) {
		throw new Error("word overflow");
	}
	return hex;
}

function addr_word(address) {
	if (!/^[0-9a-f]{40}$/i.test(address)) {
		throw new Error("invalid address");
	}
	return "00".repeat(12) + address.toLowerCase();
}

function odin_root() {
	if (process.env.ODIN_ROOT) {
		return process.env.ODIN_ROOT;
	}
	return execFileSync("odin", ["root"], { encoding: "utf8" }).trim();
}

function install_runtime() {
	globalThis.window = globalThis;
	globalThis.document = { getElementById: () => undefined, hidden: false, title: "" };
	require(path.join(odin_root(), "core", "sys", "wasm", "js", "odin.js"));
}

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
	const temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-signing-test-"));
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
	return Buffer.from(new Uint8Array(wmi.memory.buffer, ptr >>> 0, len));
}

function instantiate(wasm_bytes) {
	const wmi = new window.odin.WasmMemoryInterface();
	wmi.setIntSize(4);
	const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
	const reports = [];
	const imports = {
		...base_imports,
		evm_signing_test: {
			signing_test_report(case_id, status, ptr, len) {
				reports.push({
					case_id: Number(case_id),
					status: Number(status),
					value: read_bytes(wmi, Number(ptr) >>> 0, Number(len)),
				});
			},
		},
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

// Independent secp256k1 ECDSA verification over a known digest and public key.
const SECP_P = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2Fn;
const SECP_N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141n;
const SECP_G = [
	0x79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798n,
	0x483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8n,
];

function mod(value, m) {
	const out = value % m;
	return out >= 0n ? out : out + m;
}

function mod_pow(base, exp, m) {
	let result = 1n;
	let b = mod(base, m);
	let e = exp;
	while (e > 0n) {
		if (e & 1n) {
			result = (result * b) % m;
		}
		b = (b * b) % m;
		e >>= 1n;
	}
	return result;
}

function point_add(p1, p2) {
	if (p1 === null) {
		return p2;
	}
	if (p2 === null) {
		return p1;
	}
	const [x1, y1] = p1;
	const [x2, y2] = p2;
	if (x1 === x2) {
		if (mod(y1 + y2, SECP_P) === 0n) {
			return null;
		}
		const slope = mod(3n * x1 * x1 * mod_pow(2n * y1, SECP_P - 2n, SECP_P), SECP_P);
		const x3 = mod(slope * slope - 2n * x1, SECP_P);
		return [x3, mod(slope * (x1 - x3) - y1, SECP_P)];
	}
	const slope = mod((y2 - y1) * mod_pow(x2 - x1, SECP_P - 2n, SECP_P), SECP_P);
	const x3 = mod(slope * slope - x1 - x2, SECP_P);
	return [x3, mod(slope * (x1 - x3) - y1, SECP_P)];
}

function point_mul(k, point) {
	let result = null;
	let addend = point;
	let n = k;
	while (n > 0n) {
		if (n & 1n) {
			result = point_add(result, addend);
		}
		addend = point_add(addend, addend);
		n >>= 1n;
	}
	return result;
}

const ANVIL_PUBLIC = point_mul(BigInt("0x" + ANVIL_KEY), SECP_G);

function verify_ecdsa(digest_hex, sig, pub) {
	if (!sig || sig.length !== 65) {
		return false;
	}
	const r = BigInt("0x" + sig.subarray(0, 32).toString("hex"));
	const s = BigInt("0x" + sig.subarray(32, 64).toString("hex"));
	const parity = sig[64];
	if (r <= 0n || r >= SECP_N || s <= 0n || s >= SECP_N || s > (SECP_N >> 1n) ||
		parity > 1) {
		return false;
	}
	const e = BigInt("0x" + digest_hex);
	const w = mod_pow(s, SECP_N - 2n, SECP_N);
	const u1 = mod(e * w, SECP_N);
	const u2 = mod(r * w, SECP_N);
	const point = point_add(point_mul(u1, SECP_G), point_mul(u2, pub));
	return point !== null && mod(point[0], SECP_N) === r;
}

module.exports = {
	ANVIL_KEY,
	ANVIL0,
	ANVIL1,
	TOKEN20,
	TOKEN721,
	TOKEN1155,
	SIWE_SPEC,
	SIWE_ANVIL_TEXT,
	FIXTURE_RAW_TX,
	FIXTURE_TX_HASH,
	EXPECTED_HEX,
	EXPECTED_TEXT,
	SIGNATURE_DIGESTS,
	ANVIL_PUBLIC,
	odin_root,
	install_runtime,
	build_opt_in_wasm,
	instantiate,
	verify_ecdsa,
};
