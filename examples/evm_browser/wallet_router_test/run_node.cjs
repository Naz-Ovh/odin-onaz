// Runs the js_wasm32 wallet router suite over the real Fetch and provider
// browser adapters against a local loopback JSON-RPC fixture.
"use strict";
const fs = require("fs"), os = require("os"), path = require("path");
const http = require("http");
const { execFileSync, spawnSync } = require("child_process");
const HERE = __dirname;
const REPO = path.resolve(HERE, "..", "..", "..");
const HOST_JS = path.join(REPO, "lib", "chain", "evm", "rpc", "browser", "host.js");
const RAW_HASH = "0x" + "ab".repeat(32);

function odin_root() {
  return process.env.ODIN_ROOT || execFileSync("odin", ["root"], { encoding: "utf8" }).trim();
}
function install_runtime() {
  globalThis.window = globalThis;
  globalThis.document = { getElementById: () => undefined, hidden: false, title: "" };
  require(path.join(odin_root(), "core", "sys", "wasm", "js", "odin.js"));
}

async function main() {
  const args = process.argv.slice(2);
  let wasm_path = args.find((a) => !a.startsWith("--"));
  let temp_dir = null;
  if (!wasm_path) {
    temp_dir = fs.mkdtempSync(path.join(os.tmpdir(), "onaz-wallet-router-"));
    wasm_path = path.join(temp_dir, "wallet_router_test.wasm");
    const r = spawnSync(process.execPath, [path.join(HERE, "build_wasm.cjs"), "--strict", "--out", wasm_path], { stdio: "inherit" });
    if (r.status !== 0) throw new Error(`build failed ${r.status}`);
  }
  const stats = { chain: 1, methods: [], rawSends: [] };
  const server = http.createServer((req, res) => {
    const chunks = [];
    req.on("data", (c) => chunks.push(c));
    req.on("end", () => {
      let body;
      try { body = JSON.parse(Buffer.concat(chunks).toString("utf8")); } catch (_) { res.writeHead(400); res.end(); return; }
      const id = body.id, method = body.method, params = body.params || [];
      stats.methods.push(method);
      const send = (result, delay = 0) => setTimeout(() => {
        const text = JSON.stringify({ jsonrpc: "2.0", id, result });
        res.writeHead(200, { "Content-Type": "application/json", "Content-Length": Buffer.byteLength(text) });
        res.end(text);
      }, delay);
      const fail = (code, message) => {
        const text = JSON.stringify({ jsonrpc: "2.0", id, error: { code, message } });
        res.writeHead(200, { "Content-Type": "application/json", "Content-Length": Buffer.byteLength(text) });
        res.end(text);
      };
      switch (method) {
      case "eth_chainId": send("0x" + stats.chain.toString(16)); break;
      case "eth_blockNumber": send("0x10", 25); break;
      case "eth_getBalance": send("0x5"); break;
      case "eth_feeHistory": send({ oldestBlock: "0x1", baseFeePerGas: ["0x64", "0x64"], gasUsedRatio: [0.5] }); break;
      case "eth_getTransactionCount": send("0x2"); break;
      case "eth_estimateGas": send("0x5208"); break;
      case "eth_maxPriorityFeePerGas": send("0x2"); break;
      case "eth_sendRawTransaction":
        if (typeof params[0] !== "string" || params[0].length < 4) { fail(-32602, "raw missing"); break; }
        stats.rawSends.push(params[0]);
        send(RAW_HASH);
        break;
      default: fail(-32601, "method not found");
      }
    });
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const port = server.address().port;
  const url = `http://127.0.0.1:${port}/rpc`;
  const provider_calls = [];
  const provider = {
    async request({ method, params }) {
      provider_calls.push(method);
      if (method === "eth_chainId") return "0x89";
      if (method === "eth_blockNumber") return "0x20";
      throw Object.assign(new Error("unsupported"), { code: -32601 });
    },
  };
  try {
    install_runtime();
    const host = require(HOST_JS);
    const bytes = fs.readFileSync(wasm_path);
    const wmi = new window.odin.WasmMemoryInterface();
    wmi.setIntSize(4);
    const base_imports = window.odin.setupDefaultImports(wmi, null, wmi.memory);
    const host_imports = host.create_imports(wmi, { provider });
    let resolve_done;
    const done = new Promise((resolve) => { resolve_done = resolve; });
    const encoder = new TextEncoder();
    const imports = {
      ...base_imports,
      ...host_imports,
      evm_wallet_router_test: {
        router_config_url(ptr, cap) {
          const b = encoder.encode(url);
          if (b.length > cap) return -1;
          new Uint8Array(wmi.memory.buffer, ptr, b.length).set(b);
          return b.length;
        },
        router_set_chain(id) { stats.chain = Number(id); },
        router_finish_later() { queueMicrotask(() => { const ex = wmi.exports; ex.wallet_router_test_finish(ex.default_context_ptr()); }); },
        router_done(ok, assertions, failures, leaks, bad_frees, first_code) {
          resolve_done({ ok: ok !== 0, assertions, failures, leaks, bad_frees, first_code });
        },
      },
    };
    const inst = await WebAssembly.instantiate(bytes, imports);
    const exports = inst.instance.exports;
    wmi.setExports(exports);
    wmi.setMemory(exports.memory);
    exports._start();
    const timer = new Promise((_, reject) => setTimeout(() => reject(new Error("wallet router test timed out")), 8000));
    const result = await Promise.race([done, timer]);
    console.log(`wallet_router_test result: ${JSON.stringify(result)} http=${stats.methods.length} raw=${stats.rawSends.length} provider=${provider_calls.length}`);
    if (!result.ok) throw new Error(`assertions failed: ${JSON.stringify(result)} first=${stateFirst(result)}`);
    if (result.failures !== 0) throw new Error(`failures ${result.failures}`);
    if (result.assertions < 30) throw new Error(`too few assertions ${result.assertions}`);
    if (result.leaks !== 0 || result.bad_frees !== 0) throw new Error(`leaks=${result.leaks} bad=${result.bad_frees}`);
    if (stats.rawSends.length !== 1) throw new Error(`expected exactly one raw send, saw ${stats.rawSends.length}`);
    if (provider_calls.length < 2) throw new Error(`expected provider adapter calls, saw ${provider_calls.length}`);
    if (!stats.methods.includes("eth_sendRawTransaction")) throw new Error("missing raw send request");
    console.log(`wallet_router_test: passed ${result.assertions} assertions`);
  } finally {
    await new Promise((resolve) => server.close(resolve));
    if (temp_dir) { try { fs.rmSync(temp_dir, { recursive: true, force: true }); } catch (_) {} }
  }
}
function stateFirst(result) { return JSON.stringify(result); }
main().catch((err) => { console.error(err); process.exit(1); });
