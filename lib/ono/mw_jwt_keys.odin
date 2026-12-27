package ono

import "base:runtime"
import "core:sync"
import jwt "onaz:crypto/jwt"

// Jwt_Keys owns a replaceable set of verification keys. Do not copy it after use.
Jwt_Keys :: struct {
	_lock: sync.RW_Mutex,
	_set:  jwt.Jwks,
}

// jwt_keys_set replaces the set. A custom allocator must remain valid and be safe across threads.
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

// jwt_keys_destroy releases the set after the application has stopped using it.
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
