package dht

// Rotating-secret tokens (BEP 5): a token is 8-byte BE issue-seconds
// plus the 32-byte HMAC-SHA256 tag of (seconds || ip) under the secret
// of that 300-second epoch. Secrets live in a fixed 3-slot ring, so
// issue/verify allocate nothing. This mirrors crates/fdm-dht token.rs
// (HMAC-SHA256, 40-byte tokens), not the SHA-1 hint in the brief.

import "core:crypto"
import "core:net"
import "core:crypto/hash"
import "core:crypto/hmac"
import "core:time"

TOKEN_EPOCH_SECONDS :: 300
TOKEN_VALID_SECONDS :: 600
TOKEN_SIZE :: 40
TOKEN_SECRET_SIZE :: 32
TOKEN_SLOTS :: 3

Token_Secret :: struct {
	epoch:  u64,
	secret: [TOKEN_SECRET_SIZE]u8,
	valid:  bool,
}

// Token_Manager rotates secrets every TOKEN_EPOCH_SECONDS and keeps
// the current epoch plus the previous two. Times are Ticks measured
// from origin (any monotonic origin works).
Token_Manager :: struct {
	origin:  time.Tick,
	slots:   [TOKEN_SLOTS]Token_Secret,
	slot_len: int,
	ready:   bool,
}

token_manager_init_with_secret :: proc(tm: ^Token_Manager, origin: time.Tick, secret: [TOKEN_SECRET_SIZE]u8) -> bool {
	if tm == nil || tm.ready {
		return false
	}
	tm^ = Token_Manager{origin = origin, ready = true}
	tm.slots[0] = Token_Secret{epoch = 0, secret = secret, valid = true}
	tm.slot_len = 1
	return true
}

// token_manager_init seeds the first secret from the system RNG.
token_manager_init :: proc(tm: ^Token_Manager, origin: time.Tick) -> bool {
	secret: [TOKEN_SECRET_SIZE]u8
	crypto.rand_bytes(secret[:])
	return token_manager_init_with_secret(tm, origin, secret)
}

token_seconds :: proc(tm: ^Token_Manager, now: time.Tick) -> u64 {
	age := time.tick_diff(tm.origin, now)
	if age < 0 {
		return 0
	}
	return u64(age / time.Second)
}

// token_rotate ensures a secret exists for now's epoch, dropping any
// older than current-2. Returns the elapsed seconds.
token_rotate :: proc(tm: ^Token_Manager, now: time.Tick) -> u64 {
	seconds := token_seconds(tm, now)
	epoch := seconds / TOKEN_EPOCH_SECONDS
	if tm.slot_len > 0 && tm.slots[tm.slot_len - 1].epoch == epoch {
		return seconds
	}
	keep := 0
	for i in 0 ..< tm.slot_len {
		if epoch - min(epoch, tm.slots[i].epoch) <= 2 {
			tm.slots[keep] = tm.slots[i]
			keep += 1
		}
	}
	tm.slot_len = keep
	secret: [TOKEN_SECRET_SIZE]u8
	crypto.rand_bytes(secret[:])
	tm.slots[tm.slot_len] = Token_Secret{epoch = epoch, secret = secret, valid = true}
	tm.slot_len += 1
	return seconds
}

token_secret_for_epoch :: proc(tm: ^Token_Manager, epoch: u64) -> (secret: [TOKEN_SECRET_SIZE]u8, ok: bool) {
	for i in 0 ..< tm.slot_len {
		if tm.slots[i].valid && tm.slots[i].epoch == epoch {
			return tm.slots[i].secret, true
		}
	}
	return [TOKEN_SECRET_SIZE]u8{}, false
}

write_u64_be :: proc(dst: []u8, value: u64) {
	for i in 0 ..< 8 {
		dst[i] = u8(value >> u32(56 - 8 * i))
	}
}

