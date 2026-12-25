import * as ox from "ox";
const { Address, Hash, Hex, Secp256k1, TxEnvelopeEip1559, TxEnvelopeEip7702, TypedData } = ox;
import {
	FNV_OFFSET,
	LOOP,
	POOL_N,
	VERIFY,
	consumeBig,
	consumeBytes,
	consumeStr,
	fnvBytes,
	fnvHex,
	fnvStr,
	fnvU256,
	hexToBytes,
} from "./util.mjs";

function keccakRow(f, which, mode, iters) {
	const buf = f.keccak[which];
	const last = buf.length - 1;
	if (mode === VERIFY) {
		let h = FNV_OFFSET;
		for (let i = 0; i < 8; i++) {
			const orig = buf[last];
			buf[last] = (i + 1) & 0xff;
			h = fnvBytes(h, Hash.keccak256(buf));
			buf[last] = orig;
		}
		return h;
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		buf[last] = i & 0xff;
		sink = consumeBytes(sink, Hash.keccak256(buf));
	}
	return sink;
}

export function row_keccak_32(f, mode, iters) { return keccakRow(f, 0, mode, iters); }
export function row_keccak_68(f, mode, iters) { return keccakRow(f, 1, mode, iters); }
export function row_keccak_4096(f, mode, iters) { return keccakRow(f, 2, mode, iters); }

function addrParseRow(f, checksummed, mode, iters) {
	if (mode === VERIFY) {
		let h = FNV_OFFSET;
		const list = checksummed ? f.addrChecksum : f.addrLower;
		for (let i = 0; i < 8; i++) {
			const a = Address.from(list[i]);
			h = fnvBytes(h, hexToBytes(a));
		}
		return h;
	}
	let sink = 0;
	const pool = checksummed ? f.poolChecksum : f.poolLower;
	for (let i = 0; i < iters; i++) {
		const s = pool[i % POOL_N];
		const a = Address.from(s);
		sink = consumeStr(sink, a);
	}
	return sink;
}

export function row_address_parse_lower(f, mode, iters) { return addrParseRow(f, false, mode, iters); }
export function row_address_parse_checksum(f, mode, iters) { return addrParseRow(f, true, mode, iters); }

export function row_address_checksum_write(f, mode, iters) {
	if (mode === VERIFY) {
		let h = FNV_OFFSET;
		for (let i = 0; i < 8; i++) {
			const cs = Address.checksum(f.addrLower[i]);
			if (cs !== f.addrChecksum[i]) throw new Error("checksum fixture mismatch");
			h = fnvStr(h, cs);
		}
		return h;
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		sink = consumeStr(sink, Address.checksum(f.poolLower[i % POOL_N]));
	}
	return sink;
}

export function row_u256_dec_read(f, mode, iters) {
	if (mode === VERIFY) {
		let h = FNV_OFFSET;
		for (let i = 0; i < 8; i++) h = fnvU256(h, BigInt(f.u256Dec[i]));
		return h;
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) sink = consumeBig(sink, BigInt(f.u256Dec[i & 7]));
	return sink;
}

export function row_u256_hex_read(f, mode, iters) {
	if (mode === VERIFY) {
		let h = FNV_OFFSET;
		for (let i = 0; i < 8; i++) h = fnvU256(h, Hex.toBigInt(f.u256Hex[i]));
		return h;
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) sink = consumeBig(sink, Hex.toBigInt(f.u256Hex[i & 7]));
	return sink;
}

export function row_u256_dec_write(f, mode, iters) {
	if (mode === VERIFY) {
		let h = FNV_OFFSET;
		for (let i = 0; i < 8; i++) {
			const s = f.u256DecBig[i].toString();
			if (s !== f.u256Dec[i]) throw new Error("decimal write mismatch");
			h = fnvStr(h, s);
		}
		return h;
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) sink = consumeStr(sink, f.u256DecBig[i & 7].toString());
	return sink;
}

export function row_u256_hex_write(f, mode, iters) {
	if (mode === VERIFY) {
		let h = FNV_OFFSET;
		for (let i = 0; i < 8; i++) {
			const s = Hex.fromNumber(f.u256HexBig[i]);
			if (s !== f.u256Hex[i]) throw new Error("hex write mismatch: " + s);
			h = fnvStr(h, s);
		}
		return h;
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) sink = consumeStr(sink, Hex.fromNumber(f.u256HexBig[i & 7]));
	return sink;
}

