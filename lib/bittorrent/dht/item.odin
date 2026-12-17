package dht

// BEP 44 items: immutable (key = SHA-1 of the bencoded value) and
// mutable (key = SHA-1 of the ed25519 public key concatenated with
// the optional salt; the value is authenticated by an ed25519
// signature over the signed buffer). Values travel as their exact
// encoded bencode bytes, capped at ITEM_VALUE_MAX (1000) bytes.

import "core:crypto/ed25519"
import "core:crypto/hash"
import "core:mem"

ITEM_VALUE_MAX :: 1000
ITEM_SALT_MAX :: 64
ITEM_PUBKEY_SIZE :: 32
ITEM_SIG_SIZE :: 64

// Stored_Item is one BEP 44 value. value is the exact encoded bencode
// (owned, at most ITEM_VALUE_MAX bytes); salt is owned (empty for
// unsalted items). mutable items carry pubkey, seq and sig.
Stored_Item :: struct {
	target:  Node_Id,
	value:   []u8,
	mutable: bool,
	pubkey:  [ITEM_PUBKEY_SIZE]u8,
	salt:    []u8,
	seq:     i64,
	sig:     [ITEM_SIG_SIZE]u8,
}

// item_destroy frees the owned slices of a Stored_Item and zeroes it.
item_destroy :: proc(item: ^Stored_Item, allocator := context.allocator) {
	if item == nil {
		return
	}
	if len(item.value) > 0 {
		delete(item.value, allocator)
	}
	if len(item.salt) > 0 {
		delete(item.salt, allocator)
	}
	item^ = Stored_Item{}
}

// item_clone copies item's owned slices with allocator.
item_clone :: proc(item: Stored_Item, allocator: mem.Allocator) -> Stored_Item {
	out := item
	out.value = clone_bytes(item.value, allocator)
	out.salt = clone_bytes(item.salt, allocator)
	return out
}

sha1_of :: proc(parts: ..[]u8) -> Node_Id {
	ctx: hash.Context
	hash.init(&ctx, .Insecure_SHA1)
	for part in parts {
		if len(part) > 0 {
			hash.update(&ctx, part)
		}
	}
	out: Node_Id
	digest: [20]u8
	hash.final(&ctx, digest[:])
	copy(out[:], digest[:])
	return out
}

// item_target_immutable is the DHT key of an immutable item:
// SHA-1 of its encoded value. Values over the cap do not validate.
item_target_immutable :: proc(encoded_value: []u8) -> (target: Node_Id, ok: bool) {
	if len(encoded_value) == 0 || len(encoded_value) > ITEM_VALUE_MAX {
		return Node_Id{}, false
	}
	return sha1_of(encoded_value), true
}

// item_target_mutable is the DHT key of a mutable item:
// SHA-1 of the public key concatenated with the salt.
item_target_mutable :: proc(pubkey: [ITEM_PUBKEY_SIZE]u8, salt: []u8) -> (target: Node_Id, ok: bool) {
	if len(salt) > ITEM_SALT_MAX {
		return Node_Id{}, false
	}
	pubkey_local := pubkey
	return sha1_of(pubkey_local[:], salt), true
}

// mutable_sign_buffer builds the exact bytes an ed25519 signature
// covers (BEP 44 "Signature Verification"): the optional
// `4:salt<len>:<salt>` prefix, then `3:seqi<seq>e1:v<encoded value>`.
// The result is owned; free it with delete(buf, allocator).
mutable_sign_buffer :: proc(salt: []u8, seq: i64, encoded_value: []u8, allocator := context.allocator) -> ([]u8, bool) {
	if seq < 0 || len(salt) > ITEM_SALT_MAX || len(encoded_value) == 0 || len(encoded_value) > ITEM_VALUE_MAX {
		return nil, false
	}
	seq_scratch: [24]u8
	seq_text := format_i64_into(seq_scratch[:], seq)
	buf := make([dynamic]u8, 0, allocator)
	if len(salt) > 0 {
		append_sign_bytes(&buf, bytes_of("4:salt"))
		append_sign_number(&buf, len(salt))
		append_sign_byte(&buf, ':')
		_, _ = append(&buf, ..salt)
	}
	append_sign_bytes(&buf, bytes_of("3:seqi"))
	append_sign_bytes(&buf, bytes_of(seq_text))
	append_sign_bytes(&buf, bytes_of("e1:v"))
	_, _ = append(&buf, ..encoded_value)
	out := buf[:]
	return out, true
}

