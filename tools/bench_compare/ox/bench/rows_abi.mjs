import * as ox from "ox";
const { AbiFunction, AbiParameters } = ox;
import {
	FNV_OFFSET,
	LOOP,
	VERIFY,
	consumeBig,
	consumeStr,
	fnvBytes,
	fnvHex,
	fnvU256,
	fnvU64,
	fnvU8,
	hexToBytes,
} from "./util.mjs";

function feedTransfer(h, vals) {
	const [addr, amount] = vals;
	return fnvU256(fnvBytes(h, hexToBytes(addr)), amount);
}

function consumeTransfer(sink, vals) {
	sink = consumeStr(sink, vals[0]);
	return consumeBig(sink, vals[1]);
}

export function row_erc20_encode_static(f, mode, iters) {
	if (mode === VERIFY) {
		let h = FNV_OFFSET;
		for (let i = 0; i < 8; i++) {
			const out = AbiFunction.encodeData(f.transferFnStatic, [f.transferAddr[i], f.transferAmount[i]]);
			if (out !== f.transferCalldata[i]) throw new Error("static encode fixture mismatch");
			h = fnvHex(h, out);
		}
		return h;
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		const idx = i & 7;
		const out = AbiFunction.encodeData(f.transferFnStatic, [f.transferAddr[idx], f.transferAmount[idx]]);
		sink = consumeStr(sink, out);
	}
	return sink;
}

export function row_erc20_encode_generated(f, mode, iters) { return row_erc20_encode_static(f, mode, iters); }
export function row_erc20_encode_dynamic(f, mode, iters) {
	if (mode === VERIFY) {
		let h = FNV_OFFSET;
		for (let i = 0; i < 8; i++) {
			const fn = AbiFunction.from(f.transferHuman);
			const out = AbiFunction.encodeData(fn, [f.transferAddr[i], f.transferAmount[i]]);
			if (out !== f.transferCalldata[i]) throw new Error("dynamic encode fixture mismatch");
			h = fnvHex(h, out);
		}
		return h;
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		const idx = i & 7;
		const fn = AbiFunction.from(f.transferHuman);
		const out = AbiFunction.encodeData(fn, [f.transferAddr[idx], f.transferAmount[idx]]);
		sink = consumeStr(sink, out);
	}
	return sink;
}

function decodeRow(f, isDynamic, mode, iters) {
	if (mode === VERIFY) {
		let h = FNV_OFFSET;
		for (let i = 0; i < 8; i++) {
			const fn = isDynamic ? AbiFunction.from(f.transferHuman) : f.transferFnStatic;
			const vals = AbiFunction.decodeData(fn, f.transferCalldata[i], { checksumAddress: false });
			h = feedTransfer(h, vals);
		}
		return h;
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		const idx = i & 7;
		const fn = isDynamic ? AbiFunction.from(f.transferHuman) : f.transferFnStatic;
		const vals = AbiFunction.decodeData(fn, f.transferCalldata[idx], { checksumAddress: false });
		sink = consumeTransfer(sink, vals);
	}
	return sink;
}

export function row_erc20_decode_static(f, mode, iters) { return decodeRow(f, false, mode, iters); }
export function row_erc20_decode_direct(f, mode, iters) { return decodeRow(f, false, mode, iters); }
export function row_erc20_decode_dynamic(f, mode, iters) { return decodeRow(f, true, mode, iters); }

function feedNested(h, result) {
	const arr = result[0];
	h = fnvU64(h, arr.length);
	for (const tuple of arr) {
		h = fnvBytes(h, hexToBytes(tuple[0]));
		h = fnvU256(h, tuple[1]);
		const data = hexToBytes(tuple[2]);
		h = fnvU64(h, data.length);
		h = fnvBytes(h, data);
	}
	return h;
}

export function row_tuple_array_encode(f, mode, iters) {
	if (mode === VERIFY) {
		const params = AbiParameters.from([f.nestedType]);
		const out = AbiParameters.encode(params, f.nestedEncodeArgs);
		if (out !== f.nestedEncoded) throw new Error("nested encode fixture mismatch");
		return fnvHex(FNV_OFFSET, out);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		const params = AbiParameters.from([f.nestedType]);
		const out = AbiParameters.encode(params, f.nestedEncodeArgs);
		sink = consumeStr(sink, out);
	}
	return sink;
}

export function row_tuple_array_decode(f, mode, iters) {
	if (mode === VERIFY) {
		const params = AbiParameters.from([f.nestedType]);
		const result = AbiParameters.decode(params, f.nestedEncoded, { checksumAddress: false });
		return feedNested(FNV_OFFSET, result);
	}
	let sink = 0;
	for (let i = 0; i < iters; i++) {
		const params = AbiParameters.from([f.nestedType]);
		const result = AbiParameters.decode(params, f.nestedEncoded, { checksumAddress: false });
		const arr = result[0];
		sink = (sink ^ arr.length) | 0;
		const first = arr[0];
		sink = consumeStr(sink, first[0]);
		sink = consumeBig(sink, first[1]);
		sink = consumeStr(sink, first[2]);
	}
	return sink;
}
