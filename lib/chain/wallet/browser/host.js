// Dependency-free browser/worker/Node host bridge for encrypted opaque wallet
// blobs in IndexedDB. It uses only indexedDB, Uint8Array, TextDecoder and the
// Odin wasm memory interface. It never logs, never stores passwords or keys,
// and never makes network requests. Configure database and isolated slot names
// from the application; the checked-in file contains no secrets.
(function (root, factory) {
	"use strict";
	const api = factory();
	if (typeof module === "object" && module.exports) {
		module.exports = api;
	}
	if (root) {
		root.onazWalletHost = api;
	}
})(typeof globalThis !== "undefined" ? globalThis : this, function () {
	"use strict";

	const MODULE = "onaz_wallet_bridge";
	const STORE_NAME = "blobs";
	const DB_VERSION = 1;
	const RECORD_VERSION = 1;
	const MAX_BLOB_BYTES = 1 << 20;
	const MAX_NAME_BYTES = 256;
	const MAX_I32 = 0x7fffffff;
	const MAX_SAFE_INTEGER = 9007199254740991;
	const STATUS = Object.freeze({
		OK: 0,
		NOT_FOUND: 1,
		CONFLICT: 2,
		TOO_LARGE: 3,
		CORRUPT: 4,
		IO_FAILED: 5,
		BLOCKED: 6,
		NOT_CONFIGURED: 7,
		BUSY: 8,
		CLOSED: 9,
		UNSUPPORTED_DURABILITY: 10,
		VERSION_CHANGED: 11,
		INVALID_PARAMS: 12,
		REVISION_OVERFLOW: 13,
		OVERFLOW: 14,
		ALLOCATION_FAILED: 15,
		INTERNAL: 16,
	});

	const decoder = new TextDecoder("utf-8", { fatal: true });

	function to_safe_uint(value, max) {
		let n;
		if (typeof value === "bigint") {
			if (value < 0n || value > BigInt(max)) {
				return null;
			}
			n = Number(value);
		} else if (typeof value === "number" && Number.isSafeInteger(value) &&
			value >= 0 && value <= max) {
			n = value;
		} else {
			return null;
		}
		if (!Number.isSafeInteger(n) || n < 0 || n > max) {
			return null;
		}
		return n;
	}

	function map_idb_error(err) {
		if (err && typeof err.name === "string") {
			if (err.name === "BlockedError") {
				return STATUS.BLOCKED;
			}
			if (err.name === "VersionError") {
				return STATUS.VERSION_CHANGED;
			}
			if (err.name === "InvalidStateError") {
				return STATUS.CLOSED;
			}
		}
		return STATUS.IO_FAILED;
	}

	function parse_record(record, max_bytes) {
		if (!record || typeof record !== "object") {
			return { ok: false, status: STATUS.CORRUPT };
		}
		if (record.version !== RECORD_VERSION) {
			return { ok: false, status: STATUS.CORRUPT };
		}
		if (!Number.isSafeInteger(record.revision) || record.revision < 1 ||
			record.revision > MAX_SAFE_INTEGER) {
			return { ok: false, status: STATUS.CORRUPT };
		}
		if (!(record.bytes instanceof Uint8Array)) {
			return { ok: false, status: STATUS.CORRUPT };
		}
		if (record.bytes.byteLength > max_bytes) {
			return { ok: false, status: STATUS.TOO_LARGE };
		}
		return { ok: true, revision: record.revision, bytes: record.bytes };
	}

	function create_imports(wmi, options) {
		options = options || {};
		const idb = Object.prototype.hasOwnProperty.call(options, "indexedDB")
			? options.indexedDB
			: (typeof indexedDB !== "undefined" ? indexedDB : null);
		const channels = new Map();
		let next_handle = 1;

		function exports_ref() {
			const ex = wmi.exports;
			if (!ex || typeof ex.onaz_wallet_browser_deliver !== "function" ||
				typeof ex.onaz_wallet_browser_alloc !== "function" ||
				typeof ex.onaz_wallet_browser_free !== "function") {
				throw new Error("onazWalletHost: WasmMemoryInterface has no wallet exports yet");
			}
			return ex;
		}

		function context_ptr() {
			return exports_ref().default_context_ptr();
		}

		function new_handle() {
			while (next_handle <= 0x7fffffff && channels.has(next_handle)) {
				next_handle += 1;
			}
			if (next_handle > 0x7fffffff) {
				return 0;
			}
			const handle = next_handle;
			next_handle += 1;
			return handle;
		}

		function bytes_view(ptr, len, max_len) {
			if (typeof len !== "number" || !Number.isInteger(len) || len < 0 ||
				len > max_len) {
				return null;
			}
			if (len === 0) {
				return new Uint8Array(0);
			}
			if (!ptr) {
				return null;
			}
			const bytes = wmi.loadBytesUnshared(ptr, len);
			if (!(bytes instanceof Uint8Array) || bytes.byteLength !== len) {
				return null;
			}
			return bytes;
		}

		function is_active(channel, entry) {
			return channels.get(channel.handle) === channel &&
				!channel.closed &&
				!entry.finished &&
				channel.pending === entry;
		}

		function deliver_to_wasm(channel, entry, status, revision, bytes) {
			if (channel.closed || channels.get(channel.handle) !== channel) {
				return;
			}
			const ex = exports_ref();
			let ptr = 0;
			let len = 0;
			let out_status = status;
			let out_revision = revision;
			if (out_status === STATUS.OK && bytes && bytes.byteLength > 0) {
				if (bytes.byteLength > channel.max_bytes || bytes.byteLength > MAX_I32) {
					out_status = STATUS.TOO_LARGE;
					out_revision = 0;
				} else {
					const alloc_len = bytes.byteLength;
					try {
						ptr = ex.onaz_wallet_browser_alloc(alloc_len, context_ptr()) >>> 0;
					} catch (_err) {
						ptr = 0;
					}
					if (ptr === 0) {
						out_status = STATUS.ALLOCATION_FAILED;
						out_revision = 0;
					} else {
						const allocated_ptr = ptr;
						try {
							// ptr is the exact base returned by the Odin allocation; the view
							// is created after alloc so memory.grow cannot leave a stale buffer.
							const dst = new Uint8Array(wmi.memory.buffer, ptr, alloc_len);
							dst.set(bytes);
							len = alloc_len;
						} catch (_err) {
							// Copy failed: free the original allocation exactly once and never
							// pass its pointer to deliver with len=0 (which would leak it).
							ptr = 0;
							len = 0;
							out_status = STATUS.ALLOCATION_FAILED;
							out_revision = 0;
							try {
								ex.onaz_wallet_browser_free(allocated_ptr, alloc_len, context_ptr());
							} catch (_free_err) {
								// Free is best effort; no pointer is delivered.
							}
						}
					}
				}
			}
			ex.onaz_wallet_browser_deliver(
				channel.handle,
				BigInt(entry.op_id),
				out_status,
				BigInt(out_status === STATUS.OK ? out_revision : 0),
				ptr,
				len,
				context_ptr(),
			);
		}

		function complete_entry(entry, status, revision, bytes) {
			if (entry.finished) {
				return;
			}
			entry.finished = true;
			entry.tx = null;
			entry.bytes = null;
			const channel = entry.channel;
			if (channel.pending === entry) {
				channel.pending = null;
			}
			if (channel.closed || channels.get(channel.handle) !== channel) {
				return;
			}
			deliver_to_wasm(channel, entry, status, revision, bytes);
		}

		function abort_entry(entry, status) {
			if (entry.finished) {
				return;
			}
			entry.abort_status = status;
			const tx = entry.tx;
			if (!tx) {
				complete_entry(entry, status, 0, null);
				return;
			}
			try {
				tx.abort();
			} catch (_err) {
				entry.tx = null;
				complete_entry(entry, status, 0, null);
			}
		}

		function close_channel(handle) {
			const channel = channels.get(handle);
			if (!channel) {
				return;
			}
			channels.delete(handle);
			channel.closed = true;
			const entry = channel.pending;
			if (entry) {
				channel.pending = null;
				entry.finished = true;
				entry.fatal = STATUS.CLOSED;
				entry.bytes = null;
				const tx = entry.tx;
				entry.tx = null;
				if (tx) {
					try {
						tx.oncomplete = null;
						tx.onerror = null;
						tx.onabort = null;
					} catch (_err) {
						// Ignore handler cleanup failure.
					}
					try {
						tx.abort();
					} catch (_err) {
						// Transaction may already be finished.
					}
				}
			}
			if (channel.db) {
				const db = channel.db;
				channel.db = null;
				try {
					db.close();
				} catch (_err) {
					// Connection may already be closed.
				}
			}
		}

		function handle_versionchange(channel) {
			if (channel.closed) {
				return;
			}
			channel.fatal_status = STATUS.VERSION_CHANGED;
			if (channel.db) {
				const db = channel.db;
				channel.db = null;
				try {
					db.close();
				} catch (_err) {
					// Connection may already be closed.
				}
			}
			if (channel.pending) {
				abort_entry(channel.pending, STATUS.VERSION_CHANGED);
			}
		}

		function handle_database_close(channel) {
			if (channel.closed) {
				return;
			}
			channel.fatal_status = STATUS.CLOSED;
			channel.db = null;
			if (channel.pending) {
				abort_entry(channel.pending, STATUS.CLOSED);
			}
		}

		function open_db(channel) {
			if (channel.db) {
				return Promise.resolve(channel.db);
			}
			if (channel.fatal_status !== STATUS.OK) {
				return Promise.reject(channel.fatal_status);
			}
			if (channel.opening) {
				return channel.opening;
			}
			channel.opening = new Promise((resolve, reject) => {
				let settled = false;
				const fail = (status) => {
					if (settled) {
						return;
					}
					settled = true;
					if (channel.fatal_status === STATUS.OK) {
						channel.fatal_status = status;
					}
					reject(status);
				};
				let req;
				try {
					req = idb.open(channel.database, DB_VERSION);
				} catch (_err) {
					fail(STATUS.IO_FAILED);
					return;
				}
				req.onupgradeneeded = () => {
					if (settled || channel.closed || channel.fatal_status !== STATUS.OK) {
						// Abort an upgrade that lost its channel/blocked race; returning
						// without aborting would commit an empty v1 database without the
						// object store and permanently break later opens.
						try {
							if (req.transaction) {
								req.transaction.abort();
							}
						} catch (_abort_err) {
							// Upgrade transaction may already be aborted.
						}
						return;
					}
					try {
						const db = req.result;
						if (!db.objectStoreNames.contains(STORE_NAME)) {
							db.createObjectStore(STORE_NAME);
						}
					} catch (_err) {
						channel.upgrade_error = STATUS.IO_FAILED;
						try {
							req.transaction.abort();
						} catch (_abort_err) {
							// Upgrade transaction may already be aborted.
						}
					}
				};
				req.onerror = () => {
					fail(channel.upgrade_error || map_idb_error(req.error));
				};
				req.onblocked = () => {
					fail(STATUS.BLOCKED);
				};
				req.onsuccess = () => {
					const db = req.result;
					if (channel.closed || settled) {
						try {
							db.close();
						} catch (_err) {
							// Connection may already be closed.
						}
						return;
					}
					settled = true;
					channel.db = db;
					db.onversionchange = () => handle_versionchange(channel);
					db.onclose = () => handle_database_close(channel);
					resolve(db);
				};
			});
			return channel.opening;
		}

		function start_operation(channel, entry, runner) {
			channel.pending = entry;
			open_db(channel).then((db) => {
				if (!is_active(channel, entry)) {
					return;
				}
				try {
					runner(entry, db);
				} catch (_err) {
					if (entry.tx) {
						abort_entry(entry, STATUS.IO_FAILED);
					} else {
						complete_entry(entry, STATUS.IO_FAILED, 0, null);
					}
				}
			}).catch((status) => {
				if (!is_active(channel, entry)) {
					return;
				}
				const code = typeof status === "number" ? status : STATUS.IO_FAILED;
				complete_entry(entry, code, 0, null);
			});
		}

		function run_load(entry, db) {
			const channel = entry.channel;
			let tx;
			try {
				tx = db.transaction(STORE_NAME, "readonly");
			} catch (_err) {
				complete_entry(entry, STATUS.IO_FAILED, 0, null);
				return;
			}
			entry.tx = tx;
			let record;
			let request_ok = false;
			tx.onerror = () => {};
			tx.onabort = () => {
				if (entry.finished || entry.tx !== tx) {
					return;
				}
				const status = entry.abort_status || map_idb_error(tx.error);
				entry.abort_status = 0;
				entry.tx = null;
				complete_entry(entry, status, 0, null);
			};
			tx.oncomplete = () => {
				if (entry.finished || entry.tx !== tx) {
					return;
				}
				entry.tx = null;
				if (!request_ok) {
					complete_entry(entry, STATUS.IO_FAILED, 0, null);
					return;
				}
				if (record === undefined) {
					complete_entry(entry, STATUS.NOT_FOUND, 0, null);
					return;
				}
				const parsed = parse_record(record, channel.max_bytes);
				if (!parsed.ok) {
					complete_entry(entry, parsed.status, 0, null);
					return;
				}
				complete_entry(entry, STATUS.OK, parsed.revision, parsed.bytes);
			};
			let req;
			try {
				req = tx.objectStore(STORE_NAME).get(channel.slot);
			} catch (_err) {
				abort_entry(entry, STATUS.IO_FAILED);
				return;
			}
			req.onsuccess = () => {
				if (entry.finished || entry.tx !== tx) {
					return;
				}
				record = req.result;
				request_ok = true;
			};
			req.onerror = () => {};
		}

		function run_save(entry, db) {
			const channel = entry.channel;
			let tx;
			try {
				tx = db.transaction(STORE_NAME, "readwrite", { durability: "strict" });
			} catch (err) {
				const status = err && err.name === "TypeError"
					? STATUS.UNSUPPORTED_DURABILITY
					: STATUS.IO_FAILED;
				complete_entry(entry, status, 0, null);
				return;
			}
			if (tx.durability !== "strict") {
				try {
					tx.abort();
				} catch (_err) {
					// Transaction may already be finished.
				}
				complete_entry(entry, STATUS.UNSUPPORTED_DURABILITY, 0, null);
				return;
			}
			entry.tx = tx;
			tx.onerror = () => {};
			tx.onabort = () => {
				if (entry.finished || entry.tx !== tx) {
					return;
				}
				const status = entry.abort_status || map_idb_error(tx.error);
				entry.abort_status = 0;
				entry.tx = null;
				complete_entry(entry, status, 0, null);
			};
			tx.oncomplete = () => {
				if (entry.finished || entry.tx !== tx) {
					return;
				}
				entry.tx = null;
				if (!entry.put_issued) {
					complete_entry(entry, STATUS.IO_FAILED, 0, null);
					return;
				}
				complete_entry(entry, STATUS.OK, entry.next_revision, null);
			};
			let store;
			try {
				store = tx.objectStore(STORE_NAME);
			} catch (_err) {
				abort_entry(entry, STATUS.IO_FAILED);
				return;
			}
			let get_req;
			try {
				get_req = store.get(channel.slot);
			} catch (_err) {
				abort_entry(entry, STATUS.IO_FAILED);
				return;
			}
			get_req.onsuccess = () => {
				if (entry.finished || entry.tx !== tx) {
					return;
				}
				const current = get_req.result;
				let current_revision = 0;
				if (current !== undefined) {
					const parsed = parse_record(current, channel.max_bytes);
					if (!parsed.ok) {
						abort_entry(entry, parsed.status);
						return;
					}
					current_revision = parsed.revision;
				}
				if (current_revision !== entry.expected_revision) {
					abort_entry(entry, STATUS.CONFLICT);
					return;
				}
				if (current_revision >= MAX_SAFE_INTEGER) {
					abort_entry(entry, STATUS.REVISION_OVERFLOW);
					return;
				}
				const next_revision = current_revision + 1;
				try {
					// put() structured-clones record synchronously; bytes is our
					// detached copy made before this async transaction started.
					store.put({
						version: RECORD_VERSION,
						revision: next_revision,
						bytes: entry.bytes,
					}, channel.slot);
				} catch (_err) {
					abort_entry(entry, STATUS.IO_FAILED);
					return;
				}
				entry.next_revision = next_revision;
				entry.put_issued = true;
				entry.bytes = null;
			};
			get_req.onerror = () => {};
		}

		function bridge_wallet_open(database_ptr, database_len, slot_ptr, slot_len, max_bytes) {
			if (!idb || typeof idb.open !== "function") {
				return 0;
			}
			const db_len = to_safe_uint(database_len, MAX_NAME_BYTES);
			const sl_len = to_safe_uint(slot_len, MAX_NAME_BYTES);
			const limit = to_safe_uint(max_bytes, MAX_BLOB_BYTES);
			if (db_len === null || sl_len === null || limit === null ||
				db_len === 0 || sl_len === 0 || limit === 0) {
				return 0;
			}
			let database;
			let slot;
			try {
				database = decoder.decode(bytes_view(database_ptr, db_len, MAX_NAME_BYTES));
				slot = decoder.decode(bytes_view(slot_ptr, sl_len, MAX_NAME_BYTES));
			} catch (_err) {
				return 0;
			}
			if (database.length === 0 || slot.length === 0) {
				return 0;
			}
			const handle = new_handle();
			if (handle === 0) {
				return 0;
			}
			channels.set(handle, {
				handle,
				database,
				slot,
				max_bytes: limit,
				db: null,
				opening: null,
				fatal_status: STATUS.OK,
				pending: null,
				closed: false,
			});
			return handle;
		}

		function bridge_wallet_close(handle) {
			const h = to_safe_uint(handle, MAX_I32);
			if (h === null) {
				return;
			}
			close_channel(h);
		}

		function bridge_wallet_load(handle, op_id) {
			const h = to_safe_uint(handle, MAX_I32);
			if (h === null) {
				return STATUS.INVALID_PARAMS;
			}
			const channel = channels.get(h);
			if (!channel || channel.closed) {
				return STATUS.CLOSED;
			}
			if (channel.fatal_status !== STATUS.OK) {
				return channel.fatal_status;
			}
			if (channel.pending) {
				return STATUS.BUSY;
			}
			const id = to_safe_uint(op_id, MAX_SAFE_INTEGER);
			if (id === null || id === 0) {
				return STATUS.INVALID_PARAMS;
			}
			const entry = {
				channel,
				op_id: id,
				kind: "load",
				finished: false,
				tx: null,
				abort_status: 0,
				bytes: null,
			};
			start_operation(channel, entry, run_load);
			return STATUS.OK;
		}

		function bridge_wallet_save(handle, op_id, data_ptr, data_len, expected_revision) {
			const h = to_safe_uint(handle, MAX_I32);
			if (h === null) {
				return STATUS.INVALID_PARAMS;
			}
			const channel = channels.get(h);
			if (!channel || channel.closed) {
				return STATUS.CLOSED;
			}
			if (channel.fatal_status !== STATUS.OK) {
				return channel.fatal_status;
			}
			if (channel.pending) {
				return STATUS.BUSY;
			}
			const id = to_safe_uint(op_id, MAX_SAFE_INTEGER);
			if (id === null || id === 0) {
				return STATUS.INVALID_PARAMS;
			}
			const revision = to_safe_uint(expected_revision, MAX_SAFE_INTEGER);
			if (revision === null) {
				return STATUS.REVISION_OVERFLOW;
			}
			if (revision >= MAX_SAFE_INTEGER) {
				return STATUS.REVISION_OVERFLOW;
			}
			if (typeof data_len !== "number" || !Number.isInteger(data_len) ||
				data_len < 0) {
				return STATUS.INVALID_PARAMS;
			}
			if (data_len > channel.max_bytes || data_len > MAX_I32) {
				return STATUS.TOO_LARGE;
			}
			let copy;
			try {
				const view = bytes_view(data_ptr, data_len, channel.max_bytes);
				if (view === null) {
					return STATUS.INVALID_PARAMS;
				}
				// Copy once synchronously so later wasm memory.grow or reuse can
				// never mutate the pending IndexedDB record.
				copy = view.slice();
			} catch (_err) {
				return STATUS.ALLOCATION_FAILED;
			}
			if (copy.byteLength !== data_len) {
				return STATUS.INTERNAL;
			}
			const entry = {
				channel,
				op_id: id,
				kind: "save",
				finished: false,
				tx: null,
				abort_status: 0,
				bytes: copy,
				expected_revision: revision,
				next_revision: 0,
				put_issued: false,
			};
			start_operation(channel, entry, run_save);
			return STATUS.OK;
		}

		return {
			[MODULE]: {
				bridge_wallet_open,
				bridge_wallet_close,
				bridge_wallet_load,
				bridge_wallet_save,
			},
		};
	}

	return {
		MODULE,
		STATUS,
		create_imports,
	};
});
