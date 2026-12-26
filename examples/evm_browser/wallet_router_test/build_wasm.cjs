// Isolated js_wasm32 build for the asynchronous wallet router suite.
"use strict";
const fs = require("fs"), os = require("os"), path = require("path");
const { spawnSync } = require("child_process");
const HERE = __dirname;
const REPO = path.resolve(HERE, "..", "..", "..");
const VET = ["-vet","-vet-style","-vet-semicolon","-vet-tabs","-vet-using-param","-vet-nil-deref","-vet-uninitialized","-vet-atomic-access","-disallow-do","-warnings-as-errors"];
const args = process.argv.slice(2);
let out_path = path.join(os.tmpdir(), "onaz_wallet_router_test.wasm");
let strict = false, check_only = false;
for (let i = 0; i < args.length; i += 1) {
  if (args[i] === "--out" && i + 1 < args.length) { out_path = path.resolve(args[i + 1]); i += 1; }
  else if (args[i].startsWith("--out:")) out_path = path.resolve(args[i].slice(6));
  else if (args[i] === "--strict") strict = true;
  else if (args[i] === "--check") check_only = true;
}
const replace = {};
function walk(dir) {
  let entries;
  try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch (_) { return; }
  for (const entry of entries) {
    if (entry.name === ".git" || entry.name === "node_modules") continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walk(full);
    else if (entry.name.endsWith("_test.odin")) replace[path.resolve(full)] = "";
  }
}
walk(path.join(REPO, "lib"));
const overlay = path.join(os.tmpdir(), `onaz-wallet-router-overlay-${process.pid}.json`);
const odin_args = [check_only ? "check" : "build", HERE, `-collection:onaz=${path.join(REPO, "lib")}`, "-target:js_wasm32", `-overlay:${overlay}`];
if (!check_only) odin_args.push(`-out:${out_path}`);
if (strict) odin_args.push(...VET);
try {
  fs.writeFileSync(overlay, JSON.stringify({ Replace: replace }));
  const result = spawnSync("odin", odin_args, { stdio: "inherit" });
  process.exitCode = result.status === null ? 1 : result.status;
} finally {
  try { fs.unlinkSync(overlay); } catch (_) {}
}
