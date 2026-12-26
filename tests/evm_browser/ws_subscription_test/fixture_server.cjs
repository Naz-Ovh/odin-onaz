// Dependency-free loopback WebSocket JSON-RPC fixture for the browser
// subscription runtime suite. Binds 127.0.0.1 only and never contacts a chain.
"use strict";

const crypto = require("crypto");
const http = require("http");

const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const TEST_SUB_ID = "0xcd0c3e8af590364c09d0fa6a1210faf5";
const TEST_PARENT_HASH = "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060";
const TEST_BLOCK_HASH = "0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6";
const TEST_MINER = "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266";
const TEST_LOG_ADDRESS = "0x70997970c51812dc3a010c7d01b50e0d17dc79c8";
const NEW_HEADS_RESULT = `{"baseFeePerGas":"0x3b9aca00","gasLimit":"0x1c9c380","gasUsed":"0x5208","hash":"${TEST_BLOCK_HASH}","miner":"${TEST_MINER}","number":"0x103a8b7","parentHash":"${TEST_PARENT_HASH}","timestamp":"0x66f0c0a0"}`;
const LOGS_RESULT = `{"address":"${TEST_LOG_ADDRESS}","topics":["${TEST_PARENT_HASH}"],"data":"0x0000000000000000000000000000000000000000000000000000000000000001","blockNumber":"0x103a8b7","blockHash":"${TEST_BLOCK_HASH}","transactionHash":"${TEST_PARENT_HASH}","transactionIndex":"0x0","logIndex":"0x0","removed":false}`;
const NEW_HEADS_NOTIFICATION = `{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"${TEST_SUB_ID}","result":${NEW_HEADS_RESULT}}}`;
const LOGS_NOTIFICATION = `{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"${TEST_SUB_ID}","result":${LOGS_RESULT}}}`;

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
	if (socket.destroyed || !socket.writable) {
		return;
	}
	try {
		socket.write(encode_ws_frame(0x1, Buffer.from(text, "utf8")));
	} catch (_err) {
		// Peer closed.
	}
}

function send_ws_close(socket, code) {
	if (socket.destroyed || !socket.writable) {
		return;
	}
	const payload = Buffer.alloc(2);
	payload.writeUInt16BE(code, 0);
	try {
		socket.write(encode_ws_frame(0x8, payload));
		socket.end();
	} catch (_err) {
		// Peer closed.
	}
}

function decode_ws_frames(buffer) {
	const frames = [];
	let offset = 0;
	while (buffer.length - offset >= 2) {
		const b0 = buffer[offset];
		const b1 = buffer[offset + 1];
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
		frames.push({ opcode, payload });
		offset = pos;
	}
	return { frames, rest: buffer.subarray(offset) };
}

function handle_upgrade(req, socket, head, stats) {
	if (!req.url || !req.url.startsWith("/ws")) {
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
	stats.connections += 1;
	socket.setNoDelay(true);

	let subscribed = false;
	const respond = (payload) => {
		let request;
		try {
			request = JSON.parse(payload.toString("utf8"));
		} catch (_err) {
			send_ws_close(socket, 1007);
			return;
		}
		if (!request || typeof request !== "object") {
			send_ws_close(socket, 1007);
			return;
		}
		stats.messages += 1;
		const id = request.id;
		const method = typeof request.method === "string" ? request.method : "";
		const params = request.params;
		stats.methods.push(method);
		switch (method) {
		case "eth_subscribe": {
			const kind = Array.isArray(params) ? params[0] : undefined;
			stats.subscribeParams.push(kind);
			subscribed = true;
			send_ws_text(socket, JSON.stringify({ jsonrpc: "2.0", id, result: TEST_SUB_ID }));
			if (kind === "newHeads") {
				send_ws_text(socket, NEW_HEADS_NOTIFICATION);
			} else if (kind === "logs") {
				send_ws_text(socket, LOGS_NOTIFICATION);
			}
			return;
		}
		case "eth_unsubscribe": {
			const sub = Array.isArray(params) ? params[0] : undefined;
			stats.unsubscribeParams.push(sub);
			if (sub === TEST_SUB_ID) {
				subscribed = false;
			}
			send_ws_text(socket, JSON.stringify({ jsonrpc: "2.0", id, result: sub === TEST_SUB_ID }));
			return;
		}
		case "eth_chainId":
			send_ws_text(socket, JSON.stringify({ jsonrpc: "2.0", id, result: "0x7a69" }));
			return;
		case "eth_fixture_close":
			stats.serverCloses += 1;
			send_ws_close(socket, 1011);
			return;
		case "eth_fixture_bad_json":
			send_ws_text(socket, "{\"jsonrpc\":");
			return;
		case "eth_fixture_bad_method":
			send_ws_text(socket, "{\"jsonrpc\":\"2.0\",\"method\":123}");
			return;
		case "eth_fixture_bad_object":
			send_ws_text(socket, "{\"jsonrpc\":\"2.0\",\"params\":{\"subscription\":\"0x1\",\"result\":{}}}");
			return;
		case "eth_fixture_both":
			send_ws_text(socket, JSON.stringify({
				jsonrpc: "2.0",
				id,
				result: "0x1",
				error: { code: 1, message: "both" },
			}));
			return;
		case "eth_fixture_bad_sub":
			send_ws_text(socket, "{\"jsonrpc\":\"2.0\",\"method\":\"eth_subscription\",\"params\":{\"subscription\":1,\"result\":{}}}");
			send_ws_text(socket, JSON.stringify({ jsonrpc: "2.0", id, result: "0x1" }));
			return;
		case "eth_fixture_oversize_note":
			send_ws_text(socket,
				`{"jsonrpc":"2.0","method":"eth_subscription","params":{"subscription":"${TEST_SUB_ID}","result":"0x${"a".repeat(1400)}"}}`);
			send_ws_text(socket, JSON.stringify({ jsonrpc: "2.0", id, result: "0x1" }));
			return;
		case "eth_fixture_notify_logs":
			if (subscribed) {
				send_ws_text(socket, LOGS_NOTIFICATION);
			}
			send_ws_text(socket, JSON.stringify({ jsonrpc: "2.0", id, result: "0x1" }));
			return;
		default:
			send_ws_text(socket, JSON.stringify({
				jsonrpc: "2.0",
				id,
				error: { code: -32601, message: "method not found" },
			}));
		}
	};

	let pending = Buffer.alloc(0);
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
	socket.on("data", on_data);
	socket.on("error", () => {});
	if (head && head.length > 0) {
		on_data(head);
	}
}

function start_fixture_server() {
	const stats = {
		connections: 0,
		messages: 0,
		methods: [],
		subscribeParams: [],
		unsubscribeParams: [],
		serverCloses: 0,
	};
	const sockets = new Set();
	const server = http.createServer((_req, res) => {
		res.writeHead(404, { "Content-Type": "text/plain" });
		res.end("not found");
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
		server.listen(0, "127.0.0.1", () => {
			const port = server.address().port;
			resolve({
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
	TEST_SUB_ID,
	NEW_HEADS_RESULT,
	LOGS_RESULT,
	TEST_PARENT_HASH,
	TEST_BLOCK_HASH,
	TEST_MINER,
	TEST_LOG_ADDRESS,
};
