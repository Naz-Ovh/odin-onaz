// Local, dependency-free HTTP + WebSocket JSON-RPC fixture and static server
// for the js_wasm32 sample and Node runtime tests. It never contacts a live
// chain and contains no secrets.
"use strict";

const http = require("http");
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const { execFileSync } = require("child_process");
const { fixture_evm_rpc } = require("./fixture_evm.cjs");

const EXAMPLE_DIR = __dirname;
const REPO_ROOT = path.resolve(__dirname, "..", "..");
const HOST_JS_PATH = path.join(REPO_ROOT, "lib", "chain", "evm", "rpc", "browser", "host.js");
const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const NOTIFICATION_FRAME = JSON.stringify({
	jsonrpc: "2.0",
	method: "eth_subscription",
	params: {
		subscription: "0xfixture",
		result: { number: "0x1" },
	},
});

function odin_root() {
	if (process.env.ODIN_ROOT) {
		return process.env.ODIN_ROOT;
	}
	return execFileSync("odin", ["root"], { encoding: "utf8" }).trim();
}

function fixture_rpc(method, params) {
	switch (method) {
	case "eth_chainId":
		return { delay: 0, result: "0x7a69" };
	case "eth_blockNumber":
		return { delay: 20, result: "0x10" };
	case "eth_getBalance":
		return { delay: 160, result: "0xde0b6b3a7640000" };
	case "eth_fixture_slow":
		return { delay: 120, result: "0x1" };
	case "eth_fixture_reject":
		return { delay: 0, error: { code: 4001, message: "User rejected", data: "0x" } };
	case "eth_fixture_rpcError":
		return { delay: 0, error: { code: -32001, message: "fixture rpc error", data: "0xbeef" } };
	case "eth_fixture_big":
		return { delay: 0, result: "0x" + "a".repeat(256) };
	case "eth_fixture_close":
		return { delay: 200, close: true };
	case "eth_fixture_fanout_close":
		return { delay: 40, close: true };
	case "eth_fixture_hold":
		return { delay: 220, result: "0x99" };
	case "eth_fixture_bad_object":
		return { delay: 0, bad_object: true };
	case "eth_fixture_bad_method":
		return { delay: 0, bad_method: true };
	case "eth_fixture_bad_json":
		return { delay: 0, bad_json: true };
	default:
		return fixture_evm_rpc(method, params) ??
			{ delay: 0, error: { code: -32601, message: "method not found" } };
	}
}

function send_json(res, status, body) {
	const text = JSON.stringify(body);
	res.writeHead(status, {
		"Content-Type": "application/json",
		"Content-Length": Buffer.byteLength(text),
		"Cache-Control": "no-store",
	});
	res.end(text);
}

function read_body(req) {
	return new Promise((resolve, reject) => {
		const chunks = [];
		let total = 0;
		req.on("data", (chunk) => {
			total += chunk.length;
			if (total > 1024 * 1024) {
				reject(new Error("request too large"));
				req.destroy();
				return;
			}
			chunks.push(chunk);
		});
		req.on("end", () => resolve(Buffer.concat(chunks).toString("utf8")));
		req.on("error", reject);
	});
}

async function handle_rpc(req, res, pathname, stats) {
	stats.httpRequests += 1;
	let aborted = false;
	res.on("close", () => {
		if (!res.writableEnded) {
			aborted = true;
			stats.httpAborted += 1;
		}
	});
	let request;
	try {
		const raw = await read_body(req);
		request = JSON.parse(raw);
	} catch (_err) {
		send_json(res, 400, { jsonrpc: "2.0", id: null, error: { code: -32700, message: "parse error" } });
		return;
	}
	const id = request && typeof request === "object" ? request.id : null;
	const method = request && typeof request === "object" ? request.method : "";
	stats.httpMethods.push(method);
	if (method === "eth_sendRawTransaction" && request && Array.isArray(request.params) &&
		typeof request.params[0] === "string") {
		stats.sendRawParams.push(request.params[0]);
	}

	if (pathname === "/rpc-status500") {
		const text = "fixture http failure";
		res.writeHead(500, {
			"Content-Type": "text/plain",
			"Content-Length": Buffer.byteLength(text),
			"Cache-Control": "no-store",
		});
		res.end(text);
		return;
	}
	if (pathname === "/rpc-error") {
		send_json(res, 200, {
			jsonrpc: "2.0",
			id,
			error: { code: -32000, message: "fixture path error", data: "0xdead" },
		});
		return;
	}
	if (pathname === "/rpc-badjson") {
		const text = "this is not json";
		res.writeHead(200, {
			"Content-Type": "application/json",
			"Content-Length": Buffer.byteLength(text),
			"Cache-Control": "no-store",
		});
		res.end(text);
		return;
	}
	if (pathname === "/rpc-big") {
		send_json(res, 200, {
			jsonrpc: "2.0",
			id,
			result: "0x" + "b".repeat(256),
		});
		return;
	}

	const behavior = fixture_rpc(method, request && typeof request === "object" ? request.params : undefined);
	const respond = () => {
		if (aborted || res.destroyed || res.writableEnded) {
			return;
		}
		if (behavior.error) {
			send_json(res, 200, { jsonrpc: "2.0", id, error: behavior.error });
			return;
		}
		send_json(res, 200, { jsonrpc: "2.0", id, result: behavior.result });
	};
	if (behavior.delay > 0) {
		setTimeout(respond, behavior.delay);
	} else {
		respond();
	}
}

