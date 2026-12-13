package tls12

import "core:crypto"
import "core:crypto/aead"
import "core:crypto/hash"
import "core:crypto/hmac"

// p_hash expands secret+seed into out (RFC 5246 section 5).
p_hash :: proc(algo: hash.Algorithm, secret, seed, out: []byte) {
	a_buf: [hash.MAX_DIGEST_SIZE]byte
	a := a_buf[:0]
	// A(1) = HMAC(secret, seed)
	tmp: [hash.MAX_DIGEST_SIZE]byte
	hmac.sum(algo, tmp[:hash.DIGEST_SIZES[algo]], seed, secret)
	copy(a_buf[:], tmp[:hash.DIGEST_SIZES[algo]])
	a = a_buf[:hash.DIGEST_SIZES[algo]]
	written := 0
	for written < len(out) {
		ctx: hmac.Context
		hmac.init(&ctx, algo, secret)
		hmac.update(&ctx, a)
		hmac.update(&ctx, seed)
		block: [hash.MAX_DIGEST_SIZE]byte
		hmac.final(&ctx, block[:hash.DIGEST_SIZES[algo]])
		want := min(hash.DIGEST_SIZES[algo], len(out) - written)
		copy(out[written:written + want], block[:want])
		written += want
		if written < len(out) {
			hmac.sum(algo, tmp[:hash.DIGEST_SIZES[algo]], a, secret)
			copy(a_buf[:], tmp[:hash.DIGEST_SIZES[algo]])
			a = a_buf[:hash.DIGEST_SIZES[algo]]
		}
	}
	crypto.zero_explicit(&a_buf, size_of(a_buf))
	crypto.zero_explicit(&tmp, size_of(tmp))
}

// prf is the TLS PRF: P_hash(secret, label || seed).
prf :: proc(algo: hash.Algorithm, secret, label, seed, out: []byte) {
	seed_buf: [1024]byte
	total := len(label) + len(seed)
	if total > len(seed_buf) {
		// Only called with bounded inputs (labels and hashes/randoms).
		ensure(false, "tls12: prf seed too large")
	}
	copy(seed_buf[:len(label)], label)
	copy(seed_buf[len(label):total], seed)
	p_hash(algo, secret, seed_buf[:total], out)
	crypto.zero_explicit(&seed_buf, size_of(seed_buf))
}

derive_master_secret :: proc(
	algo: hash.Algorithm,
	premaster: []byte,
	client_random, server_random: []byte,
	ems_hash: []byte,
	out_master: []byte,
) {
	ensure(len(out_master) == MASTER_SECRET_SIZE, "tls12: bad master size")
	if ems_hash != nil {
		prf(algo, premaster, transmute([]byte)string("extended master secret"), ems_hash, out_master)
		return
	}
	seed_buf: [64]byte
	ensure(len(client_random) == RANDOM_SIZE && len(server_random) == RANDOM_SIZE, "tls12: bad randoms")
	copy(seed_buf[:32], client_random)
	copy(seed_buf[32:64], server_random)
	prf(algo, premaster, transmute([]byte)string("master secret"), seed_buf[:], out_master)
	crypto.zero_explicit(&seed_buf, size_of(seed_buf))
}

// Key_Block is the split key material for one connection.
Key_Block :: struct {
	client_key: []byte,
	server_key: []byte,
	client_iv:  []byte,
	server_iv:  []byte,
}

derive_key_block :: proc(
	algo: hash.Algorithm,
	info: Suite_Info,
	master: []byte,
	client_random, server_random: []byte,
	out: []byte,
) -> Key_Block {
	need := 2 * info.key_size + 2 * info.iv_size
	ensure(len(out) >= need, "tls12: key block buffer too small")
	ensure(len(client_random) == RANDOM_SIZE && len(server_random) == RANDOM_SIZE, "tls12: bad randoms")
	seed_buf: [64]byte
	copy(seed_buf[:32], server_random)
	copy(seed_buf[32:64], client_random)
	prf(algo, master, transmute([]byte)string("key expansion"), seed_buf[:], out[:need])
	crypto.zero_explicit(&seed_buf, size_of(seed_buf))
	kb := out[:need]
	return Key_Block{
		client_key = kb[0:info.key_size],
		server_key = kb[info.key_size:2 * info.key_size],
		client_iv = kb[2 * info.key_size:2 * info.key_size + info.iv_size],
		server_iv = kb[2 * info.key_size + info.iv_size:],
	}
}

install_keys :: proc(st: ^State, kb: Key_Block) {
	copy(st.client_key[:], kb.client_key)
	copy(st.server_key[:], kb.server_key)
	copy(st.client_iv[:], kb.client_iv)
	copy(st.server_iv[:], kb.server_iv)
	aead.init(&st.tx_ctx, st.info.aead_algo, st.client_key[:st.info.key_size])
	aead.init(&st.rx_ctx, st.info.aead_algo, st.server_key[:st.info.key_size])
	st.tx_seq = 0
	st.rx_seq = 0
}

clear_secrets :: proc(st: ^State) {
	crypto.zero_explicit(&st.client_key, size_of(st.client_key))
	crypto.zero_explicit(&st.server_key, size_of(st.server_key))
	crypto.zero_explicit(&st.client_iv, size_of(st.client_iv))
	crypto.zero_explicit(&st.server_iv, size_of(st.server_iv))
	crypto.zero_explicit(&st.rx_buf, size_of(st.rx_buf))
	aead.reset(&st.tx_ctx)
	aead.reset(&st.rx_ctx)
}

finished_verify_data :: proc(
	algo: hash.Algorithm,
	master: []byte,
	label: string,
	transcript_hash: []byte,
	out: []byte,
) {
	prf(algo, master, transmute([]byte)label, transcript_hash, out)
}