read_u64_be :: proc(src: []u8) -> u64 {
	value: u64 = 0
	for i in 0 ..< 8 {
		value = (value << 8) | u64(src[i])
	}
	return value
}

// token_issue writes a fresh 40-byte token for ip into out (len 40).
token_issue :: proc(tm: ^Token_Manager, ip: net.IP4_Address, now: time.Tick, out: []u8) -> bool {
	if tm == nil || !tm.ready || len(out) != TOKEN_SIZE {
		return false
	}
	seconds := token_rotate(tm, now)
	secret, secret_ok := token_secret_for_epoch(tm, seconds / TOKEN_EPOCH_SECONDS)
	if !secret_ok {
		return false
	}
	write_u64_be(out[0:8], seconds)
	message: [12]u8
	copy(message[0:8], out[0:8])
		for i in 0 ..< 4 {
		message[8 + i] = ip[i]
	}
	tag: [32]u8
	hmac.sum(hash.Algorithm.SHA256, tag[:], message[:], secret[:])
	copy(out[8:40], tag[:])
	return true
}

// token_verify checks a token for ip in constant time (via hmac.verify)
// and with no allocation. Tokens expire after TOKEN_VALID_SECONDS.
token_verify :: proc(tm: ^Token_Manager, ip: net.IP4_Address, token: []u8, now: time.Tick) -> bool {
	if tm == nil || !tm.ready || len(token) != TOKEN_SIZE {
		return false
	}
	seconds := token_rotate(tm, now)
	issued := read_u64_be(token[0:8])
	if issued > seconds || seconds - issued > TOKEN_VALID_SECONDS {
		return false
	}
	secret, secret_ok := token_secret_for_epoch(tm, issued / TOKEN_EPOCH_SECONDS)
	if !secret_ok {
		return false
	}
	message: [12]u8
	copy(message[0:8], token[0:8])
		for i in 0 ..< 4 {
		message[8 + i] = ip[i]
	}
	return hmac.verify(hash.Algorithm.SHA256, token[8:40], message[:], secret[:])
}

// token_issue6 is token_issue for IPv6: the HMAC message is the
// 8-byte issue-seconds plus the 16-byte IPv6 address (24 bytes), so
// tokens stay 40 bytes and the rotating-secret scheme is unchanged.
token_issue6 :: proc(tm: ^Token_Manager, ip: net.IP6_Address, now: time.Tick, out: []u8) -> bool {
	if tm == nil || !tm.ready || len(out) != TOKEN_SIZE {
		return false
	}
	seconds := token_rotate(tm, now)
	secret, secret_ok := token_secret_for_epoch(tm, seconds / TOKEN_EPOCH_SECONDS)
	if !secret_ok {
		return false
	}
	write_u64_be(out[0:8], seconds)
	message: [24]u8
	copy(message[0:8], out[0:8])
	raw := transmute([16]u8)ip
	copy(message[8:24], raw[:])
	tag: [32]u8
	hmac.sum(hash.Algorithm.SHA256, tag[:], message[:], secret[:])
	copy(out[8:40], tag[:])
	return true
}

// token_verify6 is token_verify for IPv6 tokens (see token_issue6).
token_verify6 :: proc(tm: ^Token_Manager, ip: net.IP6_Address, token: []u8, now: time.Tick) -> bool {
	if tm == nil || !tm.ready || len(token) != TOKEN_SIZE {
		return false
	}
	seconds := token_rotate(tm, now)
	issued := read_u64_be(token[0:8])
	if issued > seconds || seconds - issued > TOKEN_VALID_SECONDS {
		return false
	}
	secret, secret_ok := token_secret_for_epoch(tm, issued / TOKEN_EPOCH_SECONDS)
	if !secret_ok {
		return false
	}
	message: [24]u8
	copy(message[0:8], token[0:8])
	raw := transmute([16]u8)ip
	copy(message[8:24], raw[:])
	return hmac.verify(hash.Algorithm.SHA256, token[8:40], message[:], secret[:])
}