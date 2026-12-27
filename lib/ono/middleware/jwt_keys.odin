package middleware


import "base:runtime"
import "core:sync"
import jwt "onaz:crypto/jwt"

// Jwt_Keys owns a replaceable set of verification keys. Do not copy it after use.

// jwt_keys_set replaces the key set of k with the JWKS document json. Every key needs a unique, non-empty kid.
// Fails: the jwt error for a nil set, a document over 1 MiB, a bad or duplicate kid, or no memory.
// Memory: the parsed set is owned by k until the next set or jwt_keys_destroy; the old set is destroyed at the swap.
// Thread: any thread. A custom allocator must stay valid and thread-safe. Use: middleware.jwt_keys_set(&keys, jwks_json) or_return
// See: Jwt_Keys, jwt_keys_destroy
@(require_results)
jwt_keys_set :: proc(k: ^Jwt_Keys, json: []u8, allocator: runtime.Allocator = {}) -> jwt.Error {
	if k == nil || len(json) > 1024 * 1024 {
		return .Invalid_Key
	}
	alloc := allocator if allocator.procedure != nil else runtime.heap_allocator()
	set, err := jwt.jwks_parse(json, alloc)
	if err != .None {
		return err
	}
	for key, i in set.keys {
		if len(key.kid) == 0 {
			jwt.jwks_destroy(&set)
			return .Invalid_Key
		}
		_, _, key_err := jwt.jwk_to_verify_key(key)
		if key_err != .None {
			jwt.jwks_destroy(&set)
			return key_err
		}
		for other in set.keys[:i] {
			if key.kid == other.kid {
				jwt.jwks_destroy(&set)
				return .Invalid_Key
			}
		}
	}
	sync.rw_mutex_lock(&k._lock)
	old := k._set
	k._set = set
	sync.rw_mutex_unlock(&k._lock)
	jwt.jwks_destroy(&old)
	return .None
}

// jwt_keys_destroy releases the key set of k. Stop using k (and any Jwt that reads it) first.
// Fails: none. A nil set does nothing. See: jwt_keys_set, Jwt_Keys
jwt_keys_destroy :: proc(k: ^Jwt_Keys) {
	if k == nil {
		return
	}
	sync.rw_mutex_lock(&k._lock)
	old := k._set
	k._set = {}
	sync.rw_mutex_unlock(&k._lock)
	jwt.jwks_destroy(&old)
}