function ws_host_is_bad(host_header) {
	if (!host_header) {
		return false;
	}
	let name = host_header.toLowerCase();
	if (name.startsWith("[")) {
		const end = name.indexOf("]");
		name = end >= 0 ? name.slice(0, end + 1) : name;
	} else {
		name = name.split(":")[0];
	}
	return name !== "127.0.0.1" && name !== "localhost" && name !== "[::1]";
}

function encode_ws_frame(opcode, payload) {
	const len = payload.length;
	let header;
	if (len < 126) {
		header = Buffer.from([0x80 | opcode, len]);
	} else if (len <= 0xffff) {
		header = Buffer.alloc(4);
		header[0] = 0x80 | opcode;
		header[1] = 126;
		header.writeUInt16BE(len, 2);
	} else {
		header = Buffer.alloc(10);
		header[0] = 0x80 | opcode;
		header[1] = 127;
		header.writeBigUInt64BE(BigInt(len), 2);
	}
	return Buffer.concat([header, payload]);
}

function send_ws_text(socket, text) {
	if (socket.destroyed) {
		return;
	}
	try {
		socket.write(encode_ws_frame(0x1, Buffer.from(text, "utf8")));
	} catch (_err) {
		// Peer closed.
	}
}

function send_ws_close(socket, code) {
	if (socket.destroyed) {
		return;
	}
	const payload = Buffer.alloc(2);
	payload.writeUInt16BE(code, 0);
	try {
		socket.write(encode_ws_frame(0x8, payload));
	} catch (_err) {
		// Peer closed.
	}
	socket.end();
}

function decode_ws_frames(buffer) {
	const frames = [];
	let offset = 0;
	while (buffer.length - offset >= 2) {
		const b0 = buffer[offset];
		const b1 = buffer[offset + 1];
		const fin = (b0 & 0x80) !== 0;
		const opcode = b0 & 0x0f;
		const masked = (b1 & 0x80) !== 0;
		let len = b1 & 0x7f;
		let pos = offset + 2;
		if (len === 126) {
			if (buffer.length - pos < 2) {
				break;
			}
			len = buffer.readUInt16BE(pos);
			pos += 2;
		} else if (len === 127) {
			if (buffer.length - pos < 8) {
				break;
			}
			const big = buffer.readBigUInt64BE(pos);
			if (big > 16n * 1024n * 1024n) {
				throw new Error("frame too large");
			}
			len = Number(big);
			pos += 8;
		}
		let mask = null;
		if (masked) {
			if (buffer.length - pos < 4) {
				break;
			}
			mask = buffer.subarray(pos, pos + 4);
			pos += 4;
		}
		if (buffer.length - pos < len) {
			break;
		}
		const payload = Buffer.from(buffer.subarray(pos, pos + len));
		pos += len;
		if (mask) {
			for (let i = 0; i < payload.length; i += 1) {
				payload[i] ^= mask[i & 3];
			}
		}
		frames.push({ fin, opcode, payload });
		offset = pos;
	}
	return { frames, rest: buffer.subarray(offset) };
}