export function row_tx1559_encode(f, mode, iters) {
	if (mode === VERIFY) {
		const raw = TxEnvelopeEip1559.serialize(f.tx1559Env);
		if (raw !== f.tx1559Raw) throw new Error("tx1559 encode fixture mismatch");
		return fnvHex(FNV_OFFSET, raw);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) sink = consumeStr(sink, TxEnvelopeEip1559.serialize(f.tx1559Env));
	return sink;
}

export function row_tx1559_hash(f, mode, iters) {
	if (mode === VERIFY) {
		const h = TxEnvelopeEip1559.hash(f.tx1559Env);
		if (h !== f.tx1559Hash) throw new Error("tx1559 hash fixture mismatch");
		return fnvHex(FNV_OFFSET, h);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) sink = consumeStr(sink, TxEnvelopeEip1559.hash(f.tx1559Env));
	return sink;
}

export function row_tx1559_decode(f, mode, iters) {
	if (mode === VERIFY) {
		const env = TxEnvelopeEip1559.deserialize(f.tx1559Raw);
		const raw = TxEnvelopeEip1559.serialize(env);
		if (raw !== f.tx1559Raw) throw new Error("tx1559 roundtrip mismatch");
		return fnvHex(FNV_OFFSET, raw);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		const env = TxEnvelopeEip1559.deserialize(f.tx1559Raw);
		sink = consumeStr(sink, TxEnvelopeEip1559.serialize(env));
	}
	return sink;
}

export function row_tx7702_encode(f, mode, iters) {
	if (mode === VERIFY) {
		const raw = TxEnvelopeEip7702.serialize(f.tx7702Env);
		if (raw !== f.tx7702Raw) throw new Error("tx7702 encode fixture mismatch");
		return fnvHex(FNV_OFFSET, raw);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) sink = consumeStr(sink, TxEnvelopeEip7702.serialize(f.tx7702Env));
	return sink;
}

export function row_eip712_permit_hash(f, mode, iters) {
	if (mode === VERIFY) {
		const h = TypedData.getSignPayload(f.permitTd);
		if (h !== f.permitHash) throw new Error("permit hash fixture mismatch");
		return fnvHex(FNV_OFFSET, h);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) sink = consumeStr(sink, TypedData.getSignPayload(f.permitTd));
	return sink;
}

export function row_eip712_mail_hash(f, mode, iters) {
	if (mode === VERIFY) {
		const h = TypedData.getSignPayload(f.mailTd);
		if (h !== f.mailHash) throw new Error("mail hash fixture mismatch");
		return fnvHex(FNV_OFFSET, h);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) sink = consumeStr(sink, TypedData.getSignPayload(f.mailTd));
	return sink;
}

export function row_secp256k1_sign(f, mode, iters) {
	const canon = (sig) => {
		const r = sig.r.slice(2).padStart(64, "0");
		const s = sig.s.slice(2).padStart(64, "0");
		const p = (sig.yParity & 0xff).toString(16).padStart(2, "0");
		return "0x" + r + s + p;
	};
	if (mode === VERIFY) {
		const sig = Secp256k1.sign({ payload: f.secpPayload, privateKey: f.secpPriv });
		const hex = canon(sig);
		if (hex !== f.secpSigHex) throw new Error("secp signature mismatch " + hex);
		return fnvHex(FNV_OFFSET, hex);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		const sig = Secp256k1.sign({ payload: f.secpPayload, privateKey: f.secpPriv });
		sink = consumeStr(sink, sig.r);
		sink = consumeStr(sink, sig.s);
		sink = (sink ^ sig.yParity) | 0;
	}
	return sink;
}

export function row_secp256k1_recover(f, mode, iters) {
	if (mode === VERIFY) {
		const addr = Secp256k1.recoverAddress({ payload: f.secpPayload, signature: f.secpSig });
		if (addr.toLowerCase() !== f.secpAddr) throw new Error("secp recover mismatch");
		return fnvHex(FNV_OFFSET, addr);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		sink = consumeStr(sink, Secp256k1.recoverAddress({ payload: f.secpPayload, signature: f.secpSig }));
	}
	return sink;
}