append_sign_bytes :: proc(buf: ^[dynamic]u8, data: []u8) {
	_, _ = append(buf, ..data)
}

append_sign_byte :: proc(buf: ^[dynamic]u8, b: u8) {
	_, _ = append(buf, b)
}

append_sign_number :: proc(buf: ^[dynamic]u8, n: int) {
	scratch: [24]u8
	append_sign_bytes(buf, bytes_of(format_i64_into(scratch[:], i64(n))))
}

// format_i64_into renders v in decimal into dst (at least 20 bytes),
// returning the used suffix. seq >= 0 in all BEP 44 uses, but
// negative values render correctly too.
format_i64_into :: proc(dst: []u8, v: i64) -> string {
	if len(dst) == 0 {
		return ""
	}
	mag: u64 = u64(v)
	negative := v < 0
	if negative {
		mag = u64(-(v + 1)) + 1
	}
	pos := len(dst)
	if mag == 0 {
		pos -= 1
		dst[pos] = '0'
	}
	for mag > 0 && pos > 0 {
		pos -= 1
		dst[pos] = '0' + u8(mag % 10)
		mag /= 10
	}
	if negative && pos > 0 {
		pos -= 1
		dst[pos] = '-'
	}
	return transmute(string)dst[pos:]
}

// mutable_item_verify checks an ed25519 signature over the BEP 44
// signed buffer for (salt, seq, encoded_value) under pubkey.
mutable_item_verify :: proc(pubkey: [ITEM_PUBKEY_SIZE]u8, sig: [ITEM_SIG_SIZE]u8, salt: []u8, seq: i64, encoded_value: []u8) -> bool {
	buffer, ok := mutable_sign_buffer(salt, seq, encoded_value, context.temp_allocator)
	if !ok {
		return false
	}
	defer delete(buffer, context.temp_allocator)
	pub: ed25519.Public_Key
	pubkey_local := pubkey
	sig_local := sig
	if !ed25519.public_key_set_bytes(&pub, pubkey_local[:]) {
		return false
	}
	return ed25519.verify(&pub, buffer, sig_local[:])
}

// mutable_item_sign signs (salt, seq, encoded_value) with the 32-byte
// ed25519 seed. Use mutable_item_pubkey to get the matching key.
mutable_item_sign :: proc(seed32: []u8, salt: []u8, seq: i64, encoded_value: []u8) -> (sig: [ITEM_SIG_SIZE]u8, ok: bool) {
	if len(seed32) != 32 {
		return [ITEM_SIG_SIZE]u8{}, false
	}
	buffer, buf_ok := mutable_sign_buffer(salt, seq, encoded_value, context.temp_allocator)
	if !buf_ok {
		return [ITEM_SIG_SIZE]u8{}, false
	}
	defer delete(buffer, context.temp_allocator)
	priv: ed25519.Private_Key
	if !ed25519.private_key_set_bytes(&priv, seed32) {
		return [ITEM_SIG_SIZE]u8{}, false
	}
	ed25519.sign(&priv, buffer, sig[:])
	return sig, true
}

// mutable_item_pubkey derives the ed25519 public key for a 32-byte
// seed. The second result is false for a wrong-length seed.
mutable_item_pubkey :: proc(seed32: []u8) -> (pubkey: [ITEM_PUBKEY_SIZE]u8, ok: bool) {
	if len(seed32) != 32 {
		return [ITEM_PUBKEY_SIZE]u8{}, false
	}
	priv: ed25519.Private_Key
	if !ed25519.private_key_set_bytes(&priv, seed32) {
		return [ITEM_PUBKEY_SIZE]u8{}, false
	}
	ed25519.private_key_public_bytes(&priv, pubkey[:])
	return pubkey, true
}

// item_verify checks a received item against its target: immutable
// items must hash to target; mutable items must hash (pubkey+salt)
// to target and carry a valid signature. salt is the caller's known
// salt for the lookup (empty when none).
item_verify :: proc(item: Stored_Item, target: Node_Id, salt: []u8) -> bool {
	if !item.mutable {
		got, ok := item_target_immutable(item.value)
		return ok && got == target
	}
	got, ok := item_target_mutable(item.pubkey, salt)
	if !ok || got != target {
		return false
	}
	return mutable_item_verify(item.pubkey, item.sig, salt, item.seq, item.value)
}