function handle_upgrade(req, socket, head, stats) {
	if (!req.url || !req.url.startsWith("/ws")) {
		socket.destroy();
		return;
	}
	if (ws_host_is_bad(req.headers.host)) {
		socket.write("HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n");
		socket.destroy();
		return;
	}
	const key = req.headers["sec-websocket-key"];
	if (!key) {
		socket.write("HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n");
		socket.destroy();
		return;
	}
	const accept = crypto.createHash("sha1").update(key + WS_GUID).digest("base64");
	socket.write(
		"HTTP/1.1 101 Switching Protocols\r\n" +
		"Upgrade: websocket\r\n" +
		"Connection: Upgrade\r\n" +
		"Sec-WebSocket-Accept: " + accept + "\r\n\r\n",
	);
	stats.wsConnections += 1;
	socket.setNoDelay(true);

	let pending = Buffer.alloc(0);
	const timers = new Set();
	const schedule = (fn, delay) => {
		const timer = setTimeout(() => {
			timers.delete(timer);
			fn();
		}, delay);
		timers.add(timer);
	};
	const respond = (payload) => {
		let request;
		try {
			request = JSON.parse(payload.toString("utf8"));
		} catch (_err) {
			send_ws_close(socket, 1007);
			return;
		}
		stats.wsMessages += 1;
		const id = request && typeof request === "object" ? request.id : null;
		const method = request && typeof request === "object" ? request.method : "";
		stats.wsMethods.push(method);
		const behavior = fixture_rpc(method, request && typeof request === "object" ? request.params : undefined);
		if (behavior.close) {
			const close_socket = () => {
				stats.wsServerCloses += 1;
				send_ws_close(socket, 1011);
			};
			if (behavior.delay > 0) {
				schedule(close_socket, behavior.delay);
			} else {
				close_socket();
			}
			return;
		}
		if (method === "eth_fixture_big") {
			send_ws_text(socket, JSON.stringify({
				jsonrpc: "2.0",
				id,
				result: "0x" + "c".repeat(256),
			}));
			return;
		}
		if (behavior.bad_object) {
			send_ws_text(socket, JSON.stringify({ jsonrpc: "2.0", params: { subscription: "0xbad" } }));
			return;
		}
		if (behavior.bad_method) {
			send_ws_text(socket, "{\"jsonrpc\":\"2.0\",\"method\":123}");
			return;
		}
		if (behavior.bad_json) {
			send_ws_text(socket, "{\"jsonrpc\":");
			return;
		}
		if (!socket.destroyed) {
			send_ws_text(socket, NOTIFICATION_FRAME);
		}
		const send_response = () => {
			if (socket.destroyed) {
				return;
			}
			const response = behavior.error
				? { jsonrpc: "2.0", id, error: behavior.error }
				: { jsonrpc: "2.0", id, result: behavior.result };
			send_ws_text(socket, JSON.stringify(response));
		};
		if (behavior.delay > 0) {
			schedule(send_response, behavior.delay);
		} else {
			send_response();
		}
	};

	const on_data = (chunk) => {
		pending = Buffer.concat([pending, chunk]);
		try {
			const decoded = decode_ws_frames(pending);
			pending = decoded.rest;
			for (const frame of decoded.frames) {
				if (frame.opcode === 0x1) {
					respond(frame.payload);
				} else if (frame.opcode === 0x8) {
					send_ws_close(socket, 1000);
				} else if (frame.opcode === 0x9) {
					socket.write(encode_ws_frame(0xa, frame.payload));
				}
			}
		} catch (_err) {
			send_ws_close(socket, 1009);
		}
	};
	const on_close = () => {
		for (const timer of timers) {
			clearTimeout(timer);
		}
		timers.clear();
		stats.wsCloses += 1;
	};
	socket.on("data", on_data);
	socket.on("close", on_close);
	socket.on("error", () => {});
	if (head && head.length > 0) {
		on_data(head);
	}
}

function serve_static(req, res, pathname, options) {
	const odin = options.odinRoot || odin_root();
	const files = {
		"/": { path: path.join(EXAMPLE_DIR, "index.html"), type: "text/html; charset=utf-8" },
		"/index.html": { path: path.join(EXAMPLE_DIR, "index.html"), type: "text/html; charset=utf-8" },
		"/loader.js": { path: path.join(EXAMPLE_DIR, "loader.js"), type: "text/javascript; charset=utf-8" },
		"/host.js": { path: HOST_JS_PATH, type: "text/javascript; charset=utf-8" },
		"/odin.js": { path: path.join(odin, "core", "sys", "wasm", "js", "odin.js"), type: "text/javascript; charset=utf-8" },
		"/evm_browser.wasm": {
			path: options.wasmPath || path.join(EXAMPLE_DIR, "evm_browser.wasm"),
			type: "application/wasm",
		},
	};
	const file = files[pathname];
	if (!file) {
		res.writeHead(404, { "Content-Type": "text/plain" });
		res.end("not found");
		return;
	}
	fs.readFile(file.path, (err, data) => {
		if (err) {
			res.writeHead(404, { "Content-Type": "text/plain" });
			res.end("missing: " + path.basename(file.path));
			return;
		}
		res.writeHead(200, {
			"Content-Type": file.type,
			"Content-Length": data.length,
			"Cache-Control": "no-store",
		});
		res.end(data);
	});
}

