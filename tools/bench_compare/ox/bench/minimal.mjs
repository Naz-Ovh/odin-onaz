import { Secp256k1, TxEnvelopeEip1559 } from "ox";

const env = TxEnvelopeEip1559.from({
	chainId: 1,
	nonce: 0n,
	maxPriorityFeePerGas: 1_000_000_000n,
	maxFeePerGas: 20_000_000_000n,
	gas: 21000n,
	to: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8",
	value: 1n,
});
const signature = Secp256k1.sign({
	payload: TxEnvelopeEip1559.getSignPayload(env),
	privateKey: "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80",
});
const raw = TxEnvelopeEip1559.serialize(env, { signature });
console.log(raw.length);