function create_fixture_provider() {
	const calls = [];
	return {
		calls,
		request(args) {
			const method = args && typeof args.method === "string" ? args.method : "";
			calls.push({ method, params: args ? args.params : undefined });
			const behavior = fixture_rpc(method, args ? args.params : undefined);
			return new Promise((resolve, reject) => {
				const finish = () => {
					if (behavior.error) {
						const error = new Error(behavior.error.message);
						error.code = behavior.error.code;
						if (behavior.error.data !== undefined) {
							error.data = behavior.error.data;
						}
						reject(error);
						return;
					}
					if (behavior.close) {
						reject(new Error("fixture close is unsupported by provider"));
						return;
					}
					resolve(behavior.result);
				};
				if (behavior.delay > 0) {
					setTimeout(finish, behavior.delay);
				} else {
					Promise.resolve().then(finish);
				}
			});
		},
	};
}

function start_fixture_server(options = {}) {
	const stats = {
		httpRequests: 0,
		httpAborted: 0,
		wsConnections: 0,
		wsMessages: 0,
		wsCloses: 0,
		wsServerCloses: 0,
		wsMethods: [],
		httpMethods: [],
		sendRawParams: [],
	};
	const sockets = new Set();
	const server = http.createServer((req, res) => {
		const pathname = (req.url || "/").split("?")[0];
		if (req.method === "POST" && pathname.startsWith("/rpc")) {
			handle_rpc(req, res, pathname, stats).catch(() => {
				if (!res.writableEnded) {
					res.writeHead(500, { "Content-Type": "text/plain" });
					res.end("fixture error");
				}
			});
			return;
		}
		if (req.method === "GET" || req.method === "HEAD") {
			serve_static(req, res, pathname, options);
			return;
		}
		res.writeHead(405, { "Content-Type": "text/plain" });
		res.end("method not allowed");
	});
	server.on("connection", (socket) => {
		sockets.add(socket);
		socket.on("close", () => sockets.delete(socket));
	});
	server.on("upgrade", (req, socket, head) => {
		sockets.add(socket);
		socket.on("close", () => sockets.delete(socket));
		handle_upgrade(req, socket, head, stats);
	});
	return new Promise((resolve, reject) => {
		server.once("error", reject);
		server.listen(options.port || 0, "127.0.0.1", () => {
			const address = server.address();
			const port = address.port;
			const base = `http://127.0.0.1:${port}`;
			resolve({
				baseUrl: base,
				fetchUrl: `${base}/rpc`,
				txUrl: `${base}/rpc`,
				fetchBigUrl: `${base}/rpc-big`,
				fetch500Url: `${base}/rpc-status500`,
				wsUrl: `ws://127.0.0.1:${port}/ws`,
				stats,
				close: () => new Promise((done) => {
					for (const socket of sockets) {
						try {
							socket.destroy();
						} catch (_err) {
							// Already closed.
						}
					}
					if (typeof server.closeAllConnections === "function") {
						server.closeAllConnections();
					}
					server.close(() => done());
				}),
			});
		});
	});
}

module.exports = {
	start_fixture_server,
	create_fixture_provider,
	fixture_rpc,
	HOST_JS_PATH,
	EXAMPLE_DIR,
};

if (require.main === module) {
	const args = process.argv.slice(2);
	let wasmPath = path.join(EXAMPLE_DIR, "evm_browser.wasm");
	let port = 0;
	for (let i = 0; i < args.length; i += 1) {
		if (args[i] === "--wasm" && i + 1 < args.length) {
			wasmPath = path.resolve(args[i + 1]);
			i += 1;
		} else if (args[i] === "--port" && i + 1 < args.length) {
			port = Number(args[i + 1]);
			i += 1;
		}
	}
	start_fixture_server({ wasmPath, port }).then((fixture) => {
		console.log(`evm_browser fixture: ${fixture.baseUrl}/`);
		console.log(`  fetch: ${fixture.fetchUrl}`);
		console.log(`  ws:    ${fixture.wsUrl}`);
		console.log("  add ?provider=fixture to exercise the injected provider adapter");
	}).catch((err) => {
		console.error(err);
		process.exit(1);
	});
}
